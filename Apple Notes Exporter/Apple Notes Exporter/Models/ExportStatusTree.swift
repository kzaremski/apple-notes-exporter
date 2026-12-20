//
//  ExportStatusTree.swift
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
import Combine

// MARK: - Status Values

/// Where one note stands in the current export.
///
/// A note only ever moves forward through these, so a late report cannot undo
/// a final outcome: a note that was cancelled stays cancelled even if its task
/// then throws on the way out.
enum ExportItemStatus: Int, CaseIterable {
    case pending
    case exporting
    /// Single File only: the note was rendered, but nothing is on disk until
    /// the combined file is written at the end of the run.
    case processed
    case succeeded
    /// Written, but something about it did not work out (a failed attachment,
    /// a timestamp that could not be set, an ENEX size warning).
    case warning
    case failed
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .pending, .exporting, .processed: return false
        case .succeeded, .warning, .failed, .cancelled: return true
        }
    }

    /// What the tree's Show Only Problems keeps: notes that failed, were
    /// cancelled or finished with warnings.
    var isProblem: Bool { self == .failed || self == .warning || self == .cancelled }

    fileprivate var rank: Int {
        switch self {
        case .pending: return 0
        case .exporting: return 1
        case .processed: return 2
        case .succeeded, .warning, .failed, .cancelled: return 3
        }
    }
}

/// Per-status note counts for an account or folder, over all of its
/// descendants.
struct ExportStatusCounts: Equatable {
    private var byStatus: [Int] = Array(repeating: 0, count: ExportItemStatus.allCases.count)

    var total: Int { byStatus.reduce(0, +) }
    var finished: Int {
        self[.succeeded] + self[.warning] + self[.failed] + self[.cancelled]
    }
    /// Notes whose status `isProblem`.
    var problems: Int { self[.failed] + self[.warning] + self[.cancelled] }

    subscript(status: ExportItemStatus) -> Int {
        get { byStatus[status.rawValue] }
        set { byStatus[status.rawValue] = newValue }
    }

    func adding(_ other: ExportStatusCounts) -> ExportStatusCounts {
        var sum = self
        for status in ExportItemStatus.allCases { sum[status] += other[status] }
        return sum
    }
}

/// The outcome of the run as a whole, separate from any one note: the
/// manifest, the archive or the Single File write can still fail after every
/// note went through.
enum ExportRunStatus: Equatable {
    case idle
    case running
    case completed
    case cancelled
    case failed(String)
}

/// What a run writes: a folder tree with one file per note, or one artifact
/// (an archive, or the joined Single File) that the notes went into.
enum ExportRunOutputKind: Equatable {
    case folder
    /// ZIP or TAR. Notes are written to a staging folder that is archived and
    /// then removed, so their own paths stop existing once the run ends.
    case archive
    /// Every note joined into one file.
    case singleFile
}

/// Where one note was written.
struct ExportNoteOutput: Equatable {
    let fileURL: URL
    /// The folder its attachments went to, when it had any.
    let attachmentFolderURL: URL?
}

// MARK: - Status Tree

/// Per-note export status, arranged as account, folder and note, for the
/// Export Log window's tree view.
///
/// Storage is flat (dictionaries keyed by id), so a status change costs one
/// lookup plus a walk up the note's ancestors, and a row reads its counts in
/// constant time. Changes are coalesced: however many arrive, observers hear
/// about them at most once per `publishInterval`, so a large export does not
/// redraw the window once per note.
///
/// GUI only. The CLI, the MCP server and the Shortcuts actions do not go
/// through `ExportViewModel` and have no use for it.
// MARK: - Log Line Markers

/// The glyphs that mark a line of the flat export log, and the Errors Only
/// filter built on them.
///
/// The filter compares Unicode scalars, not Characters. A warning is written
/// as U+26A0 followed by the text variation selector U+FE0E, which Swift
/// treats as one Character that is not equal to a bare U+26A0, so a
/// Character-level `contains` drops every warning line.
enum ExportLogLine {
    static let failureMarker = "\u{2717}"
    static let warningMarker = "\u{26A0}\u{FE0E}"

