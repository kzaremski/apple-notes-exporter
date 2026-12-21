//
//  ExportSupport.swift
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
import Darwin
import UniformTypeIdentifiers

// MARK: - Logger Categories

extension Logger {
    private static var subsystem = Bundle.main.bundleIdentifier ?? "com.zaremski.AppleNotesExporter"
    static let noteQuery = Logger(subsystem: subsystem, category: "notequery")
    static let noteExport = Logger(subsystem: subsystem, category: "noteexport")
}

// MARK: - Notes database paths and TCC probe

/// Login-user home directory. `NSHomeDirectory()` can point at a container
/// in helper or sandbox contexts, which then fails to match the path TCC uses
/// for Full Disk Access.
func userHomeDirectoryPath() -> String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
        return URL(fileURLWithFileSystemRepresentation: dir, isDirectory: true, relativeTo: nil)
            .standardizedFileURL.path
    }
    return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.path
}

/// Expand tildes and standardize so TCC and sqlite see a canonical absolute path.
func resolvedFilePath(_ path: String) -> String {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
}

/// Absolute path to the live Apple Notes store.
func defaultNotesDatabasePath() -> String {
    resolvedFilePath(
        userHomeDirectoryPath() + "/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite"
    )
}

/// List the Notes group container using an absolute path.
/// That I/O is what registers this process with TCC; `isReadableFile` is not enough,
/// and there is no public API to grant Full Disk Access.
func hasNotesDatabaseAccess(at databasePath: String = defaultNotesDatabasePath()) -> Bool {
    let absoluteDB = resolvedFilePath(databasePath)
    let container = URL(fileURLWithPath: absoluteDB).deletingLastPathComponent().path
    do {
        _ = try FileManager.default.contentsOfDirectory(atPath: container)
        return true
    } catch {
        return false
    }
}

// MARK: - String Extensions for Escaping

extension String {
    var htmlEscaped: String {
        self
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Decode common HTML entities to their character equivalents
    var htmlDecoded: String {
        var result = self
        result = result.replacingOccurrences(of: "&amp;", with: "&")
        result = result.replacingOccurrences(of: "&lt;", with: "<")
        result = result.replacingOccurrences(of: "&gt;", with: ">")
        result = result.replacingOccurrences(of: "&quot;", with: "\"")
        result = result.replacingOccurrences(of: "&#39;", with: "'")
        result = result.replacingOccurrences(of: "&apos;", with: "'")
        result = result.replacingOccurrences(of: "&nbsp;", with: " ")

        // Decode numeric HTML entities (&#NNN; and &#xHHH;)
        // Decimal entities
        if let regex = try? NSRegularExpression(pattern: "&#(\\d+);", options: []) {
            let nsString = result as NSString
            let matches = regex.matches(in: result, options: [], range: NSRange(location: 0, length: nsString.length))
            // Process in reverse to preserve string indices
            for match in matches.reversed() {
                if let codeRange = Range(match.range(at: 1), in: result),
                   let codePoint = UInt32(result[codeRange]),
                   let scalar = Unicode.Scalar(codePoint) {
                    let replacement = String(Character(scalar))
                    if let fullRange = Range(match.range, in: result) {
                        result.replaceSubrange(fullRange, with: replacement)
                    }
                }
            }
        }

        // Hex entities
        if let regex = try? NSRegularExpression(pattern: "&#x([0-9a-fA-F]+);", options: []) {
            let nsString = result as NSString
            let matches = regex.matches(in: result, options: [], range: NSRange(location: 0, length: nsString.length))
            for match in matches.reversed() {
                if let codeRange = Range(match.range(at: 1), in: result),
                   let codePoint = UInt32(result[codeRange], radix: 16),
                   let scalar = Unicode.Scalar(codePoint) {
                    let replacement = String(Character(scalar))
                    if let fullRange = Range(match.range, in: result) {
                        result.replaceSubrange(fullRange, with: replacement)
                    }
                }
            }
        }

        return result
    }

    var rtfEscaped: String {
        self
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
    }

    var texEscaped: String {
        self
            .replacingOccurrences(of: "\\", with: "\\textbackslash{}")
            .replacingOccurrences(of: "&", with: "\\&")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "#", with: "\\#")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
            .replacingOccurrences(of: "~", with: "\\textasciitilde{}")
            .replacingOccurrences(of: "^", with: "\\textasciicircum{}")
    }
}

// MARK: - Sync Manifest Actor

/// Thread-safe wrapper for SyncManifest mutations during concurrent export
actor SyncManifestTracker {
    private var manifest: SyncManifest
    private var currentAdded: [SyncManifest.HistoryItem] = []
    private var currentUpdated: [SyncManifest.HistoryItem] = []

    init(manifest: SyncManifest) {
        self.manifest = manifest
    }

    func recordExport(noteId: String, modificationDate: Date, exportedPath: String, attachmentPaths: [String] = []) {
        let item = SyncManifest.HistoryItem(noteId: noteId, path: exportedPath)
        if manifest.notes[noteId] != nil {
            currentUpdated.append(item)
        } else {
            currentAdded.append(item)
        }
        manifest.recordExport(noteId: noteId, modificationDate: modificationDate, exportedPath: exportedPath, attachmentPaths: attachmentPaths)
    }

    func pruneDeleted(presentNoteIds: Set<String>) -> [SyncManifest.PrunedNote] {
        manifest.pruneDeleted(presentNoteIds: presentNoteIds)
    }

    /// Put back an entry that `pruneDeleted` removed, for a note whose files
    /// could not be deleted. The next sync then tries again instead of
    /// forgetting files that are still on disk.
    func restore(noteId: String, entry: SyncManifest.SyncedNoteEntry) {
        manifest.notes[noteId] = entry
    }

    /// Close out this incremental run with a file/folder-level diff.
    func finishRun(pruned: [SyncManifest.PrunedNote]) {
        let deleted = pruned.map { SyncManifest.HistoryItem(noteId: $0.noteId, path: $0.entry.exportedPath) }
        manifest.appendRun(SyncManifest.SyncRun(
            timestamp: Date(),
            added: currentAdded,
            updated: currentUpdated,
            deleted: deleted
        ))
        currentAdded = []
        currentUpdated = []
    }

    func getManifest() -> SyncManifest {
        return manifest
    }
}

// MARK: - Selection Refresh

/// What a GUI selection covered wholesale, so that notes created after the
/// library was loaded can join an export when the user had selected the whole
/// library, a whole account, or a whole folder.
struct NewNoteSelectionScope: Equatable {
    /// Every note id the GUI knew about when the selection was made. A fresh
    /// note outside this set was created after the library loaded.
    var knownNoteIds: Set<String>
    /// Folders whose entire contents (notes and subfolders) were selected.
    var folderIds: Set<String>
    /// Accounts whose entire contents were selected.
    var accountIds: Set<String>
    /// Real accounts in the tree, so a new Recently Deleted note of an
    /// unlisted account is matched against the "Unknown Account" node it
    /// would be shown under. nil when not known.
    var knownAccountIds: Set<String>? = nil
}

/// Re-resolve a selection made against an older snapshot of the library.
///
/// The GUI loads the library once and the user may export much later, after
/// notes were edited, deleted, trashed or created. Exporting the stale rows
/// would write old content and old modification dates (so an incremental sync
/// sees no change), and would hand deleted notes to the renderer.
///
/// - Selected notes that still exist are replaced by their fresh rows.
/// - Selected notes missing from `library` are dropped.
/// - Selected notes that were live when selected but are now in Recently
///   Deleted are dropped, so a sync prunes them like any other deletion. A note
///   that was already deleted when selected (an explicit choice) is kept.
/// - With a `newNoteScope`, live notes created since the selection was made are
///   appended when their account, or their folder or one of its ancestors, was
///   selected wholesale. `folders` supplies the parent chain for that check and
///   should come from the same snapshot as `library`.
/// - With `includeDeleted` (the export also covers Recently Deleted), a note
///   trashed since it was selected is kept, and new notes already in Recently
///   Deleted can join under a wholesale selection, matching the CLI's
///   `--include-deleted`, which exports such notes rather than pruning them.
func refreshSelection(
    _ selected: [NotesNote],
    from library: [NotesNote],
    newNoteScope: NewNoteSelectionScope? = nil,
    folders: [NotesFolder] = [],
    includeDeleted: Bool = false
) -> [NotesNote] {
    var fresh: [String: NotesNote] = [:]
    fresh.reserveCapacity(library.count)
    for note in library { fresh[note.id] = note }

    var result: [NotesNote] = []
    result.reserveCapacity(selected.count)
    var seen: Set<String> = []
    for old in selected {
        guard !seen.contains(old.id), let current = fresh[old.id] else { continue }
        if current.isDeleted && !old.isDeleted && !includeDeleted { continue }
        seen.insert(old.id)
        result.append(current)
    }

    guard let scope = newNoteScope,
          !scope.folderIds.isEmpty || !scope.accountIds.isEmpty else { return result }

    var parentOf: [String: String] = [:]
    for folder in folders {
        if let parent = folder.parentId { parentOf[folder.id] = parent }
    }
    func folderIsCovered(_ folderId: String) -> Bool {
        var current: String? = folderId
        var visited: Set<String> = []
        // The cap and the visited set guard against a cyclic ZPARENT chain.
        while let id = current, visited.count < 64, !visited.contains(id) {
            if scope.folderIds.contains(id) { return true }
            visited.insert(id)
            current = parentOf[id]
        }
        return false
    }

    for note in library
    where (includeDeleted || !note.isDeleted) && !seen.contains(note.id) && !scope.knownNoteIds.contains(note.id) {
        // The GUI shows a deleted note only in its account's Recently Deleted
        // node, never in its stored folder, so that node is the folder that
        // covers it. A deleted note of an unlisted account is shown under the
        // "Unknown Account" node instead.
        let accountNodeId = note.isDeleted
            ? NotesHierarchy.deletedNoteAccountNodeId(forAccount: note.accountId, knownAccountIds: scope.knownAccountIds)
            : note.accountId
        let covered = note.isDeleted
            ? scope.folderIds.contains(NotesHierarchy.recentlyDeletedNodeId(forAccount: accountNodeId))
            : folderIsCovered(note.folderId)
        if scope.accountIds.contains(accountNodeId) || covered {
            seen.insert(note.id)
            result.append(note)
        }
    }
    return result
}

