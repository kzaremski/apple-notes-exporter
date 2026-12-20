//
//  EngineParityTests.swift
//  Apple Notes Exporter
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import XCTest
import Combine
@testable import Apple_Notes_Exporter

/// Exports the same notes through the app's engine and the CLI's engine and
/// compares what lands on disk.
///
/// Every bug in this codebase's largest class had the same shape: two engines
/// implementing one behaviour, drifting apart, and nothing noticing. Those were
/// found by reading the two implementations side by side, which does not scale
/// and does not stay done. This does.
///
/// It runs against a generated legacy-schema database, so it needs no Notes
/// library and no Full Disk Access.
@MainActor
final class EngineParityTests: XCTestCase {

    // MARK: - Fixture

    /// The legacy (iOS 8) schema: four plain tables with raw-text bodies. The
    /// parser selects it when ZICNOTEDATA is absent, which avoids needing a
    /// protobuf generator just to have something to export.
    private static let fixtureSQL = """
    CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, ZACCOUNTIDENTIFIER TEXT, ZNAME TEXT);
    CREATE TABLE ZSTORE (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT, ZACCOUNT INTEGER);
    CREATE TABLE ZNOTEBODY (Z_PK INTEGER PRIMARY KEY, ZCONTENT TEXT);
    CREATE TABLE ZNOTE (Z_PK INTEGER PRIMARY KEY, ZCREATIONDATE REAL,
                        ZMODIFICATIONDATE REAL, ZTITLE TEXT, ZBODY INTEGER, ZSTORE INTEGER);
    INSERT INTO ZACCOUNT VALUES (1, 'fixture-account-1', 'Fixture');
    INSERT INTO ZSTORE VALUES (1, 'Notes', 1);
    INSERT INTO ZSTORE VALUES (2, 'Work', 1);
    INSERT INTO ZNOTEBODY VALUES (1, 'Body with an ampersand & a <tag> and "quotes".');
    INSERT INTO ZNOTEBODY VALUES (2, 'Second note. Unicode: café — dash.');
    INSERT INTO ZNOTEBODY VALUES (3, 'Third note in the Work folder.');
    INSERT INTO ZNOTE VALUES (1, 727012800, 728559000, 'First Note', 1, 1);
    INSERT INTO ZNOTE VALUES (2, 727012800, 728559000, 'Second Note & Friends', 2, 1);
    INSERT INTO ZNOTE VALUES (3, 727012800, 728559000, 'Work Note', 3, 2);
    """

