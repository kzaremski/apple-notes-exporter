//
//  ExportStatusTreeView.swift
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

import SwiftUI
import AppKit

/// The export sheet's tree: every note of the current export under its account
/// and folder, each with its status. Rows follow the note selector's layout:
/// icon, name, then the status where the selector has its checkbox.
///
/// Observes only the status tree, which publishes at most a few times a
/// second, never the view model, which publishes on every log line.
/// Containers start collapsed.
///
/// With `onlyProblems` (Show Only Problems in the context menu) the tree
/// shows only notes that failed, were cancelled or have warnings, under the
/// containers that hold them, which open on their own.
///
/// With `followsCurrentNote` the tree opens the folders down to the note being
/// exported and keeps it scrolled into view. Scrolling away from that row lets
/// go; scrolling back until it is on screen picks the follow up again. While
/// only problems are shown the tree does not follow; turning the filter off
/// picks the follow up again.
///
/// Right-clicking a row offers Show in Finder, and Retry for notes that failed
/// or were cancelled once the run is over. `onRetry` receives the note ids to
/// export again; without it, Retry is disabled.
@MainActor
struct ExportStatusTreeView: View {
    @EnvironmentObject var tree: ExportStatusTree
    @Binding var onlyProblems: Bool
    var followsCurrentNote = false
    var onRetry: (@MainActor ([String]) -> Void)?

    @State private var expanded: Set<String> = []
    /// Containers the user closed while Show Only Problems had opened them.
    @State private var collapsed: Set<String> = []
    /// Whether the tree is keeping the current note in view. Cleared when the
    /// current note's row scrolls out of view, set again when it scrolls back.
    @State private var following = true

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if visibleRoots.isEmpty {
                    emptyState
                } else {
                    SwiftUI.List {
                        ForEach(visibleRoots, id: \.self) { id in
                            ExportStatusNodeView(
                                id: id,
                                onlyProblems: $onlyProblems,
                                isExpanded: isExpanded,
                                setExpanded: setExpanded,
                                onNoteVisibility: noteVisibilityChanged,
                                onRetry: onRetry
                            )
                        }
                    }
                    .finderListStyle()
                    // Right-clicking empty space below the rows. Rows have
                    // their own menus, which include the same toggle.
                    .contextMenu { ShowOnlyProblemsToggle(isOn: $onlyProblems) }
                }
            }
            .onChange(of: tree.currentNoteId) { id in
                follow(id, with: proxy)
            }
            .onChange(of: onlyProblems) { on in
                if on {
                    // Open every container that holds a problem, including
                    // ones the user closed before.
                    collapsed = []
                } else {
                    following = true
                    follow(tree.currentNoteId, with: proxy)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Text(emptyMessage)
                .foregroundColor(.secondary)
            if showsNoProblems {
                Button("Show All Notes") { onlyProblems = false }
                    .buttonStyle(LinkButtonStyle())
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            if !tree.rootIds.isEmpty { ShowOnlyProblemsToggle(isOn: $onlyProblems) }
        }
        .border(SwiftUI.Color(NSColor.separatorColor), width: 1)
    }

    /// Open the path to the current note and, while following, scroll to it.
    /// The path opens even when not following, so the row is there to be
    /// found when the user scrolls back down. Nothing happens while only
    /// problems are shown: the user is looking at those, not at the run.
    private func follow(_ id: String?, with proxy: ScrollViewProxy) {
        // A finished run keeps its last note as current; jumping to it when
        // the filter is turned off would pull the user away from what they
        // were looking at. A retry sets the run running again.
        guard followsCurrentNote, !onlyProblems, tree.runStatus == .running, let id else { return }
        for ancestor in tree.ancestorIds(of: id) {
            expanded.insert(ancestor)
            collapsed.remove(ancestor)
        }
        guard following else { return }
        // Next turn of the run loop, once the opened folders have rows.
        DispatchQueue.main.async {
            proxy.scrollTo(id)
        }
    }

    /// Only the current note's row matters: it leaving view means the user
    /// scrolled away, and it coming back means they scrolled to it. Rows
    /// that come and go because of the filter say nothing about scrolling.
    private func noteVisibilityChanged(_ id: String, _ visible: Bool) {
        guard followsCurrentNote, !onlyProblems, id == tree.currentNoteId else { return }
        following = visible
    }

    private var visibleRoots: [String] {
        tree.visibleChildIds(of: nil, onlyProblems: onlyProblems)
    }

    /// The filter is on, there are notes, and none of them is a problem.
    private var showsNoProblems: Bool {
        onlyProblems && !tree.rootIds.isEmpty
    }

    private var emptyMessage: String {
        if showsNoProblems { return "No problems in this export" }
        // Idle here means the sheet is up but the export has not listed its notes yet.
        if case .idle = tree.runStatus { return "Preparing export..." }
        return "No notes to show"
    }

    /// Expand All and Collapse All on a container's menu.
    private func setExpanded(_ ids: [String], _ open: Bool) {
        for id in ids {
            if open {
                expanded.insert(id)
                collapsed.remove(id)
            } else {
                expanded.remove(id)
                collapsed.insert(id)
            }
        }
    }

    private func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: {
                if expanded.contains(id) { return true }
                return onlyProblems && !collapsed.contains(id) && tree.hasProblems(id)
            },
            set: { open in
                if open {
                    expanded.insert(id)
                    collapsed.remove(id)
                } else {
                    expanded.remove(id)
                    collapsed.insert(id)
                }
            }
        )
    }
}