// MARK: - Shared Deletion Helper

/// Delete a previously-exported note file and its attachment files.
/// Also deletes any resulting empty `(Attachments)` or ancestor folders up to (but not including) the output root.
///
/// Returns the relative paths that are still on disk afterwards, so a caller
/// can keep the manifest entry and retry on the next sync. A file that was
/// already gone counts as deleted.
@discardableResult
func deleteExportedNoteFiles(
    outputRoot: URL,
    entry: SyncManifest.SyncedNoteEntry
) -> [String] {
    let fm = FileManager.default

    // Collect all files to delete: the note plus its attachments
    var allPaths: [String] = [entry.exportedPath]
    allPaths.append(contentsOf: entry.attachmentPaths)

    // Track parent directories for cleanup pass
    var touchedDirs: Set<URL> = []
    var failed: [String] = []

    for relPath in allPaths {
        let fileURL = outputRoot.appendingPathComponent(relPath)
        touchedDirs.insert(fileURL.deletingLastPathComponent())
        // attributesOfItem does not follow symlinks, so a dangling link still
        // counts as present and is removed rather than skipped.
        guard (try? fm.attributesOfItem(atPath: fileURL.path)) != nil else { continue }
        do {
            try fm.removeItem(at: fileURL)
        } catch {
            if (try? fm.attributesOfItem(atPath: fileURL.path)) != nil {
                failed.append(relPath)
            }
        }
    }

    // Bottom-up cleanup: remove now-empty folders (Attachments, then account/folder hierarchy),
    // stopping at outputRoot.
    let rootPath = outputRoot.standardizedFileURL.path
    // Sort by depth descending so children are processed before parents.
    let sortedDirs = touchedDirs.sorted { $0.path.count > $1.path.count }
    var dirsToCheck = Set(sortedDirs)
    for dir in sortedDirs {
        var current = dir.standardizedFileURL
        while current.path.count > rootPath.count && current.path.hasPrefix(rootPath) {
            let contents = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            if contents.isEmpty {
                try? fm.removeItem(at: current)
                dirsToCheck.insert(current.deletingLastPathComponent())
            } else {
                break
            }
            current = current.deletingLastPathComponent()
        }
    }
    return failed
}

/// What a sync prune did: the notes whose files are gone, and the notes whose
/// files could not be deleted (their manifest entries were kept).
struct ExportPruneOutcome {
    var removed: [SyncManifest.PrunedNote] = []
    var failed: [(note: SyncManifest.PrunedNote, paths: [String])] = []
}

/// Drop manifest entries for notes no longer in `presentNoteIds` and delete
/// their exported files. Shared by the app and the CLI so a failed delete is
/// handled the same way in both: the entry goes back into the manifest, so the
/// next sync retries and run history does not claim a file was removed.
func pruneDeletedExports(
    tracker: SyncManifestTracker,
    presentNoteIds: Set<String>,
    outputRoot: URL
) async -> ExportPruneOutcome {
    var outcome = ExportPruneOutcome()
    let candidates = await tracker.pruneDeleted(presentNoteIds: presentNoteIds)
    for pruned in candidates {
        let stillThere = deleteExportedNoteFiles(outputRoot: outputRoot, entry: pruned.entry)
        if stillThere.isEmpty {
            outcome.removed.append(pruned)
        } else {
            await tracker.restore(noteId: pruned.noteId, entry: pruned.entry)
            outcome.failed.append((note: pruned, paths: stillThere))
        }
    }
    return outcome
}

/// A sync format switch as reported in `CLIExportEngine.ExportResult`.
struct SyncFormatChangeReport: Encodable, Equatable {
    /// Raw `ExportFormat` the folder was last synced in; nil when the manifest
    /// recorded none but some entries were still in another format.
    let previousFormat: String?
    let newFormat: String
    /// Selected notes whose old files were removed so they are written again.
    let reexportedNotes: Int
    /// Old-format files (notes plus attachments) removed from disk.
    let removedFiles: Int
    /// Old-format files that could not be removed; their notes were skipped.
    let notRemoved: [String]
    /// The same line the app and the CLI log.
    let message: String
}

/// What switching a sync folder to another format did before the export.
struct SyncFormatChangeOutcome {
    /// The format the manifest recorded before this run, when it differs
    /// from this run's. nil when unchanged or when the manifest recorded none.
    var previousFormat: String?
    /// Selected notes whose old-format files were removed; they are exported
    /// afresh in the new format.
    var reexportedNoteIds: Set<String> = []
    /// Old-format files (notes plus attachments) actually removed.
    var removedFileCount = 0
    /// Notes whose old files could not all be removed. Their entries stay in
    /// the manifest so the next sync retries, and they are not exported this
    /// run, since a new file beside the old one would leave the old one
    /// untracked.
    var failed: [(noteId: String, paths: [String])] = []

    var skippedNoteIds: Set<String> { Set(failed.map(\.noteId)) }

    /// What the CLI's JSON, the MCP tool result and the Shortcuts summary
    /// report, so a caller that never sees the log still learns that old
    /// files were removed. nil when the run changed nothing.
    func report(newFormat: ExportFormat) -> SyncFormatChangeReport? {
        let message = logMessage(newFormat: newFormat)
            ?? (failed.isEmpty ? nil : "Could not remove the old-format files of \(failed.count) note(s)")
        guard let message else { return nil }
        return SyncFormatChangeReport(
            previousFormat: previousFormat,
            newFormat: newFormat.rawValue,
            reexportedNotes: reexportedNoteIds.count,
            removedFiles: removedFileCount,
            notRemoved: failed.flatMap(\.paths),
            message: message
        )
    }

    /// The line both front ends log, or nil when nothing changed.
    func logMessage(newFormat: ExportFormat) -> String? {
        func name(_ raw: String) -> String { ExportFormat(rawValue: raw)?.displayName ?? raw }
        let files = "removing \(removedFileCount) old file(s)"
        if let previousFormat {
            return "Format changed from \(name(previousFormat)) to \(newFormat.displayName): "
                + "re-exporting \(reexportedNoteIds.count) note(s) and \(files)"
        }
        guard !reexportedNoteIds.isEmpty else { return nil }
        return "Re-exporting \(reexportedNoteIds.count) note(s) last synced in another format "
            + "as \(newFormat.displayName) and \(files)"
    }
}

/// Prepare a loaded sync manifest for a run in `format`.
///
/// Records `format` in the manifest, then, for every selected note whose
/// entry was written in another format, deletes the files that entry lists
/// (and any attachment folders left empty) and drops the entry, so the note
/// is exported again in the new format at a freshly allocated path. Only
/// files the manifest lists are touched; anything else in the folder is left
/// alone. Notes outside the selection keep their old files and entries until
/// a sync covers them. Shared by the app and the CLI (and so MCP and
/// Shortcuts), so a format switch behaves the same in each.
///
/// A manifest from an older build has no format and is taken to be in
/// `format` already, so nothing is deleted or re-exported for it.
func applySyncFormatChange(
    manifest: inout SyncManifest,
    selected notes: [NotesNote],
    format: ExportFormat,
    outputRoot: URL
) -> SyncFormatChangeOutcome {
    var outcome = SyncFormatChangeOutcome()
    if let previous = manifest.adoptFormat(format), previous != format.rawValue {
        outcome.previousFormat = previous
    }
    let fm = FileManager.default
    for note in notes {
        guard let entry = manifest.notes[note.id], manifest.isStale(entry) else { continue }
        // Count only files that were on disk to begin with: the deletion
        // treats an already missing file as deleted, but it was not removed
        // by this run and must not inflate the count the log reports.
        // attributesOfItem does not follow symlinks, matching the deletion.
        let present = ([entry.exportedPath] + entry.attachmentPaths).filter {
            (try? fm.attributesOfItem(atPath: outputRoot.appendingPathComponent($0).path)) != nil
        }
        let stillThere = deleteExportedNoteFiles(outputRoot: outputRoot, entry: entry)
        outcome.removedFileCount += present.count - stillThere.count
        if stillThere.isEmpty {
            manifest.notes.removeValue(forKey: note.id)
            outcome.reexportedNoteIds.insert(note.id)
        } else {
            outcome.failed.append((noteId: note.id, paths: stillThere))
        }
    }
    return outcome
}

// MARK: - Export Progress Tracker Actor

actor ExportProgressTracker {
    private var completedCount: Int = 0
    private var failedNotesCount: Int = 0
    private var failedAttachmentsCount: Int = 0

    func noteCompleted() -> Int {
        completedCount += 1
        return completedCount
    }

    func noteFailed() {
        failedNotesCount += 1
    }

    func attachmentFailed() {
        failedAttachmentsCount += 1
    }

    func getStats() -> (completed: Int, failedNotes: Int, failedAttachments: Int) {
        return (completedCount, failedNotesCount, failedAttachmentsCount)
    }
}

// MARK: - Internal Link Rewriting