    private func makeFixtureDatabase() throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let db = dir.appendingPathComponent("NoteStore.sqlite")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db.path]
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(Data(Self.fixtureSQL.utf8))
        stdin.fileHandleForWriting.closeFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: db.path) else {
            throw XCTSkip("could not build the fixture database with /usr/bin/sqlite3")
        }
        return db.path
    }

    private func makeOutputDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - Comparison

    /// Dates are stamped at export time and legitimately differ between two
    /// runs, so they are masked before comparing. Everything else must match.
    private func normalize(_ text: String) -> String {
        var result = text
        let datePatterns = [
            #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z"#,      // ISO 8601
            #"\d{8}T\d{6}Z"#,                                       // ENEX
            #"\w{3}, \d{2} \w{3} \d{4} \d{2}:\d{2}:\d{2} [+-]\d{4}"#, // RFC 822
            #"\w{3} \d{1,2}, \d{4} at \d{1,2}:\d{2}\s?[AP]M"#,      // medium/short
            #"\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}"#,
        ]
        for pattern in datePatterns {
            result = result.replacingOccurrences(
                of: pattern, with: "<DATE>", options: .regularExpression)
        }
        return result
    }

    private func filesUnder(_ root: URL) -> [String: String] {
        var files: [String: String] = [:]
        // /var and /private/var are the same place; resolve so the relative
        // path strips cleanly whichever form the enumerator hands back.
        let base = root.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            guard !isDirectory.boolValue, !url.lastPathComponent.hasPrefix(".") else { continue }
            let resolved = url.resolvingSymlinksInPath().path
            let relative = resolved.hasPrefix(base + "/")
                ? String(resolved.dropFirst(base.count + 1))
                : url.lastPathComponent
            files[relative] = (try? String(contentsOf: url, encoding: .utf8)) ?? "<binary>"
        }
        return files
    }

    // MARK: - Driving each engine

    private func exportViaApp(
        format: ExportFormat, db: String, to output: URL, configure: (inout ExportConfigurations) -> Void = { _ in }
    ) async throws {
        let repository = DatabaseNotesRepository(databasePath: db)
        let viewModel = ExportViewModel(repository: repository)
        // Not ExportConfigurations.load(): that reads this machine's real
        // preferences and would make the comparison depend on them.
        var configs = ExportConfigurations.default
        configure(&configs)
        viewModel.configurations = configs

        let notes = try await repository.fetchNotes(includeDeleted: false)
        await viewModel.exportNotes(notes, toDirectory: output, format: format, includeAttachments: true)
    }

    private func exportViaCLI(
        format: ExportFormat, db: String, to output: URL, configure: (inout ExportConfigurations) -> Void = { _ in }
    ) async throws {
        var configs = ExportConfigurations.default
        configure(&configs)
        let engine = CLIExportEngine(databasePath: db, configurations: configs)
        let repository = DatabaseNotesRepository(databasePath: db)
        let notes = try await repository.fetchNotes(includeDeleted: false)
        _ = try await engine.exportNotes(
            notes, toDirectory: output, format: format,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progressHandler: { _, _ in }
        )
    }

    // MARK: - Tests

    func test_appAndCLIProduceTheSameFilesForEveryTextFormat() async throws {
        let db = try makeFixtureDatabase()

        // The packaged formats carry timestamps and compressed streams, so they
        // never compare byte for byte; they are compared by structure in
        // test_appAndCLIProduceTheSamePackagedStructure.
        let formats = ExportFormat.allCases.filter { !$0.isBinaryFormat }

        var mismatches: [String] = []

        for format in formats {
            let appOut = try makeOutputDirectory()
            let cliOut = try makeOutputDirectory()

            try await exportViaApp(format: format, db: db, to: appOut)
            try await exportViaCLI(format: format, db: db, to: cliOut)

            let appFiles = filesUnder(appOut)
            let cliFiles = filesUnder(cliOut)

            if Set(appFiles.keys) != Set(cliFiles.keys) {
                let onlyApp = Set(appFiles.keys).subtracting(cliFiles.keys).sorted()
                let onlyCLI = Set(cliFiles.keys).subtracting(appFiles.keys).sorted()
                mismatches.append("\(format.rawValue): different files. app-only=\(onlyApp) cli-only=\(onlyCLI)")
                continue
            }

            for (path, appText) in appFiles.sorted(by: { $0.key < $1.key }) {
                let cliText = cliFiles[path] ?? ""
                if normalize(appText) != normalize(cliText) {
                    dump("\(format.rawValue)-\(path)", app: normalize(appText), cli: normalize(cliText))
                    mismatches.append("\(format.rawValue): \(path) differs\n"
                        + "  app: \(firstDifference(normalize(appText), normalize(cliText)))")
                }
            }
        }

        record(mismatches, as: "per-note")
        XCTAssertTrue(
            mismatches.isEmpty,
            "The app and the CLI disagree:\n" + mismatches.joined(separator: "\n")
        )
    }

    func test_appAndCLIAgreeOnSingleFileOutput() async throws {
        let db = try makeFixtureDatabase()
        var mismatches: [String] = []

        for format in ExportFormat.allCases where format.supportsConcatenation {
            let appOut = try makeOutputDirectory()
            let cliOut = try makeOutputDirectory()
            let single = { (c: inout ExportConfigurations) in c.concatenateOutput = true }

            try await exportViaApp(format: format, db: db, to: appOut, configure: single)
            try await exportViaCLI(format: format, db: db, to: cliOut, configure: single)

            let appFiles = filesUnder(appOut)
            let cliFiles = filesUnder(cliOut)

            guard appFiles.count == 1, cliFiles.count == 1 else {
                mismatches.append("\(format.rawValue): expected one file each, got app=\(appFiles.count) cli=\(cliFiles.count)")
                continue
            }
            let appText = normalize(appFiles.values.first ?? "")
            let cliText = normalize(cliFiles.values.first ?? "")
            if appText != cliText {
                dump("single-\(format.rawValue)", app: appText, cli: cliText)
                mismatches.append("\(format.rawValue): joined output differs\n  \(firstDifference(appText, cliText))")
            }
        }

        record(mismatches, as: "single-file")
        XCTAssertTrue(
            mismatches.isEmpty,
            "The app and the CLI disagree on Single File output:\n" + mismatches.joined(separator: "\n")
        )
    }

    /// A parity failure is a long report, and `xcodebuild`'s summary output
    /// truncates assertion messages. Write it somewhere readable too.
    /// DOCX, ODT and EPUB are zip containers whose bytes differ every run, so
    /// compare what is inside them instead: the same files, in the same places.
    ///
    /// The formats that write a .pdf are left out: a PDF is a flat document
    /// rather than a zip container, so it has no members to compare. PDF also
    /// renders through WebKit asynchronously, which makes it the one format
    /// whose output this test cannot compare cheaply: the export matrix
    /// covers both structurally instead.
    func test_appAndCLIProduceTheSamePackagedStructure() async throws {
        let db = try makeFixtureDatabase()
        var mismatches: [String] = []

        // Derived rather than an exclusion list, so a future format that
        // writes a .pdf does not silently land in a zip comparison.
        for format in ExportFormat.allCases
        where format.isBinaryFormat && format.fileExtension != "pdf" {
            let appOut = try makeOutputDirectory()
            let cliOut = try makeOutputDirectory()

            try await exportViaApp(format: format, db: db, to: appOut)
            try await exportViaCLI(format: format, db: db, to: cliOut)

            let appFiles = Set(filesUnder(appOut).keys)
            let cliFiles = Set(filesUnder(cliOut).keys)
            guard appFiles == cliFiles else {
                mismatches.append("\(format.rawValue): different files. "
                    + "app-only=\(appFiles.subtracting(cliFiles).sorted()) "
                    + "cli-only=\(cliFiles.subtracting(appFiles).sorted())")
                continue
            }

            for relative in appFiles.sorted() {
                let appMembers = zipMembers(at: appOut.appendingPathComponent(relative))
                let cliMembers = zipMembers(at: cliOut.appendingPathComponent(relative))
                if appMembers.isEmpty {
                    mismatches.append("\(format.rawValue): \(relative) is not a readable zip container")
                } else if appMembers != cliMembers {
                    mismatches.append("\(format.rawValue): \(relative) holds different members. "
                        + "app-only=\(appMembers.subtracting(cliMembers).sorted()) "
                        + "cli-only=\(cliMembers.subtracting(appMembers).sorted())")
                }
            }
        }

        record(mismatches, as: "packaged")
        XCTAssertTrue(
            mismatches.isEmpty,
            "The app and the CLI disagree on packaged output:\n" + mismatches.joined(separator: "\n")
        )
    }

    // MARK: - In-session freshness (GUI)

    /// Apply SQL to an existing fixture database, standing in for the user
    /// editing their library in Apple Notes while the app stays open.
    private func runSQLite(_ sql: String, on db: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [db]
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(Data(sql.utf8))
        stdin.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw XCTSkip("could not modify the fixture database with /usr/bin/sqlite3")
        }
    }

    private func assertNoExportError(_ viewModel: ExportViewModel, file: StaticString = #filePath, line: UInt = #line) {
        if case .error(let message) = viewModel.exportState {
            XCTFail("export failed: \(message)", file: file, line: line)
        }
    }

    func test_appSync_seesLibraryChangesWithinOneSession() async throws {
        // Regression: the app read NoteStore once per launch. A second sync in
        // the same session kept the deleted note's file and wrote the edited
        // note's old body, because both the selection and the library it was
        // judged against came from the launch-time snapshot.
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let repository = DatabaseNotesRepository(databasePath: db)
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        viewModel.configurations = configs

        // The GUI's selection, loaded once and reused for the whole session.
        let selection = try await repository.fetchNotes(includeDeleted: false)
        await viewModel.exportNotes(selection, toDirectory: output, format: .markdown, includeAttachments: true)
        assertNoExportError(viewModel)
        let before = filesUnder(output)
        XCTAssertTrue(before.keys.contains { $0.hasSuffix("Second Note & Friends.md") }, "\(before.keys.sorted())")

        try runSQLite("""
        DELETE FROM ZNOTE WHERE Z_PK = 2;
        UPDATE ZNOTEBODY SET ZCONTENT = 'Edited after the first sync.' WHERE Z_PK = 1;
        UPDATE ZNOTE SET ZMODIFICATIONDATE = 728600000 WHERE Z_PK = 1;
        """, on: db)

        await viewModel.exportNotes(selection, toDirectory: output, format: .markdown, includeAttachments: true)
        assertNoExportError(viewModel)
        let after = filesUnder(output)

        XCTAssertFalse(after.keys.contains { $0.hasSuffix("Second Note & Friends.md") },
                       "a note deleted in Apple Notes must be pruned: \(after.keys.sorted())")
        let edited = after.first { $0.key.hasSuffix("First Note.md") }?.value ?? ""
        XCTAssertTrue(edited.contains("Edited after the first sync."), "edit was not picked up:\n\(edited)")
        XCTAssertTrue(after.keys.contains { $0.hasSuffix("Work Note.md") }, "an untouched note must stay")
    }

    func test_notesViewModelReload_seesChangesMadeSinceLaunch() async throws {
        let db = try makeFixtureDatabase()
        let viewModel = NotesViewModel(repository: DatabaseNotesRepository(databasePath: db), defaults: isolatedDefaults())
        await viewModel.loadNotes()
        XCTAssertEqual(viewModel.allNotes.count, 3)

        try runSQLite("DELETE FROM ZNOTE WHERE Z_PK = 2;", on: db)
        await viewModel.reload()

        XCTAssertEqual(viewModel.allNotes.count, 2, "reload must re-read NoteStore, not the launch snapshot")
    }

    /// Load the library the way the GUI does, add a note to the Work folder
    /// behind its back, then export the GUI's selection from the same session.
    private func exportAfterNoteCreatedSinceLoad(
        adjustSelection: (NotesViewModel) -> Void
    ) async throws -> [String: String] {
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let repository = DatabaseNotesRepository(databasePath: db)
        let notesViewModel = NotesViewModel(repository: repository, defaults: isolatedDefaults())
        await notesViewModel.loadNotes()
        adjustSelection(notesViewModel)
        let selection = notesViewModel.selectedNotes
        let scope = notesViewModel.newNoteSelectionScope

        try runSQLite("""
        INSERT INTO ZNOTEBODY VALUES (4, 'Created after the library loaded.');
        INSERT INTO ZNOTE VALUES (4, 727012800, 728559000, 'Late Note', 4, 2);
        """, on: db)

        let exportViewModel = ExportViewModel(repository: repository)
        exportViewModel.configurations = ExportConfigurations.default
        await exportViewModel.exportNotes(
            selection, toDirectory: output, format: .markdown,
            includeAttachments: true, newNoteScope: scope
        )
        assertNoExportError(exportViewModel)
        return filesUnder(output)
    }

    func test_appExport_includesNotesCreatedSinceLoadWhenEverythingWasSelected() async throws {
        let files = try await exportAfterNoteCreatedSinceLoad { _ in }
        XCTAssertTrue(files.keys.contains { $0.hasSuffix("Late Note.md") },
                      "a wholesale selection must pick up new notes: \(files.keys.sorted())")
    }

    func test_appExport_leavesNewNotesOutOfAHandPickedSelection() async throws {
        let files = try await exportAfterNoteCreatedSinceLoad { viewModel in
            // Deselecting the folder's only note turns it into a hand-picked
            // selection, so the folder no longer counts as selected wholesale.
            if let work = viewModel.allNotes.first(where: { $0.title == "Work Note" }) {
                viewModel.toggleNote(work.id)
            }
        }
        XCTAssertFalse(files.keys.contains { $0.hasSuffix("Late Note.md") }, "\(files.keys.sorted())")
        XCTAssertFalse(files.keys.contains { $0.hasSuffix("Work Note.md") }, "\(files.keys.sorted())")
    }

    func test_appExport_newNoteInADuplicateSameNamedFolderJoinsAWholeFolderSelection() async throws {
        // Same-named sibling folders (common with CloudKit) share one tree
        // node that shows only the first folder's id. A note created after
        // load in the second "Work" must still count as inside the selected
        // folder.
        let db = try makeFixtureDatabase()
        try runSQLite("INSERT INTO ZSTORE VALUES (3, 'Work', 1);", on: db)
        let output = try makeOutputDirectory()
        let repository = DatabaseNotesRepository(databasePath: db)
        let notesViewModel = NotesViewModel(repository: repository, defaults: isolatedDefaults())
        await notesViewModel.loadNotes()
        // Deselect a note outside Work so the account is not selected
        // wholesale and only the folder rule can admit the new note.
        if let first = notesViewModel.allNotes.first(where: { $0.title == "First Note" }) {
            notesViewModel.toggleNote(first.id)
        }
        let selection = notesViewModel.selectedNotes
        let scope = notesViewModel.newNoteSelectionScope
        XCTAssertTrue(scope.accountIds.isEmpty, "the account must not be wholly selected for this test")

        try runSQLite("""
        INSERT INTO ZNOTEBODY VALUES (4, 'Created in the duplicate Work folder.');
        INSERT INTO ZNOTE VALUES (4, 727012800, 728559000, 'Late Note', 4, 3);
        """, on: db)

        let exportViewModel = ExportViewModel(repository: repository)
        exportViewModel.configurations = ExportConfigurations.default
        await exportViewModel.exportNotes(
            selection, toDirectory: output, format: .markdown,
            includeAttachments: true, newNoteScope: scope
        )
        assertNoExportError(exportViewModel)
        let files = filesUnder(output)
        XCTAssertTrue(files.keys.contains { $0.hasSuffix("Late Note.md") }, "\(files.keys.sorted())")
        XCTAssertFalse(files.keys.contains { $0.hasSuffix("First Note.md") }, "\(files.keys.sorted())")
    }

    /// Forwards to a real repository, except that the note fetches for which
    /// `isEmptyRead` returns true (by 1-based call number) come back empty,
    /// standing in for a NoteStore read that returns nothing (TCC / WAL).
    private final class EmptyNotesReadRepository: NotesRepository {
        let base: DatabaseNotesRepository
        let isEmptyRead: (Int) -> Bool
        private(set) var noteFetches = 0

        init(base: DatabaseNotesRepository, isEmptyRead: @escaping (Int) -> Bool) {
            self.base = base
            self.isEmptyRead = isEmptyRead
        }

        func fetchNotes(includeDeleted: Bool) async throws -> [NotesNote] {
            noteFetches += 1
            if isEmptyRead(noteFetches) { return [] }
            return try await base.fetchNotes(includeDeleted: includeDeleted)
        }
        func fetchAccounts() async throws -> [NotesAccount] { try await base.fetchAccounts() }
        func fetchFolders() async throws -> [NotesFolder] { try await base.fetchFolders() }
        func fetchAttachment(id: String) async throws -> Data { try await base.fetchAttachment(id: id) }
        func fetchAttachmentFilename(id: String) async -> String? { await base.fetchAttachmentFilename(id: id) }
        func fetchGalleryChildren(galleryId: String, accountId: String?) async throws -> [GalleryChild] {
            try await base.fetchGalleryChildren(galleryId: galleryId, accountId: accountId)
        }
        func generateHTML(forNoteId noteId: String) async throws -> String {
            try await base.generateHTML(forNoteId: noteId)
        }
        func processAttachmentHTML(
            _ html: String, attachments: [NotesAttachment], attachmentPaths: [String: String],
            exportDirectory: String?, embedImages: Bool, linkEmbeddedImages: Bool
        ) async -> String {
            await base.processAttachmentHTML(
                html, attachments: attachments, attachmentPaths: attachmentPaths,
                exportDirectory: exportDirectory, embedImages: embedImages, linkEmbeddedImages: linkEmbeddedImages
            )
        }
        func fetchHierarchy(sortBy: NoteSortOption, foldersOnTop: Bool) async throws -> NotesHierarchy {
            try await base.fetchHierarchy(sortBy: sortBy, foldersOnTop: foldersOnTop)
        }
        func invalidateCache() { base.invalidateCache() }
    }

    func test_appSync_emptyLibraryReadAtExportExportsTheSelectionAndPrunesNothing() async throws {
        // Regression: the pre-export refresh trusted an empty read, dropped
        // every selected note, and reported the sync as up to date.
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let base = DatabaseNotesRepository(databasePath: db)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true

        let selection = try await base.fetchNotes(includeDeleted: false)
        let first = ExportViewModel(repository: base)
        first.configurations = configs
        await first.exportNotes(selection, toDirectory: output, format: .markdown, includeAttachments: true)
        assertNoExportError(first)
        let before = filesUnder(output)

        // Edit one note so the sync has something to write.
        try runSQLite("""
        UPDATE ZNOTEBODY SET ZCONTENT = 'Edited before the empty read.' WHERE Z_PK = 1;
        UPDATE ZNOTE SET ZMODIFICATIONDATE = 728600000 WHERE Z_PK = 1;
        """, on: db)
        base.invalidateCache()
        let edited = try await base.fetchNotes(includeDeleted: false)

        let flaky = EmptyNotesReadRepository(base: base, isEmptyRead: { _ in true })
        let second = ExportViewModel(repository: flaky)
        second.configurations = configs
        await second.exportNotes(edited, toDirectory: output, format: .markdown, includeAttachments: true)
        assertNoExportError(second)
        let after = filesUnder(output)

        XCTAssertGreaterThan(flaky.noteFetches, 1, "an empty read must be retried before it is trusted")
        XCTAssertEqual(Set(after.keys), Set(before.keys), "an empty read must not prune anything")
        let firstNote = after.first { $0.key.hasSuffix("First Note.md") }?.value ?? ""
        XCTAssertTrue(firstNote.contains("Edited before the empty read."),
                      "the loaded selection must still be exported:\n\(firstNote)")
    }

    func test_appExport_emptyFirstReadAtExportIsRetried() async throws {
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let base = DatabaseNotesRepository(databasePath: db)
        let selection = try await base.fetchNotes(includeDeleted: false)
        try runSQLite("DELETE FROM ZNOTE WHERE Z_PK = 2;", on: db)

        // Only the first fetch comes back empty. The retry sees the real
        // library, so the note deleted since load is still dropped.
        let flaky = EmptyNotesReadRepository(base: base, isEmptyRead: { $0 == 1 })
        let viewModel = ExportViewModel(repository: flaky)
        viewModel.configurations = ExportConfigurations.default
        await viewModel.exportNotes(selection, toDirectory: output, format: .markdown, includeAttachments: true)
        assertNoExportError(viewModel)
        let files = filesUnder(output)

        XCTAssertEqual(flaky.noteFetches, 2)
        XCTAssertTrue(files.keys.contains { $0.hasSuffix("First Note.md") }, "\(files.keys.sorted())")
        XCTAssertFalse(files.keys.contains { $0.hasSuffix("Second Note & Friends.md") }, "\(files.keys.sorted())")
    }

    func test_sync_newNoteWithAnExportedTitleDoesNotOverwriteIt() async throws {
        // Regression: in sync mode a new note titled like an unchanged,
        // already exported note took that note's filename and overwrote it.
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()
        let sync = { (c: inout ExportConfigurations) in c.incrementalSync = true }

        try await exportViaApp(format: .markdown, db: db, to: appOut, configure: sync)
        try await exportViaCLI(format: .markdown, db: db, to: cliOut, configure: sync)

        try runSQLite("""
        INSERT INTO ZNOTEBODY VALUES (4, 'A newer note that reuses the title.');
        INSERT INTO ZNOTE VALUES (4, 727012800, 728600000, 'First Note', 4, 1);
        """, on: db)

        try await exportViaApp(format: .markdown, db: db, to: appOut, configure: sync)
        try await exportViaCLI(format: .markdown, db: db, to: cliOut, configure: sync)

        for (engine, output) in [("app", appOut), ("cli", cliOut)] {
            let files = filesUnder(output)
            let originals = files.filter { $0.key.hasSuffix("/First Note.md") }
            let copies = files.filter { $0.key.hasSuffix("/First Note (2).md") }
            XCTAssertEqual(originals.count, 1, "\(engine): \(files.keys.sorted())")
            XCTAssertEqual(copies.count, 1, "\(engine): \(files.keys.sorted())")
            XCTAssertTrue(originals.values.first?.contains("ampersand") ?? false,
                          "\(engine): the original note's file was overwritten")
            XCTAssertTrue(copies.values.first?.contains("reuses the title") ?? false, "\(engine)")
        }
    }

    // MARK: - Sync format switch

    private func manifestJSON(in output: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: output.appendingPathComponent("AppleNotesExportSyncWatermark.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Exported paths the manifest lists, read from the JSON on disk.
    private func manifestPaths(in output: URL) throws -> Set<String> {
        let notes = try XCTUnwrap(try manifestJSON(in: output)["notes"] as? [String: [String: Any]])
        var paths: Set<String> = []
        for entry in notes.values {
            if let path = entry["exportedPath"] as? String { paths.insert(path) }
            for attachment in entry["attachmentPaths"] as? [String] ?? [] { paths.insert(attachment) }
        }
        return paths
    }

    /// Strip the format fields, leaving the manifest an older build would
    /// have written.
    private func makeLegacyManifest(in output: URL) throws {
        let url = output.appendingPathComponent("AppleNotesExportSyncWatermark.json")
        var json = try manifestJSON(in: output)
        json.removeValue(forKey: "format")
        var notes = try XCTUnwrap(json["notes"] as? [String: [String: Any]])
        for (id, var entry) in notes {
            entry.removeValue(forKey: "format")
            notes[id] = entry
        }
        json["notes"] = notes
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    /// Sync the notes `select` keeps; the rest of the library still counts as
    /// present, as with a narrower --folder or a partial selection in the app.
    private func syncViaCLI(
        format: ExportFormat, db: String, to output: URL,
        select: (NotesNote) -> Bool = { _ in true }
    ) async throws -> CLIExportEngine.ExportResult {
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        let engine = CLIExportEngine(databasePath: db, configurations: configs)
        let library = try await DatabaseNotesRepository(databasePath: db).fetchNotes(includeDeleted: false)
        return try await engine.exportNotes(
            library.filter(select), toDirectory: output, format: format,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(library.map(\.id)),
            progressHandler: { _, _ in }
        )
    }

    private func syncViaApp(
        format: ExportFormat, db: String, to output: URL,
        select: (NotesNote) -> Bool = { _ in true }
    ) async throws -> ExportViewModel {
        let repository = DatabaseNotesRepository(databasePath: db)
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        viewModel.configurations = configs
        let notes = try await repository.fetchNotes(includeDeleted: false).filter(select)
        await viewModel.exportNotes(notes, toDirectory: output, format: format, includeAttachments: true)
        assertNoExportError(viewModel)
        return viewModel
    }

    private func successfulNotes(_ viewModel: ExportViewModel) -> Int? {
        if case .completed(let stats) = viewModel.exportState { return stats.successfulNotes }
        return nil
    }

    func test_sync_formatSwitchReexportsAndRemovesOnlyManifestFilesInAppAndCLI() async throws {
        // Regression: the manifest did not record the format, so a sync in a
        // new format judged every note up to date and wrote nothing.
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        _ = try await syncViaApp(format: .markdown, db: db, to: appOut)
        _ = try await syncViaCLI(format: .markdown, db: db, to: cliOut)

        var oldPaths: [String: Set<String>] = [:]
        for (engine, output) in [("app", appOut), ("cli", cliOut)] {
            oldPaths[engine] = try manifestPaths(in: output)
            XCTAssertEqual(oldPaths[engine]?.count, 3, "\(engine): \(filesUnder(output).keys.sorted())")
            // Files the manifest did not create, including a .md beside the
            // exported ones, must survive the switch.
            let account = try XCTUnwrap(oldPaths[engine]?.first?.split(separator: "/").first.map(String.init))
            try Data("mine".utf8).write(to: output.appendingPathComponent("\(account)/Notes/Hand written.md"))
            try Data("mine".utf8).write(to: output.appendingPathComponent("readme.txt"))
        }

        let appVM = try await syncViaApp(format: .html, db: db, to: appOut)
        let cliResult = try await syncViaCLI(format: .html, db: db, to: cliOut)
        XCTAssertEqual(successfulNotes(appVM), 3, "app must re-export every note in the new format")
        XCTAssertEqual(cliResult.exported, 3, "cli must re-export every note in the new format")
        // MCP returns this struct and Shortcuts summarizes it, so the switch
        // must be visible there, not only on stderr.
        XCTAssertEqual(cliResult.formatChange, SyncFormatChangeReport(
            previousFormat: "MD", newFormat: "HTML", reexportedNotes: 3, removedFiles: 3, notRemoved: [],
            message: "Format changed from MD to HTML: re-exporting 3 note(s) and removing 3 old file(s)"
        ))
        XCTAssertTrue(appVM.exportLog.contains {
            $0.contains("Format changed from MD to HTML: re-exporting 3 note(s) and removing 3 old file(s)")
        }, "\(appVM.exportLog)")

        var after: [String: Set<String>] = [:]
        for (engine, output) in [("app", appOut), ("cli", cliOut)] {
            let files = filesUnder(output)
            after[engine] = Set(files.keys)
            for old in oldPaths[engine] ?? [] {
                XCTAssertNil(files[old], "\(engine): old-format file \(old) was left behind")
            }
            XCTAssertEqual(files.keys.filter { $0.hasSuffix(".html") && !$0.hasSuffix("index.html") }.count, 3,
                           "\(engine): \(files.keys.sorted())")
            XCTAssertTrue(files.keys.contains { $0.hasSuffix("/Notes/Hand written.md") },
                          "\(engine): a file the manifest did not list was deleted")
            XCTAssertEqual(files["readme.txt"], "mine", "\(engine)")
            let json = try manifestJSON(in: output)
            XCTAssertEqual(json["format"] as? String, "HTML", "\(engine)")
            XCTAssertTrue(try manifestPaths(in: output).allSatisfy { $0.hasSuffix(".html") }, "\(engine)")
        }
        XCTAssertEqual(after["app"], after["cli"], "app and CLI must leave the same files")

        // Same format again: nothing is re-exported.
        let appAgain = try await syncViaApp(format: .html, db: db, to: appOut)
        let cliAgain = try await syncViaCLI(format: .html, db: db, to: cliOut)
        XCTAssertEqual(successfulNotes(appAgain), 0)
        XCTAssertEqual(cliAgain.exported, 0)
        XCTAssertNil(cliAgain.formatChange)
        XCTAssertEqual(Set(filesUnder(appOut).keys), after["app"])
        XCTAssertEqual(Set(filesUnder(cliOut).keys), after["cli"])
    }

    func test_sync_legacyManifestWithoutFormatBehavesAsBefore() async throws {
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        _ = try await syncViaApp(format: .markdown, db: db, to: appOut)
        _ = try await syncViaCLI(format: .markdown, db: db, to: cliOut)
        let before = (app: filesUnder(appOut), cli: filesUnder(cliOut))
        try makeLegacyManifest(in: appOut)
        try makeLegacyManifest(in: cliOut)

        // An older build's manifest is taken to be in the format being synced:
        // nothing is up for re-export and nothing is deleted.
        let appVM = try await syncViaApp(format: .markdown, db: db, to: appOut)
        let cliResult = try await syncViaCLI(format: .markdown, db: db, to: cliOut)
        XCTAssertEqual(successfulNotes(appVM), 0)
        XCTAssertEqual(cliResult.exported, 0)
        XCTAssertFalse(appVM.exportLog.contains { $0.contains("Format changed") }, "\(appVM.exportLog)")

        for (engine, output, files) in [("app", appOut, before.app), ("cli", cliOut, before.cli)] {
            let now = filesUnder(output)
            XCTAssertEqual(Set(now.keys), Set(files.keys), "\(engine)")
            let json = try manifestJSON(in: output)
            XCTAssertEqual(json["format"] as? String, "MD", "\(engine): the format is recorded from now on")
            let entries = try XCTUnwrap(json["notes"] as? [String: [String: Any]])
            XCTAssertTrue(entries.values.allSatisfy { $0["format"] as? String == "MD" }, "\(engine)")
        }
    }

    func test_sync_formatSwitchDoesNotOverwriteAFileWithTheNewName() async throws {
        // Regression: a note re-exported after a format switch took the
        // new-format name without checking the disk, so a hand-written
        // "First Note.html" was replaced by the export.
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        _ = try await syncViaApp(format: .markdown, db: db, to: appOut)
        _ = try await syncViaCLI(format: .markdown, db: db, to: cliOut)
        for output in [appOut, cliOut] {
            let first = try XCTUnwrap(try manifestPaths(in: output).first { $0.hasSuffix("/First Note.md") })
            let handWritten = output.appendingPathComponent(first).deletingPathExtension()
                .appendingPathExtension("html")
            try Data("USER-WRITTEN".utf8).write(to: handWritten)
        }

        let appVM = try await syncViaApp(format: .html, db: db, to: appOut)
        let cliResult = try await syncViaCLI(format: .html, db: db, to: cliOut)
        XCTAssertEqual(successfulNotes(appVM), 3)
        XCTAssertEqual(cliResult.exported, 3)

        var after: [String: Set<String>] = [:]
        for (engine, output) in [("app", appOut), ("cli", cliOut)] {
            let files = filesUnder(output)
            after[engine] = Set(files.keys)
            let handWritten = files.filter { $0.key.hasSuffix("/First Note.html") }
            XCTAssertEqual(handWritten.count, 1, "\(engine): \(files.keys.sorted())")
            XCTAssertEqual(handWritten.values.first, "USER-WRITTEN", "\(engine): the hand-written file was overwritten")
            let paths = try manifestPaths(in: output)
            XCTAssertFalse(paths.contains { $0.hasSuffix("/First Note.html") },
                           "\(engine): the manifest claims a file it did not create")
            let copy = try XCTUnwrap(paths.first { $0.hasSuffix("/First Note (2).html") }, "\(engine): \(paths)")
            XCTAssertTrue(files[copy]?.contains("ampersand") ?? false, "\(engine)")
        }
        XCTAssertEqual(after["app"], after["cli"], "app and CLI must leave the same files")
    }

    func test_sync_formatSwitchWithANarrowerSelectionKeepsUnselectedNotes() async throws {
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        _ = try await syncViaApp(format: .markdown, db: db, to: appOut)
        _ = try await syncViaCLI(format: .markdown, db: db, to: cliOut)
        let before = (app: filesUnder(appOut), cli: filesUnder(cliOut))

        // Only the Work folder's note is synced in the new format.
        let workOnly = { (note: NotesNote) in note.title == "Work Note" }
        let appVM = try await syncViaApp(format: .html, db: db, to: appOut, select: workOnly)
        let cliResult = try await syncViaCLI(format: .html, db: db, to: cliOut, select: workOnly)
        XCTAssertEqual(successfulNotes(appVM), 1)
        XCTAssertEqual(cliResult.exported, 1)
        XCTAssertEqual(cliResult.pruned, 0)
        XCTAssertEqual(cliResult.formatChange?.reexportedNotes, 1)
        XCTAssertEqual(cliResult.formatChange?.removedFiles, 1)

        var after: [String: Set<String>] = [:]
        for (engine, output, old) in [("app", appOut, before.app), ("cli", cliOut, before.cli)] {
            let files = filesUnder(output)
            after[engine] = Set(files.keys)
            for (path, content) in old where path.hasSuffix(".md") && !path.hasSuffix("/Work Note.md") {
                XCTAssertEqual(files[path], content, "\(engine): unselected note \(path) lost its old file")
            }
            XCTAssertFalse(files.keys.contains { $0.hasSuffix("/Work Note.md") }, "\(engine): \(files.keys.sorted())")
            XCTAssertTrue(files.keys.contains { $0.hasSuffix("/Work Note.html") }, "\(engine): \(files.keys.sorted())")
            let paths = try manifestPaths(in: output)
            XCTAssertEqual(paths.filter { $0.hasSuffix(".md") }.count, 2, "\(engine): \(paths)")
            XCTAssertEqual(paths.filter { $0.hasSuffix(".html") }.count, 1, "\(engine): \(paths)")
        }
        XCTAssertEqual(after["app"], after["cli"], "app and CLI must leave the same files")

        // A later full sync in the new format catches up the notes left out.
        _ = try await syncViaApp(format: .html, db: db, to: appOut)
        let cliFull = try await syncViaCLI(format: .html, db: db, to: cliOut)
        XCTAssertEqual(cliFull.exported, 2)
        XCTAssertEqual(cliFull.formatChange?.previousFormat, nil, "the manifest is already HTML")
        XCTAssertEqual(cliFull.formatChange?.reexportedNotes, 2)
        for (engine, output) in [("app", appOut), ("cli", cliOut)] {
            XCTAssertTrue(try manifestPaths(in: output).allSatisfy { $0.hasSuffix(".html") }, "\(engine)")
            XCTAssertFalse(filesUnder(output).keys.contains { $0.hasSuffix(".md") }, "\(engine)")
        }
    }

    func test_sync_legacyManifestThenNewFormatKeepsTheOldFiles() async throws {
        // Locks in the documented upgrade behavior: an older build recorded no
        // format, so its manifest is taken to be in the format of the first
        // run that reads it. A switch on that run is not detected; nothing is
        // exported or deleted, and the entries are recorded as that format.
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        _ = try await syncViaApp(format: .markdown, db: db, to: appOut)
        _ = try await syncViaCLI(format: .markdown, db: db, to: cliOut)
        let before = (app: filesUnder(appOut), cli: filesUnder(cliOut))
        try makeLegacyManifest(in: appOut)
        try makeLegacyManifest(in: cliOut)

        let appVM = try await syncViaApp(format: .html, db: db, to: appOut)
        let cliResult = try await syncViaCLI(format: .html, db: db, to: cliOut)
        XCTAssertEqual(successfulNotes(appVM), 0)
        XCTAssertEqual(cliResult.exported, 0)
        XCTAssertNil(cliResult.formatChange)
        XCTAssertFalse(appVM.exportLog.contains { $0.contains("Format changed") }, "\(appVM.exportLog)")

        for (engine, output, files) in [("app", appOut, before.app), ("cli", cliOut, before.cli)] {
            let now = filesUnder(output)
            for (path, content) in files where path.hasSuffix(".md") {
                XCTAssertEqual(now[path], content, "\(engine): \(path) was changed or removed")
            }
            let json = try manifestJSON(in: output)
            XCTAssertEqual(json["format"] as? String, "HTML", "\(engine)")
            let entries = try XCTUnwrap(json["notes"] as? [String: [String: Any]])
            XCTAssertTrue(entries.values.allSatisfy { $0["format"] as? String == "HTML" }, "\(engine)")
        }
    }

    /// Both engines must hand the DOCX settings to the writer. The packaged
    /// structure test above compares member names only, so it cannot see a
    /// front end that forgets to pass the configuration.
    func test_appAndCLIApplyTheSameDOCXTypography() async throws {
        let db = try makeFixtureDatabase()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()
        let typography: (inout ExportConfigurations) -> Void = {
            $0.docx = DOCXConfiguration(fontFamily: .arial, fontSizePoints: 9)
        }

        try await exportViaApp(format: .docx, db: db, to: appOut, configure: typography)
        try await exportViaCLI(format: .docx, db: db, to: cliOut, configure: typography)

        let appFiles = Set(filesUnder(appOut).keys).filter { $0.hasSuffix(".docx") }
        let cliFiles = Set(filesUnder(cliOut).keys).filter { $0.hasSuffix(".docx") }
        XCTAssertFalse(appFiles.isEmpty, "the app wrote no .docx files")
        XCTAssertEqual(appFiles, cliFiles)

        for relative in appFiles.sorted() {
            let appStyles = try XCTUnwrap(
                zipMember("word/styles.xml", at: appOut.appendingPathComponent(relative)),
                "\(relative): app output has no word/styles.xml")
            let cliStyles = try XCTUnwrap(
                zipMember("word/styles.xml", at: cliOut.appendingPathComponent(relative)),
                "\(relative): CLI output has no word/styles.xml")
            XCTAssertEqual(appStyles, cliStyles, "\(relative): styles.xml differs between app and CLI")

            let text = String(decoding: appStyles, as: UTF8.self)
            XCTAssertTrue(text.contains(#"w:ascii="Arial""#), "\(relative): app ignored the DOCX font")
            XCTAssertTrue(text.contains(#"<w:sz w:val="18"/>"#), "\(relative): app ignored the DOCX size")
        }
    }

    /// One member of a zip container, or nil if it is missing.
    private func zipMember(_ name: String, at url: URL) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, name]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }

    /// The names of the files inside a zip container, or empty if it is not one.
    private func zipMembers(at url: URL) -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return Set(String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init))
    }

    /// Write the two outputs side by side so a mismatch can be inspected with
    /// a real diff tool rather than read out of an assertion message.
    private func dump(_ label: String, app: String, cli: String) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ane-parity-dumps")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = label.replacingOccurrences(of: "/", with: "_")
        try? app.write(to: dir.appendingPathComponent("\(safe).app.txt"), atomically: true, encoding: .utf8)
        try? cli.write(to: dir.appendingPathComponent("\(safe).cli.txt"), atomically: true, encoding: .utf8)
    }

    private func record(_ mismatches: [String], as name: String) {
        guard !mismatches.isEmpty else { return }
        let report = mismatches.joined(separator: "\n")
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ane-parity-\(name).txt")
        try? report.write(to: url, atomically: true, encoding: .utf8)
        print("PARITY REPORT (\(name)) written to \(url.path); "
            + "the two outputs for each mismatch are in "
            + "\(URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ane-parity-dumps").path)"
            + "\n\(report)")
    }

    /// Describe how two outputs differ.
    ///
    /// Reports the lines present in one and not the other rather than a
    /// position-by-position diff: a single extra line near the top shifts
    /// everything below it and makes a positional diff read as total
    /// disagreement.
    private func firstDifference(_ a: String, _ b: String) -> String {
        let aLines = a.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let bLines = b.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let onlyApp = Array(Set(aLines).subtracting(bLines)).filter { !$0.isEmpty }.sorted()
        let onlyCLI = Array(Set(bLines).subtracting(aLines)).filter { !$0.isEmpty }.sorted()

        var parts: [String] = ["lines app=\(aLines.count) cli=\(bLines.count)"]
        if !onlyApp.isEmpty {
            parts.append("  only in app (\(onlyApp.count)): " + onlyApp.prefix(4).map { String($0.prefix(120)) }.joined(separator: " | "))
        }
        if !onlyCLI.isEmpty {
            parts.append("  only in cli (\(onlyCLI.count)): " + onlyCLI.prefix(4).map { String($0.prefix(120)) }.joined(separator: " | "))
        }
        if onlyApp.isEmpty && onlyCLI.isEmpty {
            parts.append("  same lines, different order or whitespace")
        }
        return parts.joined(separator: "\n")
    }

    /// A preferences store of the test's own. NotesViewModel restores the
    /// remembered note selection from its store, and the standard one belongs
    /// to the app hosting the tests.
    private func isolatedDefaults() -> UserDefaults {
        let name = "EngineParityTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    // MARK: - Progress messages

    func test_progressMessage_saysAnEstimateIsComingThenGivesIt() {
        XCTAssertEqual(ExportViewModel.progressMessage(completed: 1, total: 280, remaining: nil),
                       "Exporting notes 1 of 280 (estimating time remaining…)")
        XCTAssertEqual(ExportViewModel.progressMessage(completed: 30, total: 280, remaining: 240),
                       "Exporting notes 30 of 280 (about 4 min remaining)")
        XCTAssertEqual(ExportViewModel.progressMessage(completed: 280, total: 280, remaining: nil),
                       "Exporting notes 280 of 280")
    }

    /// The sheet shows ExportProgress.message under the bar, with the
    /// estimated time remaining once a few notes are done.
    func test_appExport_progressMessageEstimatesTimeRemaining() async throws {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1")]
        repository.mockNotes = (1...30).map { i in
            NotesNote(
                id: "n\(i)", title: "Note \(i)", plaintext: "Body \(i)", htmlBody: "<p>Body \(i)</p>",
                creationDate: Date(timeIntervalSince1970: 1_400_000_000),
                modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
                folderId: "11", accountId: "1", attachments: [],
                isDeleted: false, isInHiddenFolder: false
            )
        }
        let viewModel = ExportViewModel(repository: repository)
        viewModel.configurations = ExportConfigurations.default

        var messages: [String] = []
        let subscription = viewModel.$exportState.sink { state in
            if case .exporting(let progress) = state { messages.append(progress.message) }
        }
        defer { subscription.cancel() }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("eta-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: output) }
        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .txt)

        if case .completed = viewModel.exportState {} else {
            XCTFail("export did not complete: \(viewModel.exportState)")
        }
        XCTAssertTrue(messages.contains { $0.contains("remaining") },
                      "no progress message carried an estimate: \(messages)")
    }

    // MARK: - Output locations (GUI)

    /// Two notes in iCloud/Work, one with an attachment, through the app engine.
    private func runOutputLocationExport(
        configure: (inout ExportConfigurations) -> Void
    ) async throws -> (viewModel: ExportViewModel, output: URL) {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1")]
        repository.mockAttachmentData = Data([0x89, 0x50, 0x4E, 0x47])
        repository.mockNotes = (1...2).map { i in
            NotesNote(
                id: "n\(i)", title: "Note \(i)", plaintext: "Body \(i)", htmlBody: "<p>Body \(i)</p>",
                creationDate: Date(timeIntervalSince1970: 1_400_000_000),
                modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
                folderId: "11", accountId: "1",
                attachments: i == 1 ? [NotesAttachment(id: "att1", typeUTI: "public.png", filename: "pic.png")] : [],
                isDeleted: false, isInHiddenFolder: false
            )
        }
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configure(&configs)
        viewModel.configurations = configs
        let output = try makeOutputDirectory()
        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown)
        if case .completed = viewModel.exportState {} else {
            XCTFail("export did not complete: \(viewModel.exportState)")
        }
        return (viewModel, output)
    }

    func test_appExport_folderRunRecordsWhereEachNoteWasWritten() async throws {
        let (viewModel, output) = try await runOutputLocationExport { _ in }
        let tree = viewModel.statusTree
        XCTAssertEqual(tree.outputKind, .folder)
        XCTAssertEqual(tree.artifactURL, output)

        for id in ["n1", "n2"] {
            guard let recorded = tree.noteOutput(for: id) else {
                XCTFail("no output recorded for \(id)"); continue
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: recorded.fileURL.path),
                          "\(id) recorded a file that is not on disk")
            XCTAssertEqual(recorded.fileURL.pathExtension, ExportFormat.markdown.fileExtension)
            XCTAssertEqual(recorded.fileURL.deletingLastPathComponent().path,
                           output.appendingPathComponent("iCloud/Work").path)
            XCTAssertEqual(tree.revealURL(for: id), recorded.fileURL)
        }

        let attachments = try XCTUnwrap(tree.noteOutput(for: "n1")?.attachmentFolderURL)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: attachments.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertNil(tree.noteOutput(for: "n2")?.attachmentFolderURL)

        let folderId = ExportStatusTree.folderNodeId(account: "iCloud", path: "Work")
        XCTAssertEqual(tree.outputFolderURL(for: folderId)?.path, output.appendingPathComponent("iCloud/Work").path)
        XCTAssertEqual(tree.outputFolderURL(for: ExportStatusTree.accountNodeId("iCloud"))?.path,
                       output.appendingPathComponent("iCloud").path)
    }

    func test_appExport_archiveRunRecordsTheArchive() async throws {
        let (viewModel, output) = try await runOutputLocationExport { $0.destination.container = .zip }
        let tree = viewModel.statusTree
        XCTAssertEqual(tree.outputKind, .archive)
        let artifact = try XCTUnwrap(tree.artifactURL)
        XCTAssertEqual(artifact, viewModel.lastExportArtifactURL)
        XCTAssertEqual(artifact.pathExtension, "zip")
        XCTAssertEqual(artifact.deletingLastPathComponent().path, output.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
        // No paths into the staging folder, which is gone.
        XCTAssertNil(tree.noteOutput(for: "n1"))
        XCTAssertEqual(tree.revealURL(for: "n1"), artifact)
        XCTAssertNil(tree.outputFolderURL(for: ExportStatusTree.folderNodeId(account: "iCloud", path: "Work")))
    }

    func test_appExport_singleFileRunRecordsTheJoinedFile() async throws {
        let (viewModel, output) = try await runOutputLocationExport { $0.concatenateOutput = true }
        let tree = viewModel.statusTree
        XCTAssertEqual(tree.outputKind, .singleFile)
        let artifact = try XCTUnwrap(tree.artifactURL)
        XCTAssertEqual(artifact, viewModel.lastExportArtifactURL)
        XCTAssertEqual(artifact.deletingLastPathComponent().path, output.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
        XCTAssertNil(tree.noteOutput(for: "n1"))
        XCTAssertEqual(tree.revealURL(for: "n2"), artifact)
    }

    // MARK: - Retry

    /// A run where every note in iCloud/Work fails to write: the folder is
    /// made read-only before the export, so the notes in it cannot be
    /// created while iCloud/Home's note goes through. The permissions are put
    /// back by the returned closure (and on teardown).
    private func runExportWithFailingFolder(
        format: ExportFormat = .markdown,
        configure: (inout ExportConfigurations) -> Void
    ) async throws -> (viewModel: ExportViewModel, output: URL, unlock: () throws -> Void) {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [
            NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1"),
            NotesFolder(id: "12", name: "Home", parentId: nil, accountId: "1"),
        ]
        repository.mockNotes = [("n1", "11"), ("n2", "11"), ("n3", "12")].map { id, folder in
            NotesNote(
                id: id, title: "Note \(id)", plaintext: "Body \(id)", htmlBody: "<p>Body \(id)</p>",
                creationDate: Date(timeIntervalSince1970: 1_400_000_000),
                modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
                folderId: folder, accountId: "1", attachments: [],
                isDeleted: false, isInHiddenFolder: false
            )
        }
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configure(&configs)
        viewModel.configurations = configs

        let output = try makeOutputDirectory()
        let work = output.appendingPathComponent("iCloud/Work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: work.path)
        let unlock = {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.path)
        }
        addTeardownBlock { try? unlock() }

        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: format)
        return (viewModel, output, unlock)
    }

    private func fixtureNote(_ id: String, folder: String) -> NotesNote {
        NotesNote(
            id: id, title: "Note \(id)", plaintext: "Body \(id)", htmlBody: "<p>Body \(id)</p>",
            creationDate: Date(timeIntervalSince1970: 1_400_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
            folderId: folder, accountId: "1", attachments: [],
            isDeleted: false, isInHiddenFolder: false
        )
    }

    /// Yield until `condition` holds, for work started in another task on
    /// the main actor. False when it never did.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<10_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    func test_appExport_retryOfFailedNotesUpdatesTreeAndManifest() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { $0.incrementalSync = true }
        let tree = viewModel.statusTree
        let workId = ExportStatusTree.folderNodeId(account: "iCloud", path: "Work")
        guard case .completed(let firstRun) = viewModel.exportState else {
            return XCTFail("export did not complete: \(viewModel.exportState)")
        }
        XCTAssertEqual(firstRun.failedNotes, 2)
        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.status(of: "n2"), .failed)
        XCTAssertEqual(tree.status(of: "n3"), .succeeded)
        XCTAssertTrue(tree.retryAvailable)
        XCTAssertNil(tree.retryBlocker(for: workId))
        XCTAssertEqual(tree.retryableNoteIds(under: workId), ["n1", "n2"])
        let before = try XCTUnwrap(SyncManifest.load(from: output))
        XCTAssertEqual(Set(before.notes.keys), ["n3"])

        // Settings changed since the run must not leak into the retry.
        viewModel.configurations.addDateToFilename = true
        try unlock()
        await viewModel.retryNotes(tree.retryableNoteIds(under: workId))

        guard case .completed(let stats) = viewModel.exportState else {
            return XCTFail("retry did not complete: \(viewModel.exportState)")
        }
        XCTAssertEqual(stats.failedNotes, 0)
        XCTAssertEqual(stats.successfulNotes, 3)
        XCTAssertEqual(tree.runStatus, .completed)
        XCTAssertFalse(viewModel.isRetrying)
        XCTAssertTrue(viewModel.configurations.addDateToFilename, "the user's settings were not put back")

        let after = try XCTUnwrap(SyncManifest.load(from: output))
        XCTAssertEqual(Set(after.notes.keys), ["n1", "n2", "n3"])
        for id in ["n1", "n2"] {
            XCTAssertEqual(tree.status(of: id), .succeeded)
            let file = try XCTUnwrap(tree.noteOutput(for: id)?.fileURL)
            XCTAssertEqual(file.lastPathComponent, "Note \(id).md", "retry used the current settings")
            XCTAssertEqual(file.deletingLastPathComponent().path, output.appendingPathComponent("iCloud/Work").path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(after.notes[id]?.exportedPath, "iCloud/Work/Note \(id).md")
            // The row shows the retry, not the old failure.
            XCTAssertFalse(tree.messages(for: id).contains { $0.contains("✗") })
            XCTAssertTrue(tree.messages(for: id).contains { $0.contains("✓ Exported note") })
        }
        XCTAssertEqual(after.notes["n3"]?.exportedPath, before.notes["n3"]?.exportedPath)
        XCTAssertEqual(after.history.count, before.history.count + 1)
        XCTAssertEqual(Set(after.history.last?.added.map(\.noteId) ?? []), ["n1", "n2"])
        XCTAssertTrue(viewModel.exportLog.contains { $0.contains("Retrying 2 notes") })
        XCTAssertEqual(tree.retryableNoteIds(under: ExportStatusTree.accountNodeId("iCloud")), [])
    }

    func test_appExport_retryOfOneNoteLeavesTheOthersFailed() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { _ in }
        let tree = viewModel.statusTree
        try unlock()
        await viewModel.retryNotes(["n2", "n3"])  // n3 succeeded, so only n2 runs

        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.status(of: "n2"), .succeeded)
        XCTAssertEqual(tree.status(of: "n3"), .succeeded)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: output.appendingPathComponent("iCloud/Work/Note n2.md").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: output.appendingPathComponent("iCloud/Work/Note n1.md").path))
        guard case .completed(let stats) = viewModel.exportState else {
            return XCTFail("retry did not complete: \(viewModel.exportState)")
        }
        XCTAssertEqual(stats.failedNotes, 1)
        XCTAssertEqual(stats.successfulNotes, 2)
        XCTAssertTrue(viewModel.exportLog.contains { $0.contains("Retrying 1 note") })
        // No manifest for a plain folder run.
        XCTAssertNil(SyncManifest.load(from: output))
    }

    func test_appExport_retryIsUnavailableForArchiveAndSingleFileRuns() async throws {
        for configure: (inout ExportConfigurations) -> Void in [
            { $0.destination.container = .zip },
            { $0.concatenateOutput = true },
        ] {
            let (viewModel, _) = try await runOutputLocationExport(configure: configure)
            let tree = viewModel.statusTree
            XCTAssertFalse(tree.retryAvailable)
            XCTAssertEqual(tree.retryBlocker(for: "n1"),
                           "Retry is not available for ZIP, TAR and Single File exports; run the export again")
            let log = viewModel.exportLog
            await viewModel.retryNotes(["n1", "n2"])
            XCTAssertEqual(viewModel.exportLog, log, "a retry ran anyway")
            XCTAssertEqual(tree.runStatus, .completed)
        }
    }

    func test_appExport_retryDoesNothingWhileExporting() async throws {
        let (viewModel, _, unlock) = try await runExportWithFailingFolder { _ in }
        try unlock()
        viewModel.exportState = .exporting(ExportProgress(current: 0, total: 1, message: ""))
        await viewModel.retryNotes(["n1"])
        XCTAssertEqual(viewModel.statusTree.status(of: "n1"), .failed)
        XCTAssertFalse(viewModel.exportLog.contains { $0.contains("Retrying") })
    }

    func test_appExport_retryUsesTheRunsSettingsAndLeavesTheUsersAlone() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder(format: .html) { _ in }
        XCTAssertFalse(viewModel.configurations.html.writeFolderIndexes)
        // Changed after the run: the retry must neither use it nor touch it.
        viewModel.configurations.html.writeFolderIndexes = true
        var published = 0
        let watch = viewModel.$configurations.dropFirst().sink { _ in published += 1 }
        defer { watch.cancel() }

        try unlock()
        await viewModel.retryNotes(["n1", "n2"])

        XCTAssertEqual(viewModel.statusTree.status(of: "n1"), .succeeded)
        XCTAssertEqual(viewModel.statusTree.status(of: "n2"), .succeeded)
        let files = FileManager.default.enumerator(atPath: output.path)?.allObjects as? [String] ?? []
        XCTAssertTrue(files.contains("iCloud/Work/Note n1.html"), "\(files)")
        XCTAssertFalse(files.contains { ($0 as NSString).lastPathComponent == "index.html" },
                       "the retry wrote folder indexes the run did not: \(files)")
        XCTAssertEqual(published, 0, "the retry changed the user's settings")
        XCTAssertTrue(viewModel.configurations.html.writeFolderIndexes)
    }

    func test_appExport_retryAndExportAreRefusedWhileARetryRuns() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { _ in }
        let tree = viewModel.statusTree
        try unlock()

        let first = Task { await viewModel.retryNotes(["n1"]) }
        let started = await waitUntil { viewModel.isRetrying }
        XCTAssertTrue(started, "the retry was never seen running")
        XCTAssertTrue(viewModel.isBusy)
        XCTAssertFalse(viewModel.hasFinishedRun)

        // n2 is still failed, so only the running retry stops these.
        await viewModel.retryNotes(["n2"])
        await viewModel.exportNotes([fixtureNote("n9", folder: "12")], toDirectory: output, format: .markdown)
        XCTAssertNil(tree.status(of: "n9"), "an export replaced the retry's tree")
        XCTAssertEqual(tree.status(of: "n2"), .failed)

        await first.value
        XCTAssertFalse(viewModel.isRetrying)
        XCTAssertTrue(viewModel.hasFinishedRun)
        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertEqual(tree.status(of: "n2"), .failed)
        XCTAssertTrue(viewModel.exportLog.contains { $0.contains("Retrying 1 note") })
        XCTAssertEqual(viewModel.exportLog.filter { $0.contains("Retrying") }.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: output.appendingPathComponent("iCloud/Work/Note n2.md").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: output.appendingPathComponent("iCloud/Home/Note n9.md").path))
    }

    func test_appExport_busyUntilACancelledRunHasDrained() async throws {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [NotesFolder(id: "12", name: "Home", parentId: nil, accountId: "1")]
        repository.mockNotes = [fixtureNote("n1", folder: "12")]
        let viewModel = ExportViewModel(repository: repository)
        viewModel.configurations = .default
        let output = try makeOutputDirectory()

        let run = Task { await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown) }
        let started = await waitUntil { viewModel.isRunningExport }
        XCTAssertTrue(started, "the export was never seen running")
        // What a cancel leaves while in-flight notes drain: the state says
        // cancelled, but exportNotes has not returned.
        viewModel.exportState = .cancelled
        XCTAssertTrue(viewModel.isBusy)
        XCTAssertFalse(viewModel.hasFinishedRun)

        viewModel.clearLastRun()
        XCTAssertEqual(viewModel.exportState, .cancelled, "the draining run was cleared")
        await viewModel.exportNotes([fixtureNote("n9", folder: "12")], toDirectory: output, format: .markdown)
        XCTAssertNil(viewModel.statusTree.status(of: "n9"), "a second export started on top of the first")
        await viewModel.retryNotes(["n1"])
        XCTAssertFalse(viewModel.exportLog.contains { $0.contains("Retrying") })

        await run.value
        XCTAssertFalse(viewModel.isRunningExport)
        XCTAssertFalse(viewModel.isBusy)
        XCTAssertTrue(viewModel.hasFinishedRun)
    }

    func test_appExport_retryOfCancelledNotesExportsThem() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { _ in }
        let tree = viewModel.statusTree
        // Turn the run into one cancelled before it reached n1.
        tree.prepareRetry(["n1"])
        tree.finishCancelled()
        viewModel.exportState = .cancelled
        XCTAssertEqual(tree.status(of: "n1"), .cancelled)
        XCTAssertEqual(tree.status(of: "n2"), .failed)

        try unlock()
        await viewModel.retryNotes(["n1", "n2"])

        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertEqual(tree.status(of: "n2"), .succeeded)
        XCTAssertTrue(viewModel.exportLog.contains { $0.contains("Retrying 2 notes") })
        for id in ["n1", "n2"] {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: output.appendingPathComponent("iCloud/Work/Note \(id).md").path), id)
        }
        XCTAssertEqual(tree.runStatus, .completed)
        guard case .completed(let stats) = viewModel.exportState else {
            return XCTFail("retry did not complete: \(viewModel.exportState)")
        }
        XCTAssertEqual(stats.failedNotes, 0)
        XCTAssertEqual(stats.successfulNotes, 3)
    }

    /// A sync run that moves a note and then fails to save its manifest
    /// leaves the old manifest on disk. The retry must work from the run's
    /// own manifest: the moved note goes to its new folder, not the old path,
    /// and the notes the run wrote are recorded so the next sync does not
    /// write them again.
    func test_appExport_syncRetryIsRefusedAfterTheManifestChangedOnDisk() async throws {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [
            NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1"),
            NotesFolder(id: "12", name: "Locked", parentId: nil, accountId: "1"),
        ]
        repository.mockNotes = [fixtureNote("n1", folder: "11"), fixtureNote("n2", folder: "12")]
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        viewModel.configurations = configs
        let output = try makeOutputDirectory()
        let locked = output.appendingPathComponent("iCloud/Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown)
        XCTAssertEqual(viewModel.statusTree.status(of: "n2"), .failed)
        XCTAssertNil(viewModel.statusTree.retryBlocker(for: "n2"))

        // Another sync (the CLI, say) rewrites the manifest in the meantime.
        var other = try XCTUnwrap(SyncManifest.load(from: output))
        other.notes["elsewhere"] = other.notes["n1"]
        try other.save(to: output)
        let before = try Data(contentsOf: output.appendingPathComponent(SyncManifest.filename))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        await viewModel.retryNotes(["n2"])

        XCTAssertEqual(viewModel.statusTree.status(of: "n2"), .failed, "the retry ran over a newer manifest")
        XCTAssertNotNil(viewModel.statusTree.retryBlocker(for: "n2"))
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent(SyncManifest.filename)), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: locked.appendingPathComponent("Note n2.md").path))
    }

    func test_appExport_syncRetryAfterAFailedRunUsesTheRunsManifest() async throws {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [
            NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1"),
            NotesFolder(id: "12", name: "Home", parentId: nil, accountId: "1"),
            NotesFolder(id: "13", name: "Moved", parentId: nil, accountId: "1"),
        ]
        repository.mockNotes = [fixtureNote("n1", folder: "11"), fixtureNote("n3", folder: "12")]
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        viewModel.configurations = configs
        let output = try makeOutputDirectory()
        let oldFile = output.appendingPathComponent("iCloud/Work/Note n1.md")
        let movedFile = output.appendingPathComponent("iCloud/Moved/Note n1.md")

        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown)
        XCTAssertEqual(SyncManifest.load(from: output)?.notes["n1"]?.exportedPath, "iCloud/Work/Note n1.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path))

        // n1 moves to a folder it cannot be written into, n2 is new, and the
        // output root refuses the manifest save.
        repository.mockNotes = [
            fixtureNote("n1", folder: "13"), fixtureNote("n2", folder: "12"), fixtureNote("n3", folder: "12"),
        ]
        let moved = output.appendingPathComponent("iCloud/Moved")
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: moved.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: output.path)
        let unlock = {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: output.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moved.path)
        }
        addTeardownBlock { try? unlock() }

        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown)
        guard case .error = viewModel.exportState else {
            return XCTFail("the manifest save did not fail: \(viewModel.exportState)")
        }
        let tree = viewModel.statusTree
        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.status(of: "n2"), .succeeded)
        // The run healed n1 (removing its old file) but could not save that.
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
        XCTAssertEqual(SyncManifest.load(from: output)?.notes["n1"]?.exportedPath, "iCloud/Work/Note n1.md")
        XCTAssertNil(SyncManifest.load(from: output)?.notes["n2"])

        try unlock()
        await viewModel.retryNotes(["n1"])

        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path), "the retry used the stale path")
        let manifest = try XCTUnwrap(SyncManifest.load(from: output))
        XCTAssertEqual(manifest.notes["n1"]?.exportedPath, "iCloud/Moved/Note n1.md")
        XCTAssertEqual(manifest.notes["n2"]?.exportedPath, "iCloud/Home/Note n2.md")
        XCTAssertNotNil(manifest.notes["n3"])
        guard case .completed = viewModel.exportState else {
            return XCTFail("retry did not complete: \(viewModel.exportState)")
        }

        // The next sync finds everything in place.
        await viewModel.exportNotes(repository.mockNotes, toDirectory: output, format: .markdown)
        XCTAssertTrue(viewModel.exportLog.contains { $0.contains("All notes are up to date") }, "\(viewModel.exportLog)")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: output.appendingPathComponent("iCloud/Home/Note n2 2.md").path))
    }

    // MARK: - Last export

    func test_lastRun_hasFinishedRunFollowsTheExportState() {
        let viewModel = ExportViewModel(repository: MockNotesRepository())
        XCTAssertFalse(viewModel.hasFinishedRun, "nothing has run yet")
        viewModel.exportState = .exporting(ExportProgress(current: 0, total: 1, message: ""))
        XCTAssertFalse(viewModel.hasFinishedRun)
        XCTAssertTrue(viewModel.isBusy)
        for finished: ExportState in [.completed(ExportStatistics()), .cancelled, .error("disk full")] {
            viewModel.exportState = finished
            XCTAssertTrue(viewModel.hasFinishedRun, "\(finished)")
            XCTAssertFalse(viewModel.isBusy)
        }
    }

    func test_lastRun_isKeptAfterTheRunAndCanStillBeRetried() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { _ in }
        // Done only closes the sheet; nothing in the view model is cleared.
        XCTAssertTrue(viewModel.hasFinishedRun)
        XCTAssertFalse(viewModel.isBusy)
        XCTAssertFalse(viewModel.exportLog.isEmpty)
        XCTAssertEqual(viewModel.lastExportArtifactURL, output)
        let tree = viewModel.statusTree
        XCTAssertEqual(tree.runStatus, .completed)
        XCTAssertEqual(tree.artifactURL, output)
        XCTAssertTrue(tree.retryAvailable)
        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.status(of: "n3"), .succeeded)

        // The reopened sheet's Retry still works on the kept run.
        try unlock()
        await viewModel.retryNotes(["n1"])
        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertTrue(viewModel.hasFinishedRun)
    }

    func test_lastRun_clearLastRunDropsEverything() async throws {
        let (viewModel, _, unlock) = try await runExportWithFailingFolder { _ in }
        viewModel.clearLastRun()

        XCTAssertEqual(viewModel.exportState, .idle)
        XCTAssertFalse(viewModel.hasFinishedRun)
        XCTAssertFalse(viewModel.shouldCancel)
        XCTAssertTrue(viewModel.exportLog.isEmpty)
        XCTAssertNil(viewModel.lastExportArtifactURL)
        // The tree's reset leaves it ready for the next run (runStatus
        // .running); nothing shows it until that run starts.
        let tree = viewModel.statusTree
        XCTAssertTrue(tree.rootIds.isEmpty)
        XCTAssertNil(tree.status(of: "n1"))
        XCTAssertNil(tree.artifactURL)
        XCTAssertFalse(tree.retryAvailable)

        // Nothing left to retry.
        try unlock()
        await viewModel.retryNotes(["n1"])
        XCTAssertTrue(viewModel.exportLog.isEmpty, "a retry ran on a cleared run")
        XCTAssertEqual(viewModel.exportState, .idle)
    }

    func test_lastRun_startingANewExportClearsIt() async throws {
        let (viewModel, output, unlock) = try await runExportWithFailingFolder { _ in }
        let accounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        let folders = [NotesFolder(id: "12", name: "Home", parentId: nil, accountId: "1")]
        let note = NotesNote(
            id: "n9", title: "Note n9", plaintext: "Body", htmlBody: "<p>Body</p>",
            creationDate: Date(timeIntervalSince1970: 1_400_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
            folderId: "12", accountId: "1", attachments: [],
            isDeleted: false, isInHiddenFolder: false
        )
        viewModel.prepareStatusTree(for: [note], accounts: accounts, folders: folders, outputRoot: output)

        XCTAssertFalse(viewModel.hasFinishedRun, "the sheet would reopen the old run")
        XCTAssertTrue(viewModel.isBusy)
        XCTAssertTrue(viewModel.exportLog.isEmpty)
        XCTAssertNil(viewModel.lastExportArtifactURL)
        let tree = viewModel.statusTree
        XCTAssertNil(tree.status(of: "n1"), "the old run's rows survived")
        XCTAssertEqual(tree.status(of: "n9"), .pending)
        XCTAssertNil(tree.artifactURL)
        XCTAssertFalse(tree.retryAvailable)

        // The old run's retry context is gone too.
        try unlock()
        viewModel.exportState = .completed(ExportStatistics())
        await viewModel.retryNotes(["n1"])
        XCTAssertTrue(viewModel.exportLog.isEmpty, "a retry ran on the old run")
    }

    func test_lastRun_isNotClearedWhileARunIsInProgress() async throws {
        let (viewModel, output, _) = try await runExportWithFailingFolder { _ in }
        let log = viewModel.exportLog
        let running = ExportState.exporting(ExportProgress(current: 0, total: 3, message: ""))
        viewModel.exportState = running

        viewModel.clearLastRun()
        viewModel.prepareStatusTree(for: [], accounts: [], folders: [], outputRoot: output)

        XCTAssertEqual(viewModel.exportState, running)
        XCTAssertEqual(viewModel.exportLog, log)
        XCTAssertEqual(viewModel.lastExportArtifactURL, output)
        XCTAssertEqual(viewModel.statusTree.status(of: "n1"), .failed)
        XCTAssertTrue(viewModel.statusTree.retryAvailable)
    }

    // MARK: - CLI progress events

    private final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [CLIExportEngine.ProgressEvent] = []
        func append(_ event: CLIExportEngine.ProgressEvent) { lock.lock(); stored.append(event); lock.unlock() }
        var events: [CLIExportEngine.ProgressEvent] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    func test_cliProgressEvents_carryEachFinishedNotesCost() async throws {
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let engine = CLIExportEngine(databasePath: db, configurations: .default)
        let notes = try await DatabaseNotesRepository(databasePath: db).fetchNotes(includeDeleted: false)
        let log = EventLog()
        _ = try await engine.exportNotes(
            notes, toDirectory: output, format: .markdown,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progress: { log.append($0) }
        )
        let events = log.events
        let expectedWork = notes.map { ExportTimeEstimator.cost(of: $0, includeAttachments: true) }.reduce(0, +)
        // One event per note. The count is read from the shared tracker, so
        // notes finishing together can repeat it; it never goes back.
        XCTAssertEqual(events.count, notes.count)
        XCTAssertEqual(events.map(\.current), events.map(\.current).sorted())
        XCTAssertEqual(events.last?.current, notes.count)
        XCTAssertTrue(events.allSatisfy { $0.total == notes.count && $0.finishedCost != nil })
        XCTAssertEqual(events.compactMap(\.finishedCost).reduce(0, +), expectedWork, accuracy: 1e-9)
        XCTAssertTrue(events.allSatisfy { $0.totalWork == expectedWork })
        XCTAssertEqual(events.map(\.elapsed), events.map(\.elapsed).sorted())
    }

    func test_cliProgressEvents_whenConcatenating_creditThePreviousNote() async throws {
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        var configs = ExportConfigurations.default
        configs.concatenateOutput = true
        let engine = CLIExportEngine(databasePath: db, configurations: configs)
        let notes = try await DatabaseNotesRepository(databasePath: db).fetchNotes(includeDeleted: false)
        let log = EventLog()
        _ = try await engine.exportNotes(
            notes, toDirectory: output, format: .markdown,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progress: { log.append($0) }
        )
        let events = log.events
        // Unchanged count: sent as each note starts, as before.
        XCTAssertEqual(events.map(\.current), Array(0..<notes.count))
        XCTAssertNil(events.first?.finishedCost)
        XCTAssertTrue(events.dropFirst().allSatisfy { $0.finishedCost != nil })
    }

    func test_cliTwoArgumentProgressHandler_getsTheSameCounts() async throws {
        let db = try makeFixtureDatabase()
        let output = try makeOutputDirectory()
        let engine = CLIExportEngine(databasePath: db, configurations: .default)
        let notes = try await DatabaseNotesRepository(databasePath: db).fetchNotes(includeDeleted: false)
        let log = EventLog()
        _ = try await engine.exportNotes(
            notes, toDirectory: output, format: .markdown,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progressHandler: { current, total in
                log.append(CLIExportEngine.ProgressEvent(
                    current: current, total: total, finishedCost: nil, totalWork: 0, elapsed: 0))
            }
        )
        XCTAssertEqual(log.events.count, notes.count)
        XCTAssertEqual(log.events.last?.current, notes.count)
        XCTAssertTrue(log.events.allSatisfy { $0.total == notes.count })
    }

    // MARK: - PDF page setup reaching the engine

    /// The CLI and MCP both build their configuration with
    /// applyPDFPageSetup and hand it to CLIExportEngine. Check that what the
    /// engine holds is what Vector PDF renders with, and that the page size
    /// lands on the PDF it writes. The fixture has no handwriting, so the
    /// pdf-vector export takes the regular PDF path, which uses the shared
    /// page size.
    func test_pdfPageSetup_reachesCLIExportEngineAndItsOutput() async throws {
        var configs = ExportConfigurations.default
        XCTAssertNil(configs.applyPDFPageSetup(pageSize: "legal", landscape: true, split: "ipad-11-portrait"))

        let db = try makeFixtureDatabase()
        let engine = CLIExportEngine(databasePath: db, configurations: configs)
        let held = await engine.configurations
        XCTAssertEqual(held.pdf.pageSize, .legal)
        XCTAssertEqual(held.pdfVector.pageSize, .legal)
        XCTAssertEqual(held.pdfVector.orientation, .landscape)

        // What PaperVectorPDF is given: Legal on its side, one 11-inch iPad
        // screen in portrait per page.
        let options = held.pdfVector.renderOptions()
        XCTAssertEqual(options.pageSize, CGSize(width: 1008, height: 612))
        let aspect = try XCTUnwrap(options.sliceAspectRatio)
        XCTAssertEqual(aspect, 1194.0 / 834.0, accuracy: 1e-9)

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-pdf-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: output) }
        let notes = try await DatabaseNotesRepository(databasePath: db).fetchNotes(includeDeleted: false)
        let result = try await engine.exportNotes(
            notes, toDirectory: output, format: .pdfVector,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progressHandler: { _, _ in }
        )
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(result.exported, notes.count)

        let pdfs = filesUnder(output).keys.filter { $0.hasSuffix(".pdf") }
        XCTAssertEqual(pdfs.count, notes.count)
        for path in pdfs {
            let url = output.appendingPathComponent(path)
            let document = try XCTUnwrap(CGPDFDocument(url as CFURL), path)
            let page = try XCTUnwrap(document.page(at: 1), path)
            let box = page.getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, 612, accuracy: 1, path)
            XCTAssertEqual(box.height, 1008, accuracy: 1, path)
        }
    }
}

