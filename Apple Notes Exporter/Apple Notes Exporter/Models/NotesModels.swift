//
//  NotesModels.swift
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

import Foundation

// MARK: - Sort Options

enum NoteSortOption: String, CaseIterable {
    case name = "Name"
    case dateModified = "Date Modified"
    case dateCreated = "Date Created"
}

// MARK: - Base Protocol

/// Base protocol for all Notes items (accounts, folders, notes, attachments)
protocol NotesItem: Identifiable, Hashable, CustomStringConvertible {
    var id: String { get }
    var name: String { get }
}

// MARK: - Account

/// Represents a Notes account (iCloud, Gmail, On My Mac, etc.)
struct NotesAccount: NotesItem {
    let id: String
    let name: String
    let identifier: String
    let accountType: AccountType

    enum AccountType: Int {
        case local = 0
        case exchange = 1
        case imap = 2
        case iCloud = 3
        case google = 4

        var displayName: String {
            switch self {
            case .local: return "On My Mac"
            case .exchange: return "Exchange"
            case .imap: return "IMAP"
            case .iCloud: return "iCloud"
            case .google: return "Google"
            }
        }
    }

    var description: String { name }

    var icon: String { "globe" }
}

// MARK: - Folder

/// Represents a folder within a Notes account
struct NotesFolder: NotesItem {
    let id: String
    let name: String
    let parentId: String?
    let accountId: String
    /// ZIDENTIFIER of the folder. Apple marks each account's default folder
    /// with a "DefaultFolder" prefix ("DefaultFolder-CloudKit" on iCloud),
    /// which is how we find it without depending on the localized name.
    /// Empty when the schema predates the column.
    var identifier: String = ""

    var description: String { name }

    var icon: String { "folder" }

    /// Check if this is a root-level folder (no parent)
    var isRootFolder: Bool { parentId == nil }

    /// True when Apple flags this as the account's default ("Notes") folder.
    var isDefaultFolder: Bool {
        identifier.range(of: "DefaultFolder", options: .caseInsensitive) != nil
    }
}

// MARK: - Folder Visibility

/// Why Apple Notes does not show a folder. Mirrors the ANE_FOLDER_HIDDEN_*
/// bits in AppleNotesKit.h. Only the bits in `hidingMask` hide a folder;
/// the rest are recorded for diagnostics.
struct FolderHiddenReason: OptionSet, Hashable {
    let rawValue: Int

    static let marked = FolderHiddenReason(rawValue: 1)
    static let trash = FolderHiddenReason(rawValue: 2)
    static let account = FolderHiddenReason(rawValue: 4)
    static let placeholder = FolderHiddenReason(rawValue: 8)
    static let ancestor = FolderHiddenReason(rawValue: 16)
    static let smart = FolderHiddenReason(rawValue: 32)
    static let encrypted = FolderHiddenReason(rawValue: 64)
    static let minVersion = FolderHiddenReason(rawValue: 128)

    /// The reasons that hide a folder and its notes (ANE_FOLDER_HIDING_MASK).
    static let hidingMask: FolderHiddenReason = [.marked, .trash, .account, .ancestor]

    /// Names in bit order, for diagnostics output.
    static let named: [(FolderHiddenReason, String)] = [
        (.marked, "marked"), (.trash, "trash"), (.account, "account"),
        (.placeholder, "placeholder"), (.ancestor, "ancestor"), (.smart, "smart"),
        (.encrypted, "encrypted"), (.minVersion, "minVersion"),
    ]

    var hidesFolder: Bool { !intersection(.hidingMask).isEmpty }

    /// Names of the set bits in bit order. Unknown bits are named by value.
    var names: [String] {
        var result = Self.named.filter { self.contains($0.0) }.map { $0.1 }
        let known = Self.named.reduce(0) { $0 | $1.0.rawValue }
        let unknown = rawValue & ~known
        if unknown != 0 { result.append("bits\(unknown)") }
        return result
    }

    /// "none", or the set bit names joined with "+".
    var label: String { isEmpty ? "none" : names.joined(separator: "+") }
}

/// State of a folder's owning account (ANE_FOLDER_OWNER_* in AppleNotesKit.h).
enum FolderOwnerState: Int {
    case unknown = 0
    case none = 1
    case live = 2
    case deleted = 3
    case missing = 4

