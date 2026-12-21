//
//  FolderVisibilityTests.swift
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
@testable import Apple_Notes_Exporter

/// Folders Apple Notes does not show (#56): deleted folders, folders under a
/// deleted folder, folders of a deleted account and the Recently Deleted
/// (trash) folder. They must not reach the picker, list-folders, MCP or
/// Shortcuts, and the notes inside them count as Recently Deleted. These
/// tests run the real C parser through DatabaseNotesRepository.
final class FolderVisibilityTests: XCTestCase {

    /// 2024-03-15 12:00:00 UTC, as Core Data seconds since 2001-01-01.
    private let march15: Double = 732_196_800
    /// 2024-06-20 12:00:00 UTC.
    private let june20: Double = 740_577_600

    private enum PK {
        static let account: Int64 = 1
        static let deletedAccount: Int64 = 2

        // Shown.
        static let notesFolder: Int64 = 10
        static let work: Int64 = 11
        static let missingOwner: Int64 = 18
        static let noOwner: Int64 = 19
        static let placeholder: Int64 = 20
        static let smart: Int64 = 21
        static let danglingParent: Int64 = 22
        static let cycleA: Int64 = 23
        static let cycleB: Int64 = 24
        // Hidden.
        static let marked: Int64 = 12
        static let markedChild: Int64 = 13
        static let markedGrandchild: Int64 = 14
        static let trash: Int64 = 15
        static let trashChild: Int64 = 16
        static let deletedAccountFolder: Int64 = 17
        static let trashByIdentifier: Int64 = 25

        // Notes.
        static let liveNote: Int64 = 100
        static let trashNote: Int64 = 101
        static let grandchildNote: Int64 = 102
        static let deletedAccountNote: Int64 = 103
        static let placeholderNote: Int64 = 104
        static let markedNoteInLiveFolder: Int64 = 105
        static let danglingParentNote: Int64 = 106
    }

    private static let shownFolders: Set<Int64> = [
        PK.notesFolder, PK.work, PK.missingOwner, PK.noOwner, PK.placeholder,
        PK.smart, PK.danglingParent, PK.cycleA, PK.cycleB,
    ]
    private static let hiddenFolders: Set<Int64> = [
        PK.marked, PK.markedChild, PK.markedGrandchild, PK.trash, PK.trashChild,
        PK.deletedAccountFolder, PK.trashByIdentifier,
    ]

    private func makeLibrary() throws -> String {
        var fixture = NoteStoreFixture()
        fixture.addColumn("ZFOLDERTYPE")
        fixture.addColumn("ZSMARTFOLDERQUERYJSON", type: "VARCHAR")
        fixture.addColumn("ZMINIMUMSUPPORTEDNOTESVERSION")

        fixture.addAccount(pk: PK.account, name: "iCloud")
        // A deleted account. Its row has no ZOWNER, so a subselect that
        // compared the account row with itself (the unprefixed-column bug)
        // would find no owner and leave its folder visible.
        fixture.insertObject(pk: PK.deletedAccount, entity: .account, [
            "ZNAME": .text("Gone Account"),
            "ZIDENTIFIER": .text("gone-account"),
            "ZACCOUNTTYPE": .int(3),
            "ZMARKEDFORDELETION": .int(1),
        ])

        fixture.addFolder(pk: PK.notesFolder, title: "Notes", account: PK.account,
                          identifier: "DefaultFolder-CloudKit", extra: ["ZFOLDERTYPE": .int(0)])
        fixture.addFolder(pk: PK.work, title: "Work", account: PK.account,
                          extra: ["ZFOLDERTYPE": .int(0)])

        // A deleted folder, its child and its grandchild.
        fixture.addFolder(pk: PK.marked, title: "Old", account: PK.account,
                          extra: ["ZMARKEDFORDELETION": .int(1)])
        fixture.addFolder(pk: PK.markedChild, title: "Old Child", account: PK.account,
                          parent: PK.marked)
        fixture.addFolder(pk: PK.markedGrandchild, title: "Old Grandchild", account: PK.account,
                          parent: PK.markedChild)

        // The Recently Deleted container and a folder inside it.
        fixture.addFolder(pk: PK.trash, title: "Recently Deleted", account: PK.account,
                          extra: ["ZFOLDERTYPE": .int(1)])
        fixture.addFolder(pk: PK.trashChild, title: "Trashed Folder", account: PK.account,
                          parent: PK.trash)
        // A trash container known only by its identifier.
        fixture.addFolder(pk: PK.trashByIdentifier, title: "Papierkorb", account: PK.account,
                          identifier: "TrashFolder-CloudKit", extra: ["ZFOLDERTYPE": .int(0)])

        // A folder of the deleted account.
        fixture.addFolder(pk: PK.deletedAccountFolder, title: "Gone Folder", account: PK.deletedAccount)

        // Owner problems that must not hide a folder.
        fixture.addFolder(pk: PK.missingOwner, title: "Missing Owner", account: 999)
        fixture.addFolder(pk: PK.noOwner, title: "No Owner", account: PK.account,
                          extra: ["ZOWNER": .null])

        // Diagnostic-only signals.
        fixture.addFolder(pk: PK.placeholder, title: "Syncing", account: PK.account,
                          extra: ["ZNEEDSINITIALFETCHFROMCLOUD": .int(1)])
        fixture.addFolder(pk: PK.smart, title: "Smart", account: PK.account,
                          extra: ["ZSMARTFOLDERQUERYJSON": .text("{\"tags\":[\"x\"]}")])

        // Broken parent chains: a dangling parent and a two-folder cycle.
        // The cycle shares a title, for the duplicate-title count.
        fixture.addFolder(pk: PK.danglingParent, title: "Dangling", account: PK.account,
                          parent: 777)
        fixture.addFolder(pk: PK.cycleA, title: "Loop", account: PK.account, parent: PK.cycleB)
        fixture.addFolder(pk: PK.cycleB, title: "Loop", account: PK.account, parent: PK.cycleA)

        func note(_ pk: Int64, _ title: String, folder: Int64,
                  account: Int64 = PK.account, marked: Bool = false) {
            fixture.addNote(pk: pk, title: title,
                            creationDate: march15, modificationDate: june20,
                            folder: folder, account: account,
                            body: .blob(NoteStoreFixture.opaqueBody),
                            markedForDeletion: marked)
        }
        note(PK.liveNote, "Live", folder: PK.work)
        // In the trash folder but not marked: this is how Recently Deleted
        // notes look on modern stores.
        note(PK.trashNote, "Trashed", folder: PK.trash)
        note(PK.grandchildNote, "Under Deleted", folder: PK.markedGrandchild)
        note(PK.deletedAccountNote, "Gone", folder: PK.deletedAccountFolder,
             account: PK.deletedAccount)
        note(PK.placeholderNote, "Syncing Note", folder: PK.placeholder)
        note(PK.markedNoteInLiveFolder, "Marked", folder: PK.work, marked: true)
        note(PK.danglingParentNote, "Dangling Note", folder: PK.danglingParent)

        return try fixture.build(for: self)
    }

