//
//  StubNoteTests.swift
//  Apple Notes ExporterTests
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
import SQLite3
@testable import Apple_Notes_Exporter

/// Contentless stub note rows (#45): rows the modern note query matches that
/// have no title, no body blob, no dates and no lock. They used to export as
/// empty files named "2001-01-01 (n)". These tests run the real C parser
/// through DatabaseNotesRepository, the path the GUI, CLI and MCP all use.
final class StubNoteTests: XCTestCase {

    /// 2024-03-15 12:00:00 UTC, as Core Data seconds since 2001-01-01. Noon
    /// UTC keeps the calendar day the same in every time zone from UTC-11 to
    /// UTC+11, so date-derived titles do not depend on where the tests run.
    private let march15: Double = 732_196_800
    /// 2024-06-20 12:00:00 UTC.
    private let june20: Double = 740_577_600

    // Primary keys of the rows in `makeLibrary`.
    private enum PK {
        // Stubs: must be skipped.
        static let stubNullEverything: Int64 = 10
        static let stubRenamedEntityNullData: Int64 = 11
        static let stubZeroDates: Int64 = 12
        static let stubEmptyBlobBlankTitle: Int64 = 13
        static let stubMarkedForDeletion: Int64 = 14
        // Real notes: must be kept.
        static let lockedNoContent: Int64 = 20
        static let lockedWithTitle: Int64 = 21
        static let bodyNotDownloaded: Int64 = 22
        static let untitledWithBody: Int64 = 23
        static let titledNoDates: Int64 = 24
        static let untitledModificationOnly: Int64 = 25
        static let renamedEntityWithBody: Int64 = 26
        static let deletedRealNote: Int64 = 27
    }

    private static let stubCount = 5

    private func makeLibrary() throws -> String {
        var fixture = NoteStoreFixture()
        fixture.addAccount(pk: 1)
        fixture.addFolder(pk: 2, title: "Notes", account: 1)

        // An ICNote row with nothing at all and no ZICNOTEDATA row.
        fixture.addNote(pk: PK.stubNullEverything, title: nil,
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1)
        // A non-ICNote row that only matches through `data.Z_PK IS NOT NULL`,
        // with a ZICNOTEDATA row whose ZDATA is NULL.
        fixture.addNote(pk: PK.stubRenamedEntityNullData, entity: .renamedNote, title: nil,
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1, body: .nullData)
        // Dates stored as a literal 0.0 rather than NULL.
        fixture.addNote(pk: PK.stubZeroDates, title: nil,
                        creationDate: 0, modificationDate: 0,
                        folder: 2, account: 1, passwordProtected: false)
        // A zero-length ZDATA blob and a whitespace-only title.
        fixture.addNote(pk: PK.stubEmptyBlobBlankTitle, title: " \t\n",
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1, body: .blob([]))
        // A stub that is also marked for deletion: skipped even when deleted
        // notes are requested.
        fixture.addNote(pk: PK.stubMarkedForDeletion, title: nil,
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1, markedForDeletion: true)

        // A locked note with no title, dates or body: kept.
        fixture.addNote(pk: PK.lockedNoContent, title: nil,
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1, passwordProtected: true)
        // A locked note with a title and dates but no body: kept.
        fixture.addNote(pk: PK.lockedWithTitle, title: "Locked Note",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, passwordProtected: true)
        // A note whose body has not been downloaded: kept.
        fixture.addNote(pk: PK.bodyNotDownloaded, title: "Not Downloaded",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1)
        // An untitled note with a body (a pure ink drawing, say): kept, and
        // titled with its creation date.
        fixture.addNote(pk: PK.untitledWithBody, title: nil,
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        // A titled note with NULL dates: kept under its own title.
        fixture.addNote(pk: PK.titledNoDates, title: "No Dates",
                        creationDate: nil, modificationDate: nil,
                        folder: 2, account: 1)
        // No title and no creation date, but a modification date: kept, and
        // titled with the modification date.
        fixture.addNote(pk: PK.untitledModificationOnly, title: nil,
                        creationDate: nil, modificationDate: june20,
                        folder: 2, account: 1)
        // A non-ICNote row with a real body: kept.
        fixture.addNote(pk: PK.renamedEntityWithBody, entity: .renamedNote,
                        title: "Renamed Entity Note",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        // A real note marked for deletion: only with includeDeleted.
        fixture.addNote(pk: PK.deletedRealNote, title: "Deleted Note",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, body: .blob(NoteStoreFixture.opaqueBody),
                        markedForDeletion: true)

        return try fixture.build(for: self)
    }

    private func notesByID(_ notes: [NotesNote]) -> [Int64: NotesNote] {
        var result: [Int64: NotesNote] = [:]
        for note in notes {
            if let pk = Int64(note.id) { result[pk] = note }
        }
        return result
    }

    // MARK: - Skipping

    func test_fetchNotes_skipsContentlessStubRows() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let notes = notesByID(try await repository.fetchNotes(includeDeleted: false))

        XCTAssertEqual(Set(notes.keys), [
            PK.lockedNoContent, PK.lockedWithTitle, PK.bodyNotDownloaded,
            PK.untitledWithBody, PK.titledNoDates, PK.untitledModificationOnly,
            PK.renamedEntityWithBody,
        ])
        XCTAssertEqual(repository.lastSkippedStubNoteCount, Self.stubCount)
    }

    func test_fetchNotes_includeDeleted_stillSkipsStubs() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let notes = notesByID(try await repository.fetchNotes(includeDeleted: true))

        XCTAssertNil(notes[PK.stubMarkedForDeletion], "a deleted stub is still a stub")
        XCTAssertNotNil(notes[PK.deletedRealNote], "a deleted real note is kept when asked for")
        XCTAssertEqual(notes[PK.deletedRealNote]?.isDeleted, true)
        for stub in [PK.stubNullEverything, PK.stubRenamedEntityNullData,
                     PK.stubZeroDates, PK.stubEmptyBlobBlankTitle] {
            XCTAssertNil(notes[stub], "stub row \(stub) should be skipped")
        }
        XCTAssertEqual(notes.count, 8)
        XCTAssertEqual(repository.lastSkippedStubNoteCount, Self.stubCount)
    }