    var label: String {
        switch self {
        case .unknown: return "unknown"
        case .none: return "none"
        case .live: return "live"
        case .deleted: return "deleted"
        case .missing: return "missing"
        }
    }
}

/// One folder row with its visibility state.
struct FolderVisibilityRecord {
    let folder: NotesFolder
    var hiddenReason: FolderHiddenReason = []
    /// ZFOLDERTYPE, nil when NULL or when the schema has no such column.
    var folderType: Int? = nil
    var ownerState: FolderOwnerState = .unknown

    var isHidden: Bool { hiddenReason.hidesFolder }
}

/// Every folder of a library with its visibility, plus the schema facts the
/// diagnostics report needs.
struct FolderVisibilityReport {
    let records: [FolderVisibilityRecord]
    /// Detected schema version (an ane_version raw value), nil when unknown.
    let schemaVersion: Int?
    /// False when the parser fell back to the minimal folder query.
    let visibilityAvailable: Bool
    /// Which folder state columns ZICCLOUDSYNCINGOBJECT has.
    let columns: [String: Bool]

    /// The folders Apple Notes does not show. Their notes are Recently
    /// Deleted notes, and a folder filter may name one by id.
    var hiddenFolders: [NotesFolder] {
        records.filter(\.isHidden).map(\.folder)
    }
}

/// Name-free aggregates over a library's folders, for bug reports about
/// folders the exporter shows that Apple Notes does not (`list-folders
/// --diagnose`). Holds counts only: no folder titles or identifiers.
struct FolderDiagnostics: Encodable, Equatable {
    let schemaVersion: Int?
    let visibilityAvailable: Bool
    let columns: [String: Bool]
    let totalFolders: Int
    let visibleFolders: Int
    let hiddenFolders: Int
    /// Folder count per full reason combination ("none", "marked+ancestor").
    let reasonCombinations: [String: Int]
    /// Folder count per reason bit; a folder counts once for each bit set.
    let reasonCounts: [String: Int]
    /// Folder count per raw ZFOLDERTYPE value ("null" when unset).
    let folderTypes: [String: Int]
    /// Parent state: "none", "visible", "hidden" or "dangling" (the parent
    /// is not a folder row, such as an account or a missing row).
    let parentStates: [String: Int]
    /// Owner state: see `FolderOwnerState.label`.
    let ownerStates: [String: Int]
    /// Folders whose title is shared with at least one other folder.
    let foldersWithDuplicateTitles: Int

    init(report: FolderVisibilityReport) {
        let records = report.records
        schemaVersion = report.schemaVersion
        visibilityAvailable = report.visibilityAvailable
        columns = report.columns
        totalFolders = records.count
        hiddenFolders = records.filter(\.isHidden).count
        visibleFolders = totalFolders - hiddenFolders

        var combinations: [String: Int] = [:]
        var perBit: [String: Int] = [:]
        var types: [String: Int] = [:]
        var owners: [String: Int] = [:]
        for record in records {
            combinations[record.hiddenReason.label, default: 0] += 1
            for name in record.hiddenReason.names { perBit[name, default: 0] += 1 }
            types[record.folderType.map { String($0) } ?? "null", default: 0] += 1
            owners[record.ownerState.label, default: 0] += 1
        }
        reasonCombinations = combinations
        reasonCounts = perBit
        folderTypes = types
        ownerStates = owners

        var byId: [String: FolderVisibilityRecord] = [:]
        for record in records { byId[record.folder.id] = record }
        var parents: [String: Int] = [:]
        for record in records {
            let state: String
            if let parentId = record.folder.parentId {
                if let parent = byId[parentId] {
                    state = parent.isHidden ? "hidden" : "visible"
                } else {
                    state = "dangling"
                }
            } else {
                state = "none"
            }
            parents[state, default: 0] += 1
        }
        parentStates = parents

        var titleCounts: [String: Int] = [:]
        for record in records { titleCounts[record.folder.name, default: 0] += 1 }
        foldersWithDuplicateTitles = titleCounts.values.filter { $0 > 1 }.reduce(0, +)
    }
}

// MARK: - Note