    private func ids<T>(_ items: [T], _ id: (T) -> String) -> Set<Int64> {
        Set(items.compactMap { Int64(id($0)) })
    }

    // MARK: - Folders

    func test_fetchFolders_excludesFoldersNotesDoesNotShow() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let folders = try await repository.fetchFolders()

        XCTAssertEqual(ids(folders, \.id), Self.shownFolders)
    }

    func test_fetchFolderVisibility_reportsReasons() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let report = try await repository.fetchFolderVisibility()

        XCTAssertTrue(report.visibilityAvailable)
        XCTAssertEqual(report.columns["ZFOLDERTYPE"], true)
        XCTAssertEqual(ids(report.records, \.folder.id), Self.shownFolders.union(Self.hiddenFolders))

        var byPK: [Int64: FolderVisibilityRecord] = [:]
        for record in report.records { byPK[Int64(record.folder.id)!] = record }

        XCTAssertEqual(byPK[PK.notesFolder]?.hiddenReason, [])
        XCTAssertEqual(byPK[PK.marked]?.hiddenReason, .marked)
        XCTAssertEqual(byPK[PK.markedChild]?.hiddenReason, .ancestor)
        XCTAssertEqual(byPK[PK.markedGrandchild]?.hiddenReason, .ancestor)
        XCTAssertEqual(byPK[PK.trash]?.hiddenReason, .trash)
        XCTAssertEqual(byPK[PK.trash]?.folderType, 1)
        XCTAssertEqual(byPK[PK.trashChild]?.hiddenReason, .ancestor)
        XCTAssertEqual(byPK[PK.trashByIdentifier]?.hiddenReason, .trash)
        XCTAssertEqual(byPK[PK.deletedAccountFolder]?.hiddenReason, .account)
        XCTAssertEqual(byPK[PK.placeholder]?.hiddenReason, .placeholder)
        XCTAssertEqual(byPK[PK.smart]?.hiddenReason, .smart)
        XCTAssertEqual(byPK[PK.danglingParent]?.hiddenReason, [])
        XCTAssertEqual(byPK[PK.cycleA]?.hiddenReason, [])
        XCTAssertEqual(byPK[PK.cycleB]?.hiddenReason, [])

        XCTAssertEqual(byPK[PK.notesFolder]?.ownerState, .live)
        XCTAssertEqual(byPK[PK.deletedAccountFolder]?.ownerState, .deleted)
        XCTAssertEqual(byPK[PK.missingOwner]?.ownerState, .missing)
        XCTAssertEqual(byPK[PK.missingOwner]?.hiddenReason, [])
        XCTAssertEqual(byPK[PK.noOwner]?.ownerState, FolderOwnerState.none)
        XCTAssertEqual(byPK[PK.noOwner]?.hiddenReason, [])

        for pk in Self.hiddenFolders { XCTAssertEqual(byPK[pk]?.isHidden, true, "folder \(pk)") }
        for pk in Self.shownFolders { XCTAssertEqual(byPK[pk]?.isHidden, false, "folder \(pk)") }
    }

    func test_missingStateColumns_schemaStillWorks() async throws {
        var fixture = NoteStoreFixture()
        // No ZFOLDERTYPE, ZSMARTFOLDERQUERYJSON or ZMINIMUMSUPPORTEDNOTESVERSION
        // (the default fixture has none of them), and drop the remaining
        // state columns too. ZGENERATION keeps the iOS 17 code path.
        fixture.removeColumn("ZNEEDSINITIALFETCHFROMCLOUD")
        fixture.removeColumn("ZUNAPPLIEDENCRYPTEDRECORDDATA")
        fixture.addAccount(pk: 1)
        fixture.addFolder(pk: 10, title: "Notes", account: 1)
        fixture.addFolder(pk: 11, title: "Old", account: 1, extra: ["ZMARKEDFORDELETION": .int(1)])
        fixture.addFolder(pk: 12, title: "Old Child", account: 1, parent: 11)
        fixture.addFolder(pk: 13, title: "Papierkorb", account: 1, identifier: "TrashFolder-CloudKit")
        // No trash signal: a folder that is only named like the trash stays.
        fixture.addFolder(pk: 14, title: "Recently Deleted", account: 1)
        fixture.addNote(pk: 100, title: "Trashed", creationDate: march15, modificationDate: june20,
                        folder: 13, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        let repository = DatabaseNotesRepository(databasePath: try fixture.build(for: self))

        let folders = try await repository.fetchFolders()
        XCTAssertEqual(ids(folders, \.id), [10, 14])

        let report = try await repository.fetchFolderVisibility()
        XCTAssertTrue(report.visibilityAvailable, "the full query must prepare without the state columns")
        XCTAssertEqual(report.columns["ZFOLDERTYPE"], false)
        XCTAssertEqual(report.columns["ZNEEDSINITIALFETCHFROMCLOUD"], false)

        let deleted = try await repository.fetchNotes(includeDeleted: true)
        XCTAssertEqual(deleted.first?.isDeleted, true)
        XCTAssertEqual(deleted.first?.isInHiddenFolder, true)
        let live = try await repository.fetchNotes(includeDeleted: false)
        XCTAssertTrue(live.isEmpty)
    }

    // MARK: - Notes

    func test_fetchNotes_notesInHiddenFoldersAreRecentlyDeleted() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())

        let live = try await repository.fetchNotes(includeDeleted: false)
        XCTAssertEqual(ids(live, \.id), [PK.liveNote, PK.placeholderNote, PK.danglingParentNote])
        XCTAssertTrue(live.allSatisfy { !$0.isDeleted && !$0.isInHiddenFolder })

        let all = try await repository.fetchNotes(includeDeleted: true)
        var byPK: [Int64: NotesNote] = [:]
        for note in all { byPK[Int64(note.id)!] = note }
        XCTAssertEqual(byPK.count, 7)
        for pk in [PK.trashNote, PK.grandchildNote, PK.deletedAccountNote] {
            XCTAssertEqual(byPK[pk]?.isDeleted, true, "note \(pk)")
            XCTAssertEqual(byPK[pk]?.isInHiddenFolder, true, "note \(pk)")
        }
        XCTAssertEqual(byPK[PK.markedNoteInLiveFolder]?.isDeleted, true)
        XCTAssertEqual(byPK[PK.markedNoteInLiveFolder]?.isInHiddenFolder, false)
        // The folder id is kept as stored; export routes it by isDeleted.
        XCTAssertEqual(byPK[PK.trashNote]?.folderId, String(PK.trash))
    }

    // MARK: - Hierarchy

    private func folderIds(in node: NotesHierarchy.FolderNode) -> [String] {
        [node.folder.id] + node.subfolders.flatMap { folderIds(in: $0) }
    }

    func test_hierarchy_neverShowsHiddenFolders() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let hierarchy = try await repository.fetchHierarchy(sortBy: .name, foldersOnTop: true)

        let shown = Set(hierarchy.accounts.flatMap { $0.folders.flatMap { folderIds(in: $0) } })
        for pk in Self.hiddenFolders {
            XCTAssertFalse(shown.contains(String(pk)), "hidden folder \(pk) reached the tree")
        }
        XCTAssertFalse(shown.contains { $0.hasPrefix("recently-deleted-") },
                       "no Recently Deleted node without deleted notes")
    }

    func test_hierarchy_includeDeleted_groupsDeletedNotesUnderRecentlyDeleted() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        async let accounts = repository.fetchAccounts()
        async let folders = repository.fetchFolders()
        async let notes = repository.fetchNotes(includeDeleted: true)
        let allAccounts = try await accounts
        let allFolders = try await folders
        let allNotes = try await notes
        let hierarchy = NotesHierarchy.build(accounts: allAccounts, folders: allFolders, notes: allNotes)

        XCTAssertEqual(hierarchy.accounts.map(\.account.id),
                       [String(PK.account), NotesHierarchy.unknownAccountNodeId])
        let account = try XCTUnwrap(hierarchy.accounts.first)
        let trashNode = try XCTUnwrap(account.folders.last)
        XCTAssertEqual(trashNode.folder.id, NotesHierarchy.recentlyDeletedNodeId(forAccount: account.account.id))
        XCTAssertEqual(trashNode.folder.name, recentlyDeletedFolderName)
        XCTAssertEqual(ids(trashNode.notes, \.id), [
            PK.trashNote, PK.grandchildNote, PK.markedNoteInLiveFolder,
        ])
        // No deleted note shows up anywhere else.
        let elsewhere = account.folders.dropLast().flatMap { collectNotes($0) }
        XCTAssertTrue(elsewhere.allSatisfy { !$0.isDeleted })

        // The deleted account is not listed. Its note sits under an Unknown
        // Account node, the same account directory the export writes it to.
        let unknown = try XCTUnwrap(hierarchy.accounts.last)
        XCTAssertEqual(unknown.account.name, unknownAccountName)
        XCTAssertEqual(unknown.folders.map(\.folder.id),
                       [NotesHierarchy.recentlyDeletedNodeId(forAccount: NotesHierarchy.unknownAccountNodeId)])
        let orphan = try XCTUnwrap(unknown.folders.first?.notes.first)
        XCTAssertEqual(unknown.folders.first?.notes.count, 1)
        XCTAssertEqual(orphan.id, String(PK.deletedAccountNote))

        var accountLookup: [String: String] = [:]
        for item in allAccounts { accountLookup[item.id] = item.name }
        var folderLookup: [String: NotesFolder] = [:]
        for item in allFolders { folderLookup[item.id] = item }
        XCTAssertEqual(
            expectedExportDirectory(for: orphan, accountLookup: accountLookup, folderLookup: folderLookup),
            "\(unknown.account.name)/\(recentlyDeletedFolderName)")
    }

    func test_hierarchy_withoutDeletedNotes_hasNoUnknownAccountNode() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let hierarchy = try await repository.fetchHierarchy(sortBy: .name, foldersOnTop: true)
        XCTAssertFalse(hierarchy.accounts.contains { $0.account.id == NotesHierarchy.unknownAccountNodeId })
    }

    private func collectNotes(_ node: NotesHierarchy.FolderNode) -> [NotesNote] {
        node.notes + node.subfolders.flatMap { collectNotes($0) }
    }

    // MARK: - Diagnostics

    func test_diagnostics_countsWithoutNames() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let diagnostics = FolderDiagnostics(report: try await repository.fetchFolderVisibility())

        XCTAssertEqual(diagnostics.totalFolders, 16)
        XCTAssertEqual(diagnostics.visibleFolders, 9)
        XCTAssertEqual(diagnostics.hiddenFolders, 7)
        XCTAssertEqual(diagnostics.reasonCombinations["none"], 7)
        XCTAssertEqual(diagnostics.reasonCombinations["ancestor"], 3)
        XCTAssertEqual(diagnostics.reasonCombinations["trash"], 2)
        XCTAssertEqual(diagnostics.reasonCounts["placeholder"], 1)
        XCTAssertEqual(diagnostics.reasonCounts["smart"], 1)
        XCTAssertEqual(diagnostics.folderTypes["1"], 1)
        XCTAssertEqual(diagnostics.parentStates["hidden"], 3)
        XCTAssertEqual(diagnostics.parentStates["dangling"], 1)
        XCTAssertEqual(diagnostics.parentStates["visible"], 2)
        XCTAssertEqual(diagnostics.ownerStates["deleted"], 1)
        XCTAssertEqual(diagnostics.ownerStates["missing"], 1)
        XCTAssertEqual(diagnostics.ownerStates["none"], 1)
        XCTAssertEqual(diagnostics.foldersWithDuplicateTitles, 2)

        let json = String(data: try JSONEncoder().encode(diagnostics), encoding: .utf8) ?? ""
        for name in ["Work", "Loop", "Papierkorb", "Gone Folder", "TrashFolder", "DefaultFolder"] {
            XCTAssertFalse(json.contains(name), "diagnostics leaked \(name)")
        }
    }

    func test_hiddenReason_labelsAndMask() {
        XCTAssertEqual(FolderHiddenReason([]).label, "none")
        XCTAssertEqual(FolderHiddenReason([.marked, .ancestor]).label, "marked+ancestor")
        XCTAssertEqual(FolderHiddenReason(rawValue: 23), .hidingMask)
        XCTAssertTrue(FolderHiddenReason.trash.hidesFolder)
        XCTAssertFalse(FolderHiddenReason([.placeholder, .smart, .encrypted, .minVersion]).hidesFolder)
        XCTAssertEqual(FolderHiddenReason(rawValue: 256).names, ["bits256"])
    }

    // MARK: - Export routing and selection

    private func deletedNote(id: String, folderId: String, inHiddenFolder: Bool) -> NotesNote {
        NotesNote(
            id: id, title: "Note \(id)", plaintext: "", htmlBody: nil,
            creationDate: Date(timeIntervalSinceReferenceDate: march15),
            modificationDate: Date(timeIntervalSinceReferenceDate: june20),
            folderId: folderId, accountId: "1", attachments: [],
            isDeleted: true, isInHiddenFolder: inHiddenFolder
        )
    }

    func test_hiddenFolderNote_exportsUnderRecentlyDeleted() {
        let work = NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1")
        let note = deletedNote(id: "101", folderId: "15", inHiddenFolder: true)

        let directory = expectedExportDirectory(
            for: note,
            accountLookup: ["1": "iCloud"],
            folderLookup: ["11": work]
        )
        XCTAssertEqual(directory, "iCloud/Recently Deleted")
    }

    func test_hiddenFolderNote_selectedOnlyWithTrashOrIncludeDeleted() {
        let live = NotesNote(
            id: "100", title: "Live", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "11", accountId: "1", attachments: []
        )
        let trashed = deletedNote(id: "101", folderId: "15", inHiddenFolder: true)
        let notes = [live, trashed]

        let plain = selectedNotes(from: notes, folderIds: [], noteIds: [],
                                  includeDeleted: false, selectAllTrash: false)
        XCTAssertEqual(plain.map(\.id), ["100"])

        let withDeleted = selectedNotes(from: notes, folderIds: [], noteIds: [],
                                        includeDeleted: true, selectAllTrash: false)
        XCTAssertEqual(withDeleted.map(\.id), ["100", "101"])

        let trashOnly = applyNoteSelection(
            notes: notes, folders: [], folderFilters: ["Recently Deleted"],
            matchContains: false, includeSubfolders: true, includeDeleted: false, noteIds: []
        )
        XCTAssertEqual(trashOnly.map(\.id), ["101"])
    }

    func test_hiddenFolderId_selectsItsNotesOnlyWithDeleted() async throws {
        let repository = DatabaseNotesRepository(databasePath: try makeLibrary())
        let folders = try await repository.fetchFolders()
        let hidden = try await repository.fetchFolderVisibility().hiddenFolders
        XCTAssertEqual(ids(hidden, \.id), Self.hiddenFolders)

        // The id list-folders --include-hidden prints for the deleted folder.
        let filter = [String(PK.marked)]
        XCTAssertTrue(unmatchedFolderFilters(filters: filter, folders: folders, hiddenFolders: hidden).isEmpty)
        XCTAssertEqual(hiddenFolderFilters(filters: filter, folders: folders, hiddenFolders: hidden), filter)

        let notes = try await repository.fetchNotes(includeDeleted: true)
        let selected = applyNoteSelection(
            notes: notes, folders: folders, folderFilters: filter, matchContains: false,
            includeSubfolders: true, includeDeleted: true, noteIds: [], hiddenFolders: hidden)
        // The deleted folder's grandchild holds the only note under it.
        XCTAssertEqual(ids(selected, \.id), [PK.grandchildNote])
    }

    // MARK: - GUI selection refresh

    func test_refreshSelection_recentlyDeletedNodeCoversNewDeletedNotes() {
        func note(_ id: String, folder: String, deleted: Bool) -> NotesNote {
            var note = NotesNote(
                id: id, title: id, plaintext: "", htmlBody: nil,
                creationDate: Date(timeIntervalSinceReferenceDate: march15),
                modificationDate: Date(timeIntervalSinceReferenceDate: june20),
                folderId: folder, accountId: "1", attachments: []
            )
            note.isDeleted = deleted
            return note
        }
        let library = [
            note("new-trashed", folder: "15", deleted: true),
            note("new-marked-in-work", folder: "11", deleted: true),
            note("new-live-in-work", folder: "11", deleted: false),
        ]

        // Only the account's Recently Deleted node was selected wholesale.
        let trashNode = NewNoteSelectionScope(
            knownNoteIds: [], folderIds: [NotesHierarchy.recentlyDeletedNodeId(forAccount: "1")], accountIds: [])
        XCTAssertEqual(
            Set(refreshSelection([], from: library, newNoteScope: trashNode, includeDeleted: true).map(\.id)),
            ["new-trashed", "new-marked-in-work"],
            "a new deleted note belongs to the Recently Deleted node, wherever it is stored")
        XCTAssertTrue(
            refreshSelection([], from: library, newNoteScope: trashNode, includeDeleted: false).isEmpty,
            "without Recently Deleted included, no deleted note joins")

        // A new deleted note of an unlisted account is shown under the
        // Unknown Account node, so that node covers it, not account 1's.
        let orphan = NotesNote(
            id: "new-orphan", title: "new-orphan", plaintext: "", htmlBody: nil,
            creationDate: Date(timeIntervalSinceReferenceDate: march15),
            modificationDate: Date(timeIntervalSinceReferenceDate: june20),
            folderId: "17", accountId: "2", attachments: [], isDeleted: true
        )
        let unknownTrash = NewNoteSelectionScope(
            knownNoteIds: [],
            folderIds: [NotesHierarchy.recentlyDeletedNodeId(forAccount: NotesHierarchy.unknownAccountNodeId)],
            accountIds: [], knownAccountIds: ["1"])
        XCTAssertEqual(
            refreshSelection([], from: library + [orphan], newNoteScope: unknownTrash, includeDeleted: true).map(\.id),
            ["new-orphan"])
        let accountOneTrash = NewNoteSelectionScope(
            knownNoteIds: [], folderIds: [NotesHierarchy.recentlyDeletedNodeId(forAccount: "1")],
            accountIds: [], knownAccountIds: ["1"])
        XCTAssertEqual(
            Set(refreshSelection([], from: library + [orphan], newNoteScope: accountOneTrash, includeDeleted: true).map(\.id)),
            ["new-trashed", "new-marked-in-work"])

        // Only the Work folder was selected wholesale: the GUI never shows a
        // deleted note there, so a new one does not join through it.
        let work = NewNoteSelectionScope(knownNoteIds: [], folderIds: ["11"], accountIds: [])
        XCTAssertEqual(
            refreshSelection([], from: library, newNoteScope: work, includeDeleted: true).map(\.id),
            ["new-live-in-work"])
    }

    // MARK: - GUI and CLI parity

    /// A small library: one live note and one note in the trash folder.
    private func makeTrashLibrary() throws -> String {
        var fixture = NoteStoreFixture()
        fixture.addColumn("ZFOLDERTYPE")
        fixture.addAccount(pk: 1, name: "iCloud")
        fixture.addFolder(pk: 10, title: "Notes", account: 1,
                          identifier: "DefaultFolder-CloudKit", extra: ["ZFOLDERTYPE": .int(0)])
        fixture.addFolder(pk: 11, title: "Work", account: 1, extra: ["ZFOLDERTYPE": .int(0)])
        fixture.addFolder(pk: 15, title: "Recently Deleted", account: 1,
                          identifier: "TrashFolder-CloudKit", extra: ["ZFOLDERTYPE": .int(1)])
        fixture.addNote(pk: 100, title: "Live", creationDate: march15, modificationDate: june20,
                        folder: 11, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        fixture.addNote(pk: 101, title: "Trashed", creationDate: march15, modificationDate: june20,
                        folder: 15, account: 1, body: .blob(NoteStoreFixture.opaqueBody))
        return try fixture.build(for: self)
    }

    private func makeOutputDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Exported note files under `root`, as paths relative to it. The sync
    /// manifest and other non-note files are left out.
    private func noteFiles(under root: URL) -> Set<String> {
        let base = root.resolvingSymlinksInPath().path
        var files: Set<String> = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "md" else { continue }
            let resolved = url.resolvingSymlinksInPath().path
            files.insert(resolved.hasPrefix(base + "/") ? String(resolved.dropFirst(base.count + 1)) : resolved)
        }
        return files
    }

    @MainActor
    private func syncViaApp(db: String, to output: URL, includeDeleted: Bool) async throws {
        let repository = DatabaseNotesRepository(databasePath: db)
        let viewModel = ExportViewModel(repository: repository)
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        viewModel.configurations = configs
        // The GUI's selection: everything it loaded, with or without
        // Recently Deleted.
        let selection = try await repository.fetchNotes(includeDeleted: includeDeleted)
        await viewModel.exportNotes(selection, toDirectory: output, format: .markdown,
                                    includeAttachments: true, includeDeleted: includeDeleted)
        if case .error(let message) = viewModel.exportState {
            XCTFail("app export failed: \(message)")
        }
    }

    private func syncViaCLI(db: String, to output: URL, includeDeleted: Bool) async throws {
        var configs = ExportConfigurations.default
        configs.incrementalSync = true
        let engine = CLIExportEngine(databasePath: db, configurations: configs)
        // As in ExportCommand: the pool and the selection both come from
        // fetchNotes(includeDeleted:).
        let notes = try await engine.fetchNotes(includeDeleted: includeDeleted)
        _ = try await engine.exportNotes(
            notes, toDirectory: output, format: .markdown,
            includeAttachments: true, verbose: false,
            allKnownNoteIds: Set(notes.map(\.id)),
            progressHandler: { _, _ in }
        )
    }

    @MainActor
    func test_sync_trashNotes_appAndCLIExportThenPruneAlike() async throws {
        let db = try makeTrashLibrary()
        let appOut = try makeOutputDirectory()
        let cliOut = try makeOutputDirectory()

        // With Recently Deleted included, the trash note exports under
        // <Account>/Recently Deleted, never under its stored folder.
        try await syncViaApp(db: db, to: appOut, includeDeleted: true)
        try await syncViaCLI(db: db, to: cliOut, includeDeleted: true)
        let appFirst = noteFiles(under: appOut)
        XCTAssertEqual(appFirst, noteFiles(under: cliOut))
        XCTAssertTrue(appFirst.contains("iCloud/Work/Live.md"), "\(appFirst.sorted())")
        XCTAssertTrue(appFirst.contains("iCloud/Recently Deleted/Trashed.md"), "\(appFirst.sorted())")

        // Without it, the next sync prunes the trash note on both surfaces.
        try await syncViaApp(db: db, to: appOut, includeDeleted: false)
        try await syncViaCLI(db: db, to: cliOut, includeDeleted: false)
        let appSecond = noteFiles(under: appOut)
        XCTAssertEqual(appSecond, noteFiles(under: cliOut))
        XCTAssertEqual(appSecond, ["iCloud/Work/Live.md"])
    }

    @MainActor
    func test_notesViewModel_includeRecentlyDeletedShowsTrashUnderRecentlyDeleted() async throws {
        // The toggle persists to the standard defaults; put the user's value back.
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: includeRecentlyDeletedDefaultsKey)
        addTeardownBlock {
            if let saved = saved {
                defaults.set(saved, forKey: includeRecentlyDeletedDefaultsKey)
            } else {
                defaults.removeObject(forKey: includeRecentlyDeletedDefaultsKey)
            }
        }

        // Its own store, so the remembered selection of the app hosting the
        // tests is neither read nor overwritten.
        let viewModel = NotesViewModel(repository: DatabaseNotesRepository(databasePath: try makeTrashLibrary()),
                                       defaults: isolatedDefaults())
        viewModel.includeRecentlyDeleted = false
        await viewModel.loadNotes()
        XCTAssertEqual(viewModel.allNotes.map(\.id), ["100"])
        XCTAssertFalse(viewModel.hierarchy.accounts.flatMap(\.folders).contains { $0.folder.name == recentlyDeletedFolderName },
                       "the trash folder must not reach the tree")

        viewModel.includeRecentlyDeleted = true
        await viewModel.reload()
        XCTAssertEqual(Set(viewModel.selectedNotes.map(\.id)), ["100", "101"])
        let account = try XCTUnwrap(viewModel.hierarchy.accounts.first)
        let trashNode = try XCTUnwrap(account.folders.last)
        XCTAssertEqual(trashNode.folder.id, NotesHierarchy.recentlyDeletedNodeId(forAccount: "1"))
        XCTAssertEqual(trashNode.notes.map(\.id), ["101"])
        XCTAssertTrue(viewModel.newNoteSelectionScope.folderIds.contains(trashNode.folder.id))
    }

    // MARK: - Remembered selection

    private func isolatedDefaults() -> UserDefaults {
        let name = "FolderVisibilityTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func liveNote(_ id: String, in folderId: String) -> NotesNote {
        NotesNote(
            id: id, title: "Note \(id)", plaintext: "", htmlBody: nil,
            creationDate: Date(timeIntervalSinceReferenceDate: march15),
            modificationDate: Date(timeIntervalSinceReferenceDate: june20),
            folderId: folderId, accountId: "1", attachments: [],
            isDeleted: false, isInHiddenFolder: false
        )
    }

    /// iCloud with Work (w1, w2) and Home (h1, h2).
    private func selectionLibrary() -> MockNotesRepository {
        let repository = MockNotesRepository()
        repository.mockAccounts = [NotesAccount(id: "1", name: "iCloud", identifier: "A", accountType: .iCloud)]
        repository.mockFolders = [
            NotesFolder(id: "11", name: "Work", parentId: nil, accountId: "1"),
            NotesFolder(id: "12", name: "Home", parentId: nil, accountId: "1"),
        ]
        repository.mockNotes = [liveNote("w1", in: "11"), liveNote("w2", in: "11"),
                                liveNote("h1", in: "12"), liveNote("h2", in: "12")]
        return repository
    }

    @MainActor
    func test_selection_selectsEverythingWhenNothingIsRemembered() async {
        let viewModel = NotesViewModel(repository: selectionLibrary(), defaults: isolatedDefaults())
        await viewModel.loadNotes()
        XCTAssertEqual(Set(viewModel.selectedNotes.map(\.id)), ["w1", "w2", "h1", "h2"])
    }

    @MainActor
    func test_selection_comesBackAndFullFoldersPickUpNewNotes() async throws {
        let defaults = isolatedDefaults()
        let repository = selectionLibrary()
        let first = NotesViewModel(repository: repository, defaults: defaults)
        await first.loadNotes()
        first.toggleNote("h1")
        first.saveSelection()

        let saved = try XCTUnwrap(SavedNoteSelection.load(from: defaults))
        XCTAssertEqual(saved.accountIds, [])
        XCTAssertEqual(saved.folderIds, ["11"])
        XCTAssertEqual(saved.noteIds, ["h2"], "notes of a fully checked folder are stored as the folder")

        // Since then: a note added to each folder, and w2 deleted.
        repository.mockNotes = [liveNote("w1", in: "11"), liveNote("w3", in: "11"),
                                liveNote("h1", in: "12"), liveNote("h2", in: "12"), liveNote("h3", in: "12")]
        let second = NotesViewModel(repository: repository, defaults: defaults)
        await second.loadNotes()
        XCTAssertEqual(Set(second.selectedNotes.map(\.id)), ["w1", "w3", "h2"],
                       "Work was fully checked, so w3 joins; Home was hand-picked, so h3 does not")
    }

    @MainActor
    func test_selection_wholeAccountAndEmptySelectionAreKept() async throws {
        let defaults = isolatedDefaults()
        let repository = selectionLibrary()
        let first = NotesViewModel(repository: repository, defaults: defaults)
        await first.loadNotes()
        first.saveSelection()
        XCTAssertEqual(try XCTUnwrap(SavedNoteSelection.load(from: defaults)).accountIds, ["1"])

        repository.mockNotes.append(liveNote("h3", in: "12"))
        let second = NotesViewModel(repository: repository, defaults: defaults)
        await second.loadNotes()
        XCTAssertTrue(second.isNoteSelected("h3"))

        // Unchecking everything is remembered too, not taken as "nothing saved".
        second.clearSelections()
        second.saveSelection()
        let third = NotesViewModel(repository: repository, defaults: defaults)
        await third.loadNotes()
        XCTAssertEqual(third.selectedCount, 0)
    }

    @MainActor
    func test_recentlyDeletedToggle_rebuildsInPlaceAndCarriesTheSelection() async throws {
        let standard = UserDefaults.standard
        let previous = standard.object(forKey: includeRecentlyDeletedDefaultsKey)
        addTeardownBlock {
            if let previous { standard.set(previous, forKey: includeRecentlyDeletedDefaultsKey) }
            else { standard.removeObject(forKey: includeRecentlyDeletedDefaultsKey) }
        }

        let repository = selectionLibrary()
        repository.mockNotes.append(deletedNote(id: "d1", folderId: "11", inHiddenFolder: false))
        let viewModel = NotesViewModel(repository: repository, defaults: isolatedDefaults())
        viewModel.includeRecentlyDeleted = false
        await viewModel.loadNotes()
        XCTAssertFalse(viewModel.allNotes.contains { $0.id == "d1" }, "hidden while the toggle is off")
        XCTAssertEqual(viewModel.selectedCount, 4)

        // Whole library checked: the notes that appear join the selection.
        await viewModel.setIncludeRecentlyDeleted(true)
        XCTAssertTrue(viewModel.includeRecentlyDeleted)
        XCTAssertTrue(viewModel.allNotes.contains { $0.id == "d1" })
        XCTAssertTrue(viewModel.isNoteSelected("d1"))
        XCTAssertEqual(viewModel.selectedCount, 5)

        // Hiding them again takes them out of the selection and the count.
        await viewModel.setIncludeRecentlyDeleted(false)
        XCTAssertFalse(viewModel.allNotes.contains { $0.id == "d1" })
        XCTAssertFalse(viewModel.isNoteSelected("d1"))
        XCTAssertEqual(viewModel.selectedCount, 4)
        XCTAssertEqual(Set(viewModel.selectedNotes.map(\.id)), ["w1", "w2", "h1", "h2"])
    }
}