/// The checkable Show Only Problems item, on every menu of the tree.
private struct ShowOnlyProblemsToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("Show Only Problems", isOn: $isOn)
            .help("Show only notes that failed, were cancelled or have warnings")
    }
}

// MARK: - Rows

/// One account, folder or note. A container builds its children only while
/// it is expanded.
@MainActor
private struct ExportStatusNodeView: View {
    @EnvironmentObject var tree: ExportStatusTree
    let id: String
    @Binding var onlyProblems: Bool
    let isExpanded: @MainActor (String) -> Binding<Bool>
    let setExpanded: @MainActor ([String], Bool) -> Void
    let onNoteVisibility: @MainActor (String, Bool) -> Void
    let onRetry: (@MainActor ([String]) -> Void)?

    var body: some View {
        if let node = tree.node(id) {
            switch node.kind {
            case .note:
                ExportNoteRow(node: node)
                    .contextMenu { noteMenu(node) }
                    .id(id)
                    .onAppear { onNoteVisibility(id, true) }
                    .onDisappear { onNoteVisibility(id, false) }
            case .account, .folder:
                DisclosureGroup(isExpanded: isExpanded(id)) {
                    ForEach(visibleChildren(of: node), id: \.self) { childId in
                        ExportStatusNodeView(
                            id: childId,
                            onlyProblems: $onlyProblems,
                            isExpanded: isExpanded,
                            setExpanded: setExpanded,
                            onNoteVisibility: onNoteVisibility,
                            onRetry: onRetry
                        )
                    }
                } label: {
                    ExportContainerRow(node: node, counts: tree.counts(for: id), isExpanded: isExpanded(id))
                        .contextMenu { containerMenu(node) }
                }
            }
        }
    }

    // MARK: Context Menus

