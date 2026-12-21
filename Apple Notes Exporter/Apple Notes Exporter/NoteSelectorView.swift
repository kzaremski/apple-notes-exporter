//
//  NoteSelectorView.swift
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

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Finder Look

/// Finder's own full-color icons, for the note selector and the export
/// status tree.
enum FinderIcon {
    static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)
    /// The blank document Finder shows for a file of no particular kind.
    static let document: NSImage = NSWorkspace.shared.icon(for: .data)

    private static let network: NSImage =
        NSImage(named: NSImage.networkName) ?? NSWorkspace.shared.icon(for: .folder)

    /// The computer for On My Mac, the iCloud Drive icon for iCloud, and
    /// the network globe for everything else, including an unknown type.
    static func account(_ type: NotesAccount.AccountType?) -> NSImage {
        switch type {
        case .local:
            return NSImage(named: NSImage.computerName) ?? network
        case .iCloud:
            return iCloud
        case .exchange, .imap, .google, nil:
            return network
        }
    }

    private static let iCloud: NSImage = {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard FileManager.default.fileExists(atPath: drive.path) else { return network }
        return NSWorkspace.shared.icon(forFile: drive.path)
    }()
}

/// A Finder icon at Finder's list-view size.
struct FinderIconImage: View {
    let image: NSImage

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: 16, height: 16)
    }
}

extension View {
    /// Finder list-view look: alternating row stripes and Finder's row
    /// height. The stripes need macOS 12; macOS 11 keeps the plain list in
    /// a border.
    @ViewBuilder
    func finderListStyle() -> some View {
        if #available(macOS 12.0, *) {
            self
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .environment(\.defaultMinListRowHeight, 20)
        } else {
            self
                .environment(\.defaultMinListRowHeight, 20)
                .border(SwiftUI.Color(NSColor.separatorColor), width: 1)
        }
    }
}

// MARK: - Native Checkbox

/// Width of the trailing column in the note selector and export tree rows:
/// the native checkbox's own 16 pt (measured), with no padding around it, so
/// a name can run right up to the checkbox or status icon.
let trailingColumnWidth: CGFloat = 16


/// AppKit's own checkbox, including the dash for a partly selected account or
/// folder. SwiftUI's checkbox Toggle cannot show that mixed state before
/// macOS 13, which is why these rows used to draw square SF Symbols instead.
///
/// The selection model owns the state. A click only reports it; the button is
/// put straight back to the model's state, so AppKit's own off/on/mixed cycle
/// never shows a state the model did not set.
struct NativeCheckbox: NSViewRepresentable {
    let state: NSControl.StateValue
    var accessibilityLabel: String = ""
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator,
                              action: #selector(Coordinator.clicked(_:)))
        button.allowsMixedState = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.state = state
        context.coordinator.action = action
        button.state = state
        button.setAccessibilityLabel(accessibilityLabel)
    }

    final class Coordinator: NSObject {
        var state: NSControl.StateValue = .off
        var action: () -> Void = {}

        @objc func clicked(_ sender: NSButton) {
            sender.state = state
            action()
        }
    }
}

/// Checkbox state for a set of notes: on when all are selected, off when none
/// are, mixed otherwise. An empty set is off.
private func checkboxState(_ notes: [NotesNote], isSelected: (String) -> Bool) -> NSControl.StateValue {
    guard !notes.isEmpty else { return .off }
    let selected = notes.filter { isSelected($0.id) }.count
    if selected == notes.count { return .on }
    return selected == 0 ? .off : .mixed
}

// MARK: - Loading Indicator

struct LoaderLine: View {
    let label: String

    var body: some View {
        HStack {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle())
                .padding(.trailing, -15)
                .scaleEffect(0.5)
            Text(label)
        }
    }
}

// MARK: - Account Row

struct AccountRow: View {
    @EnvironmentObject var viewModel: NotesViewModel
    let accountNode: NotesHierarchy.AccountNode
    @Binding var isExpanded: Bool

    private func collectAllNotes(from folders: [NotesHierarchy.FolderNode]) -> [NotesNote] {
        var notes: [NotesNote] = []
        for folder in folders {
            notes.append(contentsOf: folder.notes)
            notes.append(contentsOf: collectAllNotes(from: folder.subfolders))
        }
        return notes
    }