/// Pre-allocate a unique filename for each note, honoring the sync manifest's existing paths.
/// Returns `[note.id: <relative path from output root, including extension>]`.
///
/// `existingManifest` must be the manifest the export writes against (after
/// any path healing), so that its recorded paths are both reused and reserved.
///
/// `avoidFilesOnDisk` is set for incremental sync, which promises never to
/// replace a file its manifest did not create: a name already on disk is then
/// taken too. Plain exports leave it off and keep writing over a file of the
/// same name, as they have since this pre-allocation was added.
///
/// Output filenames match what exportNote will produce later, so we can rewrite
/// applenotes:note/UUID links to real file paths before the notes are rendered.
func buildInternalLinkPathMap(
    allNotes: [NotesNote],
    notesWithPaths: [(note: NotesNote, folderURL: URL)],
    outputRoot: URL,
    format: ExportFormat,
    addDatePrefix: Bool,
    dateFormat: String,
    existingManifest: SyncManifest?,
    avoidFilesOnDisk: Bool = false
) -> [String: String] {
    var map: [String: String] = [:]
    var reservedByFolder: [String: Set<String>] = [:]
    let rootPath = outputRoot.standardizedFileURL.path

    // Start with the paths recorded by previous sync runs. Each of those files
    // is still on disk, so its name is taken in its folder: a new note with the
    // same title must get a suffix rather than overwrite it.
    if let manifest = existingManifest {
        for (id, entry) in manifest.notes {
            map[id] = entry.exportedPath
            let fileURL = outputRoot.appendingPathComponent(entry.exportedPath)
            let folderKey = fileURL.deletingLastPathComponent().standardizedFileURL.path
            reservedByFolder[folderKey, default: []].insert(exportFilenameKey(fileURL.lastPathComponent))
        }
        // Links in note bodies use ZIDENTIFIER, which the manifest does not
        // record, so map it for every note that already has a file.
        for note in allNotes where !note.identifier.isEmpty {
            if let entry = manifest.notes[note.id] {
                map[note.identifier] = entry.exportedPath
            }
        }
    }

    // Pre-allocate filenames for notes being exported this run.
    for pair in notesWithPaths {
        let note = pair.note
        let folderURL = pair.folderURL

        // A note already in the manifest is written back to its recorded path
        // (the export overrides the filename with it), so links must point
        // there too rather than at a freshly allocated name.
        if existingManifest?.notes[note.id] != nil { continue }

        let baseName: String
        if addDatePrefix {
            let formatter = DateFormatter()
            formatter.dateFormat = dateFormat
            baseName = "\(formatter.string(from: note.creationDate)) \(note.sanitizedFileName)"
        } else {
            baseName = note.sanitizedFileName
        }

        let folderKey = folderURL.standardizedFileURL.path
        // Names are compared by `exportFilenameKey`, not exactly: the default macOS
        // volume (APFS/HFS+) is case- and normalization-insensitive, so "Art.md" and
        // "art.md" are the same file there and the second write would overwrite the first.
        var used = reservedByFolder[folderKey] ?? []
        // HTML exports write index.html as a folder listing; never let a note claim that name.
        if format == .html {
            used.insert(exportFilenameKey("index.html"))
        }

        // In a sync, a file already on disk that no manifest entry accounts
        // for is not ours to overwrite: a hand-written file, or one a format
        // switch would otherwise collide with (a re-exported note's old file
        // was removed, so its name is free). The export writes to this name
        // without checking the disk again, so the check has to happen here.
        // Files the manifest lists are already in `used`.
        func taken(_ name: String) -> Bool {
            if used.contains(exportFilenameKey(name)) { return true }
            return avoidFilesOnDisk
                && FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(name).path)
        }

        var filename = "\(baseName).\(format.fileExtension)"
        var counter = 2
        while taken(filename) && counter <= 10000 {
            filename = "\(baseName) (\(counter)).\(format.fileExtension)"
            counter += 1
        }
        used.insert(exportFilenameKey(filename))
        reservedByFolder[folderKey] = used

        let fullPath = folderURL.appendingPathComponent(filename).standardizedFileURL.path
        let rel: String
        if fullPath.hasPrefix(rootPath + "/") {
            rel = String(fullPath.dropFirst(rootPath.count + 1))
        } else if fullPath == rootPath {
            rel = filename
        } else {
            rel = folderURL.appendingPathComponent(filename).path
        }
        // Links in note bodies use ZIDENTIFIER (UUID), not the Core Data PK.
        map[note.id] = rel
        if !note.identifier.isEmpty {
            map[note.identifier] = rel
        }
    }

    return map
}

/// Rewrite `applenotes:note/UUID?...` links in HTML to relative paths to the target note's exported file.
/// - currentNoteRelativePath: path of the note whose HTML we are rewriting, relative to the output root.
/// - noteIdToRelativePath: map from note ID to target file path, relative to the output root.
func rewriteInternalLinks(
    html: String,
    currentNoteRelativePath: String,
    noteIdToRelativePath: [String: String]
) -> String {
    guard !noteIdToRelativePath.isEmpty,
          html.contains("applenotes:note/") else { return html }

    // Match applenotes:note/UUID, stopping at the first non-UUID character (?, ", ', >, space, etc.)
    // The query class must exclude ] and ) as well: Apple renders an inline
    // link as "alt [url]", and swallowing the bracket leaves it unbalanced.
    let pattern = #"applenotes:note/([A-Fa-f0-9][A-Fa-f0-9\-]{7,})(\?[^"'<>\s\]\)]*)?"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }

    // Apple stores ZIDENTIFIER uppercase but writes the UUID lowercase into
    // applenotes: links, so a case-sensitive lookup never matches on real
    // data. Normalize here rather than relying on how the caller keyed it.
    var loweredIndex: [String: String] = [:]
    loweredIndex.reserveCapacity(noteIdToRelativePath.count)
    for (key, value) in noteIdToRelativePath {
        let lowered = key.lowercased()
        if loweredIndex[lowered] == nil { loweredIndex[lowered] = value }
    }

    let nsHtml = html as NSString
    let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHtml.length))

    guard !matches.isEmpty else { return html }

    var result = html
    // Process matches in reverse so NSRange offsets stay valid.
    for match in matches.reversed() {
        let fullRange = match.range
        let uuidRange = match.range(at: 1)
        guard uuidRange.location != NSNotFound else { continue }

        let uuid = nsHtml.substring(with: uuidRange)
        guard let targetRelPath = noteIdToRelativePath[uuid]
                ?? loweredIndex[uuid.lowercased()] else { continue }

        let relativeLink = relativePathFromSource(currentNoteRelativePath, toTarget: targetRelPath)
        let encoded = relativeLink.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? relativeLink

        // Replace the matched substring using Range<String.Index>
        if let range = Range(fullRange, in: result) {
            result.replaceSubrange(range, with: encoded)
        }
    }

    return result
}

/// Compute a relative file path from `source` to `target`, both relative to a common root.
/// Example: source="iCloud/Work/A.md", target="iCloud/Personal/B.md" -> "../Personal/B.md".
func relativePathFromSource(_ source: String, toTarget target: String) -> String {
    let sourceComponents = source.split(separator: "/").map(String.init)
    let targetComponents = target.split(separator: "/").map(String.init)
    guard !sourceComponents.isEmpty else { return target }

    // Source's directory is sourceComponents without the last element (filename).
    let sourceDir = Array(sourceComponents.dropLast())

    // Find common prefix length
    var common = 0
    while common < sourceDir.count && common < targetComponents.count
          && sourceDir[common] == targetComponents[common] {
        common += 1
    }

    var parts: [String] = []
    parts.append(contentsOf: Array(repeating: "..", count: sourceDir.count - common))
    parts.append(contentsOf: targetComponents.dropFirst(common))
    return parts.isEmpty ? targetComponents.last ?? "" : parts.joined(separator: "/")
}

// MARK: - Shared Export Helpers

/// Detect file extension from magic bytes at the start of data.
func detectFileExtension(from data: Data) -> String? {
    guard data.count >= 4 else { return nil }
    let bytes = [UInt8](data.prefix(8))

    if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return "jpg" }
    if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "png" }
    if bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46 { return "pdf" }
    if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return "gif" }
    if data.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 { return "heic" }

    return nil
}

/// Sanitize a string for use as a filename, replacing invalid characters with underscores.
func sanitizeExportFilename(_ name: String) -> String {
    let invalidCharacters = CharacterSet(charactersIn: "\\/:*?\"<>|")
        .union(.newlines)
        .union(.illegalCharacters)
        .union(.controlCharacters)
    return name.components(separatedBy: invalidCharacters).joined(separator: "_")
}

/// Last-resort name when an account exposes no default folder at all. Only
/// reached on libraries with no ZIDENTIFIER column and no folder named "Notes".
let fallbackNotesFolderName = "Notes"

/// Account directory a note exports under when its account is not in the
/// account list (a note left behind in a deleted account's folder). The GUI
/// tree shows such notes under an account node of the same name.
let unknownAccountName = "Unknown Account"

/// Folder name Recently Deleted notes export under, inside their account.
/// The GUI tree shows them under a folder of the same name.
let recentlyDeletedFolderName = "Recently Deleted"

/// The folder Apple Notes files an account's loose notes into: its default
/// folder. Prefers Apple's "DefaultFolder" ZIDENTIFIER marker so this keeps
/// working on localized libraries where the folder is called "Notizen" or
/// "\u{5907}\u{5FD8}\u{5F55}", and falls back to a root folder literally named
/// "Notes" for older schemas that carry no identifier.
///
/// Candidates are sorted by id so a library with more than one marked folder
/// still resolves to the same folder on every run; export paths and the sync
/// manifest both depend on this being stable.
func defaultNotesFolder(forAccount accountId: String?, in folderLookup: [String: NotesFolder]) -> NotesFolder? {
    guard let accountId, !accountId.isEmpty else { return nil }
    let inAccount = folderLookup.values
        .filter { $0.accountId == accountId }
        .sorted { $0.id < $1.id }

    if let marked = inAccount.first(where: { $0.isDefaultFolder }) {
        return marked
    }
    return inAccount.first { folder in
        folder.name.compare(fallbackNotesFolderName, options: .caseInsensitive) == .orderedSame
            && (folder.parentId == nil || folder.parentId == accountId)
    }
}

/// Join a folder to its ancestors, innermost last. Bounded so a self-parenting
/// or cyclic ZPARENT chain cannot spin forever.
private func folderPath(for folder: NotesFolder, in folderLookup: [String: NotesFolder]) -> String {
    var components: [String] = [sanitizeExportFilename(folder.name)]
    var currentParentId = folder.parentId
    var depth = 0
    while let parentId = currentParentId, let parentFolder = folderLookup[parentId], depth < 64 {
        components.insert(sanitizeExportFilename(parentFolder.name), at: 0)
        currentParentId = parentFolder.parentId
        depth += 1
    }
    return components.joined(separator: "/")
}

/// Folder name a note listing (CLI `list-notes`, MCP `list_notes`) shows for
/// a note. A Recently Deleted note shows "Recently Deleted", as MCP
/// `get_note` and the export do: its stored folder is often hidden and so
/// missing from `folderLookup`, and even when it is not, the note is not in
/// it as far as Apple Notes is concerned. nil when a live note's folder is
/// unknown, so each caller keeps its own placeholder.
func listedFolderName(for note: NotesNote, folderLookup: [String: NotesFolder]) -> String? {
    if note.isDeleted { return recentlyDeletedFolderName }
    return folderLookup[note.folderId]?.name
}

