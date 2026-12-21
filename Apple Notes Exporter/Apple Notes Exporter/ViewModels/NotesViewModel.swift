//
//  NotesViewModel.swift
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
import OSLog

// MARK: - Notes ViewModel

/// UserDefaults key for `NotesViewModel.includeRecentlyDeleted`.
let includeRecentlyDeletedDefaultsKey = "includeRecentlyDeleted"

/// The note selection as it is remembered between launches.
///
/// Fully checked accounts and folders are stored as such rather than as their
/// notes, so a note added to one since comes back checked, the same rule an
/// export uses for notes created after the library loaded. `noteIds` holds the
/// checked notes outside those. Ids that no longer exist simply match nothing.
struct SavedNoteSelection: Codable, Equatable {
    var accountIds: Set<String> = []
    var folderIds: Set<String> = []
    var noteIds: Set<String> = []

    static let defaultsKey = "savedNoteSelection"

    static func load(from defaults: UserDefaults = .standard) -> SavedNoteSelection? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(SavedNoteSelection.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

@MainActor
class NotesViewModel: ObservableObject {
    // MARK: - Published Properties

    @Published var hierarchy: NotesHierarchy = NotesHierarchy(accounts: [])
    @Published var selectionState = NotesSelectionState()
    @Published var loadingState: LoadingState = .idle

    // Sorting and display preferences
    @Published var sortOption: NoteSortOption = .dateModified
    @Published var foldersOnTop: Bool = true

    /// Show Recently Deleted notes too (notes marked for deletion, and notes
    /// in the Recently Deleted folder or another folder Notes does not show).
    /// They appear under a "Recently Deleted" folder in each account and
    /// export there. Off by default, like --include-deleted in the CLI.
    /// The library is always read with them, so changing this only rebuilds
    /// the tree; use setIncludeRecentlyDeleted(_:) to change it.
    @Published var includeRecentlyDeleted: Bool =
        UserDefaults.standard.bool(forKey: includeRecentlyDeletedDefaultsKey) {
        didSet {
            UserDefaults.standard.set(includeRecentlyDeleted, forKey: includeRecentlyDeletedDefaultsKey)
        }
    }

    // Computed properties for UI
    var selectedCount: Int {
        selectionState.selectedCount
    }

    var accountsCount: Int {
        hierarchy.accounts.count
    }

    var allNotes: [NotesNote] {
        hierarchy.accounts.flatMap { account in
            account.folders.flatMap { folder in
                collectNotes(from: folder)
            }
        }
    }

    var selectedNotes: [NotesNote] {
        selectionState.selectedNotes(from: allNotes)
    }

    // MARK: - Dependencies

    private let repository: NotesRepository
    private let defaults: UserDefaults

    // Store raw data for rebuilding hierarchy. rawNotes includes Recently
    // Deleted notes whether or not they are shown.
    private var rawAccounts: [NotesAccount] = []
    private var rawFolders: [NotesFolder] = []
    private var rawNotes: [NotesNote] = []

    /// The notes the tree shows: all of them, or all but Recently Deleted.
    private var visibleRawNotes: [NotesNote] {
        includeRecentlyDeleted ? rawNotes : rawNotes.filter { !$0.isDeleted }
    }

    /// The accounts and folders as last loaded, for laying out an export.
    var loadedAccounts: [NotesAccount] { rawAccounts }
    var loadedFolders: [NotesFolder] { rawFolders }

    // MARK: - Initialization

    init(repository: NotesRepository = DatabaseNotesRepository(), defaults: UserDefaults = .standard) {
        self.repository = repository
        self.defaults = defaults
    }

    // MARK: - Data Loading

    /// Load all notes from the database
    func loadNotes() async {
        loadingState = .loading(message: "Loading notes from database...")

        // Always read Recently Deleted notes; whether they are shown is a
        // filter on the tree, so the toggle does not need another read.
        let includeDeleted = true
        do {
            // Fetch raw data from repository
            async let accountsTask = repository.fetchAccounts()
            async let foldersTask = repository.fetchFolders()
            async let notesTask = repository.fetchNotes(includeDeleted: includeDeleted)

            var (accounts, folders, notes) = try await (accountsTask, foldersTask, notesTask)

            // The live Notes DB can be empty on the first read (TCC / WAL).
            // Retry a couple of times before giving up on an empty library.
            if accounts.isEmpty || (notes.isEmpty && folders.isEmpty) {
                for attempt in 1...3 {
                    repository.invalidateCache()
                    try await Task.sleep(nanoseconds: 400_000_000)
                    Logger.noteQuery.info("Retrying NoteStore read (attempt \(attempt + 1))")
                    async let a = repository.fetchAccounts()
                    async let f = repository.fetchFolders()
                    async let n = repository.fetchNotes(includeDeleted: includeDeleted)
                    (accounts, folders, notes) = try await (a, f, n)
                    if !accounts.isEmpty && !(notes.isEmpty && folders.isEmpty) { break }
                }
            }

            // Store raw data for rebuilding
            rawAccounts = accounts
            rawFolders = folders
            rawNotes = notes

            // Build hierarchy with current sort options
            hierarchy = NotesHierarchy.build(
                accounts: accounts,
                folders: folders,
                notes: visibleRawNotes,
                sortBy: sortOption,
                foldersOnTop: foldersOnTop
            )

            loadingState = .loaded

            // Bring back the selection from the last session, or select
            // everything when there is none (the first launch).
            if let saved = SavedNoteSelection.load(from: defaults) {
                restoreSelection(saved)
            } else {
                selectAll()
            }

            Logger.noteQuery.info("Raw fetch: \(accounts.count) accounts, \(folders.count) folders, \(notes.count) notes")
            Logger.noteQuery.info("Loaded \(self.allNotes.count) notes from \(self.accountsCount) accounts (tree)")
            Logger.noteQuery.info("Selected \(self.selectedCount) notes")

        } catch let error as RepositoryError {
            loadingState = .error(error.localizedDescription)
            Logger.noteQuery.error("Repository error: \(error.localizedDescription)")

        } catch {
            loadingState = .error("Failed to load notes: \(error.localizedDescription)")
            Logger.noteQuery.error("Unexpected error: \(error.localizedDescription)")
        }
    }

    /// Rebuild hierarchy with current sort settings (uses cached data, does not reload from database)
    func rebuildHierarchy() async {
        // Build hierarchy using stored raw data with current sort options
        hierarchy = NotesHierarchy.build(
            accounts: rawAccounts,
            folders: rawFolders,
            notes: visibleRawNotes,
            sortBy: sortOption,
            foldersOnTop: foldersOnTop
        )

        Logger.noteQuery.debug("Rebuilt hierarchy with sort: \(self.sortOption.rawValue), foldersOnTop: \(self.foldersOnTop)")
    }

    /// Show or hide Recently Deleted notes without reading the library again.
    /// The tree is rebuilt in place, so it stays on screen and open folders
    /// stay open. The selection carries over by the remembered-selection
    /// rules: a fully checked account or folder takes in the notes that
    /// appear, and notes that are hidden drop out.
    func setIncludeRecentlyDeleted(_ include: Bool) async {
        guard include != includeRecentlyDeleted else { return }
        let selection = savedSelection
        includeRecentlyDeleted = include
        await rebuildHierarchy()
        restoreSelection(selection)
    }

    /// Reload notes from database (useful after permissions granted)
    func reload() async {
        // The reload restores the remembered selection, so remember the
        // current one first or a check made since the last save is lost.
        saveSelection()
        selectionState.clearAll()
        // The repository keeps one NoteStore snapshot for its lifetime. Without
        // dropping it, a reload re-reads that same old copy and never shows
        // anything changed in Apple Notes since the app launched.
        repository.invalidateCache()
        await loadNotes()
    }

    /// The parts of the current selection that were made wholesale (the whole
    /// library, an account, or a folder), for an export to pick up notes
    /// created after the library loaded. A folder counts only while every note
    /// and subfolder under it is still selected, so deselecting one note turns
    /// the folder back into a hand-picked set.
    var newNoteSelectionScope: NewNoteSelectionScope {
        var folderIds: Set<String> = []
        var accountIds: Set<String> = []

        func fullySelected(_ node: NotesHierarchy.FolderNode) -> Bool {
            // Evaluate every child so nested fully selected folders are
            // recorded even when a sibling is not.
            let childResults = node.subfolders.map { fullySelected($0) }
            let notesSelected = node.notes.allSatisfy { selectionState.isNoteSelected($0.id) }
            let isEmpty = node.notes.isEmpty && node.subfolders.isEmpty
            let selected = isEmpty
                ? selectionState.isFolderSelected(node.folder.id, in: hierarchy)
                : (notesSelected && !childResults.contains(false))
            // Record every folder merged into this node, not just the one it
            // displays, so a new note in any same-named duplicate is covered.
            if selected { folderIds.formUnion(node.allFolderIds) }
            return selected
        }

        for account in hierarchy.accounts {
            let results = account.folders.map { fullySelected($0) }
            if !results.isEmpty && !results.contains(false) {
                accountIds.insert(account.account.id)
            }
        }

        var known = Set(rawNotes.map(\.id))
        known.formUnion(allNotes.map(\.id))
        let knownAccountIds = Set(hierarchy.accounts.map(\.account.id))
            .subtracting([NotesHierarchy.unknownAccountNodeId])
        return NewNoteSelectionScope(knownNoteIds: known, folderIds: folderIds, accountIds: accountIds,
                                     knownAccountIds: knownAccountIds)
    }

    // MARK: - Selection Management

    /// Toggle a single note's selection
    func toggleNote(_ noteId: String) {
        selectionState.toggleNote(noteId)
    }

    /// Select all notes in a folder
    func selectFolder(_ folderNode: NotesHierarchy.FolderNode) {
        selectionState.selectFolder(folderNode)
    }

    /// Deselect all notes in a folder
    func deselectFolder(_ folderNode: NotesHierarchy.FolderNode) {
        selectionState.deselectFolder(folderNode)
    }

    /// Toggle folder selection
    func toggleFolder(_ folderNode: NotesHierarchy.FolderNode) {
        if selectionState.isFolderSelected(folderNode.folder.id, in: hierarchy) {
            deselectFolder(folderNode)
        } else {
            selectFolder(folderNode)
        }
    }

    // MARK: - Remembered Selection

    /// The current selection in its remembered form.
    var savedSelection: SavedNoteSelection {
        let scope = newNoteSelectionScope
        var noteIds: Set<String> = []

        func collect(_ node: NotesHierarchy.FolderNode) {
            // A fully checked folder is stored as the folder.
            guard scope.folderIds.isDisjoint(with: node.allFolderIds) else { return }
            for note in node.notes where selectionState.isNoteSelected(note.id) {
                noteIds.insert(note.id)
            }
            node.subfolders.forEach(collect)
        }
        for account in hierarchy.accounts where !scope.accountIds.contains(account.account.id) {
            account.folders.forEach(collect)
        }
        return SavedNoteSelection(accountIds: scope.accountIds, folderIds: scope.folderIds, noteIds: noteIds)
    }

    /// Remember the current selection for the next launch.
    func saveSelection() {
        guard case .loaded = loadingState else { return }
        savedSelection.save(to: defaults)
    }

    /// Apply a remembered selection to the library as loaded now.
    func restoreSelection(_ saved: SavedNoteSelection) {
        selectionState.clearAll()

        func apply(_ node: NotesHierarchy.FolderNode, covered: Bool) {
            if covered || !saved.folderIds.isDisjoint(with: node.allFolderIds) {
                selectionState.selectFolder(node)
                return
            }
            for note in node.notes where saved.noteIds.contains(note.id) {
                selectionState.selectNote(note.id)
            }
            node.subfolders.forEach { apply($0, covered: false) }
        }
        for account in hierarchy.accounts {
            let wholeAccount = saved.accountIds.contains(account.account.id)
            account.folders.forEach { apply($0, covered: wholeAccount) }
        }
    }

    /// Clear all selections
    func clearSelections() {
        selectionState.clearAll()
    }

    /// Select all notes
    func selectAll() {
        for account in hierarchy.accounts {
            for folder in account.folders {
                selectFolder(folder)
            }
        }
    }

    // MARK: - Helper Methods

    /// Recursively collect all notes from a folder and its subfolders
    private func collectNotes(from folder: NotesHierarchy.FolderNode) -> [NotesNote] {
        var notes = folder.notes
        for subfolder in folder.subfolders {
            notes.append(contentsOf: collectNotes(from: subfolder))
        }
        return notes
    }

    /// Check if a note is selected
    func isNoteSelected(_ noteId: String) -> Bool {
        selectionState.isNoteSelected(noteId)
    }

    /// Check if a folder is selected
    func isFolderSelected(_ folderId: String) -> Bool {
        selectionState.isFolderSelected(folderId, in: hierarchy)
    }

    /// Get accounts with unique identifiers
    func getAccountsWithUniqueIds() -> [(id: String, name: String)] {
        hierarchy.accounts.map { account in
            (id: account.account.id, name: account.account.name)
        }
    }
}

// MARK: - Mock for Previews

extension NotesViewModel {
    /// Create a mock view model for SwiftUI previews
    static func preview() -> NotesViewModel {
        let mockRepo = MockNotesRepository.preview()
        let viewModel = NotesViewModel(repository: mockRepo)

        // Simulate loaded state
        Task {
            await viewModel.loadNotes()
        }

        return viewModel
    }
}