/// How the Export Apple Notes Shortcut builds its configurations from the
/// app's saved format options, its own parameters and the overrides.
///
/// Every test reads an isolated UserDefaults suite; nothing here touches the
/// preferences the real app saved on this machine.
final class ShortcutConfigurationTests: XCTestCase {

    private func isolatedDefaults() -> UserDefaults {
        let name = "ShortcutConfigurationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// Format options the app might have saved, every section off its default,
    /// plus export sheet settings the Shortcut must not pick up.
    private func customizedAppOptions() -> ExportConfigurations {
        var configs = ExportConfigurations.default
        configs.html.fontFamily = .serif
        configs.html.fontSizePoints = 18
        configs.html.marginSize = 10
        configs.html.writeFolderIndexes = true
        configs.pdf.pageSize = .legal
        configs.pdfVector.pageSize = .a5
        configs.pdfVector.orientation = .landscape
        configs.pdfVector.margin = 12
        configs.pdfVector.apply(.iPad13Landscape)
        configs.latex.template = "custom template"
        configs.rtf.fontFamily = .monospace
        configs.rtf.fontSizePoints = 20
        configs.docx = DOCXConfiguration(fontFamily: .georgia, fontSizePoints: 13)
        configs.includeAttachments = true
        configs.sharedAttachmentsFolder = true
        configs.addDateToFilename = true
        configs.filenameDateFormat = .euDateTime
        configs.incrementalSync = true
        configs.destination = ExportDestination(layout: .singleFile, container: .zip)
        return configs
    }

    private func build(
        useApp: Bool = true,
        defaults: UserDefaults,
        general: ShortcutGeneralOptions = ShortcutGeneralOptions(),
        overrides: ShortcutFormatOverrides = ShortcutFormatOverrides()
    ) throws -> ExportConfigurations {
        try ShortcutExportConfiguration.build(
            useAppFormatOptions: useApp, defaults: defaults, general: general, overrides: overrides
        ).get()
    }

    private func assertFormatOptionsAreDefaults(
        _ configs: ExportConfigurations, file: StaticString = #filePath, line: UInt = #line
    ) {
        let defaults = ExportConfigurations.default
        XCTAssertEqual(configs.html.fontFamily, defaults.html.fontFamily, file: file, line: line)
        XCTAssertEqual(configs.html.fontSizePoints, defaults.html.fontSizePoints, file: file, line: line)
        XCTAssertEqual(configs.html.marginSize, defaults.html.marginSize, file: file, line: line)
        XCTAssertEqual(configs.pdf.pageSize, defaults.pdf.pageSize, file: file, line: line)
        XCTAssertEqual(configs.pdfVector.pageSize, defaults.pdfVector.pageSize, file: file, line: line)
        XCTAssertEqual(configs.pdfVector.orientation, defaults.pdfVector.orientation, file: file, line: line)
        XCTAssertEqual(configs.pdfVector.splitMode, defaults.pdfVector.splitMode, file: file, line: line)
        XCTAssertEqual(configs.latex.template, defaults.latex.template, file: file, line: line)
        XCTAssertEqual(configs.rtf.fontFamily, defaults.rtf.fontFamily, file: file, line: line)
        XCTAssertEqual(configs.docx, defaults.docx, file: file, line: line)
    }

    func test_absentSavedOptions_fallsBackToDefaults() throws {
        let defaults = isolatedDefaults()
        XCTAssertNil(ExportConfigurations.load(from: defaults))
        assertFormatOptionsAreDefaults(try build(defaults: defaults))
    }

    func test_corruptSavedOptions_fallsBackToDefaults() throws {
        let defaults = isolatedDefaults()
        defaults.set(Data("not json".utf8), forKey: ExportConfigurations.userDefaultsKey)
        XCTAssertNil(ExportConfigurations.load(from: defaults))
        assertFormatOptionsAreDefaults(try build(defaults: defaults))

        // Valid JSON of the wrong shape is just as unusable.
        defaults.set(Data(#"{"html": 3}"#.utf8), forKey: ExportConfigurations.userDefaultsKey)
        assertFormatOptionsAreDefaults(try build(defaults: defaults))
    }

    func test_presentSavedOptions_supplyEveryFormatSection() throws {
        let defaults = isolatedDefaults()
        customizedAppOptions().save(to: defaults)

        let configs = try build(defaults: defaults)
        XCTAssertEqual(configs.html.fontFamily, .serif)
        XCTAssertEqual(configs.html.fontSizePoints, 18)
        XCTAssertEqual(configs.html.marginSize, 10)
        XCTAssertEqual(configs.pdf.pageSize, .legal)
        XCTAssertEqual(configs.pdfVector.pageSize, .a5)
        XCTAssertEqual(configs.pdfVector.orientation, .landscape)
        XCTAssertEqual(configs.pdfVector.margin, 12)
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)
        XCTAssertEqual(configs.pdfVector.iPadModel, .thirteenInch)
        XCTAssertEqual(configs.pdfVector.iPadOrientation, .landscape)
        XCTAssertEqual(configs.latex.template, "custom template")
        XCTAssertEqual(configs.rtf.fontFamily, .monospace)
        XCTAssertEqual(configs.rtf.fontSizePoints, 20)
        XCTAssertEqual(configs.docx, DOCXConfiguration(fontFamily: .georgia, fontSizePoints: 13))
    }

    /// The app's export sheet settings describe the app's last export, not
    /// this one. The Shortcut's own parameters decide them.
    func test_presentSavedOptions_doNotLeakExportSheetSettings() throws {
        let defaults = isolatedDefaults()
        customizedAppOptions().save(to: defaults)

        let configs = try build(defaults: defaults)
        XCTAssertFalse(configs.includeAttachments)
        XCTAssertFalse(configs.sharedAttachmentsFolder)
        XCTAssertFalse(configs.addDateToFilename)
        XCTAssertEqual(configs.filenameDateFormat, .iso)
        XCTAssertFalse(configs.incrementalSync)
        XCTAssertEqual(configs.destination, ExportDestination())
        XCTAssertFalse(configs.html.writeFolderIndexes)

        let general = ShortcutGeneralOptions(
            includeAttachments: true, sharedAttachmentsFolder: true, addDateToFilename: true,
            filenameDateFormat: .usDate, concatenateOutput: true, incrementalSync: true,
            writeHTMLFolderIndexes: true
        )
        let explicit = try build(defaults: defaults, general: general)
        XCTAssertTrue(explicit.includeAttachments)
        XCTAssertTrue(explicit.sharedAttachmentsFolder)
        XCTAssertTrue(explicit.addDateToFilename)
        XCTAssertEqual(explicit.filenameDateFormat, .usDate)
        XCTAssertTrue(explicit.concatenateOutput)
        XCTAssertNil(explicit.archiveFormat)
        XCTAssertTrue(explicit.incrementalSync)
        XCTAssertTrue(explicit.html.writeFolderIndexes)
        // Still the app's font: the general options touch nothing else in html.
        XCTAssertEqual(explicit.html.fontFamily, .serif)
    }

    /// Settings saved before DOCX and Vector PDF existed have no key for
    /// them; the sections that are there still come through.
    func test_olderSavedOptions_decodeWithDefaultsForMissingSections() throws {
        let defaults = isolatedDefaults()
        let full = try JSONEncoder().encode(customizedAppOptions())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: full) as? [String: Any])
        object.removeValue(forKey: "docx")
        object.removeValue(forKey: "pdfVector")
        object.removeValue(forKey: "destination")
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: ExportConfigurations.userDefaultsKey)