/// Build a relative folder path by walking up the parent folder chain.
func buildExportFolderPath(folderId: String, folderLookup: [String: NotesFolder], accountId: String? = nil, isDeleted: Bool = false) -> String {
    if isDeleted {
        return sanitizeExportFilename(recentlyDeletedFolderName)
    }
    if let folder = folderLookup[folderId] {
        return folderPath(for: folder, in: folderLookup)
    }

    // Unfiled / epoch notes often have a missing or dangling ZFOLDER. Apple
    // Notes shows them in the account's default folder; full and incremental
    // export both do the same rather than inventing an "Unknown Folder".
    if let fallback = defaultNotesFolder(forAccount: accountId, in: folderLookup) {
        return folderPath(for: fallback, in: folderLookup)
    }
    return sanitizeExportFilename(fallbackNotesFolderName)
}

/// Relative directory (account plus folder path) a note belongs in.
func expectedExportDirectory(
    for note: NotesNote,
    accountLookup: [String: String],
    folderLookup: [String: NotesFolder]
) -> String {
    let accountKey = sanitizeExportFilename(accountLookup[note.accountId] ?? unknownAccountName)
    let folderPath = buildExportFolderPath(
        folderId: note.folderId,
        folderLookup: folderLookup,
        accountId: note.accountId,
        isDeleted: note.isDeleted
    )
    return "\(accountKey)/\(folderPath)"
}

/// Drop manifest entries whose files no longer sit where the current resolver
/// would put them, deleting the stale files so the next pass re-exports them in
/// the right place.
///
/// This repairs sync directories written by older versions, which parked
/// unresolvable notes in "Unknown Folder" and then kept overwriting them there
/// forever, and it also picks up notes the user has since moved between folders
/// in Apple Notes. Only the directory is compared: the filename can legitimately
/// differ by a collision suffix such as "Title (2).md".
@discardableResult
func healManifestPaths(
    manifest: inout SyncManifest,
    notes: [NotesNote],
    accountLookup: [String: String],
    folderLookup: [String: NotesFolder],
    outputRoot: URL
) -> [SyncManifest.PrunedNote] {
    var healed: [SyncManifest.PrunedNote] = []
    for note in notes {
        guard let entry = manifest.notes[note.id] else { continue }
        let storedDirectory = (entry.exportedPath as NSString).deletingLastPathComponent
        let expectedDirectory = expectedExportDirectory(
            for: note,
            accountLookup: accountLookup,
            folderLookup: folderLookup
        )
        guard storedDirectory != expectedDirectory else { continue }

        deleteExportedNoteFiles(outputRoot: outputRoot, entry: entry)
        manifest.notes.removeValue(forKey: note.id)
        healed.append(SyncManifest.PrunedNote(noteId: note.id, entry: entry))
    }
    return healed
}

// MARK: - Evernote Limits

/// Evernote's documented ceilings, from Limits.thrift in the EDAM SDK.
enum ENEXLimits {
    /// EDAM_NOTE_CONTENT_LEN_MAX: the ENML content of a single note.
    static let noteContentMax = 5_242_880
    /// EDAM_NOTE_SIZE_MAX_FREE: a whole note including its resources.
    static let noteSizeFreeMax = 26_214_400
    /// EDAM_NOTE_SIZE_MAX_PREMIUM: the same ceiling on a paid plan.
    static let noteSizePaidMax = 209_715_200

    /// A message for a note Evernote may refuse, or nil when it is within the
    /// free-account ceiling. Whether it imports depends on the destination
    /// account, which the exporter cannot know, so this is a warning and not
    /// an error: the file is still written.
    static func oversizeWarning(title: String, byteCount: Int) -> String? {
        guard byteCount > noteSizeFreeMax else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        let free = ByteCountFormatter.string(fromByteCount: Int64(noteSizeFreeMax), countStyle: .file)
        let paid = ByteCountFormatter.string(fromByteCount: Int64(noteSizePaidMax), countStyle: .file)
        if byteCount > noteSizePaidMax {
            return "'\(title)' is \(size), over Evernote's \(paid) per-note limit even on a paid plan. Evernote will refuse it."
        }
        return "'\(title)' is \(size), over Evernote's \(free) per-note limit for free accounts. It needs a paid Evernote plan, which raises the limit to \(paid)."
    }
}

// MARK: - Archive Output

/// Default base name for a single-file (concatenated) export.
let concatenatedFileBaseName = "Exported Notes"

/// Where a single-file export should write.
///
/// `destination` is either the file the user named or a directory to put one
/// in, mirroring how a zip destination is resolved.
func concatenatedExportURL(destination: URL, format: ExportFormat) -> URL {
    destination.pathExtension.lowercased() == format.fileExtension
        ? destination
        : destination.appendingPathComponent("\(concatenatedFileBaseName).\(format.fileExtension)")
}

/// The CSS cap that keeps an image inside a PDF's printable area.
///
/// Derived from the real page size and margins. The CLI used to assume a 36pt
/// top and bottom margin regardless of configuration, so any non-default margin
/// gave it a different cap from the app's.
func imageHeightConstraint(forPDF: Bool, pageSize: CGSize?, margins: NSEdgeInsets?) -> String {
    guard forPDF, let pageSize, let margins else { return "" }
    // 20pt of slack so an image never touches the margin.
    let safeMaxHeight = max(100, pageSize.height - margins.top - margins.bottom - 20)
    return "max-height: \(safeMaxHeight)pt; height: auto;"
}
/// One note paired with where it is written and what it is called there.
typealias NoteExportPlacement = (note: NotesNote, folderURL: URL, folderName: String, accountName: String)

/// Flatten the account → folder → notes hierarchy into export order.
///
/// Sorted, because the hierarchy is a `Dictionary` and its iteration order
/// varies between runs of the same process. That order decided the order of a
/// Single File export and, through `buildInternalLinkPathMap`, which of two
/// notes with the same title got the `(2)` suffix — so an export was not
/// reproducible, and two engines exporting the same library disagreed.
func flattenExportHierarchy(
    _ hierarchy: [String: [String: [NotesNote]]],
    outputRoot: URL
) -> [NoteExportPlacement] {
    var placements: [NoteExportPlacement] = []
    for accountName in hierarchy.keys.sorted() {
        guard let folders = hierarchy[accountName] else { continue }
        let accountURL = outputRoot.appendingPathComponent(sanitizeExportFilename(accountName))
        for folderPath in folders.keys.sorted() {
            guard let folderNotes = folders[folderPath] else { continue }
            let folderURL = accountURL.appendingPathComponent(folderPath)
            for note in folderNotes {
                placements.append((note: note, folderURL: folderURL,
                                   folderName: folderPath, accountName: accountName))
            }
        }
    }
    return placements
}

/// The document used when a note's rich body cannot be generated.
///
/// Both engines had their own version of this — the app a styled document, the
/// CLI a bare one — so every export of a note whose protobuf failed to decode
/// differed between them in HTML, and in TeX, RTF and ENEX, which are all
/// converted from it.
func plaintextFallbackHTMLDocument(plaintext: String) -> String {
    return """
    <html>
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
            body { font-family: -apple-system, system-ui; font-size: 12pt; line-height: 1.6; }
            pre { white-space: pre-wrap; word-wrap: break-word; }
        </style>
    </head>
    <body>
        <pre>\(plaintext.htmlEscaped)</pre>
    </body>
    </html>
    """
}