/// Represents an individual note with all its content and metadata
struct NotesNote: NotesItem {
    let id: String
    let title: String
    let plaintext: String
    let htmlBody: String?  // Optional - generated on-demand during export
    let creationDate: Date
    let modificationDate: Date
    let folderId: String
    let accountId: String
    let attachments: [NotesAttachment]
    /// ZIDENTIFIER UUID used in applenotes:note/ links. Empty for legacy notes.
    var identifier: String = ""
    /// True for a note in Recently Deleted: the note is marked for deletion
    /// (ZMARKEDFORDELETION), or it sits in a folder Apple Notes does not show
    /// (the Recently Deleted folder itself, a deleted folder or one under it,
    /// or a folder of a deleted account). Such notes are left out unless
    /// deleted notes are requested, and export under "Recently Deleted".
    var isDeleted: Bool = false
    /// True when the note's folder is one Apple Notes does not show. Always
    /// implies `isDeleted`; kept separately for diagnostics.
    var isInHiddenFolder: Bool = false

    var name: String { title }
    var description: String { title }
    var icon: String { "doc" }

    /// Check if note has any attachments
    var hasAttachments: Bool { !attachments.isEmpty }

    /// Generate sanitized filename for export
    var sanitizedFileName: String {
        let invalidCharacters = CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.newlines)
            .union(.illegalCharacters)
            .union(.controlCharacters)

        return title.components(separatedBy: invalidCharacters).joined(separator: "")
    }
}

// MARK: - Attachment

/// Represents a file attachment within a note
struct NotesAttachment: NotesItem {
    let id: String
    let typeUTI: String
    let filename: String?

    var name: String { filename ?? id.components(separatedBy: "/").last ?? "Unnamed" }
    var description: String { name }
    var icon: String { "paperclip" }

    /// Extract file extension from type UTI
    var fileExtension: String? {
        // If filename already has an extension, use that
        if let filename = filename,
           let ext = filename.components(separatedBy: ".").last,
           ext.count <= 5 && ext != filename {
            return ext
        }

        let utiExtensions: [String: String] = [
            "public.jpeg": "jpg",
            "public.png": "png",
            "public.pdf": "pdf",
            "public.heic": "heic",
            "public.heif": "heif",
            "public.tiff": "tiff",
            "public.image": "jpg",
            "public.mpeg-4": "mp4",
            "public.mp3": "mp3",
            "public.mpeg-4-audio": "m4a",
            "public.plain-text": "txt",
            "public.text": "txt",
            "public.shell-script": "sh",
            "public.zip-archive": "zip",
            "com.apple.quicktime-movie": "mov",
            "com.apple.m4a-audio": "m4a",
            "com.apple.paper": "jpg",
            "com.apple.drawing": "jpg",
            "com.apple.drawing.2": "jpg",
            "com.apple.paper.doc.pdf": "pdf",
            "com.apple.paper.doc.scan": "pdf",
            "com.apple.notes.gallery": "jpg",
            "com.adobe.pdf": "pdf",
            "com.adobe.encapsulated-postscript": "eps",
            "com.compuserve.gif": "gif",
            "com.microsoft.word.doc": "doc",
            "org.openxmlformats.wordprocessingml.document": "docx",
            "com.microsoft.excel.xls": "xls",
            "org.openxmlformats.spreadsheetml.sheet": "xlsx",
            "com.microsoft.powerpoint.ppt": "ppt",
            "org.openxmlformats.presentationml.presentation": "pptx",
        ]

        return utiExtensions[typeUTI]
    }
}

// MARK: - Hierarchical Structure

/// Represents a hierarchical tree structure for displaying accounts/folders/notes
struct NotesHierarchy {
    let accounts: [AccountNode]

    struct AccountNode: Identifiable {
        let account: NotesAccount
        let folders: [FolderNode]

        var id: String { account.id }
    }

    struct FolderNode: Identifiable {
        let folder: NotesFolder
        let subfolders: [FolderNode]
        let notes: [NotesNote]
        /// Every folder merged into this node. Same-named sibling folders (for
        /// example several CloudKit "Notes" folders) share one node, and
        /// `folder` is only the first of them.
        var mergedFolderIds: [String] = []

        var id: String { folder.id }

        /// `folder.id` plus the ids of every folder merged into this node.
        var allFolderIds: Set<String> {
            Set(mergedFolderIds).union([folder.id])
        }

        /// Count all notes recursively
        var totalNoteCount: Int {
            notes.count + subfolders.reduce(0) { $0 + $1.totalNoteCount }
        }