    func test_fetchNotes_libraryWithoutStubs_reportsZeroSkipped() async throws {
        var fixture = NoteStoreFixture()
        fixture.addAccount(pk: 1)
        fixture.addFolder(pk: 2, title: "Notes", account: 1)
        fixture.addNote(pk: 10, title: "Only Note",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        let repository = DatabaseNotesRepository(databasePath: try fixture.build(for: self))

        let notes = try await repository.fetchNotes(includeDeleted: false)

        XCTAssertEqual(notes.map(\.id), ["10"])
        XCTAssertEqual(notes.first?.title, "Only Note")
        XCTAssertEqual(repository.lastSkippedStubNoteCount, 0)
    }

    func test_fetchNotes_onlyStubs_returnsEmpty() async throws {
        var fixture = NoteStoreFixture()
        fixture.addAccount(pk: 1)
        fixture.addFolder(pk: 2, title: "Notes", account: 1)
        for pk in Int64(10)..<13 {
            fixture.addNote(pk: pk, title: nil, creationDate: nil, modificationDate: nil,
                            folder: 2, account: 1)
        }
        let repository = DatabaseNotesRepository(databasePath: try fixture.build(for: self))

        let notes = try await repository.fetchNotes(includeDeleted: true)

        XCTAssertTrue(notes.isEmpty)
        XCTAssertEqual(repository.lastSkippedStubNoteCount, 3)
    }

    // MARK: - Snapshot cleanup

    /// Point the C parser's snapshots (it reads TMPDIR) at a fresh directory
    /// for this test, so snapshots other test processes open in the shared
    /// temporary directory can neither fail these checks nor satisfy them.
    /// XCTest runs one test at a time per process, so changing the variable
    /// for the test's duration does not affect another test.
    private func isolateSnapshotDirectory() throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-snapshot-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let saved = getenv("TMPDIR").map { String(cString: $0) }
        setenv("TMPDIR", dir, 1)
        addTeardownBlock {
            if let saved { setenv("TMPDIR", saved, 1) } else { unsetenv("TMPDIR") }
            try? FileManager.default.removeItem(atPath: dir)
        }
        return dir
    }