/// The HTML document a single exported note is wrapped in.
///
/// This existed as two copies that had drifted in ways no one would spot by
/// eye: the app centered the content with `margin: <n> auto` and the CLI did
/// not, so CLI and MCP output was left-aligned. Formatting differences also
/// leaked downstream, because TeX, RTF and ENEX pass whitespace through from
/// the HTML they are converted from.
func noteHTMLDocument(
    title: String,
    created: String,
    modified: String,
    fontFamily: String,
    fontSize: String,
    margin: String,
    imageConstraint: String,
    body: String
) -> String {
    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta name="created" content="\(created)">
        <meta name="modified" content="\(modified)">
        <title>\(title.htmlEscaped)</title>
        <style>
            body {
                font-family: \(fontFamily);
                font-size: \(fontSize);
                max-width: 800px;
                margin: \(margin) auto;
                padding: 0 20px;
                line-height: 1.0;
            }
            /* Remove all spacing around headings and paragraphs */
            h1, h2, h3, h4, h5, h6, p { margin: 0; padding: 0; line-height: 1.0; }
            /* Remove spacing around lists but keep indentation */
            ul, ol { margin: 0; margin-left: 1.5em; padding: 0; padding-left: 0.5em; }
            li { margin: 0; padding: 0; line-height: 1.0; }
            img { max-width: 100%; \(imageConstraint) }
        </style>
    </head>
    <body>
        <div class="content">
            \(body)
        </div>
    </body>
    </html>
    """
}

/// How the intermediate HTML should be generated for a given target format.
///
/// Most formats want exactly what the user configured. Two do not, and the app
/// knew that while the CLI did not: `--format markdown` from the CLI wrote
/// multi-megabyte base64 data URIs into the .md where the app wrote
/// `![](Note (Attachments)/img.jpg)`.
///
/// Exhaustive on purpose: a new format has to state which side it falls on.
func htmlConfiguration(for format: ExportFormat, base: HTMLConfiguration) -> HTMLConfiguration {
    var config = base
    switch format {
    case .txt:
        // Plain text has nowhere to put an image, so building the inline
        // base64 only for the converter to strip it is wasted work.
        config.embedImagesInline = false
        config.linkEmbeddedImages = false
    case .markdown, .anytype:
        // Markdown links the exported file rather than carrying the bytes.
        // Anytype also drops base64 images on import, so linking is the only
        // way its images arrive at all.
        config.embedImagesInline = false
        config.linkEmbeddedImages = true
    case .html, .pdf, .pdfVector, .rtf, .tex, .json, .jsonl, .xml, .csv,
         .opml, .org, .enex, .docx, .odt, .epub:
        break
    }
    return config
}

/// Every file extension this app writes, archives included.
///
/// Used to tell "the user named the output file" from "the user named a
/// directory that happens to contain a dot". Derived rather than listed: the
/// MCP copy of this set was written out by hand as `["zip"]` and silently
/// missed `tar` when the TAR destination was added.
let exportProducedExtensions: Set<String> = Set(ExportFormat.allCases.map(\.fileExtension))
    .union(ExportArchiveFormat.allCases.map(\.fileExtension))

/// The id set that "this note was deleted from Apple Notes" is judged against,
/// or nil when pruning must be skipped this run.
///
/// Pruning deletes exported files, so it is only ever safe against the whole
/// library. When the library could not be read, this returns nil rather than
/// falling back to the current selection: judging deletion against a subset
/// would delete the exported files of every note the user simply did not
/// select this time.
///
/// An empty library also returns nil. A read that comes back empty while a
/// manifest still lists notes is far more likely to be a failed or truncated
/// read than a library whose every note was deleted, and treating it as real
/// would delete every exported file.
func prunePresentNoteIds(libraryNoteIds: Set<String>?, selectedNoteIds: [String]) -> Set<String>? {
    guard let libraryNoteIds, !libraryNoteIds.isEmpty else { return nil }
    return libraryNoteIds.union(selectedNoteIds)
}

/// Best-effort MIME type for a file extension, for embedding a file in a
/// container format that has to declare one. Unknown types fall back to the
/// generic binary type rather than being dropped.
func mimeType(forPathExtension ext: String) -> String {
    guard !ext.isEmpty,
          let type = UTType(filenameExtension: ext.lowercased()),
          let mime = type.preferredMIMEType else {
        return "application/octet-stream"
    }
    return mime
}

/// Attachments the exported HTML links to, read back so they can be carried
/// inside a single-document format instead of as sibling files.
///
/// Only paths the markup actually references are included: an image embedded
/// inline is already a resource, and emitting it again would attach the same
/// bytes to the note twice.
func linkedAttachmentResources(
    linkedIn html: String,
    paths: [String: String],
    outputRoot: URL?
) -> [ENEXResource] {
    guard let outputRoot else { return [] }
    var seen = Set<String>()
    var resources: [ENEXResource] = []

    for relativePath in paths.values.sorted() {
        guard seen.insert(relativePath).inserted else { continue }
        guard html.contains("href=\"\(relativePath.htmlEscaped)\"")
                || html.contains("href=\"\(relativePath)\"") else { continue }

        let fileURL = outputRoot.appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: fileURL) else { continue }

        resources.append(ENEXResource(
            data: data,
            mime: mimeType(forPathExtension: fileURL.pathExtension),
            filename: fileURL.lastPathComponent,
            relativePath: relativePath
        ))
    }
    return resources
}

/// Joins per-note output into the one file a Single File export produces.
///
/// The app and the CLI each had their own copy of this, and they had drifted:
/// the CLI had no case for ENEX (so notes were joined with a Markdown rule
/// inside XML) and applied neither the JSON array nor the CSV header. Both now
/// go through here so a format only has to be described once.
enum ConcatenatedExport {

    /// What goes between two notes. Formats that are a single structured
    /// document get their separator from the syntax; prose formats get a
    /// visible divider.
    static func separator(for format: ExportFormat) -> String {
        switch format {
        case .html, .pdf:
            return "\n<hr style=\"page-break-after: always;\">\n"
        case .markdown:
            return "\n\n---\n\n"
        case .txt:
            return "\n\n" + String(repeating: "=", count: 72) + "\n\n"
        case .rtf:
            return "\n\\page\n"
        case .tex:
            return "\n\n\\newpage\n\n"
        case .json:
            return ",\n"                                    // array elements
        case .org:
            return "\n\n" + String(repeating: "-", count: 72) + "\n\n"
        case .jsonl, .xml, .csv, .opml, .enex:
            return "\n"
        case .pdfVector, .docx, .odt, .epub, .anytype:
            return ""                                       // cannot be joined
        }
    }

    /// The joined notes plus whatever wrapper the format's syntax requires.
    ///
    /// `parts` for ENEX must be `<note>` elements rather than whole documents,
    /// since the `<en-export>` root is added here exactly once.
    /// Exhaustive on purpose, and for the same reason as `separator(for:)`: a
    /// format that needs a document wrapper must not get one by omission. This
    /// is the shape that let concatenated ENEX ship as several XML documents
    /// glued together.
    static func assemble(_ parts: [String], format: ExportFormat) -> String {
        let joined = parts.joined(separator: separator(for: format))
        switch format {
        case .json:
            return "[\n" + joined + "\n]"
        case .csv:
            return NotesNote.csvHeader() + "\n" + joined
        case .enex:
            return ENEXDocument.wrap(joined)
        case .xml:
            return XMLNotesDocument.wrap(joined)
        case .opml:
            return OPMLDocument.wrap(joined)
        case .html, .txt, .markdown, .rtf, .tex, .jsonl,
             .org:
            return joined                       // no wrapper: notes just abut
        case .pdf, .pdfVector, .docx, .odt, .epub, .anytype:
            return joined                       // never concatenated; see supportsConcatenation
        }
    }
}

/// Default root name for an archive export: both the folder inside the archive
/// and the archive itself when the user has not named one.
let exportArchiveRootName = "Apple Notes Export"

/// Archive containers the exporter can deliver.
enum ExportArchiveFormat: String, CaseIterable {
    case zip
    case tar

    var fileExtension: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP Archive"
        case .tar: return "TAR Archive"
        }
    }

    var systemImage: String {
        switch self {
        case .zip: return "doc.zipper"
        case .tar: return "shippingbox"
        }
    }
}

/// Write `sourceURL` (a directory) into an archive at `destinationURL`.
func createArchive(_ format: ExportArchiveFormat, at sourceURL: URL, to destinationURL: URL) throws {
    switch format {
    case .zip: try zipDirectory(at: sourceURL, to: destinationURL)
    case .tar: try tarDirectory(at: sourceURL, to: destinationURL)
    }
}

/// Tar `sourceURL` (a directory) to `destinationURL`.
///
/// Uses bsdtar with -C so the archive contains the folder itself rather than an
/// absolute path, matching the layout the zip export produces. tar records each
/// entry's modification time, so the note dates the exporter stamps on every
/// file survive being unpacked.
func tarDirectory(at sourceURL: URL, to destinationURL: URL) throws {
    if FileManager.default.fileExists(atPath: destinationURL.path) {
        try FileManager.default.removeItem(at: destinationURL)
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = [
        "-cf", destinationURL.path,
        "-C", sourceURL.deletingLastPathComponent().path,
        sourceURL.lastPathComponent
    ]
    let errorPipe = Pipe()
    process.standardError = errorPipe
    process.standardOutput = Pipe()

    try process.run()
    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        let detail = String(data: errorData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw NSError(domain: "AppleNotesExporter", code: Int(process.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: detail.isEmpty
                ? "tar exited with status \(process.terminationStatus)."
                : "tar failed: \(detail)"
        ])
    }
}

/// Zip `sourceURL` (a directory) to `destinationURL`.
///
/// The archive holds one root folder named after `sourceURL`, the layout
/// Finder's "Compress" produces. Synchronous and throwing: the caller needs to
/// know whether the artifact was actually written before it reports success
/// and deletes the staging directory.
///
/// This used NSFileCoordinator's .forUploading intent until it turned out to
/// shift dates. A ZIP entry's DOS date and time is local time with no zone.
/// .forUploading stores the UTC time only in an Info-ZIP 0x5455 extended
/// timestamp, which `ditto -x -k` ignores; ditto then reads the DOS time as
/// standard time, so a file modified during daylight saving time came back
/// an hour late. `ditto -c -k` avoids that but writes no ZIP64 records, which
/// breaks archives over 4 GB for every other unzipper. StreamingZIPWriter
/// writes both UTC fields and ZIP64, streams to disk, and records folder
/// entries, so the folder dates the exporter sets survive as well.
func zipDirectory(at sourceURL: URL, to destinationURL: URL) throws {
    // Build the archive under a hidden name next to the destination and rename it
    // into place only once it is complete. A failed or killed export then never
    // leaves a truncated file under the final name, and an archive already there
    // survives until the new one is ready to replace it.
    let partialURL = destinationURL.deletingLastPathComponent()
        .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).partial")
    do {
        try StreamingZIPWriter().archiveDirectory(at: sourceURL, to: partialURL)
        guard rename(partialURL.path, destinationURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey:
                    "Could not move the archive to \(destinationURL.path): \(String(cString: strerror(errno))).",
            ])
        }
    } catch {
        try? FileManager.default.removeItem(at: partialURL)
        throw error
    }
}

/// A path in `directory` that collides with nothing already there.
func uniqueExportURL(in directory: URL, baseName: String, extension ext: String?) -> URL {
    func candidate(_ name: String) -> URL {
        let url = directory.appendingPathComponent(name)
        return ext.map { url.appendingPathExtension($0) } ?? url
    }
    var url = candidate(baseName)
    var counter = 2
    while FileManager.default.fileExists(atPath: url.path), counter <= 1000 {
        url = candidate("\(baseName) (\(counter))")
        counter += 1
    }
    return url
}

/// Resolve where a zip export should stage its files and write its archive.
///
/// `destination` is either the archive the user named or a folder to put one
/// in. The archive's own name becomes the root folder inside it.
func archiveExportLocations(destination: URL, format: ExportArchiveFormat = .zip) -> (staging: URL, archive: URL) {
    let archive = destination.pathExtension.lowercased() == format.fileExtension
        ? destination
        : uniqueExportURL(in: destination, baseName: exportArchiveRootName, extension: format.fileExtension)
    let rootName = archive.deletingPathExtension().lastPathComponent
    let staging = uniqueExportURL(
        in: archive.deletingLastPathComponent(), baseName: rootName, extension: nil
    )
    return (staging, archive)
}

/// Generate a unique filename by appending a counter suffix if a collision exists.
func generateUniqueExportFilename(baseName: String, extension ext: String, inDirectory directory: URL) -> String {
    let initial = "\(baseName).\(ext)"
    // HTML exports write index.html as a folder listing; never let a note claim that name.
    let reserved = ext.lowercased() == "html" && initial.lowercased() == "index.html"
    if !reserved && !FileManager.default.fileExists(atPath: directory.appendingPathComponent(initial).path) {
        return initial
    }
    var counter = 2
    while counter <= 10000 {
        let candidate = "\(baseName) (\(counter)).\(ext)"
        if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            return candidate
        }
        counter += 1
    }
    return "\(baseName)_\(UUID().uuidString).\(ext)"
}

/// Key under which two filenames count as the same file on a default macOS volume:
/// case-insensitive and Unicode-normalization-insensitive.
func exportFilenameKey(_ filename: String) -> String {
    filename.precomposedStringWithCanonicalMapping.lowercased()
}

/// Split a filename into name and extension at the last dot.
func splitExportFilename(_ filename: String) -> (name: String, ext: String) {
    if let lastDot = filename.lastIndex(of: "."), lastDot != filename.startIndex {
        return (String(filename[..<lastDot]), String(filename[filename.index(after: lastDot)...]))
    }
    return (filename, "")
}

/// Set file creation and modification timestamps.
func setExportFileTimestamps(_ fileURL: URL, creationDate: Date, modificationDate: Date) throws {
    try FileManager.default.setAttributes([
        .creationDate: creationDate,
        .modificationDate: modificationDate
    ], ofItemAtPath: fileURL.path)
}

/// Set folder timestamps based on the oldest creation and latest modification dates of notes within.
func setExportFolderTimestamps(hierarchy: [String: [String: [NotesNote]]], outputURL: URL) throws {
    for (accountName, folders) in hierarchy {
        let accountURL = outputURL.appendingPathComponent(sanitizeExportFilename(accountName))
        var accountOldest: Date?
        var accountLatest: Date?

        for (folderPath, notes) in folders {
            guard !notes.isEmpty else { continue }
            let folderURL = accountURL.appendingPathComponent(folderPath)
            let oldest = notes.map { $0.creationDate }.min() ?? Date()
            let latest = notes.map { $0.modificationDate }.max() ?? Date()
            try setExportFileTimestamps(folderURL, creationDate: oldest, modificationDate: latest)
            if accountOldest == nil || oldest < accountOldest! { accountOldest = oldest }
            if accountLatest == nil || latest > accountLatest! { accountLatest = latest }
        }
        if let o = accountOldest, let l = accountLatest {
            try setExportFileTimestamps(accountURL, creationDate: o, modificationDate: l)
        }
    }
}

/// Attachment UTI prefixes that represent inline/non-file content (not exported as files).
let nonFileAttachmentPrefixes: [String] = [
    "com.apple.notes.table",
    "com.apple.notes.inlinetextattachment",
    "com.apple.notes.inlinehashtagattachment",
    "com.apple.notes.inlinementionattachment",
    "public.url"
]

/// Split comma-separated CLI tokens, also flattening repeated --folder values.
func parseListArgument(_ values: [String]) -> [String] {
    values.flatMap { raw in
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }.filter { !$0.isEmpty }
}

func parseListArgument(_ value: String?) -> [String] {
    guard let value else { return [] }
    return parseListArgument([value])
}

/// True when a filter refers to Apple Notes' Recently Deleted folder.
func isRecentlyDeletedFolderName(_ name: String) -> Bool {
    name.compare(recentlyDeletedFolderName, options: .caseInsensitive) == .orderedSame
}

/// Folder IDs matching `filters` (comma-separated or repeated).
/// Default match is exact folder id or case-insensitive exact name.
/// `matchContains` restores substring matching. Descendants are included unless disabled.
/// With `matchNames` off only exact ids match (used for hidden folders).
func matchingFolderIds(
    filters: [String],
    folders: [NotesFolder],
    matchContains: Bool = false,
    includeDescendants: Bool = true,
    matchNames: Bool = true
) -> Set<String> {
    let tokens = parseListArgument(filters)
    guard !tokens.isEmpty else { return [] }

    var matched: Set<String> = []
    for token in tokens {
        if isRecentlyDeletedFolderName(token) { continue }
        let lowered = token.lowercased()
        let hits = folders.filter { folder in
            folder.id.caseInsensitiveCompare(token) == .orderedSame
                || (matchNames && folder.name.compare(token, options: .caseInsensitive) == .orderedSame)
                || (matchNames && matchContains && folder.name.lowercased().contains(lowered))
        }
        for folder in hits { matched.insert(folder.id) }
    }

    guard !matched.isEmpty else { return matched }
    guard includeDescendants else { return matched }

    var childrenByParent: [String: [String]] = [:]
    for folder in folders {
        if let parent = folder.parentId {
            childrenByParent[parent, default: []].append(folder.id)
        }
    }

    var stack = Array(matched)
    while let current = stack.popLast() {
        for child in childrenByParent[current] ?? [] {
            if matched.insert(child).inserted {
                stack.append(child)
            }
        }
    }
    return matched
}

func matchingFolderIds(filter: String, folders: [NotesFolder]) -> Set<String> {
    matchingFolderIds(filters: [filter], folders: folders, matchContains: false, includeDescendants: true)
}

/// Folder filters the user asked for that match no folder in the library.
///
/// An empty match set is indistinguishable from "no filter requested" once it
/// reaches `selectedNotes`, so a mistyped `--folder` would otherwise select the
/// whole library instead of nothing. Callers use this to fail loudly instead.
/// Recently Deleted is never in the folder list (on stores that keep it as a
/// folder row, that row is hidden), so it never counts as unmatched. Nor does
/// the id of a folder in `hiddenFolders` (see `hiddenFolderFilters`).
func unmatchedFolderFilters(
    filters: [String],
    folders: [NotesFolder],
    matchContains: Bool = false,
    hiddenFolders: [NotesFolder] = []
) -> [String] {
    parseListArgument(filters).filter { token in
        if isRecentlyDeletedFolderName(token) { return false }
        if hiddenFolders.contains(where: { $0.id.caseInsensitiveCompare(token) == .orderedSame }) {
            return false
        }
        return !folderFilterMatchesShownFolder(token, folders: folders, matchContains: matchContains)
    }
}

private func folderFilterMatchesShownFolder(_ token: String, folders: [NotesFolder], matchContains: Bool) -> Bool {
    let lowered = token.lowercased()
    return folders.contains { folder in
        folder.id.caseInsensitiveCompare(token) == .orderedSame
            || folder.name.compare(token, options: .caseInsensitive) == .orderedSame
            || (matchContains && folder.name.lowercased().contains(lowered))
    }
}

/// Folder filters that name a hidden folder (one `list-folders
/// --include-hidden` prints) by id and match no shown folder. Hidden folders
/// are matched by id only, so a filter by name never reaches into them.
///
/// The notes of a hidden folder are Recently Deleted notes. Callers accept
/// these filters when deleted notes are included and otherwise fail with
/// `hiddenFolderFilterMessage`, instead of reporting an unknown folder.
func hiddenFolderFilters(
    filters: [String],
    folders: [NotesFolder],
    hiddenFolders: [NotesFolder],
    matchContains: Bool = false
) -> [String] {
    parseListArgument(filters).filter { token in
        !isRecentlyDeletedFolderName(token)
            && !folderFilterMatchesShownFolder(token, folders: folders, matchContains: matchContains)
            && hiddenFolders.contains { $0.id.caseInsensitiveCompare(token) == .orderedSame }
    }
}

/// Error for folder filters naming hidden folders while deleted notes are
/// not included. `remedy` names the option that includes them on the
/// calling surface (a CLI flag, an MCP argument or a Shortcuts parameter).
func hiddenFolderFilterMessage(_ tokens: [String], remedy: String) -> String {
    let names = tokens.map { "'\($0)'" }.joined(separator: ", ")
    let single = tokens.count == 1
    let subject = single ? "Folder \(names) is" : "Folders \(names) are"
    return "\(subject) hidden in Apple Notes (a deleted folder, a folder inside one, "
        + "a folder of a deleted account, or Recently Deleted), so \(single ? "its" : "their") notes count as "
        + "Recently Deleted notes. \(remedy) to select them."
}

/// Apply CLI/MCP/Shortcuts note selection. `hiddenFolders` lets a filter
/// name a hidden folder by id; its notes (all Recently Deleted) are selected
/// only when deleted notes are kept.
func applyNoteSelection(
    notes: [NotesNote],
    folders: [NotesFolder],
    folderFilters: [String],
    matchContains: Bool,
    includeSubfolders: Bool,
    includeDeleted: Bool,
    noteIds: [String],
    hiddenFolders: [NotesFolder] = []
) -> [NotesNote] {
    let tokens = parseListArgument(folderFilters)
    let wantsTrash = tokens.contains { isRecentlyDeletedFolderName($0) }
    let keepDeleted = includeDeleted || wantsTrash
    var folderIds = matchingFolderIds(
        filters: tokens,
        folders: folders,
        matchContains: matchContains,
        includeDescendants: includeSubfolders
    )
    if keepDeleted && !hiddenFolders.isEmpty {
        folderIds.formUnion(matchingFolderIds(
            filters: hiddenFolderFilters(filters: tokens, folders: folders,
                                         hiddenFolders: hiddenFolders, matchContains: matchContains),
            folders: hiddenFolders,
            includeDescendants: includeSubfolders,
            matchNames: false
        ))
    }
    return selectedNotes(
        from: notes,
        folderIds: folderIds,
        noteIds: Set(parseListArgument(noteIds)),
        includeDeleted: keepDeleted,
        selectAllTrash: wantsTrash
    )
}

/// Apply CLI/MCP note selection: listed note ids UNION notes in matching folders.
/// `includeDeleted` keeps Recently Deleted notes in the pool.
/// `selectAllTrash` is set when a filter is the Recently Deleted folder.
func selectedNotes(
    from notes: [NotesNote],
    folderIds: Set<String>,
    noteIds: Set<String>,
    includeDeleted: Bool,
    selectAllTrash: Bool
) -> [NotesNote] {
    if selectAllTrash && folderIds.isEmpty && noteIds.isEmpty {
        return notes.filter(\.isDeleted)
    }

    return notes.filter { note in
        if !includeDeleted && note.isDeleted { return false }

        if folderIds.isEmpty && noteIds.isEmpty {
            return true
        }
        if !noteIds.isEmpty && noteIds.contains(note.id) {
            return true
        }
        if note.isDeleted {
            if selectAllTrash { return true }
            return !folderIds.isEmpty && folderIds.contains(note.folderId)
        }
        return !folderIds.isEmpty && folderIds.contains(note.folderId)
    }
}

/// Directory and HTML-relative prefix for a note's attachments.
func attachmentExportLocation(
    sharedDump: Bool,
    outputRoot: URL,
    noteDirectory: URL,
    noteBaseName: String,
    filename: String
) -> (directory: URL, relativePath: String) {
    if !sharedDump {
        let dir = noteDirectory.appendingPathComponent("\(noteBaseName) (Attachments)")
        return (dir, "\(noteBaseName) (Attachments)/\(filename)")
    }

    let rootPath = outputRoot.standardizedFileURL.path
    let dirPath = noteDirectory.standardizedFileURL.path
    let relDir: String
    if dirPath == rootPath {
        relDir = ""
    } else if dirPath.hasPrefix(rootPath + "/") {
        relDir = String(dirPath.dropFirst(rootPath.count + 1))
    } else {
        relDir = ""
    }

    var attRel = "Attachments"
    if !relDir.isEmpty { attRel += "/\(relDir)" }
    attRel += "/\(noteBaseName)/\(filename)"

    let noteRel = relDir.isEmpty ? "note.ext" : "\(relDir)/note.ext"
    let href = relativePathFromSource(noteRel, toTarget: attRel)
    let dir = outputRoot.appendingPathComponent(
        attRel.split(separator: "/").dropLast().map(String.init).joined(separator: "/"),
        isDirectory: true
    )
    return (dir, href)
}

// MARK: - Attachment Export

/// One thing that happened while writing a note's attachments.
///
/// The exporter decides *what* happened and how it reads; each surface decides
/// where it goes and at what threshold. Returning a buffer rather than taking a
/// log closure is deliberate: the app's log is `@MainActor`, so a closure could
/// only reach it by hopping, which would reorder these lines against the note's
/// own. Draining the buffer at the call site preserves the original ordering.
struct AttachmentExportEvent {
    enum Severity { case info, warning }
    let severity: Severity
    let message: String
}

struct AttachmentExportResult {
    /// Attachment id, and each gallery child id, to a path relative to the note.
    var paths: [String: String] = [:]
    /// In the order they occurred.
    var events: [AttachmentExportEvent] = []
    /// Attachments that could not be written. Already counted on the tracker.
    var failures: Int = 0
}

/// Write a note's file attachments to disk and report where they landed.
///
/// The app, the CLI, the MCP server and the Shortcuts action all export
/// attachments through here. This used to exist as four separate copies, and
/// they drifted: the CLI's had no gallery expansion at all, so every gallery in
/// a CLI, MCP or Shortcuts export silently lost its images.
///
/// Nothing here is isolated, so the file I/O runs off the main thread even when
/// the app calls it.
func exportNoteAttachments(
    _ attachments: [NotesAttachment],
    toDirectory directory: URL,
    outputRoot: URL,
    noteBaseName: String,
    noteTitle: String,
    creationDate: Date,
    modificationDate: Date,
    sharedAttachmentsFolder: Bool,
    repository: NotesRepository,
    tracker: ExportProgressTracker? = nil
) async throws -> AttachmentExportResult {
    var result = AttachmentExportResult()

    let fileAttachments = filterFileAttachments(attachments)
    guard !fileAttachments.isEmpty else { return result }

    let attachmentsURL = attachmentExportLocation(
        sharedDump: sharedAttachmentsFolder,
        outputRoot: outputRoot,
        noteDirectory: directory,
        noteBaseName: noteBaseName,
        filename: "placeholder"
    ).directory
    try FileManager.default.createDirectory(at: attachmentsURL, withIntermediateDirectories: true)

    // One place to resolve collisions, so a fix cannot reach only half the
    // branches again. The extension fallback matters: a base name with no
    // extension previously became "name (2)." with a trailing dot.
    var usedFilenames: [String: Int] = [:]
    func claim(_ base: String) -> String {
        guard let count = usedFilenames[base] else {
            usedFilenames[base] = 1
            return base
        }
        usedFilenames[base] = count + 1
        let (name, ext) = splitExportFilename(base)
        return "\(name) (\(count + 1)).\(ext.isEmpty ? "bin" : ext)"
    }

    func write(_ data: Data, as filename: String) throws -> String {
        let loc = attachmentExportLocation(
            sharedDump: sharedAttachmentsFolder,
            outputRoot: outputRoot,
            noteDirectory: directory,
            noteBaseName: noteBaseName,
            filename: filename
        )
        try FileManager.default.createDirectory(at: loc.directory, withIntermediateDirectories: true)
        let fileURL = loc.directory.appendingPathComponent(filename)
        try data.write(to: fileURL)
        do {
            try setExportFileTimestamps(fileURL, creationDate: creationDate, modificationDate: modificationDate)
        } catch {
            // The bytes are on disk and correct; only the dates are wrong. That
            // is not worth failing the whole note over, which is what throwing
            // from here used to do.
            result.events.append(AttachmentExportEvent(
                severity: .warning,
                message: "Could not set timestamps on \(filename): \(error.localizedDescription)"
            ))
        }
        return loc.relativePath
    }

    for attachment in fileAttachments {
        try Task.checkCancellation()

        // A gallery is a container and holds no bytes of its own, so asking the
        // parser for its data fails by design; it has to be expanded.
        if attachment.typeUTI == "com.apple.notes.gallery" {
            do {
                let children = try await repository.fetchGalleryChildren(
                    galleryId: attachment.id, accountId: nil)
                for child in children {
                    let ext = child.filename.flatMap { fn in
                        fn.components(separatedBy: ".").last.flatMap { e in e.count <= 5 && e != fn ? e : nil }
                    } ?? child.uti.flatMap { NotesAttachment(id: child.id, typeUTI: $0, filename: nil).fileExtension }
                      ?? detectFileExtension(from: child.data)
                      ?? "jpg"
                    let filename = claim(child.filename ?? "\(child.id).\(ext)")
                    let relativePath = try write(child.data, as: filename)

                    result.paths[child.id] = relativePath
                    // The note's markup refers to the container, not the
                    // children, so point it at the first one.
                    if result.paths[attachment.id] == nil {
                        result.paths[attachment.id] = relativePath
                    }
                    result.events.append(AttachmentExportEvent(
                        severity: .info,
                        message: "✓ Exported attachment: \(filename) for note '\(noteTitle)'"
                    ))
                }
            } catch {
                result.failures += 1
                await tracker?.attachmentFailed()
                result.events.append(AttachmentExportEvent(
                    severity: .warning,
                    message: "✗ Gallery expansion failed for \(attachment.id): \(error.localizedDescription)"
                ))
                Logger.noteExport.warning(
                    "Gallery expansion failed for \(attachment.id, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
            continue
        }

        do {
            let data = try await repository.fetchAttachment(id: attachment.id)

            let baseFilename: String
            if let filename = attachment.filename {
                baseFilename = filename
            } else if let fetched = await repository.fetchAttachmentFilename(id: attachment.id) {
                baseFilename = fetched
            } else {
                let ext = attachment.fileExtension ?? detectFileExtension(from: data) ?? "bin"
                baseFilename = "\(attachment.id).\(ext)"
            }

            let filename = claim(baseFilename)
            result.paths[attachment.id] = try write(data, as: filename)
            result.events.append(AttachmentExportEvent(
                severity: .info,
                message: "✓ Exported attachment: \(filename) for note '\(noteTitle)'"
            ))
        } catch {
            result.failures += 1
            await tracker?.attachmentFailed()
            let details = attachmentFailureDetails(attachment, noteTitle: noteTitle, error: error)
            result.events.append(AttachmentExportEvent(
                severity: .warning,
                message: "✗ Failed to export attachment - \(details)"
            ))
            Logger.noteExport.warning("Failed to export attachment: \(details, privacy: .public)")
            // Carry on; one bad attachment must not cost the others.
        }
    }

    do {
        try setExportFileTimestamps(attachmentsURL, creationDate: creationDate, modificationDate: modificationDate)
    } catch {
        result.events.append(AttachmentExportEvent(
            severity: .warning,
            message: "Could not set timestamps on the attachments folder: \(error.localizedDescription)"
        ))
    }

    return result
}

/// Everything known about a failed attachment, for the export log.
private func attachmentFailureDetails(
    _ attachment: NotesAttachment, noteTitle: String, error: Error
) -> String {
    var details = [
        "Attachment ID: \(attachment.id)",
        "Type: \(attachment.typeUTI)",
        "Note: '\(noteTitle)'"
    ]
    if let filename = attachment.filename { details.append("Filename: \(filename)") }
    details.append("Error: \(error.localizedDescription)")

    let nsError = error as NSError
    details.append("Domain: \(nsError.domain)")
    details.append("Code: \(nsError.code)")
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
        details.append("Underlying: \(underlying.localizedDescription)")
    }
    return details.joined(separator: ", ")
}

/// Marker comment written into generated folder index.html files so a later
/// export can tell them apart from a note that happened to be titled "index".
let htmlFolderIndexMarker = "apple-notes-exporter-folder-index"

/// Write an `index.html` listing in each directory under `root` that contains
/// exported HTML notes or subfolders. Skips `* (Attachments)` directories.
func writeHTMLFolderIndexes(underRoot root: URL) throws {
    let fm = FileManager.default
    var dirs: [URL] = [root]
    let keys: [URLResourceKey] = [.isDirectoryKey]
    if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { continue }
            if url.lastPathComponent.hasSuffix(" (Attachments)") || url.lastPathComponent == "Attachments" {
                enumerator.skipDescendants()
                continue
            }
            dirs.append(url)
        }
    }
    dirs.sort { $0.path.split(separator: "/").count > $1.path.split(separator: "/").count }
    for dir in dirs {
        try writeHTMLFolderIndex(inFolder: dir)
    }
}

/// Write a single folder's `index.html` listing sibling HTML notes and subfolders.
func writeHTMLFolderIndex(inFolder folderURL: URL) throws {
    let fm = FileManager.default
    let contents = (try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []

    var subfolders: [URL] = []
    var notes: [URL] = []
    for url in contents {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if values?.isDirectory == true {
            if !url.lastPathComponent.hasSuffix(" (Attachments)") && url.lastPathComponent != "Attachments" {
                subfolders.append(url)
            }
            continue
        }
        if url.pathExtension.lowercased() == "html" && url.lastPathComponent.lowercased() != "index.html" {
            notes.append(url)
        }
    }

    let indexURL = folderURL.appendingPathComponent("index.html")
    if fm.fileExists(atPath: indexURL.path),
       let existing = try? String(contentsOf: indexURL, encoding: .utf8),
       !existing.contains(htmlFolderIndexMarker) {
        // A note was exported as index.html (older builds). Move it aside.
        let renamed = generateUniqueExportFilename(baseName: "index", extension: "html", inDirectory: folderURL)
        try fm.moveItem(at: indexURL, to: folderURL.appendingPathComponent(renamed))
        notes.append(folderURL.appendingPathComponent(renamed))
    }

    notes.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    subfolders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

    guard !notes.isEmpty || !subfolders.isEmpty else { return }

    func href(_ filename: String) -> String {
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        return encoded.htmlEscaped
    }

    var items: [String] = []
    for sub in subfolders {
        let name = sub.lastPathComponent.htmlEscaped
        items.append("    <li><a href=\"\(href(sub.lastPathComponent))/index.html\">\(name)/</a></li>")
    }
    for note in notes {
        let name = note.deletingPathExtension().lastPathComponent.htmlEscaped
        items.append("    <li><a href=\"\(href(note.lastPathComponent))\">\(name)</a></li>")
    }

    let folderName = folderURL.lastPathComponent.htmlEscaped
    let html = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="UTF-8">
      <title>\(folderName)</title>
      <!-- \(htmlFolderIndexMarker) -->
      <style>
        body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; margin: 2em; line-height: 1.5; }
        h1 { font-size: 1.4em; }
        ul { padding-left: 1.2em; }
      </style>
    </head>
    <body>
      <h1>\(folderName)</h1>
      <ul>
    \(items.joined(separator: "\n"))
      </ul>
    </body>
    </html>
    """
    try html.write(to: indexURL, atomically: true, encoding: .utf8)
}