        /// Get the most recent modification date from all notes in this folder and subfolders
        var mostRecentModificationDate: Date? {
            var allDates: [Date] = notes.map { $0.modificationDate }
            for subfolder in subfolders {
                if let subfolderDate = subfolder.mostRecentModificationDate {
                    allDates.append(subfolderDate)
                }
            }
            return allDates.max()
        }

        /// Get the earliest creation date from all notes in this folder and subfolders
        var earliestCreationDate: Date? {
            var allDates: [Date] = notes.map { $0.creationDate }
            for subfolder in subfolders {
                if let subfolderDate = subfolder.earliestCreationDate {
                    allDates.append(subfolderDate)
                }
            }
            return allDates.min()
        }
    }

    /// Build hierarchy from flat arrays
    static func build(
        accounts: [NotesAccount],
        folders: [NotesFolder],
        notes: [NotesNote],
        sortBy: NoteSortOption = .dateModified,
        foldersOnTop: Bool = true
    ) -> NotesHierarchy {
        let accountIds = Set(accounts.map { $0.id })
        let folderIds = Set(folders.map { $0.id })

        // Recently Deleted notes (only present when the caller fetched them)
        // never go into a regular folder: their folder is hidden or they are
        // marked for deletion. Each account shows them in one trailing
        // "Recently Deleted" node, where the exporter writes them too. Those
        // whose account is not listed (a deleted account) go under an
        // "Unknown Account" node, matching the export's account directory.
        let deletedNotes = notes.filter(\.isDeleted)
        let notes = deletedNotes.isEmpty ? notes : notes.filter { !$0.isDeleted }

        // Infer a missing folder account from notes in that folder, then
        // the first real account. Treat a parent that is not a known folder
        // or account as a root (CloudKit often stores the parent only in
        // ZSERVERRECORDDATA, leaving ZPARENT empty or dangling).
        let normalizedFolders: [NotesFolder] = folders.map { folder in
            var accountId = folder.accountId
            if !accountIds.contains(accountId) {
                if let inferred = notes.first(where: {
                    $0.folderId == folder.id && accountIds.contains($0.accountId)
                })?.accountId {
                    accountId = inferred
                } else if let first = accounts.first {
                    accountId = first.id
                }
            }
            var parentId = folder.parentId
            if let parent = parentId,
               parent != accountId,
               !folderIds.contains(parent),
               !accountIds.contains(parent) {
                parentId = nil
            }
            return NotesFolder(
                id: folder.id,
                name: folder.name,
                parentId: parentId,
                accountId: accountId,
                identifier: folder.identifier
            )
        }

        let accountNodes = accounts.map { account in
            let accountFolders = normalizedFolders.filter { $0.accountId == account.id }
            let rootFolders = accountFolders.filter { $0.parentId == nil || $0.parentId == account.id }

            // Group root folders by name to merge duplicates
            var groupedFolders: [String: [NotesFolder]] = [:]
            for folder in rootFolders {
                groupedFolders[folder.name, default: []].append(folder)
            }
            var folderNodes = groupedFolders.map { (name, foldersWithSameName) in
                buildMergedFolderNode(folders: foldersWithSameName, allFolders: accountFolders, notes: notes, sortBy: sortBy, foldersOnTop: foldersOnTop)
            }
            // Sort root folders based on sort option
            .sorted { folder1, folder2 in
                sortFolders(folder1, folder2, by: sortBy)
            }

            // Notes whose folder is missing from this account still belong
            // here if their accountId matches (or no account matched).
            var placedNoteIds = Set<String>()
            for node in folderNodes {
                placedNoteIds.formUnion(collectNoteIds(from: node))
            }
            let unfiled = notes.filter { note in
                !placedNoteIds.contains(note.id)
                    && (note.accountId == account.id
                        || (!accountIds.contains(note.accountId) && account.id == accounts.first?.id))
            }
            .sorted { sortNotes($0, $1, by: sortBy) }

            if !unfiled.isEmpty {
                // Show loose notes where the exporter will actually write them:
                // the account's default folder. A separate "Unfiled" node here
                // would disagree with the exported tree on disk.
                var accountFolderLookup: [String: NotesFolder] = [:]
                for folder in accountFolders { accountFolderLookup[folder.id] = folder }
                let defaultFolder = defaultNotesFolder(forAccount: account.id, in: accountFolderLookup)

                let existingIndex = defaultFolder.flatMap { target in
                    folderNodes.firstIndex { $0.folder.id == target.id || $0.folder.name == target.name }
                }

                if let index = existingIndex {
                    // Root folders sharing a name are already merged into one
                    // node, so fold the loose notes into that same node.
                    let node = folderNodes[index]
                    folderNodes[index] = FolderNode(
                        folder: node.folder,
                        subfolders: node.subfolders,
                        notes: (node.notes + unfiled).sorted { sortNotes($0, $1, by: sortBy) },
                        mergedFolderIds: node.mergedFolderIds
                    )
                } else {
                    let placeholder = NotesFolder(
                        id: "unfiled-\(account.id)",
                        name: defaultFolder?.name ?? fallbackNotesFolderName,
                        parentId: nil,
                        accountId: account.id
                    )
                    folderNodes.append(FolderNode(
                        folder: placeholder,
                        subfolders: [],
                        notes: unfiled
                    ))
                }
            }

            let deletedInAccount = deletedNotes.filter { $0.accountId == account.id }
            if !deletedInAccount.isEmpty {
                folderNodes.append(recentlyDeletedNode(
                    accountId: account.id, notes: deletedInAccount, sortBy: sortBy))
            }

            return AccountNode(account: account, folders: folderNodes)
        }

        let orphanedDeleted = deletedNotes.filter { !accountIds.contains($0.accountId) }
        guard !orphanedDeleted.isEmpty else {
            return NotesHierarchy(accounts: accountNodes)
        }
        let unknownAccount = NotesAccount(
            id: unknownAccountNodeId,
            name: unknownAccountName,
            identifier: "",
            accountType: .local
        )
        let unknownNode = AccountNode(
            account: unknownAccount,
            folders: [recentlyDeletedNode(
                accountId: unknownAccountNodeId, notes: orphanedDeleted, sortBy: sortBy)]
        )
        return NotesHierarchy(accounts: accountNodes + [unknownNode])
    }