    /// ane-notestore-* directories in `dir`, by name.
    private func snapshotDirectories(in dir: String) throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
        return Set(names.filter { $0.hasPrefix("ane-notestore-") })
    }

    /// A one-note library. With `wal`, the store is in WAL mode like the live
    /// NoteStore, so the snapshot copy is WAL mode too and SQLite keeps -wal
    /// and -shm files next to it. A read-write connection stays open on the
    /// store until teardown, standing in for Notes.app: /usr/bin/sqlite3
    /// deletes the store's own -wal and -shm on exit, and a read-only
    /// connection cannot open a WAL database without them.
    private func makeSnapshotLibrary(wal: Bool) throws -> String {
        var fixture = NoteStoreFixture()
        fixture.addAccount(pk: 1)
        fixture.addFolder(pk: 2, title: "Notes", account: 1)
        fixture.addNote(pk: 10, title: "Only Note",
                        creationDate: march15, modificationDate: june20,
                        folder: 2, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        guard wal else { return try fixture.build(for: self) }
        fixture.execute("PRAGMA journal_mode=WAL;")
        let path = try fixture.build(for: self)

        var holder: OpaquePointer?
        guard sqlite3_open_v2(path, &holder, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(holder, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(holder)
            throw NoteStoreFixture.BuildError(description: "could not hold the WAL fixture open")
        }
        let held = holder
        addTeardownBlock { sqlite3_close(held) }
        return path
    }

    /// Open the snapshot through the repository, check it made exactly one
    /// directory in the isolated `tmp`, close it with `close`, and assert
    /// `tmp` holds no snapshot directory afterward.
    private func assertSnapshotRemoved(path: String, tmp: String, expectWALFiles: Bool,
                                       close: (DatabaseNotesRepository) -> Void,
                                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let repository = DatabaseNotesRepository(databasePath: path)
        let notes = try await repository.fetchNotes(includeDeleted: false)
        XCTAssertEqual(notes.map(\.id), ["10"], file: file, line: line)

        let created = try snapshotDirectories(in: tmp)
        XCTAssertEqual(created.count, 1, "expected one ane-notestore-* directory in TMPDIR, found \(created.sorted())",
                       file: file, line: line)
        if expectWALFiles, let name = created.first {
            // The case that used to leak: SQLite's -shm sits beside the copy.
            let shm = (tmp as NSString).appendingPathComponent(name + "/NoteStore.sqlite-shm")
            XCTAssertTrue(FileManager.default.fileExists(atPath: shm),
                          "expected a WAL-mode snapshot with a -shm file", file: file, line: line)
        }

        close(repository)

        let remaining = try snapshotDirectories(in: tmp)
        XCTAssertTrue(remaining.isEmpty, "snapshot directories left behind: \(remaining.sorted())",
                      file: file, line: line)
    }

    func test_closingSnapshot_removesTempDirectory_walStore() async throws {
        let tmp = try isolateSnapshotDirectory()
        let path = try makeSnapshotLibrary(wal: true)
        for _ in 0..<3 {
            try await assertSnapshotRemoved(path: path, tmp: tmp, expectWALFiles: true) { $0.invalidateCache() }
        }
    }

    func test_closingSnapshot_removesTempDirectory_rollbackJournalStore() async throws {
        let tmp = try isolateSnapshotDirectory()
        let path = try makeSnapshotLibrary(wal: false)
        for _ in 0..<3 {
            try await assertSnapshotRemoved(path: path, tmp: tmp, expectWALFiles: false) { $0.invalidateCache() }
        }
    }

    func test_releasingRepository_removesTempDirectory() async throws {
        // deinit is the other place the snapshot is closed.
        let tmp = try isolateSnapshotDirectory()
        let path = try makeSnapshotLibrary(wal: true)
        for _ in 0..<3 {
            var repository: DatabaseNotesRepository? = DatabaseNotesRepository(databasePath: path)
            _ = try await repository?.fetchNotes(includeDeleted: false)
            XCTAssertEqual(try snapshotDirectories(in: tmp).count, 1)
            repository = nil
            XCTAssertTrue(try snapshotDirectories(in: tmp).isEmpty)
        }
    }

    /// Make an ane-notestore-* directory holding the files a snapshot leaves
    /// (copy, -wal, -shm), with its modification time `age` seconds ago.
    private func makeLeftoverSnapshot(in tmp: String, name: String, age: TimeInterval) throws -> String {
        let dir = (tmp as NSString).appendingPathComponent(name)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
        for file in ["NoteStore.sqlite", "NoteStore.sqlite-wal", "NoteStore.sqlite-shm"] {
            FileManager.default.createFile(atPath: (dir as NSString).appendingPathComponent(file),
                                           contents: Data("x".utf8))
        }
        // Last, since adding files updates the directory's modification time.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)],
                                              ofItemAtPath: dir)
        return dir
    }

    /// Hold an flock on `dir` until teardown, as a process with that
    /// snapshot open does.
    private func holdLock(on dir: String) throws {
        let fd = open(dir, O_RDONLY | O_DIRECTORY)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { Darwin.close(fd) }
            throw NoteStoreFixture.BuildError(description: "could not lock \(dir)")
        }
        addTeardownBlock { Darwin.close(fd) }
    }

    /// A GUI session that quits, crashes or is killed never closes its last
    /// snapshot (Swift runs no deinit at exit). The next open removes such
    /// leftovers, and only those: a recent directory may belong to a process
    /// that has not locked it yet, and a locked one is in use.
    func test_open_removesStaleUnlockedSnapshotDirectories() async throws {
        let tmp = try isolateSnapshotDirectory()
        let path = try makeSnapshotLibrary(wal: true)
        let stale = try makeLeftoverSnapshot(in: tmp, name: "ane-notestore-stale1", age: 7200)
        let staleToo = try makeLeftoverSnapshot(in: tmp, name: "ane-notestore-stale2", age: 3 * 86400)
        _ = try makeLeftoverSnapshot(in: tmp, name: "ane-notestore-recent", age: 5)
        let locked = try makeLeftoverSnapshot(in: tmp, name: "ane-notestore-locked", age: 7200)
        try holdLock(on: locked)
        // Not a snapshot directory by name: never touched.
        _ = try makeLeftoverSnapshot(in: tmp, name: "other-notestore-old", age: 7200)

        let repository = DatabaseNotesRepository(databasePath: path)
        _ = try await repository.fetchNotes(includeDeleted: false)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleToo))
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp)
        XCTAssertTrue(names.contains("ane-notestore-recent"))
        XCTAssertTrue(names.contains("ane-notestore-locked"))
        XCTAssertTrue(names.contains("other-notestore-old"))
        XCTAssertEqual(try snapshotDirectories(in: tmp).count, 3, "recent, locked and the new snapshot")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: (locked as NSString).appendingPathComponent("NoteStore.sqlite")))

        repository.invalidateCache()
        XCTAssertEqual(try snapshotDirectories(in: tmp), ["ane-notestore-recent", "ane-notestore-locked"])
    }

    /// An open snapshot is locked, so another repository's open (the CLI or
    /// MCP server running alongside the GUI) does not remove it, however old
    /// its directory is.
    func test_open_keepsAnotherRepositorysLiveSnapshot() async throws {
        let tmp = try isolateSnapshotDirectory()
        let path = try makeSnapshotLibrary(wal: true)

        let first = DatabaseNotesRepository(databasePath: path)
        _ = try await first.fetchNotes(includeDeleted: false)
        let firstDirs = try snapshotDirectories(in: tmp)
        XCTAssertEqual(firstDirs.count, 1)
        let firstDir = (tmp as NSString).appendingPathComponent(firstDirs.first ?? "")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)],
                                              ofItemAtPath: firstDir)

        let second = DatabaseNotesRepository(databasePath: path)
        _ = try await second.fetchNotes(includeDeleted: false)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: (firstDir as NSString).appendingPathComponent("NoteStore.sqlite")))
        XCTAssertEqual(try snapshotDirectories(in: tmp).count, 2)
        // The first snapshot still reads.
        let folders = try await first.fetchFolders()
        XCTAssertEqual(folders.count, 1)

        first.invalidateCache()
        second.invalidateCache()
        XCTAssertTrue(try snapshotDirectories(in: tmp).isEmpty)
    }

    // MARK: - Kept rows and their titles

    func test_fetchNotes_keptRows_haveExpectedTitles() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let notes = notesByID(try await repository.fetchNotes(includeDeleted: false))

        XCTAssertEqual(notes[PK.lockedNoContent]?.title, "Untitled")
        XCTAssertEqual(notes[PK.lockedWithTitle]?.title, "Locked Note")
        XCTAssertEqual(notes[PK.bodyNotDownloaded]?.title, "Not Downloaded")
        XCTAssertEqual(notes[PK.untitledWithBody]?.title, "2024-03-15")
        XCTAssertEqual(notes[PK.titledNoDates]?.title, "No Dates")
        XCTAssertEqual(notes[PK.untitledModificationOnly]?.title, "2024-06-20")
        XCTAssertEqual(notes[PK.renamedEntityWithBody]?.title, "Renamed Entity Note")
        for note in notes.values {
            XCTAssertFalse(note.title.hasPrefix("2001-01-01"), "\(note.id) got a reference-date title")
            XCTAssertFalse(note.title.hasPrefix("2000-12-31"), "\(note.id) got a reference-date title")
        }
    }

    func test_fetchNotes_keptRows_keepFolderAndAccount() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let notes = try await repository.fetchNotes(includeDeleted: false)

        XCTAssertFalse(notes.isEmpty)
        for note in notes {
            XCTAssertEqual(note.folderId, "2", "note \(note.id)")
            XCTAssertEqual(note.accountId, "1", "note \(note.id)")
        }
    }

    // MARK: - Title fallback

    private let utc = TimeZone(identifier: "UTC")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    func test_noteTitle_storedTitleWins_trimmed() {
        let title = DatabaseNotesRepository.noteTitle(
            rawTitle: "  Groceries \n", creationDate: march15, modificationDate: june20, timeZone: utc)
        XCTAssertEqual(title, "Groceries")
    }

    func test_noteTitle_blankTitle_usesCreationDate() {
        for zone in [utc, losAngeles, tokyo] {
            XCTAssertEqual(DatabaseNotesRepository.noteTitle(
                rawTitle: " \t", creationDate: march15, modificationDate: june20, timeZone: zone),
                "2024-03-15", zone.identifier)
            XCTAssertEqual(DatabaseNotesRepository.noteTitle(
                rawTitle: nil, creationDate: march15, modificationDate: june20, timeZone: zone),
                "2024-03-15", zone.identifier)
        }
    }

    func test_noteTitle_zeroCreationDate_usesModificationDate() {
        for zone in [utc, losAngeles, tokyo] {
            XCTAssertEqual(DatabaseNotesRepository.noteTitle(
                rawTitle: nil, creationDate: 0, modificationDate: june20, timeZone: zone),
                "2024-06-20", zone.identifier)
        }
    }

    func test_noteTitle_noDates_isUntitledInEveryTimeZone() {
        // The old fallback formatted 0 directly: 2001-01-01 in UTC, and
        // 2000-12-31 west of UTC.
        for zone in [utc, losAngeles, tokyo] {
            XCTAssertEqual(DatabaseNotesRepository.noteTitle(
                rawTitle: nil, creationDate: 0, modificationDate: 0, timeZone: zone),
                "Untitled", zone.identifier)
            XCTAssertEqual(DatabaseNotesRepository.noteTitle(
                rawTitle: "", creationDate: 0, modificationDate: 0, timeZone: zone),
                "Untitled", zone.identifier)
        }
    }

    func test_noteTitle_dayBoundary_followsTimeZone() {
        // 2024-03-15 23:30 UTC is still the 15th in Los Angeles and already
        // the 16th in Tokyo: the fallback formats in the given zone.
        let lateMarch15 = march15 + 11.5 * 3600
        XCTAssertEqual(DatabaseNotesRepository.noteTitle(
            rawTitle: nil, creationDate: lateMarch15, modificationDate: 0, timeZone: utc), "2024-03-15")
        XCTAssertEqual(DatabaseNotesRepository.noteTitle(
            rawTitle: nil, creationDate: lateMarch15, modificationDate: 0, timeZone: losAngeles), "2024-03-15")
        XCTAssertEqual(DatabaseNotesRepository.noteTitle(
            rawTitle: nil, creationDate: lateMarch15, modificationDate: 0, timeZone: tokyo), "2024-03-16")
    }
}