/// Filter attachments to only include exportable file attachments.
func filterFileAttachments(_ attachments: [NotesAttachment]) -> [NotesAttachment] {
    attachments.filter { attachment in
        !nonFileAttachmentPrefixes.contains { attachment.typeUTI.hasPrefix($0) }
    }
}

/// Create a copy of a NotesNote with a replaced htmlBody.
func noteWithHTML(_ note: NotesNote, html: String) -> NotesNote {
    NotesNote(
        id: note.id, title: note.title, plaintext: note.plaintext,
        htmlBody: html, creationDate: note.creationDate,
        modificationDate: note.modificationDate, folderId: note.folderId,
        accountId: note.accountId, attachments: note.attachments,
        identifier: note.identifier,
        isDeleted: note.isDeleted
    )
}

// MARK: - Vector handwriting export

/// UTIs whose attachment content lives in a paper bundle rather than in Media.
/// Only these can be redrawn as vector art; a `com.apple.drawing` sketch from
/// an older Notes version stores its strokes elsewhere and still falls back to
/// the ordinary PDF pipeline.
let paperAttachmentUTIs: Set<String> = ["com.apple.paper"]

/// Write a note's handwriting to `url` as a vector PDF.
///
/// Returns the page count, or nil when the note carries nothing this path can
/// draw -- a typed note, or one whose bundle is missing because Notes has not
/// synced it down. Callers fall back to the ordinary PDF export in that case,
/// choosing Vector PDF for a whole folder still exports the typed notes in it.
func writePaperVectorPDF(for note: NotesNote,
                         to url: URL,
                         configuration: PDFVectorConfiguration) throws -> Int? {
    let paperAttachments = note.attachments.filter { paperAttachmentUTIs.contains($0.typeUTI) }
    guard !paperAttachments.isEmpty else { return nil }

    var documents: [PaperDocument] = []
    for attachment in paperAttachments {
        guard let bundleURL = PaperBundleLocator.bundleURL(forAttachmentID: attachment.id) else { continue }
        // One unreadable canvas must not lose the others in the same note.
        guard let reader = try? PaperBundleReader(bundleURL: bundleURL),
              let document = try? reader.read(), !document.isEmpty else { continue }
        documents.append(document)
    }
    guard !documents.isEmpty else { return nil }

    return try PaperVectorPDF.write(documents,
                                    to: url,
                                    title: note.title,
                                    options: configuration.renderOptions())
}