    /// The trailing Recently Deleted node of an account.
    private static func recentlyDeletedNode(
        accountId: String,
        notes: [NotesNote],
        sortBy: NoteSortOption
    ) -> FolderNode {
        FolderNode(
            folder: NotesFolder(
                id: recentlyDeletedNodeId(forAccount: accountId),
                name: recentlyDeletedFolderName,
                parentId: nil,
                accountId: accountId
            ),
            subfolders: [],
            notes: notes.sorted { sortNotes($0, $1, by: sortBy) }
        )
    }

    /// Id of the synthetic account node that holds Recently Deleted notes
    /// whose account is not in the account list. Not a real account id.
    static let unknownAccountNodeId = "unknown-account"

    /// Account node a Recently Deleted note is shown under: its own account
    /// when that is listed, otherwise the "Unknown Account" node. A nil
    /// `knownAccountIds` means the account list is not known, and the note's
    /// own account id is used as is.
    static func deletedNoteAccountNodeId(forAccount accountId: String, knownAccountIds: Set<String>?) -> String {
        guard let knownAccountIds, !knownAccountIds.contains(accountId) else { return accountId }
        return unknownAccountNodeId
    }

    /// Id of the synthetic Recently Deleted node of an account. Not a real
    /// folder id, like the "unfiled-" placeholder.
    static func recentlyDeletedNodeId(forAccount accountId: String) -> String {
        "recently-deleted-\(accountId)"
    }

    private static func collectNoteIds(from node: FolderNode) -> Set<String> {
        var ids = Set(node.notes.map { $0.id })
        for subfolder in node.subfolders {
            ids.formUnion(collectNoteIds(from: subfolder))
        }
        return ids
    }