    private func toggleAccount() {
        let allNotes = collectAllNotes(from: accountNode.folders)
        let allSelected = allNotes.allSatisfy { viewModel.isNoteSelected($0.id) }

        for folder in accountNode.folders {
            if allSelected {
                viewModel.deselectFolder(folder)
            } else {
                viewModel.selectFolder(folder)
            }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            FinderIconImage(image: FinderIcon.account(accountNode.account.accountType))
            Text(accountNode.account.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            // Only show checkbox if account has notes
            let allNotes = collectAllNotes(from: accountNode.folders)
            if !allNotes.isEmpty {
                NativeCheckbox(
                    state: checkboxState(allNotes, isSelected: viewModel.isNoteSelected),
                    accessibilityLabel: "Select \(accountNode.account.name)",
                    action: toggleAccount
                )
                .frame(width: trailingColumnWidth)
            } else {
                // Keep spacing consistent with other rows
                Spacer()
                    .frame(width: trailingColumnWidth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            let allNotes = collectAllNotes(from: accountNode.folders)
            if !allNotes.isEmpty {
                let allSelected = allNotes.allSatisfy { viewModel.isNoteSelected($0.id) }
                Button(allSelected ? "Deselect" : "Select") {
                    toggleAccount()
                }
            }
        }
        .onTapGesture(count: 2) {
            // Double-click to expand/collapse
            isExpanded.toggle()
        }
    }
}

// MARK: - Folder Row

struct FolderRow: View {
    @EnvironmentObject var viewModel: NotesViewModel
    let folderNode: NotesHierarchy.FolderNode
    @Binding var isExpanded: Bool

    private func collectAllNotes(from folder: NotesHierarchy.FolderNode) -> [NotesNote] {
        var notes = folder.notes
        for subfolder in folder.subfolders {
            notes.append(contentsOf: collectAllNotes(from: subfolder))
        }
        return notes
    }

    private func toggleFolder() {
        let allNotes = collectAllNotes(from: folderNode)
        let allSelected = allNotes.allSatisfy { viewModel.isNoteSelected($0.id) }

        if allSelected {
            viewModel.deselectFolder(folderNode)
        } else {
            viewModel.selectFolder(folderNode)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            FinderIconImage(image: FinderIcon.folder)
            Text(folderNode.folder.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            // Only show checkbox if folder has notes
            let allNotes = collectAllNotes(from: folderNode)
            if !allNotes.isEmpty {
                NativeCheckbox(
                    state: checkboxState(allNotes, isSelected: viewModel.isNoteSelected),
                    accessibilityLabel: "Select \(folderNode.folder.name)",
                    action: toggleFolder
                )
                .frame(width: trailingColumnWidth)
            } else {
                // Show "empty" message where checkbox would be
                Text("This folder is empty.")
                    .italic()
                    .foregroundColor(.secondary)
                    .font(.caption)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            let allNotes = collectAllNotes(from: folderNode)
            if !allNotes.isEmpty {
                let allSelected = allNotes.allSatisfy { viewModel.isNoteSelected($0.id) }
                Button(allSelected ? "Deselect" : "Select") {
                    toggleFolder()
                }
            }
        }
        .onTapGesture(count: 2) {
            // Double-click to expand/collapse
            isExpanded.toggle()
        }
    }
}

// MARK: - Note Row

struct NoteRow: View {
    @EnvironmentObject var viewModel: NotesViewModel
    let note: NotesNote

    var body: some View {
        HStack(spacing: 6) {
            FinderIconImage(image: FinderIcon.document)
            Text(note.title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            NativeCheckbox(
                state: viewModel.isNoteSelected(note.id) ? .on : .off,
                accessibilityLabel: "Select \(note.title)",
                action: { viewModel.toggleNote(note.id) }
            )
            .frame(width: trailingColumnWidth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            let isSelected = viewModel.isNoteSelected(note.id)
            Button(isSelected ? "Deselect" : "Select") {
                viewModel.toggleNote(note.id)
            }
        }
    }
}

// MARK: - Account Disclosure Group

struct AccountDisclosureGroup: View {
    @EnvironmentObject var viewModel: NotesViewModel
    let accountNode: NotesHierarchy.AccountNode
    @State private var isExpanded: Bool = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(accountNode.folders) { folderNode in
                FolderDisclosureGroup(folderNode: folderNode)
            }
        } label: {
            AccountRow(accountNode: accountNode, isExpanded: $isExpanded)
        }
    }
}

// MARK: - Note Selector View

struct NoteSelectorView: View {
    @ObservedObject var sharedState: AppleNotesExporterState
    @EnvironmentObject var viewModel: NotesViewModel
    @Binding var showNoteSelectorView: Bool

    private var showsList: Bool {
        !viewModel.loadingState.isLoading && viewModel.accountsCount > 0
    }

    var body: some View {
        VStack {
            Text("Select the accounts, folders, and notes that you would like to include in the export.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            VStack {
                if viewModel.loadingState.isLoading {
                    if case .loading(let message) = viewModel.loadingState {
                        LoaderLine(label: message)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                } else if viewModel.accountsCount == 0 {
                    Text("No notes or note accounts were found!")
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SwiftUI.List {
                        ForEach(viewModel.hierarchy.accounts) { accountNode in
                            AccountDisclosureGroup(accountNode: accountNode)
                        }
                    }
                    .finderListStyle()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            // The list draws its own border; the loading and empty states
            // need one to show the same frame.
            .border(showsList ? SwiftUI.Color.clear : SwiftUI.Color(NSColor.separatorColor), width: 1)
            .padding([.top, .bottom], 5)

            HStack {
                Image(systemName: "info.circle")
                Text("Notes that are locked with a password cannot be exported.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                // Recently Deleted notes are hidden from the tree (and the
                // export) unless asked for, matching --include-deleted in the
                // CLI. The tree is rebuilt in place rather than reloaded, so
                // it stays open where it was.
                Toggle("Include Recently Deleted", isOn: Binding(
                    get: { viewModel.includeRecentlyDeleted },
                    set: { newValue in
                        Task {
                            await viewModel.setIncludeRecentlyDeleted(newValue)
                            sharedState.update()
                        }
                    }
                ))
                .disabled(sharedState.exporting || viewModel.loadingState.isLoading)
                .help("Show notes from Recently Deleted under a Recently Deleted folder in each account, and export them there.")

                Spacer()

                Button {
                    sharedState.update() // Update counts before closing
                    showNoteSelectorView = false
                } label: {
                    Image(systemName: "checkmark")
                    Text("Done")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            // Update counts when the selector opens
            sharedState.update()
        }
        .onDisappear {
            // The selector is the only place the selection changes.
            viewModel.saveSelection()
        }
    }
}

// MARK: - Folder Disclosure Group

struct FolderDisclosureGroup: View {
    @EnvironmentObject var viewModel: NotesViewModel
    let folderNode: NotesHierarchy.FolderNode
    @State private var isExpanded: Bool = false

    // Helper to check if folder is completely empty (no notes in this folder or any subfolders)
    private var isFolderCompletelyEmpty: Bool {
        let allNotes = collectAllNotes(from: folderNode)
        return allNotes.isEmpty
    }

    private func collectAllNotes(from folder: NotesHierarchy.FolderNode) -> [NotesNote] {
        var notes = folder.notes
        for subfolder in folder.subfolders {
            notes.append(contentsOf: collectAllNotes(from: subfolder))
        }
        return notes
    }

    var body: some View {
        if isFolderCompletelyEmpty {
            // Empty folder - don't make it expandable, just show the row
            // Use constant binding since empty folders can't be expanded
            FolderRow(folderNode: folderNode, isExpanded: .constant(false))
        } else if folderNode.subfolders.isEmpty {
            // Folder with no subfolders - just show the folder and its notes
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(folderNode.notes) { note in
                    NoteRow(note: note)
                }
            } label: {
                FolderRow(folderNode: folderNode, isExpanded: $isExpanded)
            }
        } else {
            // Folder with subfolders - show recursive structure
            DisclosureGroup(isExpanded: $isExpanded) {
                if viewModel.foldersOnTop {
                    // Show subfolders first (folders before notes)
                    ForEach(folderNode.subfolders) { subfolderNode in
                        FolderDisclosureGroup(folderNode: subfolderNode)
                    }

                    // Show notes in this folder after subfolders
                    ForEach(folderNode.notes) { note in
                        NoteRow(note: note)
                    }
                } else {
                    // Mix folders and notes together (already sorted)
                    ForEach(folderNode.subfolders) { subfolderNode in
                        FolderDisclosureGroup(folderNode: subfolderNode)
                    }

                    ForEach(folderNode.notes) { note in
                        NoteRow(note: note)
                    }
                }
            } label: {
                FolderRow(folderNode: folderNode, isExpanded: $isExpanded)
            }
        }
    }
}