    private static let failureScalar: Unicode.Scalar = "\u{2717}"
    private static let warningScalar: Unicode.Scalar = "\u{26A0}"

    /// True for a line that reports a failure or a warning.
    static func isErrorOrWarning(_ line: String) -> Bool {
        line.unicodeScalars.contains { $0 == failureScalar || $0 == warningScalar }
    }

    /// A warning line as the log shows it: given the warning marker unless
    /// it already carries a failure or warning marker of its own.
    static func warning(_ message: String) -> String {
        isErrorOrWarning(message) ? message : warningMarker + " " + message
    }
}

@MainActor
final class ExportStatusTree: ObservableObject {

    enum NodeKind {
        case account
        case folder
        case note
    }

    struct Node: Identifiable {
        let id: String
        let kind: NodeKind
        let name: String
        let parentId: String?
        fileprivate(set) var childIds: [String] = []
    }

    // MARK: State

    private(set) var nodes: [String: Node] = [:]
    private(set) var rootIds: [String] = []
    private(set) var runStatus: ExportRunStatus = .idle
    /// A line shown above the tree, such as the unchanged-note count of an
    /// incremental sync. Unchanged notes get no rows of their own.
    private(set) var headerSummary: String?
    /// The note that most recently started exporting, for the sheet's tree to
    /// follow. Stays on the last one once it finishes; nil before the first.
    private(set) var currentNoteId: String?

    private var statuses: [String: ExportItemStatus] = [:]
    private var counts: [String: ExportStatusCounts] = [:]
    private var messages: [String: [String]] = [:]
    private var attachmentFailures: [String: Int] = [:]
    private var notesWithWarnings: Set<String> = []
    /// Note ids in build order, so a sweep over them is stable.
    private var noteIds: [String] = []

    /// Whether this run writes a folder tree or one artifact. Set when the
    /// run starts, so per-note paths into an archive's staging folder are
    /// never recorded.
    private(set) var outputKind: ExportRunOutputKind = .folder
    /// What the finished run produced: the output folder, the archive or the
    /// Single File. Nil until the run completes.
    private(set) var artifactURL: URL?
    /// Archive and Single File runs: the folder the artifact is written
    /// into, which Show in Finder falls back to when there is no artifact.
    private var artifactFolderURL: URL?
    /// Folder runs only: the file each finished note was written to.
    private var noteOutputs: [String: ExportNoteOutput] = [:]
    /// The directory each account and folder's notes go to, from the layout.
    private var containerFolderURLs: [String: URL] = [:]
    /// Whether the export view model kept what it needs to export this run's
    /// failed notes again. Only folder runs that got as far as laying out
    /// their notes have it.
    private(set) var retryAvailable = false

    // MARK: Publishing

    let publishInterval: TimeInterval
    private var flushScheduled = false

    init(publishInterval: TimeInterval = 0.1) {
        self.publishInterval = publishInterval
    }

    // MARK: - Reading

    func node(_ id: String) -> Node? { nodes[id] }

    func status(of noteId: String) -> ExportItemStatus? { statuses[noteId] }

    func counts(for containerId: String) -> ExportStatusCounts {
        counts[containerId] ?? ExportStatusCounts()
    }

    func messages(for id: String) -> [String] { messages[id] ?? [] }

    func failedAttachmentCount(for noteId: String) -> Int { attachmentFailures[noteId] ?? 0 }

    /// True when the run writes one artifact (an archive or a Single File)
    /// rather than a file per note.
    var producesSingleArtifact: Bool { outputKind != .folder }

    /// Where a note was written. Nil until it finishes, and always nil for an
    /// archive or Single File run, whose notes have no file of their own.
    func noteOutput(for noteId: String) -> ExportNoteOutput? { noteOutputs[noteId] }

    /// The directory an account's or folder's notes went to, when it exists
    /// on disk. Nil for an archive or Single File run.
    func outputFolderURL(for containerId: String) -> URL? {
        guard outputKind == .folder, let url = containerFolderURLs[containerId] else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url
    }