    /// Build a merged folder node from multiple folders with the same name
    private static func buildMergedFolderNode(
        folders: [NotesFolder],
        allFolders: [NotesFolder],
        notes: [NotesNote],
        sortBy: NoteSortOption,
        foldersOnTop: Bool
    ) -> FolderNode {
        // Use the first folder as the representative
        let representativeFolder = folders[0]

        // Collect all folder IDs that need to be merged
        let folderIds = Set(folders.map { $0.id })

        // Find all subfolders that belong to any of these merged folders
        let childFolders = allFolders.filter { folderIds.contains($0.parentId ?? "") }

        // Group child folders by name and recursively merge them
        var groupedChildFolders: [String: [NotesFolder]] = [:]
        for folder in childFolders {
            groupedChildFolders[folder.name, default: []].append(folder)
        }
        let subfolders = groupedChildFolders.map { (name, foldersWithSameName) in
            buildMergedFolderNode(folders: foldersWithSameName, allFolders: allFolders, notes: notes, sortBy: sortBy, foldersOnTop: foldersOnTop)
        }
        // Sort subfolders based on sort option
        .sorted { folder1, folder2 in
            sortFolders(folder1, folder2, by: sortBy)
        }

        // Collect all notes from all merged folders, sorted based on sort option
        let folderNotes = notes
            .filter { folderIds.contains($0.folderId) }
            .sorted { note1, note2 in
                sortNotes(note1, note2, by: sortBy)
            }

        return FolderNode(
            folder: representativeFolder,
            subfolders: subfolders,
            notes: folderNotes,
            mergedFolderIds: folders.map(\.id)
        )
    }

    /// Sort two folders based on the given sort option
    private static func sortFolders(_ folder1: FolderNode, _ folder2: FolderNode, by sortOption: NoteSortOption) -> Bool {
        switch sortOption {
        case .name:
            return folder1.folder.name.localizedCaseInsensitiveCompare(folder2.folder.name) == .orderedAscending
        case .dateModified:
            let date1 = folder1.mostRecentModificationDate ?? Date.distantPast
            let date2 = folder2.mostRecentModificationDate ?? Date.distantPast
            return date1 > date2
        case .dateCreated:
            // For folders, we'll use the earliest creation date from notes within
            let date1 = folder1.earliestCreationDate ?? Date.distantFuture
            let date2 = folder2.earliestCreationDate ?? Date.distantFuture
            return date1 < date2
        }
    }

    /// Sort two notes based on the given sort option
    private static func sortNotes(_ note1: NotesNote, _ note2: NotesNote, by sortOption: NoteSortOption) -> Bool {
        switch sortOption {
        case .name:
            return note1.title.localizedCaseInsensitiveCompare(note2.title) == .orderedAscending
        case .dateModified:
            return note1.modificationDate > note2.modificationDate
        case .dateCreated:
            return note1.creationDate > note2.creationDate
        }
    }
}

// MARK: - Selection State

/// Manages note selection state separately from data model
struct NotesSelectionState {
    private var selectedNoteIds: Set<String> = []
    private var selectedFolderIds: Set<String> = []

    /// Check if a note is selected
    func isNoteSelected(_ noteId: String) -> Bool {
        selectedNoteIds.contains(noteId)
    }

    /// Check if a folder is selected (all notes within it selected)
    func isFolderSelected(_ folderId: String, in hierarchy: NotesHierarchy) -> Bool {
        selectedFolderIds.contains(folderId)
    }

    /// Toggle note selection
    mutating func toggleNote(_ noteId: String) {
        if selectedNoteIds.contains(noteId) {
            selectedNoteIds.remove(noteId)
        } else {
            selectedNoteIds.insert(noteId)
        }
    }

    /// Select all notes in a folder
    mutating func selectFolder(_ folderNode: NotesHierarchy.FolderNode) {
        // Select all notes in this folder
        folderNode.notes.forEach { selectedNoteIds.insert($0.id) }

        // Recursively select notes in subfolders
        folderNode.subfolders.forEach { selectFolder($0) }

        selectedFolderIds.insert(folderNode.folder.id)
    }

    /// Deselect all notes in a folder
    mutating func deselectFolder(_ folderNode: NotesHierarchy.FolderNode) {
        // Deselect all notes in this folder
        folderNode.notes.forEach { selectedNoteIds.remove($0.id) }

        // Recursively deselect notes in subfolders
        folderNode.subfolders.forEach { deselectFolder($0) }

        selectedFolderIds.remove(folderNode.folder.id)
    }

    /// Get all selected notes
    func selectedNotes(from allNotes: [NotesNote]) -> [NotesNote] {
        allNotes.filter { selectedNoteIds.contains($0.id) }
    }

    /// Get count of selected notes
    var selectedCount: Int {
        selectedNoteIds.count
    }