        let configs = try build(defaults: defaults)
        XCTAssertEqual(configs.html.fontFamily, .serif)
        XCTAssertEqual(configs.latex.template, "custom template")
        XCTAssertEqual(configs.docx, DOCXConfiguration.defaultConfiguration)
        XCTAssertEqual(configs.pdfVector.splitMode, .fitPage)
        XCTAssertEqual(configs.pdfVector.pageSize, PDFVectorConfiguration.defaultConfiguration.pageSize)
    }

    func test_overrides_winOverSavedOptions() throws {
        let defaults = isolatedDefaults()
        customizedAppOptions().save(to: defaults)

        let overrides = ShortcutFormatOverrides(
            htmlFontFamily: .monospace, htmlFontSize: 9,
            docxFont: .courierNew, docxFontSize: 24,
            pageSize: .tabloid, vectorSplit: .fitPage
        )
        let configs = try build(defaults: defaults, overrides: overrides)
        XCTAssertEqual(configs.html.fontFamily, .monospace)
        XCTAssertEqual(configs.html.fontSizePoints, 9)
        XCTAssertEqual(configs.html.marginSize, 10, "an override replaces only what it names")
        XCTAssertEqual(configs.docx, DOCXConfiguration(fontFamily: .courierNew, fontSizePoints: 24))
        XCTAssertEqual(configs.pdf.pageSize, .tabloid)
        XCTAssertEqual(configs.pdfVector.pageSize, .tabloid)
        XCTAssertEqual(configs.pdfVector.splitMode, .fitPage)
        XCTAssertEqual(configs.pdfVector.orientation, .landscape)
        XCTAssertEqual(configs.rtf.fontFamily, .monospace)
    }

    func test_partialOverride_keepsTheRestOfTheSavedSection() throws {
        let defaults = isolatedDefaults()
        customizedAppOptions().save(to: defaults)

        let configs = try build(defaults: defaults, overrides: ShortcutFormatOverrides(docxFontSize: 16))
        XCTAssertEqual(configs.docx, DOCXConfiguration(fontFamily: .georgia, fontSizePoints: 16))
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)

        let split = try build(defaults: defaults, overrides: ShortcutFormatOverrides(vectorSplit: .iPad11Portrait))
        XCTAssertEqual(split.pdfVector.splitMode, .iPadScreen)
        XCTAssertEqual(split.pdfVector.iPadModel, .elevenInch)
        XCTAssertEqual(split.pdfVector.iPadOrientation, .portrait)
        XCTAssertEqual(split.pdfVector.pageSize, .a5)
    }

    func test_toggleOff_ignoresSavedOptionsButAppliesOverrides() throws {
        let defaults = isolatedDefaults()
        customizedAppOptions().save(to: defaults)

        assertFormatOptionsAreDefaults(try build(useApp: false, defaults: defaults))

        let configs = try build(
            useApp: false, defaults: defaults,
            overrides: ShortcutFormatOverrides(docxFont: .arial, pageSize: .a5, vectorSplit: .iPad11Landscape)
        )
        XCTAssertEqual(configs.docx, DOCXConfiguration(fontFamily: .arial, fontSizePoints: 11))
        XCTAssertEqual(configs.pdf.pageSize, .a5)
        XCTAssertEqual(configs.pdfVector.pageSize, .a5)
        XCTAssertEqual(configs.pdfVector.iPadOrientation, .landscape)
        XCTAssertEqual(configs.html.fontFamily, ExportConfigurations.default.html.fontFamily)
        XCTAssertEqual(configs.latex.template, LaTeXConfiguration.defaultTemplate)
    }

    func test_invalidDOCXFontSize_isRejectedWithTheCLIMessage() {
        let defaults = isolatedDefaults()
        for bad in [7.0, 100, .nan, .infinity] {
            let result = ShortcutExportConfiguration.build(
                useAppFormatOptions: true, defaults: defaults,
                general: ShortcutGeneralOptions(), overrides: ShortcutFormatOverrides(docxFontSize: bad)
            )
            var reference = DOCXConfiguration.defaultConfiguration
            let cliMessage = reference.apply(font: nil, size: bad)
            XCTAssertNotNil(cliMessage)
            XCTAssertEqual(result.failureMessage, cliMessage, "size \(bad)")
        }
        XCTAssertEqual(
            ShortcutExportConfiguration.build(
                useAppFormatOptions: false, defaults: defaults,
                general: ShortcutGeneralOptions(), overrides: ShortcutFormatOverrides(docxFontSize: 100)
            ).failureMessage,
            "DOCX/ODT font size must be between 8 and 72 points; got 100.0."
        )
    }

    /// The AppEnums must cover every case of the type they stand for, so a
    /// font or split added to the model shows up as a failure here rather
    /// than as an option Shortcuts silently cannot pick.
    func test_appEnums_coverEveryModelCase() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("App Intents need macOS 13") }
        XCTAssertEqual(
            Set(DOCXFontOption.allCases.map(\.toDOCXFontFamily)),
            Set(DOCXConfiguration.FontFamily.allCases)
        )
        XCTAssertEqual(DOCXFontOption.allCases.count, DOCXConfiguration.FontFamily.allCases.count)
        for option in DOCXFontOption.allCases {
            XCTAssertEqual(
                String(localized: DOCXFontOption.caseDisplayRepresentations[option]!.title),
                option.toDOCXFontFamily.displayName
            )
        }
        XCTAssertEqual(
            Set(PageSizeOption.allCases.map(\.toPageSize)),
            Set(PDFConfiguration.PageSize.allCases)
        )
        XCTAssertEqual(
            Set(VectorSplitOption.allCases.map(\.toSplitToken)),
            Set(PDFVectorConfiguration.SplitToken.allCases)
        )
        XCTAssertEqual(VectorSplitOption.allCases.count, PDFVectorConfiguration.SplitToken.allCases.count)
    }
}

private extension Result where Failure == ShortcutOptionError {
    var failureMessage: String? {
        if case .failure(let error) = self { return error.message }
        return nil
    }
}