    @ViewBuilder
    private func noteMenu(_ node: ExportStatusTree.Node) -> some View {
        showInFinderButton(node.id)
        // A note of an archive or Single File run has no file of its own.
        let file = tree.producesSingleArtifact ? nil : tree.revealURL(for: node.id)
        Button("Open") {
            if let file { NSWorkspace.shared.open(file) }
        }
        .disabled(file == nil)
        Divider()
        retryButton("Retry", for: node.id)
        Divider()
        Button("Copy Details") {
            let status = tree.status(of: node.id) ?? .pending
            let text = ExportNoteDetails.text(title: node.name, status: status, messages: tree.messages(for: node.id))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        Divider()
        ShowOnlyProblemsToggle(isOn: $onlyProblems)
    }

    @ViewBuilder
    private func containerMenu(_ node: ExportStatusTree.Node) -> some View {
        showInFinderButton(node.id)
        Divider()
        retryButton(
            node.kind == .account ? "Retry Failed Notes in This Account" : "Retry Failed Notes in This Folder",
            for: node.id
        )
        Divider()
        Button("Expand All") { setExpanded(tree.containerIds(under: node.id), true) }
        Button("Collapse All") { setExpanded(tree.containerIds(under: node.id), false) }
        Divider()
        ShowOnlyProblemsToggle(isOn: $onlyProblems)
    }

    private func showInFinderButton(_ id: String) -> some View {
        let url = tree.finderURL(for: id)
        return Button("Show in Finder") {
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        .disabled(url == nil)
    }

    private func retryButton(_ title: String, for id: String) -> some View {
        let blocker = onRetry == nil ? "Retry is not available here" : tree.retryBlocker(for: id)
        return Button(title) {
            let ids = tree.retryableNoteIds(under: id)
            guard !ids.isEmpty else { return }
            onRetry?(ids)
        }
        .disabled(blocker != nil)
        .help(blocker ?? "Export again with the same settings, into the same place")
    }

    private func visibleChildren(of node: ExportStatusTree.Node) -> [String] {
        tree.visibleChildIds(of: node.id, onlyProblems: onlyProblems)
    }
}

private struct ExportContainerRow: View {
    let node: ExportStatusTree.Node
    let counts: ExportStatusCounts
    @Binding var isExpanded: Bool

    var body: some View {
        HStack(spacing: 6) {
            // The tree knows accounts by name only, so every account gets
            // the network icon here.
            FinderIconImage(image: node.kind == .account ? FinderIcon.account(nil) : FinderIcon.folder)
            Text(node.name.isEmpty ? "Untitled" : node.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if counts[.failed] > 0 {
                ExportCountBadge(count: counts[.failed], color: .red, help: "Failed")
            }
            if counts[.warning] > 0 {
                ExportCountBadge(count: counts[.warning], color: .orange, help: "Exported with warnings")
            }
            Text("\(counts.finished)/\(counts.total)")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .fixedSize()
            // The same column as the notes' status, so a problem can be
            // followed down the tree by eye.
            Group {
                if let status = counts.summaryStatus {
                    ExportStatusGlyph(status: status)
                        .help(status.containerLabel)
                }
            }
            .frame(width: trailingColumnWidth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            // Double-click to expand/collapse, as in the note selector
            isExpanded.toggle()
        }
    }
}

@MainActor
private struct ExportNoteRow: View {
    @EnvironmentObject var tree: ExportStatusTree
    let node: ExportStatusTree.Node

    @State private var showingDetails = false

    var body: some View {
        let status = tree.status(of: node.id) ?? .pending
        let failedAttachments = tree.failedAttachmentCount(for: node.id)
        HStack(spacing: 6) {
            FinderIconImage(image: FinderIcon.document)
            Text(node.name.isEmpty ? "Untitled" : node.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if failedAttachments > 0 {
                Text("\(failedAttachments) attachment\(failedAttachments == 1 ? "" : "s") failed")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize()
            }
            // Where the note selector has its checkbox. Clicking the status
            // shows the note's details and log lines.
            Button {
                showingDetails = true
            } label: {
                ExportStatusGlyph(status: status)
            }
            .buttonStyle(BorderlessButtonStyle())
            .frame(width: trailingColumnWidth)
            .help("\(status.label). Click for details.")
            .popover(isPresented: $showingDetails, arrowEdge: .trailing) {
                ExportNoteDetails(title: node.name, status: status, messages: tree.messages(for: node.id))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The blank space between the title and the status glyph belongs to
        // the row too, so right-clicking it opens the note's menu.
        .contentShape(Rectangle())
    }
}

private struct ExportNoteDetails: View {
    let title: String
    let status: ExportItemStatus
    let messages: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ExportStatusGlyph(status: status)
                Text(title.isEmpty ? "Untitled" : title)
                    .font(.headline)
                    .lineLimit(2)
            }
            Text(status.label)
                .font(.caption)
                .foregroundColor(.secondary)
            Divider()
            if messages.isEmpty {
                Text("No messages for this note.")
                    .foregroundColor(.secondary)
            } else {
                ScrollView {
                    Text(messages.joined(separator: "\n"))
                        .font(.system(size: NSFont.smallSystemFontSize, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 200)
            }
            HStack {
                Spacer()
                Button("Copy") {
                    let text = Self.text(title: title, status: status, messages: messages)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    /// What Copy puts on the pasteboard, here and in the row's menu.
    static func text(title: String, status: ExportItemStatus, messages: [String]) -> String {
        ([title, status.label] + messages).joined(separator: "\n")
    }
}

// MARK: - Small Pieces

private struct ExportStatusGlyph: View {
    let status: ExportItemStatus

    var body: some View {
        switch status {
        case .pending:
            Image(systemName: "circle").foregroundColor(.secondary)
        case .exporting:
            // Mini size rather than a scaled small one: scaleEffect inside the
            // row's fixed frame gave the AppKit spinner a min/max size that
            // rounding made unsatisfiable, logged on every update.
            ProgressView().controlSize(.mini)
        case .processed:
            Image(systemName: "clock").foregroundColor(.secondary)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(.red)
        case .cancelled:
            Image(systemName: "minus.circle").foregroundColor(.secondary)
        }
    }
}

private struct ExportCountBadge: View {
    let count: Int
    let color: SwiftUI.Color
    let help: String

    var body: some View {
        Text("\(count)")
            .font(.caption)
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .background(Capsule().fill(color))
            .fixedSize()
            .help(help)
    }
}

extension ExportStatusCounts {
    /// One status standing for everything under an account or folder. A
    /// failure shows first, then a warning, so they stand out while the rest
    /// is still running; then work in progress; then the outcome. nil when
    /// the container holds no notes.
    var summaryStatus: ExportItemStatus? {
        guard total > 0 else { return nil }
        for status: ExportItemStatus in [.failed, .warning, .exporting, .processed, .pending, .cancelled]
            where self[status] > 0 {
            return status
        }
        return .succeeded
    }
}

extension ExportItemStatus {
    /// How the status reads in a note's detail popover.
    var label: String {
        switch self {
        case .pending: return "Waiting"
        case .exporting: return "Exporting"
        case .processed: return "Rendered, waiting for the combined file"
        case .succeeded: return "Exported"
        case .warning: return "Exported with warnings"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    /// How a container's summary status reads on hover.
    var containerLabel: String {
        switch self {
        case .pending: return "Waiting"
        case .exporting: return "Exporting"
        case .processed: return "Waiting for the combined file"
        case .succeeded: return "All exported"
        case .warning: return "Some exported with warnings"
        case .failed: return "Some failed"
        case .cancelled: return "Some cancelled"
        }
    }
}