    /// Clear all selections
    mutating func clearAll() {
        selectedNoteIds.removeAll()
        selectedFolderIds.removeAll()
    }
}

// MARK: - Export Format

/// Supported export formats
enum ExportFormat: String, CaseIterable {
    case html = "HTML"
    case pdf = "PDF"
    /// Apple Pencil handwriting redrawn as vector art instead of the canvas
    /// thumbnail Notes hands out. Writes a .pdf like `pdf` does; see
    /// PaperVector.swift.
    case pdfVector = "PDFVECTOR"
    case tex = "TEX"
    case markdown = "MD"
    /// Markdown with YAML front matter that Anytype's importer turns into
    /// properties. Declared right after Markdown so its tile sits beside it.
    case anytype = "ANYTYPE"
    case rtf = "RTF"
    case txt = "TXT"
    case json = "JSON"
    case jsonl = "JSONL"
    case xml = "XML"
    case csv = "CSV"
    case opml = "OPML"
    case org = "ORG"
    case rst = "RST"
    case adoc = "ADOC"
    case docx = "DOCX"
    case odt = "ODT"
    case epub = "EPUB"
    case enex = "ENEX"

    /// Exhaustive on purpose: two formats write an extension that is not
    /// their lowercased raw value, and a new one must state which it does.
    var fileExtension: String {
        switch self {
        case .pdfVector:
            // Vector PDF is a way of producing a PDF, so must not write ".pdfvector".
            return "pdf"
        case .anytype:
            // Anytype's Markdown importer reads plain .md files.
            return "md"
        case .html, .pdf, .tex, .markdown, .rtf, .txt, .json, .jsonl, .xml,
             .csv, .opml, .org, .rst, .adoc, .docx, .odt, .epub, .enex:
            return rawValue.lowercased()
        }
    }

    /// What the user sees. Most raw values already read as a name;
    /// "PDFVECTOR" and "ANYTYPE" do not.
    var displayName: String {
        switch self {
        case .pdfVector:
            return "Vector PDF"
        case .anytype:
            return "Anytype"
        case .html, .pdf, .tex, .markdown, .rtf, .txt, .json, .jsonl, .xml,
             .csv, .opml, .org, .rst, .adoc, .docx, .odt, .epub, .enex:
            return rawValue
        }
    }

    /// The token this format is advertised by on the command line and in the
    /// MCP schema. `init?(cliString:)` also accepts aliases; this is the one
    /// we print.
    ///
    /// Exists so the lists of formats in help text, error messages and the MCP
    /// JSON schema can be derived rather than hand-written. They were
    /// hand-written, and had drifted: the CLI's "Valid formats:" line omitted
    /// pdf entirely.
    var cliToken: String {
        switch self {
        case .markdown:
            return "markdown"                   // "md" is accepted as an alias
        case .pdfVector:
            // Cannot be `fileExtension`: that is "pdf", which already names
            // another format, so the token has to be spelled out.
            return "pdf-vector"
        case .anytype:
            // Its extension is "md", which already names Markdown.
            return "anytype"
        case .html, .pdf, .rtf, .txt, .tex, .json, .jsonl, .xml, .csv,
             .opml, .org, .rst, .adoc, .docx, .odt, .epub, .enex:
            return fileExtension
        }
    }

    /// Every format's advertised token, comma separated.
    static var advertisedTokens: String {
        allCases.map(\.cliToken).joined(separator: ", ")
    }

    /// One-line description shown under the format grid.
    ///
    /// Lives on the enum, exhaustively, because the view switched over the raw
    /// `String` with `default: return ""` -- a newly added format silently got
    /// a blank description and nothing failed to build.
    var blurb: String {
        switch self {
        case .html:     return "Standard web format with full styling and images."
        case .pdf:      return "Portable document format for sharing and printing."
        case .pdfVector:   return "Handwriting as sharp vector art, split across pages."
        case .markdown: return "Markdown format for documentation, wikis, and Obsidian, etc."
        case .anytype:  return "Markdown with properties, ready to import into Anytype."
        case .txt:      return "Plain text format compatible with any editor."
        case .rtf:      return "Rich text format for word processors."
        case .tex:      return "For typesetting within LaTeX software."
        case .json:     return "Structured note data for APIs and data processing."
        case .jsonl:    return "One JSON object per line for LLM and RAG pipelines."
        case .xml:      return "Structured note data in XML for interoperability."
        case .csv:      return "Flat table format for spreadsheets and databases."
        case .opml:     return "Outline format for RSS readers and outliners."
        case .org:      return "Emacs Org-mode format for notes and task management."
        case .rst:      return "reStructuredText for Sphinx and Python documentation."
        case .adoc:     return "AsciiDoc format for technical documentation."
        case .docx:     return "Microsoft Word format for Office and Google Docs."
        case .odt:      return "OpenDocument text for LibreOffice and open-source editors."
        case .epub:     return "E-book format for Kindle, Apple Books, and readers."
        case .enex:     return "Evernote export format for import into Evernote, Joplin, etc."
        }
    }