    /// What to show in Finder for an item: the run's artifact for an archive
    /// or Single File run, otherwise the note's file or the container's
    /// folder. Nil when there is nothing on disk to show yet.
    func revealURL(for id: String) -> URL? {
        if producesSingleArtifact {
            guard let url = artifactURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
        guard let node = nodes[id] else { return nil }
        switch node.kind {
        case .note:
            guard let url = noteOutputs[id]?.fileURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        case .account, .folder:
            return outputFolderURL(for: id)
        }
    }

    /// What Show in Finder selects for an item: `revealURL(for:)` when there
    /// is one, otherwise the nearest folder on disk at or above where the item
    /// would have gone, up to the output root. A failed note has no file, so
    /// it falls back to its folder. An archive or Single File run without
    /// its artifact (cancelled, failed, or moved since) falls back to the
    /// folder the artifact goes in. Nil when none of those exist.
    func finderURL(for id: String) -> URL? {
        if let url = revealURL(for: id) { return url }
        if producesSingleArtifact {
            guard nodes[id] != nil, let folder = artifactFolderURL else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return folder
        }
        guard let node = nodes[id] else { return nil }
        var current: String? = node.kind == .note ? node.parentId : id
        var outermost: URL?
        while let containerId = current {
            if let url = outputFolderURL(for: containerId) { return url }
            outermost = containerFolderURLs[containerId] ?? outermost
            current = nodes[containerId]?.parentId
        }
        // One level above the account's folder is the output root.
        guard let root = outermost?.deletingLastPathComponent() else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return root
    }

    /// The item and every account or folder under it, for Expand All and
    /// Collapse All. Empty for a note.
    func containerIds(under id: String) -> [String] {
        guard let node = nodes[id], node.kind != .note else { return [] }
        return [id] + node.childIds.flatMap { containerIds(under: $0) }
    }

    /// The notes at or under an item that failed or were cancelled, in tree
    /// order: what a retry of that item exports again.
    func retryableNoteIds(under id: String) -> [String] {
        guard let node = nodes[id] else { return [] }
        switch node.kind {
        case .note:
            let status = statuses[id]
            return status == .failed || status == .cancelled ? [id] : []
        case .account, .folder:
            return node.childIds.flatMap { retryableNoteIds(under: $0) }
        }
    }

    /// Why an item cannot be retried right now, as its menu item's tooltip.
    /// Nil when it can.
    func retryBlocker(for id: String) -> String? {
        if producesSingleArtifact {
            return "Retry is not available for ZIP, TAR and Single File exports; run the export again"
        }
        if runStatus == .running || runStatus == .idle {
            return "Retry is available once the export finishes"
        }
        if !retryAvailable {
            return "Retry is not available for this export; run the export again"
        }
        if retryableNoteIds(under: id).isEmpty {
            return nodes[id]?.kind == .note
                ? "Only failed or cancelled notes can be retried"
                : "Nothing in here failed or was cancelled"
        }
        return nil
    }

    /// Attachments that could not be written, over every note in the tree.
    var totalFailedAttachments: Int { attachmentFailures.values.reduce(0, +) }

    /// The account and folders above an item, outermost first.
    func ancestorIds(of id: String) -> [String] {
        var ids: [String] = []
        forEachAncestor(of: id) { ids.append($0) }
        return ids.reversed()
    }

    /// Totals over every note in the tree.
    var overallCounts: ExportStatusCounts {
        rootIds.reduce(ExportStatusCounts()) { $0.adding(counts(for: $1)) }
    }

    /// True when the item, or anything under it, failed, was cancelled or
    /// has warnings. Goes by status, so a note still exporting is not a
    /// problem yet even if a warning was already logged for it.
    func hasProblems(_ id: String) -> Bool {
        guard let node = nodes[id] else { return false }
        switch node.kind {
        case .note: return statuses[id]?.isProblem ?? false
        case .account, .folder: return counts(for: id).problems > 0
        }
    }

    /// True when any note in the tree is a problem.
    var hasAnyProblems: Bool { overallCounts.problems > 0 }

    /// The rows to list under a container, or at the top level when `id` is
    /// nil, in tree order. With `onlyProblems`, only the notes that are a
    /// problem and the containers that hold one: what Show Only Problems
    /// leaves in the tree.
    func visibleChildIds(of id: String?, onlyProblems: Bool) -> [String] {
        let ids: [String]
        if let id {
            ids = nodes[id]?.childIds ?? []
        } else {
            ids = rootIds
        }
        return onlyProblems ? ids.filter { hasProblems($0) } : ids
    }

    // MARK: - Building

    /// Start a new run: drop everything from the last one.
    func reset() {
        nodes = [:]
        rootIds = []
        statuses = [:]
        counts = [:]
        messages = [:]
        attachmentFailures = [:]
        notesWithWarnings = []
        noteIds = []
        noteOutputs = [:]
        containerFolderURLs = [:]
        outputKind = .folder
        artifactURL = nil
        artifactFolderURL = nil
        retryAvailable = false
        headerSummary = nil
        currentNoteId = nil
        runStatus = .running
        publishNow()
    }

    /// Swap in a new layout for the same run. The sheet shows a layout from
    /// the library as loaded before the export starts; once the export has
    /// re-read the library, its own layout replaces that one, dropping notes
    /// deleted since and adding notes created since. The run's state and
    /// messages stay, and so do the run's output kind and artifact. Container
    /// ids come from names, so folders the user opened stay open.
    func replaceLayout(with placements: [NoteExportPlacement]) {
        replaceLayout(entries: placements.map {
            (noteId: $0.note.id, title: $0.note.title, folderName: $0.folderName, accountName: $0.accountName)
        })
        recordContainerFolders(placements)
    }

    /// The same, without needing whole notes.
    func replaceLayout(entries: [(noteId: String, title: String, folderName: String, accountName: String)]) {
        nodes = [:]
        rootIds = []
        statuses = [:]
        counts = [:]
        attachmentFailures = [:]
        notesWithWarnings = []
        noteIds = []
        noteOutputs = [:]
        containerFolderURLs = [:]
        currentNoteId = nil
        build(entries: entries)
        publishNow()
    }

    /// Lay out the notes this run will export. Takes the output of
    /// `flattenExportHierarchy`, so the order matches the export order.
    func build(from placements: [NoteExportPlacement]) {
        build(entries: placements.map {
            (noteId: $0.note.id, title: $0.note.title, folderName: $0.folderName, accountName: $0.accountName)
        })
        recordContainerFolders(placements)
    }

    /// Remember the directory each container's notes go to. A placement's
    /// `folderURL` is the note's own folder; each container above it is one
    /// path component up, since `build` makes one folder node per component.
    private func recordContainerFolders(_ placements: [NoteExportPlacement]) {
        for placement in placements {
            guard let parentId = nodes[placement.note.id]?.parentId else { continue }
            var url = placement.folderURL
            var current: String? = parentId
            while let id = current, containerFolderURLs[id] == nil {
                containerFolderURLs[id] = url
                url = url.deletingLastPathComponent()
                current = nodes[id]?.parentId
            }
        }
    }

    /// The same, without needing whole notes.
    ///
    /// Splitting `folderName` on "/" is safe: `folderPath(for:in:)` runs every
    /// component through `sanitizeExportFilename`, which replaces "/", before
    /// joining them with "/".
    func build(entries: [(noteId: String, title: String, folderName: String, accountName: String)]) {
        for entry in entries where nodes[entry.noteId] == nil {
            let accountId = Self.accountNodeId(entry.accountName)
            if nodes[accountId] == nil {
                nodes[accountId] = Node(id: accountId, kind: .account, name: entry.accountName, parentId: nil)
                rootIds.append(accountId)
            }

            var parentId = accountId
            var path = ""
            for component in entry.folderName.split(separator: "/") {
                path = path.isEmpty ? String(component) : path + "/" + component
                let folderId = Self.folderNodeId(account: entry.accountName, path: path)
                if nodes[folderId] == nil {
                    nodes[folderId] = Node(id: folderId, kind: .folder, name: String(component), parentId: parentId)
                    nodes[parentId]?.childIds.append(folderId)
                }
                parentId = folderId
            }

            nodes[entry.noteId] = Node(id: entry.noteId, kind: .note, name: entry.title, parentId: parentId)
            nodes[parentId]?.childIds.append(entry.noteId)
            statuses[entry.noteId] = .pending
            noteIds.append(entry.noteId)
            forEachAncestor(of: entry.noteId) { counts[$0, default: ExportStatusCounts()][.pending] += 1 }
        }
        markDirty()
    }

    func setHeaderSummary(_ summary: String?) {
        headerSummary = summary
        markDirty()
    }

    // MARK: - Updating Notes

    /// Move a note to a new status. Backward moves are ignored, which is what
    /// keeps a cancelled note from turning red when its task throws on the
    /// way out. A note that would succeed becomes a warning instead when it
    /// had a failed attachment or a warning message.
    func setStatus(_ noteId: String, _ newStatus: ExportItemStatus) {
        guard let old = statuses[noteId], newStatus.rank > old.rank else { return }
        var target = newStatus
        if target == .succeeded && noteHasWarnings(noteId) {
            target = .warning
        }
        apply(target, to: noteId, from: old)
    }

    /// Attach a log line to an item, shown in its detail popover. A warning
    /// line on a note that already finished cleanly turns it into a warning.
    func addMessage(_ message: String, for id: String, isWarning: Bool = false) {
        guard nodes[id] != nil else { return }
        messages[id, default: []].append(message)
        if isWarning {
            notesWithWarnings.insert(id)
            if statuses[id] == .succeeded { apply(.warning, to: id, from: .succeeded) }
        }
        markDirty()
    }

    /// Record attachments of a note that could not be written.
    func recordAttachmentFailures(_ count: Int, for noteId: String) {
        guard count > 0, nodes[noteId] != nil else { return }
        attachmentFailures[noteId, default: 0] += count
        if statuses[noteId] == .succeeded { apply(.warning, to: noteId, from: .succeeded) }
        markDirty()
    }

    /// Settle every note that has not reached a final outcome. Notes that did
    /// finish are left alone.
    func markRemaining(as status: ExportItemStatus) {
        for id in noteIds {
            if let current = statuses[id], !current.isTerminal {
                setStatus(id, status)
            }
        }
    }

    /// Single File: once the combined file is written (or fails to be), the
    /// notes that were only rendered get their real outcome.
    func resolveProcessed(as status: ExportItemStatus) {
        for id in noteIds where statuses[id] == .processed {
            setStatus(id, status)
        }
    }

    // MARK: - Output Locations

    /// Say what this run writes. Called as the run starts, after the layout
    /// is in place. `artifactFolderURL` is where an archive or Single File
    /// will be written; it is ignored for a folder run.
    func beginOutput(kind: ExportRunOutputKind, artifactFolderURL: URL? = nil) {
        outputKind = kind
        self.artifactFolderURL = kind == .folder ? nil : artifactFolderURL
        artifactURL = nil
        noteOutputs = [:]
        markDirty()
    }

    /// Record the file a finished note was written to. Ignored for an archive
    /// or Single File run: the path would be inside a staging folder that is
    /// gone once the run ends, so the run's artifact stands in for every note.
    func recordOutput(_ output: ExportNoteOutput, for noteId: String) {
        guard outputKind == .folder, nodes[noteId]?.kind == .note else { return }
        noteOutputs[noteId] = output
        markDirty()
    }

    /// Record what the finished run produced.
    func setArtifact(_ url: URL?) {
        artifactURL = url
        markDirty()
    }

    // MARK: - Retry

    /// Say whether this run's failed notes can be exported again.
    func setRetryAvailable(_ available: Bool) {
        retryAvailable = available
        markDirty()
    }

    /// Put failed or cancelled notes back to waiting for a retry, the one
    /// backward move a note can make. Their messages, attachment failures,
    /// warnings and recorded paths go with the old attempt, so the row shows
    /// the retry alone; the flat log keeps both. The run is running again
    /// until the retry finishes. Returns the notes that were reset, in the
    /// order given; others are left alone.
    @discardableResult
    func prepareRetry(_ ids: [String]) -> [String] {
        var reset: [String] = []
        for id in ids {
            guard let old = statuses[id], old == .failed || old == .cancelled else { continue }
            messages[id] = nil
            attachmentFailures[id] = nil
            notesWithWarnings.remove(id)
            noteOutputs[id] = nil
            apply(.pending, to: id, from: old)
            reset.append(id)
        }
        guard !reset.isEmpty else { return reset }
        runStatus = .running
        publishNow()
        return reset
    }

    // MARK: - Run Outcome

    func finishCompleted() {
        resolveProcessed(as: .succeeded)
        runStatus = .completed
        publishNow()
    }

    func finishCancelled() {
        markRemaining(as: .cancelled)
        runStatus = .cancelled
        publishNow()
    }

    /// The run threw. Rendered-but-unwritten notes failed with it; notes that
    /// never got going were not attempted, so they read as cancelled.
    func finishFailed(_ message: String) {
        resolveProcessed(as: .failed)
        markRemaining(as: .cancelled)
        runStatus = .failed(message)
        publishNow()
    }

    /// An incremental sync that found nothing to export.
    func finishUpToDate(unchangedCount: Int) {
        headerSummary = Self.unchangedSummary(unchangedCount)
        runStatus = .completed
        publishNow()
    }

    // MARK: - Helpers

    /// The status a note's task ends in when it throws. A CancellationError
    /// is a cancellation. After the user asked to cancel, an error whose
    /// domain and code say "cancelled" (an interrupted WebKit or URL load, a
    /// cancelled Cocoa operation) is one too. Any other error is a real
    /// failure of the note, even when it lands just after a cancel request,
    /// so the tree, the log and the failure count agree on it.
    nonisolated static func terminalStatus(for error: Error, cancelRequested: Bool) -> ExportItemStatus {
        if error is CancellationError { return .cancelled }
        if cancelRequested && isCancellationError(error) { return .cancelled }
        return .failed
    }

    nonisolated static func isCancellationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        switch nsError.domain {
        case NSCocoaErrorDomain:
            return nsError.code == NSUserCancelledError
        case NSURLErrorDomain:
            return nsError.code == NSURLErrorCancelled
        default:
            return false
        }
    }