/// Generate text content for a note in the given format.
/// Render one note as text in the given format.
///
/// `concatenating` matters only for ENEX, where a Single File export needs the
/// bare `<note>` element so every note can share one `<en-export>` root.
/// `attachmentResources` carries file attachments that should travel inside the
/// .enex instead of being linked as sibling files.
func generateExportTextContent(
    for note: NotesNote,
    format: ExportFormat,
    folderName: String?,
    accountName: String?,
    concatenating: Bool = false,
    attachmentResources: [ENEXResource] = [],
    rtfFontFamily: String = "Helvetica",
    rtfFontSize: Double = 12,
    latexTemplate: String = LaTeXConfiguration.defaultTemplate
) -> String {
    switch format {
    case .html:     return note.htmlBody ?? ""
    case .txt:      return note.toPlainText()
    case .markdown: return note.toMarkdown()
    case .anytype:  return note.toAnytypeMarkdown(folderPath: folderName, accountName: accountName)
    case .rtf:      return note.toRTF(fontFamily: rtfFontFamily, fontSize: rtfFontSize)
    case .tex:      return note.toLatex(template: latexTemplate)
    case .json:     return note.toJSON(folderName: folderName, accountName: accountName)
    case .jsonl:    return note.toJSONL(folderName: folderName, accountName: accountName)
    case .xml:
        return concatenating
            ? note.toXMLNoteElement(folderName: folderName, accountName: accountName)
            : note.toXML(folderName: folderName, accountName: accountName)
    case .csv:      return note.toCSV(folderName: folderName, accountName: accountName)
    case .opml:
        return concatenating ? note.toOPMLOutline() : note.toOPML()
    case .org:      return note.toOrg()
    case .enex:
        return concatenating
            ? note.toENEXNoteElement(attachmentResources: attachmentResources)
            : note.toENEX(attachmentResources: attachmentResources)
    case .pdf, .pdfVector, .docx, .odt, .epub:
        fatalError("Format \(format.rawValue) should not use generateExportTextContent()")
    }
}