    /// SF Symbol for the format tile. Exhaustive for the same reason as
    /// `blurb`: the view's `default: return "doc"` hid new formats behind a
    /// generic icon.
    var systemImage: String {
        switch self {
        case .html:     return "globe"
        case .pdf:      return "doc.richtext"
        case .pdfVector:   return "scribble.variable"
        case .tex:      return "function"
        case .markdown: return "number"
        case .anytype:  return "square.stack.3d.up"
        case .rtf:      return "doc.text"
        case .txt:      return "text.alignleft"
        case .json:     return "curlybraces"
        case .jsonl:    return "list.dash"
        case .xml:      return "chevron.left.forwardslash.chevron.right"
        case .csv:      return "rectangle.split.3x3"
        case .opml:     return "list.bullet.indent"
        case .org:      return "leaf"
        case .rst:      return "text.book.closed"
        case .adoc:     return "doc.plaintext"
        case .docx:     return "doc.fill"
        case .odt:      return "doc.text.fill"
        case .epub:     return "book"
        case .enex:     return "square.and.arrow.up.on.square"
        }
    }

    /// Whether this format has an options sheet in the app. The list was
    /// written out twice, three lines apart, in the view.
    var hasOptionsSheet: Bool {
        switch self {
        case .html, .pdf, .pdfVector, .tex, .rtf, .docx:
            return true
        case .markdown, .anytype, .txt, .json, .jsonl, .xml, .csv,
             .opml, .org, .rst, .adoc, .odt, .epub, .enex:
            return false
        }
    }

    /// Whether every note can be joined into one file.
    ///
    /// Single source of truth for the GUI selector and the CLI flag, which
    /// previously disagreed: the GUI allowed only MD and TXT while the CLI
    /// accepted any format and would happily write a DOCX into a text file.
    /// Derived from `concatenationUnavailableReason`, so every format that
    /// cannot be joined has a reason to show for it.
    var supportsConcatenation: Bool { concatenationUnavailableReason == nil }

    /// Why Single File is not available for this format, or nil when it is.
    /// Worded to follow "... is not available for <format>: ".
    ///
    /// Exhaustive on purpose: producing text is not enough to be joinable.
    /// Anytype output is text, but its importer creates one object per file,
    /// so a joined file would import as a single object holding every note.
    var concatenationUnavailableReason: String? {
        switch self {
        case .pdf, .pdfVector, .docx, .odt, .epub:
            // Containers with their own internal structure.
            return "it is a packaged format with its own internal structure, so there is nothing to join."
        case .anytype:
            return "Anytype imports one object per file, so each note has to stay in its own file."
        case .html, .tex, .markdown, .rtf, .txt, .json, .jsonl, .xml, .csv,
             .opml, .org, .rst, .adoc, .enex:
            return nil
        }
    }

    /// Whether this format produces binary (Data) output instead of text (String)
    /// Exhaustive on purpose. Under a `default:` a newly added packaged format
    /// would silently be treated as text and written with `String.write(to:)`.
    var isBinaryFormat: Bool {
        switch self {
        case .pdf, .pdfVector, .docx, .odt, .epub:
            return true
        case .html, .txt, .markdown, .anytype, .rtf, .tex, .json, .jsonl, .xml, .csv,
             .opml, .org, .rst, .adoc, .enex:
            return false
        }
    }
}

// MARK: - Loading State

/// Represents the current loading state for async operations
enum LoadingState: Equatable {
    case idle
    case loading(message: String)
    case loaded
    case error(String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .error(let message) = self { return message }
        return nil
    }
}