    nonisolated static func unchangedSummary(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) unchanged note\(count == 1 ? "" : "s") not re-exported"
    }

    nonisolated static func accountNodeId(_ accountName: String) -> String {
        "\u{1}account\u{1}" + accountName
    }

    nonisolated static func folderNodeId(account: String, path: String) -> String {
        "\u{1}folder\u{1}" + account + "\u{1}" + path
    }

    private func noteHasWarnings(_ noteId: String) -> Bool {
        (attachmentFailures[noteId] ?? 0) > 0 || notesWithWarnings.contains(noteId)
    }

    private func apply(_ status: ExportItemStatus, to noteId: String, from old: ExportItemStatus) {
        statuses[noteId] = status
        if status == .exporting {
            currentNoteId = noteId
        }
        forEachAncestor(of: noteId) { id in
            counts[id, default: ExportStatusCounts()][old] -= 1
            counts[id, default: ExportStatusCounts()][status] += 1
        }
        markDirty()
    }

    private func forEachAncestor(of id: String, _ body: (String) -> Void) {
        var current = nodes[id]?.parentId
        while let id = current {
            body(id)
            current = nodes[id]?.parentId
        }
    }

    /// Schedule one publish for however many changes arrive before it fires.
    private func markDirty() {
        guard !flushScheduled else { return }
        flushScheduled = true
        let delay = UInt64(max(0, publishInterval) * 1_000_000_000)
        Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let self = self else { return }
            self.flushScheduled = false
            self.objectWillChange.send()
        }
    }

    private func publishNow() {
        objectWillChange.send()
    }
}