// MARK: - Export time estimate

/// Estimates the time left in an export from how fast work is getting done.
///
/// Two things make it better than notes-done over time-elapsed:
///
/// - It counts work, not notes. Each note gets a cost from what is known
///   before it is exported (its attachments, weighted by type), so a run of
///   photo-heavy notes ahead raises the estimate before the export reaches
///   them, and a run of plain text notes lowers it.
/// - It uses the recent rate, not the average since the start. Throughput is
///   an exponentially weighted moving average with a time constant of about
///   ten seconds, so a slowdown or speed-up shows within seconds.
///
/// The shown value is steadied: it changes at most once a second, drops
/// straight to a lower estimate, and climbs only part of the way toward a
/// higher one, so one heavy note does not make it jump.
struct ExportTimeEstimator {
    /// Rate samples are taken over at least this long.
    static let sampleInterval: TimeInterval = 0.5
    /// Time constant of the moving average.
    static let timeConstant: TimeInterval = 10
    /// How often the shown estimate may change.
    static let displayInterval: TimeInterval = 1
    /// Fraction of a rise in the estimate that is shown at each update.
    static let riseFactor = 0.3

    let totalWork: Double
    private(set) var doneWork: Double = 0
    private(set) var doneNotes = 0

    private var rate: Double?
    private var lastSample: (time: TimeInterval, work: Double) = (0, 0)
    private var shown: (time: TimeInterval, seconds: TimeInterval)?

    init(totalWork: Double) {
        self.totalWork = max(totalWork, 0)
    }

    /// Relative cost of exporting a note. Text is 1; attachments add by
    /// type, image conversion (HEIC to JPEG) being the slowest. Without
    /// attachments only their placeholders are rendered, which is cheap.
    static func cost(of note: NotesNote, includeAttachments: Bool) -> Double {
        note.attachments.reduce(1) { total, attachment in
            guard includeAttachments else { return total + 0.2 }
            let uti = attachment.typeUTI.lowercased()
            if uti.contains("heic") || uti.contains("heif") { return total + 6 }
            if uti.hasPrefix("public.") && (uti.contains("jpeg") || uti.contains("png")
                || uti.contains("image") || uti.contains("tiff") || uti.contains("gif")) {
                return total + 3
            }
            if uti.contains("pdf") || uti.contains("movie") || uti.contains("video")
                || uti.contains("audio") || uti.contains("mpeg") {
                return total + 4
            }
            return total + 1.5
        }
    }

    /// Record a finished note. `elapsed` is seconds since the first note
    /// started.
    mutating func noteFinished(cost: Double, elapsed: TimeInterval) {
        doneWork += cost
        doneNotes += 1
        let interval = elapsed - lastSample.time
        guard interval >= Self.sampleInterval else { return }
        let sample = (doneWork - lastSample.work) / interval
        if let current = rate {
            let weight = 1 - exp(-interval / Self.timeConstant)
            rate = current + weight * (sample - current)
        } else {
            // First sample: the average so far, which is all there is.
            rate = doneWork / max(elapsed, Self.sampleInterval)
        }
        lastSample = (elapsed, doneWork)
    }

    /// Seconds left, or nil while there is too little to go on: fewer than
    /// three notes or two seconds in, or the export finished.
    mutating func remaining(elapsed: TimeInterval) -> TimeInterval? {
        guard doneNotes >= 3, elapsed >= 2, doneWork < totalWork else { return nil }
        let currentRate = rate ?? doneWork / elapsed
        guard currentRate > 0 else { return nil }
        let estimate = (totalWork - doneWork) / currentRate

        guard let previous = shown else {
            shown = (elapsed, estimate)
            return estimate
        }
        // What the last shown value has counted down to by now.
        let projected = max(previous.seconds - (elapsed - previous.time), 0)
        guard elapsed - previous.time >= Self.displayInterval else { return projected }
        let next = estimate <= projected ? estimate : projected + Self.riseFactor * (estimate - projected)
        shown = (elapsed, next)
        return next
    }

    /// "a few seconds", "about 40 sec", "about 4 min", "about 1 hr 20 min".
    static func describe(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<10:
            return "a few seconds"
        case ..<60:
            return "about \(Int((seconds / 5).rounded()) * 5) sec"
        case ..<3600:
            return "about \(max(1, Int((seconds / 60).rounded()))) min"
        default:
            let minutes = Int((seconds / 60).rounded())
            let hours = minutes / 60, rest = minutes % 60
            return rest == 0 ? "about \(hours) hr" : "about \(hours) hr \(rest) min"
        }
    }
}
