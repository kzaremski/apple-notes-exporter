//
//  ExportViewModel.swift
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
import SwiftUI
import OSLog
import HtmlToPdf

// MARK: - Export Errors

enum ExportError: Error, LocalizedError {
    case pdfGenerationTimeout

    var errorDescription: String? {
        switch self {
        case .pdfGenerationTimeout:
            return "PDF generation timed out after 60 seconds. This note may contain many large images or corrupted attachments."
        }
    }
}

// MARK: - Export Progress

struct ExportProgress: Equatable {
    var current: Int = 0
    var total: Int = 0
    var message: String = ""
    var percentage: Double {
        guard total > 0 else { return 0 }
        return Double(current) / Double(total)
    }
}

// MARK: - Export Statistics

struct ExportStatistics: Equatable {
    var successfulNotes: Int = 0
    var failedNotes: Int = 0
    var failedAttachments: Int = 0
    var completionDate: Date = Date()
}

// MARK: - Export State

enum ExportState: Equatable {
    case idle
    case exporting(ExportProgress)
    case completed(ExportStatistics)
    case cancelled
    case error(String)

    var isExporting: Bool {
        if case .exporting = self { return true }
        return false
    }
}

/// The library refresh before an export read no notes at all while the
/// selection was not empty. Handled like a failed read: the loaded selection is
/// exported as is and nothing is pruned.
private struct EmptyLibraryReadError: Error {}

// MARK: - Export ViewModel

@MainActor
class ExportViewModel: ObservableObject {
    // MARK: - Published Properties

    @Published var exportState: ExportState = .idle
    @Published var shouldCancel: Bool = false
    @Published var exportLog: [String] = []
    @Published var configurations: ExportConfigurations

    /// Per-note status for the Export Log window's tree view. Kept out of
    /// this object's own published state so a view that shows the tree does
    /// not redraw on every log line.
    let statusTree: ExportStatusTree

    // MARK: - Statistics Tracking

    private var failedNotesCount: Int = 0
    private var failedAttachmentsCount: Int = 0

    /// Pre-allocated note-id -> relative file path map, set at the start of each export.
    /// Used by generateHTML to rewrite applenotes:note/UUID links to real paths.
    private var internalLinkMap: [String: String] = [:]

    // MARK: - Concurrency Settings

    /// Calculate optimal number of concurrent exports based on system resources
    /// Formula: min(core_count, total_ram_gb_rounded_up / 2)
    /// This balances CPU availability with memory constraints
    private var maxConcurrentExports: Int {
        let coreCount = ProcessInfo.processInfo.processorCount

        // Get total physical memory in bytes
        let totalMemory = ProcessInfo.processInfo.physicalMemory

        // Convert to gigabytes and round up to nearest gigabyte
        let totalMemoryGB = Int(ceil(Double(totalMemory) / 1_073_741_824.0))

        // Calculate memory-based limit (half of available RAM in GB)
        let memoryLimit = max(1, totalMemoryGB / 2)

        // Take the minimum to respect both CPU and memory constraints
        let optimal = min(coreCount, memoryLimit)

        // Ensure at least 1 concurrent task, cap at 16 for safety
        return max(1, min(optimal, 16))
    }

    private let logLock = NSLock()  // Thread-safe logging

    /// Set by prepareStatusTree, so exportNotes keeps that tree rather than
    /// clearing it.
    private var statusTreePrepared = false

    /// What the last folder run needs to export some of its notes again: the
    /// settings, the output root and each note's place, as the run had them.
    private struct RetryContext {
        let format: ExportFormat
        let includeAttachments: Bool
        let configurations: ExportConfigurations
        let outputURL: URL
        let isSync: Bool
        let placements: [NoteExportPlacement]
        let hierarchy: [String: [String: [NotesNote]]]
        let internalLinkMap: [String: String]
        /// A sync run's manifest as the run left it in memory: healed,
        /// holding every note the run wrote, and kept even when the run was
        /// cancelled or failed before saving it. The copy on disk can be the
        /// one from before the run.
        let syncTracker: SyncManifestTracker?
    }

    /// The settings a retry exports with: the finished run's, kept apart
    /// from the user's `configurations` so the retry never changes (or
    /// saves) what the user has chosen. Nil outside a retry.
    private var retryConfigurations: ExportConfigurations?

    /// The settings the export path reads.
    private var activeConfigurations: ExportConfigurations {
        retryConfigurations ?? configurations
    }

    /// True from the moment `exportNotes` starts until it returns. A
    /// cancelled run sets its state to `.cancelled` before its in-flight
    /// notes have drained and before its tail has run, so the state alone
    /// cannot say the run is over.
    @Published private(set) var isRunningExport = false

    /// Kept from the last run that wrote a folder tree. Nil for archive and
    /// Single File runs, and for runs that failed before laying out notes.
    private var retryContext: RetryContext?

    /// The sync manifest's bytes on disk (empty when there is none) as the
    /// last run or retry left them. A retry saves the run's manifest over the
    /// one on disk, so it refuses when the file has changed since, for
    /// example after a CLI or MCP sync into the same folder.
    private var syncManifestOnDiskAfterRun: Data?

    private static func syncManifestBytes(in directory: URL) -> Data {
        (try? Data(contentsOf: directory.appendingPathComponent(SyncManifest.filename))) ?? Data()
    }

    private func rememberSyncManifestOnDisk() {
        guard let context = retryContext, context.isSync else {
            syncManifestOnDiskAfterRun = nil
            return
        }
        syncManifestOnDiskAfterRun = Self.syncManifestBytes(in: context.outputURL)
    }

    /// True while `retryNotes` is running.
    @Published private(set) var isRetrying = false

    // MARK: - Dependencies

    private let repository: NotesRepository

    // MARK: - Initialization

    init(repository: NotesRepository = DatabaseNotesRepository()) {
        self.repository = repository
        self.configurations = ExportConfigurations.load()
        self.statusTree = ExportStatusTree()
    }

    // MARK: - Configuration Management

    func saveConfigurations() {
        configurations.save()
    }

    // MARK: - Export Operations

    /// Export notes to the specified output directory
    /// Root name used for both the staging folder and the archive.
    static let zipRootName = exportArchiveRootName

    /// What the finished export actually produced: the archive for a zip
    /// export, otherwise the output folder. The archive name can differ from
    /// the destination the user picked, so the UI cannot infer it.
    @Published var lastExportArtifactURL: URL?


    func exportNotes(
        _ notes: [NotesNote],
        toDirectory destinationURL: URL,
        format: ExportFormat,
        includeAttachments: Bool = true,
        newNoteScope: NewNoteSelectionScope? = nil,
        includeDeleted: Bool = false
    ) async {
        var notes = notes
        // A retry owns the status tree and the shared run state until it
        // finishes. The sheet shows Cancel rather than starting an export
        // then, so this is only a backstop.
        guard !isRetrying else {
            Logger.noteExport.warning("Export requested while a retry is running; ignored")
            return
        }
        // The same for a run that is still draining after a cancel.
        guard !isRunningExport else {
            Logger.noteExport.warning("Export requested while another export is finishing; ignored")
            return
        }
        isRunningExport = true
        defer {
            isRunningExport = false
            rememberSyncManifestOnDisk()
        }
        // A new export replaces the last run the sheet could reopen.
        clearRunState()
        // Keep a tree laid out by prepareStatusTree just before the sheet
        // opened; the layout is replaced once the library is re-read.
        if !statusTreePrepared {
            statusTree.reset()
        }
        statusTreePrepared = false
        // Show an empty bar while the library is re-read and the selection is
        // resolved, which can take a few seconds before the first note starts.
        exportState = .exporting(ExportProgress(
            current: 0,
            total: notes.count,
            message: "Preparing export..."
        ))
        let startTime = Date()

        // A zip export writes the tree into a staging folder next to where the
        // archive will land, so the archive has a single tidy root and the
        // user's chosen folder is never littered with loose note files. The
        // staging folder is removed once the archive exists.
        let archiveFormat = activeConfigurations.incrementalSync ? nil : activeConfigurations.archiveFormat
        let makeZip = archiveFormat != nil

        // In zip mode the destination may be the archive the user named in the
        // save panel, or a plain folder if they picked one before switching
        // modes. Either way the archive's own name becomes the root folder
        // inside it, so "Trip Notes.zip" expands to a "Trip Notes" folder.
        // With Single File the destination may be the file the user named in the
        // save panel. Attachments and folder paths still need a directory to work
        // in, and that has to be the file's containing folder: using the file path
        // itself buries the whole tree inside a folder called "Exported Notes.md"
        // and the final write then collides with that folder.
        let singleFileURL: URL? =
            (!makeZip && activeConfigurations.concatenateOutput && format.supportsConcatenation)
            ? concatenatedExportURL(destination: destinationURL, format: format)
            : nil

        let archiveURL: URL
        let outputURL: URL
        if makeZip {
            let locations = archiveExportLocations(destination: destinationURL, format: archiveFormat ?? .zip)
            archiveURL = locations.archive
            outputURL = locations.staging
        } else if let singleFileURL {
            archiveURL = singleFileURL
            outputURL = singleFileURL.deletingLastPathComponent()
        } else {
            archiveURL = destinationURL
            outputURL = destinationURL
        }
        // Per-note paths are recorded only for a folder tree. An archive's
        // notes sit in a staging folder that is removed once it is archived,
        // and Single File writes no file per note, so the artifact stands in.
        // The folder the artifact lands in is what Show in Finder falls back
        // to when the run ends without one.
        if makeZip {
            statusTree.beginOutput(kind: .archive, artifactFolderURL: archiveURL.deletingLastPathComponent())
        } else if singleFileURL != nil {
            statusTree.beginOutput(kind: .singleFile, artifactFolderURL: outputURL)
        } else {
            statusTree.beginOutput(kind: .folder)
        }

        do {
            if makeZip {
                try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
            }
            // Incremental sync: load existing manifest and filter to new/changed notes
            let isSync = activeConfigurations.incrementalSync

            // The selection was made against the snapshot the GUI loaded, which
            // may be long out of date. Re-read NoteStore once and resolve the
            // selection against it, so edits, deletions and (for a wholesale
            // selection) new notes since launch are all seen. The same read
            // supplies the library that pruning is judged against.
            repository.invalidateCache()
            // Pruning must be judged against the whole library, not this run's
            // selection, or exporting a subset would delete the files of every
            // note the user did not happen to select this time.
            // nil means "the library is unknown", which suppresses pruning. A
            // failed read must keep that meaning: collapsing it to an empty set
            // would say "the library contains nothing", and every previously
            // exported note would be pruned from disk as deleted.
            var libraryNoteIds: Set<String>?
            // Folders read alongside the library, reused by sync path healing
            // below so both see the same snapshot.
            var refreshedFolders: [NotesFolder]?
            do {
                // Deleted rows are fetched too, so a note the user deliberately
                // selected from Recently Deleted still resolves. They are left
                // out of the library that pruning compares against.
                var library = try await repository.fetchNotes(includeDeleted: true)
                // The live NoteStore can come back empty on the first read
                // (TCC / WAL), as NotesViewModel.loadNotes also works around.
                // Retry before trusting an empty read against a non-empty
                // selection.
                if library.isEmpty && !notes.isEmpty {
                    for attempt in 1...3 {
                        repository.invalidateCache()
                        try await Task.sleep(nanoseconds: 400_000_000)
                        Logger.noteExport.info("Retrying NoteStore read before export (attempt \(attempt + 1))")
                        library = try await repository.fetchNotes(includeDeleted: true)
                        if !library.isEmpty { break }
                    }
                }
                if library.isEmpty && !notes.isEmpty {
                    // Still empty: far likelier a failed read than a library
                    // whose every selected note was deleted. Export the loaded
                    // selection and leave libraryNoteIds nil so nothing is pruned.
                    throw EmptyLibraryReadError()
                }
                if newNoteScope != nil {
                    do {
                        refreshedFolders = try await repository.fetchFolders()
                    } catch {
                        // Without the parent chain, a new note is matched only
                        // against its own folder, not a selected ancestor.
                        log("⚠︎ Could not read folders; notes created in subfolders since the library was loaded may be left out.")
                        Logger.noteExport.warning(
                            "Folder read failed during selection refresh: \(error.localizedDescription, privacy: .public)"
                        )
                    }
                }
                // With Recently Deleted included (the note selector toggle), a
                // note trashed since it was selected is still exported, and a
                // new note already in Recently Deleted can join a wholesale
                // selection, as with --include-deleted in the CLI.
                let refreshed = refreshSelection(
                    notes, from: library, newNoteScope: newNoteScope, folders: refreshedFolders ?? [],
                    includeDeleted: includeDeleted
                )
                let refreshedIds = Set(refreshed.map(\.id))
                let originalIds = Set(notes.map(\.id))
                let dropped = originalIds.subtracting(refreshedIds).count
                let added = refreshedIds.subtracting(originalIds).count
                if dropped > 0 {
                    log("Skipping \(dropped) selected note(s) deleted from Apple Notes since the library was loaded")
                }
                if added > 0 {
                    log("Including \(added) note(s) created since the library was loaded")
                }
                notes = refreshed
                if isSync {
                    // Same pool the CLI, MCP and Shortcuts prune against: with
                    // Recently Deleted included, its notes are still part of
                    // the library and their files are kept.
                    libraryNoteIds = Set(library.filter { includeDeleted || !$0.isDeleted }.map(\.id))
                }
            } catch {
                libraryNoteIds = nil
                if error is EmptyLibraryReadError {
                    log("⚠︎ The library read came back empty; exporting the notes as loaded"
                        + (isSync ? " and skipping pruning this run." : "."))
                } else if isSync {
                    log("⚠︎ Could not read the full library; deleted notes will not be pruned this run.")
                }
                Logger.noteExport.warning(
                    "Library refresh failed; exporting the loaded selection and skipping prune: \(error.localizedDescription, privacy: .public)"
                )
            }
            let existingManifest = isSync ? SyncManifest.load(from: outputURL) : nil
            let syncTracker: SyncManifestTracker?

            let notesToExport: [NotesNote]
            var activeManifest = existingManifest
            if isSync, var manifest = existingManifest {
                // Read what can still fail before anything is deleted below,
                // so a failed read leaves the folder as it was.
                let accounts = try await repository.fetchAccounts()
                let folders: [NotesFolder]
                if let refreshedFolders {
                    folders = refreshedFolders
                } else {
                    folders = try await repository.fetchFolders()
                }

                // A folder last synced in another format: remove the old files
                // the manifest lists for the selected notes so they are
                // written again in this format.
                let formatChange = applySyncFormatChange(
                    manifest: &manifest, selected: notes, format: format, outputRoot: outputURL
                )
                if let message = formatChange.logMessage(newFormat: format) {
                    log(message)
                }
                for failure in formatChange.failed {
                    log("⚠︎ Could not remove \(failure.paths.joined(separator: ", ")); that note keeps its old format until the next sync")
                    Logger.noteExport.warning("Format change cleanup failed for \(failure.paths.count) file(s)")
                }
                if !formatChange.reexportedNoteIds.isEmpty {
                    // Record the deletions now, so the manifest on disk matches
                    // the folder even if the export below fails partway.
                    try manifest.save(to: outputURL)
                }

                // Repair entries that point somewhere the note no longer
                // belongs. Older versions parked unresolvable notes in
                // "Unknown Folder" and then overwrote them there forever; the
                // same applies to a note moved between folders in Apple Notes.
                var accountLookup: [String: String] = [:]
                for account in accounts { accountLookup[account.id] = account.name }
                var folderLookup: [String: NotesFolder] = [:]
                for folder in folders { folderLookup[folder.id] = folder }

                let relocated = healManifestPaths(
                    manifest: &manifest,
                    notes: notes,
                    accountLookup: accountLookup,
                    folderLookup: folderLookup,
                    outputRoot: outputURL
                )
                if !relocated.isEmpty {
                    log("Relocating \(relocated.count) note(s) whose export folder changed")
                }
                activeManifest = manifest

                let skipped = formatChange.skippedNoteIds
                notesToExport = manifest.notesNeedingExport(from: notes).filter { !skipped.contains($0.id) }
                // Start from existing manifest so we preserve entries for unchanged notes
                syncTracker = SyncManifestTracker(manifest: manifest)
                if notesToExport.isEmpty {
                    let removed: [SyncManifest.PrunedNote] = await pruneIfLibraryKnown(
                        tracker: syncTracker!,
                        libraryNoteIds: libraryNoteIds,
                        selected: notes,
                        outputRoot: outputURL
                    )
                    await syncTracker!.finishRun(pruned: removed)
                    let updatedManifest = await syncTracker!.getManifest()
                    try updatedManifest.save(to: outputURL)
                    lastExportArtifactURL = outputURL
                    statusTree.setArtifact(outputURL)
                    log(removed.isEmpty
                        ? "✓ All notes are up to date, nothing to export"
                        : "✓ All present notes are up to date; pruned \(removed.count) deleted note(s)")
                    statusTree.finishUpToDate(unchangedCount: notes.count)
                    exportState = .completed(ExportStatistics(
                        successfulNotes: 0,
                        failedNotes: 0,
                        failedAttachments: 0,
                        completionDate: Date()
                    ))
                    return
                }
                log("Incremental sync: \(notesToExport.count) new/changed notes of \(notes.count) total")
            } else {
                notesToExport = notes
                syncTracker = isSync ? SyncManifestTracker(manifest: .empty(format: format)) : nil
            }

            // Start exporting
            exportState = .exporting(ExportProgress(
                current: 0,
                total: notesToExport.count,
                message: isSync ? "Starting incremental sync..." : "Starting export..."
            ))

            // Group notes by account and folder for organized output
            let hierarchy = try await organizeNotesByHierarchy(notesToExport)

            // Create all directory structure upfront. Single File writes one
            // file and no tree, so creating it would leave an empty copy of the
            // whole folder hierarchy sitting beside that file.
            if singleFileURL == nil {
                for (accountName, folders) in hierarchy {
                    let accountURL = outputURL.appendingPathComponent(sanitizeExportFilename(accountName))
                    try FileManager.default.createDirectory(at: accountURL, withIntermediateDirectories: true)

                    for (folderPath, _) in folders {
                        let folderURL = accountURL.appendingPathComponent(folderPath)
                        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
                    }
                }
            }

            // Flatten notes with their folder paths for concurrent export
            let notesWithPaths = flattenExportHierarchy(hierarchy, outputRoot: outputURL)
            statusTree.replaceLayout(with: notesWithPaths)
            if isSync {
                statusTree.setHeaderSummary(ExportStatusTree.unchangedSummary(notes.count - notesToExport.count))
            }

            // Pre-allocate filenames so applenotes:note/UUID internal links can be
            // rewritten to actual relative file paths during rendering.
            let simplifiedPairs = notesWithPaths.map { (note: $0.note, folderURL: $0.folderURL) }
            self.internalLinkMap = buildInternalLinkPathMap(
                allNotes: notes,
                notesWithPaths: simplifiedPairs,
                outputRoot: outputURL,
                format: format,
                addDatePrefix: activeConfigurations.addDateToFilename,
                dateFormat: activeConfigurations.filenameDateFormat.rawValue,
                existingManifest: activeManifest,
                avoidFilesOnDisk: isSync
            )
            defer { self.internalLinkMap = [:] }

            // A folder run can export its failed notes again later, into the
            // same paths. An archive's staging folder is gone once the run
            // ends and a Single File cannot be patched note by note.
            if !makeZip && singleFileURL == nil {
                retryContext = RetryContext(
                    format: format,
                    includeAttachments: includeAttachments,
                    configurations: activeConfigurations,
                    outputURL: outputURL,
                    isSync: isSync,
                    placements: notesWithPaths,
                    hierarchy: hierarchy,
                    internalLinkMap: internalLinkMap,
                    syncTracker: syncTracker
                )
                statusTree.setRetryAvailable(true)
            }

            // Check if we should concatenate all notes into a single file
            let canConcatenate = format.supportsConcatenation
            if activeConfigurations.concatenateOutput && canConcatenate {
                try await exportNotesConcatenated(
                    notesWithPaths,
                    format: format,
                    includeAttachments: includeAttachments,
                    totalNotes: notesToExport.count,
                    outputURL: outputURL,
                    fileURL: singleFileURL
                        ?? concatenatedExportURL(destination: outputURL, format: format),
                    startTime: startTime
                )
            } else {
                // Export notes concurrently (default behavior)
                try await exportNotesConcurrently(
                    notesWithPaths,
                    format: format,
                    includeAttachments: includeAttachments,
                    totalNotes: notesToExport.count,
                    startTime: startTime,
                    syncTracker: syncTracker,
                    syncManifest: activeManifest,
                    outputRootURL: outputURL
                )
            }

            // Check if export was cancelled before marking as completed
            guard !shouldCancel else {
                // State already set to .cancelled in exportNotesConcurrently.
                // Settled only now, after the task group has drained, so the
                // in-flight notes have already reported.
                statusTree.finishCancelled()
                return
            }

            // Set folder timestamps based on their notes. Single File writes no
            // folder tree, and stamping paths that were never created throws.
            // A volume that refuses dates (some network shares) must not fail
            // an export whose files were all written.
            if singleFileURL == nil {
                do {
                    try setExportFolderTimestamps(hierarchy: hierarchy, outputURL: outputURL)
                } catch {
                    log("⚠︎ Could not set folder dates: \(error.localizedDescription)")
                    Logger.noteExport.warning("Folder timestamps failed: \(error.localizedDescription)")
                }
            }

            // Prune deleted notes from manifest, remove their files, then save.
            if let syncTracker = syncTracker {
                let removed: [SyncManifest.PrunedNote] = await pruneIfLibraryKnown(
                    tracker: syncTracker,
                    libraryNoteIds: libraryNoteIds,
                    selected: notes,
                    outputRoot: outputURL
                )
                await syncTracker.finishRun(pruned: removed)
                let finalManifest = await syncTracker.getManifest()
                try finalManifest.save(to: outputURL)
                log("✓ Sync manifest saved")
            }

            // Not when concatenating: there is no exported tree to index, and
            // outputURL is then the folder the user saved the file into, so
            // this would write an index.html into every directory under it.
            if format == .html && !activeConfigurations.concatenateOutput && activeConfigurations.html.writeFolderIndexes {
                try writeHTMLFolderIndexes(underRoot: outputURL)
            }

            if makeZip {
                log("Creating \(archiveURL.lastPathComponent)...")
                try createArchive(archiveFormat ?? .zip, at: outputURL, to: archiveURL)
                try? FileManager.default.removeItem(at: outputURL)
                log("✓ Wrote \(archiveURL.lastPathComponent)")
            }

            lastExportArtifactURL = (makeZip || singleFileURL != nil) ? archiveURL : outputURL
            statusTree.setArtifact(lastExportArtifactURL)

            // Export completed successfully
            let successfulNotes = notesToExport.count - failedNotesCount
            exportState = .completed(ExportStatistics(
                successfulNotes: successfulNotes,
                failedNotes: failedNotesCount,
                failedAttachments: failedAttachmentsCount,
                completionDate: Date()
            ))
            statusTree.finishCompleted()
            Logger.noteExport.info("Export completed: \(successfulNotes) successful, \(self.failedNotesCount) failed notes, \(self.failedAttachmentsCount) failed attachments")

        } catch {
            if makeZip {
                try? FileManager.default.removeItem(at: outputURL)
            }
            exportState = .error(error.localizedDescription)
            statusTree.finishFailed(error.localizedDescription)
            Logger.noteExport.error("Export failed: \(error.localizedDescription)")
        }
    }

    /// Export notes concurrently using TaskGroup
    private func exportNotesConcurrently(
        _ notesWithPaths: [(note: NotesNote, folderURL: URL, folderName: String, accountName: String)],
        format: ExportFormat,
        includeAttachments: Bool,
        totalNotes: Int,
        startTime: Date,
        syncTracker: SyncManifestTracker? = nil,
        syncManifest: SyncManifest? = nil,
        outputRootURL: URL? = nil
    ) async throws {
        let tracker = ExportProgressTracker()
        // Time the notes themselves. startTime is when Export was clicked,
        // which also counts the library re-read and inflates early estimates.
        let notesStart = Date()
        // Each note's cost, known up front, so the estimate can weigh what is
        // left rather than count it.
        var costs: [String: Double] = [:]
        for entry in notesWithPaths {
            costs[entry.note.id] = ExportTimeEstimator.cost(of: entry.note, includeAttachments: includeAttachments)
        }
        var estimator = ExportTimeEstimator(totalWork: costs.values.reduce(0, +))

        // Each task returns its note's id so the estimator can credit its cost.
        try await withThrowingTaskGroup(of: String.self) { group in
            var iterator = notesWithPaths.makeIterator()
            var activeTaskCount = 0

            // Launch initial batch of concurrent exports
            while activeTaskCount < maxConcurrentExports, let noteWithPath = iterator.next() {
                let overridePath = syncManifest?.existingPath(for: noteWithPath.note.id)
                group.addTask {
                    await self.exportNoteConcurrently(
                        noteWithPath.note,
                        toDirectory: noteWithPath.folderURL,
                        format: format,
                        includeAttachments: includeAttachments,
                        tracker: tracker,
                        syncTracker: syncTracker,
                        overrideRelativePath: overridePath,
                        outputRootURL: outputRootURL,
                        folderName: noteWithPath.folderName,
                        accountName: noteWithPath.accountName
                    )
                    return noteWithPath.note.id
                }
                activeTaskCount += 1
            }

            // Process completed tasks and launch new ones
            for try await finishedId in group {
                // Check for cancellation
                if shouldCancel {
                    group.cancelAll()
                    exportState = .cancelled
                    Logger.noteExport.info("Export cancelled by user")
                    return
                }

                // Update progress
                let stats = await tracker.getStats()
                let completed = stats.completed

                // Update stats on main actor
                failedNotesCount = stats.failedNotes
                failedAttachmentsCount = stats.failedAttachments

                let elapsed = Date().timeIntervalSince(notesStart)
                estimator.noteFinished(cost: costs[finishedId] ?? 1, elapsed: elapsed)
                let message = Self.progressMessage(
                    completed: completed,
                    total: totalNotes,
                    remaining: estimator.remaining(elapsed: elapsed)
                )

                exportState = .exporting(ExportProgress(
                    current: completed,
                    total: totalNotes,
                    message: message
                ))

                // Launch next task if available
                if let noteWithPath = iterator.next() {
                    let overridePath = syncManifest?.existingPath(for: noteWithPath.note.id)
                    group.addTask {
                        await self.exportNoteConcurrently(
                            noteWithPath.note,
                            toDirectory: noteWithPath.folderURL,
                            format: format,
                            includeAttachments: includeAttachments,
                            tracker: tracker,
                            syncTracker: syncTracker,
                            overrideRelativePath: overridePath,
                            outputRootURL: outputRootURL,
                            folderName: noteWithPath.folderName,
                            accountName: noteWithPath.accountName
                        )
                        return noteWithPath.note.id
                    }
                }
            }
        }
    }

    /// Export all notes concatenated into a single file
    private func exportNotesConcatenated(
        _ notesWithPaths: [(note: NotesNote, folderURL: URL, folderName: String, accountName: String)],
        format: ExportFormat,
        includeAttachments: Bool,
        totalNotes: Int,
        outputURL: URL,
        fileURL: URL,
        startTime: Date
    ) async throws {
        var contentParts: [String] = []

        for (index, noteWithPath) in notesWithPaths.enumerated() {
            guard !shouldCancel else {
                exportState = .cancelled
                Logger.noteExport.info("Export cancelled by user")
                return
            }

            let note = noteWithPath.note

            exportState = .exporting(ExportProgress(
                current: index,
                total: totalNotes,
                message: "Processing note \(index + 1) of \(totalNotes)..."
            ))

            statusTree.setStatus(note.id, .exporting)
            do {
                // Export attachments if needed (into the output root directory)
                var attachmentPaths: [String: String] = [:]
                if includeAttachments && note.hasAttachments {
                    let attachments = try await exportNoteAttachments(
                        note.attachments,
                        toDirectory: outputURL,
                        outputRoot: outputURL,
                        noteBaseName: note.sanitizedFileName,
                        noteTitle: note.title,
                        creationDate: note.creationDate,
                        modificationDate: note.modificationDate,
                        sharedAttachmentsFolder: activeConfigurations.sharedAttachmentsFolder,
                        repository: repository
                    )
                    attachmentPaths = attachments.paths
                    failedAttachmentsCount += attachments.failures
                    statusTree.recordAttachmentFailures(attachments.failures, for: note.id)
                    for event in attachments.events {
                        log(event.message, item: note.id, isWarning: event.severity == .warning)
                    }
                }

                // Generate content for this note
                let content = try await generateContent(
                    for: note,
                    format: format,
                    attachmentPaths: attachmentPaths,
                    exportDirectory: outputURL,
                    folderName: noteWithPath.folderName,
                    accountName: noteWithPath.accountName,
                    concatenating: true
                )
                contentParts.append(content)
                log("✓ Processed note: \(note.title)", item: note.id)
                // Nothing is on disk until the combined file is written.
                statusTree.setStatus(note.id, .processed)
            } catch {
                failedNotesCount += 1
                log("✗ Failed to process note '\(note.title)': \(error.localizedDescription)", item: note.id)
                statusTree.setStatus(note.id, .failed)
                Logger.noteExport.error("Failed to process note \(note.id) for concatenation: \(error.localizedDescription)")
            }
        }

        guard !shouldCancel else {
            exportState = .cancelled
            return
        }

        // Join the notes and apply whatever wrapper the format needs, shared
        // with the CLI so the two cannot describe a format differently.
        let concatenated = ConcatenatedExport.assemble(contentParts, format: format)

        // Write the single concatenated file. The caller resolved the path,
        // since it also had to derive the working directory from it.
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        if format == .pdf {
            // For PDF, the concatenated content is HTML — render it
            let pdfConfig = activeConfigurations.pdf
            let pageSize = pdfConfig.pageSize.dimensions
            let margins = pdfConfig.htmlConfiguration.toPDFEdgeInsets()
            let pdfConfiguration = HtmlToPdf.PDFConfiguration(
                margins: margins,
                paperSize: CGSize(width: pageSize.width, height: pageSize.height)
            )

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await concatenated.print(to: fileURL, configuration: pdfConfiguration)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(totalNotes) * 60_000_000_000)
                    throw ExportError.pdfGenerationTimeout
                }
                try await group.next()
                group.cancelAll()
            }
        } else {
            try concatenated.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        log("✓ Exported concatenated file: \(fileURL.lastPathComponent)")
        statusTree.resolveProcessed(as: .succeeded)
    }

    /// Export a single note concurrently (non-throwing wrapper for TaskGroup)
    private func exportNoteConcurrently(
        _ note: NotesNote,
        toDirectory directory: URL,
        format: ExportFormat,
        includeAttachments: Bool,
        tracker: ExportProgressTracker,
        syncTracker: SyncManifestTracker? = nil,
        overrideRelativePath: String? = nil,
        outputRootURL: URL? = nil,
        folderName: String? = nil,
        accountName: String? = nil
    ) async {
        statusTree.setStatus(note.id, .exporting)
        do {
            let output = try await exportNoteSafely(
                note,
                toDirectory: directory,
                format: format,
                includeAttachments: includeAttachments,
                tracker: tracker,
                syncTracker: syncTracker,
                overrideRelativePath: overrideRelativePath,
                outputRootURL: outputRootURL,
                folderName: folderName,
                accountName: accountName
            )
            _ = await tracker.noteCompleted()
            statusTree.recordOutput(output, for: note.id)
            statusTree.setStatus(note.id, .succeeded)
        } catch {
            // A note interrupted by a cancel is not a failed note: it is not
            // counted as failed and gets no red log line, so the tree, the
            // log and the statistics agree. The tree never downgrades a final
            // status, so this also cannot undo a cancel that was settled first.
            let terminal = ExportStatusTree.terminalStatus(for: error, cancelRequested: shouldCancel)
            statusTree.setStatus(note.id, terminal)
            if terminal == .cancelled {
                log("Cancelled export of note '\(note.title)'", item: note.id)
                return
            }
            await tracker.noteFailed()

            // Build detailed error message for user logs
            var errorDetails = [
                "Note: '\(note.title)'",
                "ID: \(note.id)",
                "Format: \(format.rawValue)",
                "Error: \(error.localizedDescription)"
            ]

            if let nsError = error as NSError? {
                errorDetails.append("Domain: \(nsError.domain)")
                errorDetails.append("Code: \(nsError.code)")

                if let underlyingError = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                    errorDetails.append("Underlying: \(underlyingError.localizedDescription)")
                }
            }

            let detailedMessage = "✗ Failed to export note - " + errorDetails.joined(separator: ", ")
            log(detailedMessage, item: note.id)
            Logger.noteExport.error("Failed to export note: \(errorDetails.joined(separator: ", "))")
        }
    }

    /// Export a single note to disk (thread-safe version for concurrent export).
    /// Returns where the note and its attachments were written.
    @discardableResult
    private func exportNoteSafely(
        _ note: NotesNote,
        toDirectory directory: URL,
        format: ExportFormat,
        includeAttachments: Bool,
        tracker: ExportProgressTracker,
        syncTracker: SyncManifestTracker? = nil,
        overrideRelativePath: String? = nil,
        outputRootURL: URL? = nil,
        folderName: String? = nil,
        accountName: String? = nil
    ) async throws -> ExportNoteOutput {
        // Check for cancellation before starting export
        try Task.checkCancellation()

        // Determine file URL — either overwrite at existing path (sync) or generate new
        let fileURL: URL
        let uniqueBaseName: String

        if let relativePath = overrideRelativePath, let rootURL = outputRootURL {
            // Sync mode: overwrite at previously exported path
            fileURL = rootURL.appendingPathComponent(relativePath)
            // Ensure parent directory exists (in case folder structure was deleted)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            uniqueBaseName = fileURL.deletingPathExtension().lastPathComponent
        } else if let preAllocated = internalLinkMap[note.id] {
            // Use the pre-allocated filename so applenotes:note/UUID links
            // rewritten in other notes resolve to this actual file.
            let filename = (preAllocated as NSString).lastPathComponent
            fileURL = directory.appendingPathComponent(filename)
            uniqueBaseName = filename.replacingOccurrences(of: ".\(format.fileExtension)", with: "")
        } else {
            // Fallback: generate unique filename by hitting the filesystem
            let baseFilename: String
            if activeConfigurations.addDateToFilename {
                let formatter = DateFormatter()
                formatter.dateFormat = activeConfigurations.filenameDateFormat.rawValue
                let datePrefix = formatter.string(from: note.creationDate)
                baseFilename = "\(datePrefix) \(note.sanitizedFileName)"
            } else {
                baseFilename = note.sanitizedFileName
            }
            let filename = generateUniqueExportFilename(
                baseName: baseFilename,
                extension: format.fileExtension,
                inDirectory: directory
            )
            fileURL = directory.appendingPathComponent(filename)
            uniqueBaseName = filename.replacingOccurrences(of: ".\(format.fileExtension)", with: "")
        }

        // Export attachments before note content (required for HTML attachment path resolution)
        var attachmentPaths: [String: String] = [:]
        if includeAttachments && note.hasAttachments {
            // Check for cancellation before processing attachments
            try Task.checkCancellation()

            let attachments = try await exportNoteAttachments(
                note.attachments,
                toDirectory: directory,
                outputRoot: outputRootURL ?? directory,
                noteBaseName: uniqueBaseName,
                noteTitle: note.title,
                creationDate: note.creationDate,
                modificationDate: note.modificationDate,
                sharedAttachmentsFolder: activeConfigurations.sharedAttachmentsFolder,
                repository: repository,
                tracker: tracker
            )
            attachmentPaths = attachments.paths
            statusTree.recordAttachmentFailures(attachments.failures, for: note.id)
            // Drained here, back on the main actor, so these lines still
            // precede the note's own "✓ Exported" line as they always did.
            for event in attachments.events {
                log(event.message, item: note.id, isWarning: event.severity == .warning)
            }
        }

        // Vector handwriting: redraw the note's paper canvas as real paths.
        // nil means there was nothing to redraw -- a typed note, or one whose
        // canvas is blank -- and the ordinary PDF pipeline takes over below.
        var vectorPages: Int?
        if format == .pdfVector {
            try Task.checkCancellation()
            vectorPages = try writePaperVectorPDF(for: note, to: fileURL, configuration: activeConfigurations.pdfVector)
        }

        // Handle PDF export separately (binary format, requires WebKit).
        // The vector case has to come first: Vector PDF is a binary format, so
        // otherwise a note it had already written would fall through to the
        // DOCX/ODT/EPUB branch and be overwritten.
        if let vectorPages {
            log("✓ Exported Vector PDF: \(note.title) (\(vectorPages) page\(vectorPages == 1 ? "" : "s"), vector)", item: note.id)
        } else if format == .pdf || format == .pdfVector {
            if format == .pdfVector {
                log("• No handwriting in \(note.title); exporting as a regular PDF", item: note.id)
            }
            // Check for cancellation before expensive PDF generation
            try Task.checkCancellation()

            // Use PDF configuration
            let pdfConfig = activeConfigurations.pdf

            // Apply page size and margin configuration
            let pageSize = pdfConfig.pageSize.dimensions
            let margins = pdfConfig.htmlConfiguration.toPDFEdgeInsets()

            // Generate HTML with PDF-specific constraints
            let pageSizeCG = CGSize(width: pageSize.width, height: pageSize.height)
            let marginsNS = pdfConfig.htmlConfiguration.toNSEdgeInsets()

            let html = try await generateHTML(
                for: note,
                config: pdfConfig.htmlConfiguration,
                forPDF: true,
                attachmentPaths: attachmentPaths,
                exportDirectory: directory,
                pdfPageSize: pageSizeCG,
                pdfMargins: marginsNS
            )
            let pdfConfiguration = HtmlToPdf.PDFConfiguration(
                margins: margins,
                paperSize: pageSizeCG
            )

            // Add timeout for PDF generation to prevent infinite hangs on corrupted images
            // Notes with many images can take 30+ seconds to render
            // HEIC conversion to JPEG helps, but timeout still needed for truly corrupted files
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await html.print(to: fileURL, configuration: pdfConfiguration)
                }

                group.addTask {
                    // 60 second timeout - allows image-heavy notes to render while catching infinite hangs
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    throw ExportError.pdfGenerationTimeout
                }

                // Wait for first task to complete (either PDF finishes or timeout)
                try await group.next()
                group.cancelAll()
            }

            log("✓ Exported PDF: \(note.title)", item: note.id)
        } else if format.isBinaryFormat {
            // Binary ZIP-based formats (DOCX, ODT, EPUB)
            try Task.checkCancellation()
            let data = try await generateBinaryContent(for: note, format: format, attachmentPaths: attachmentPaths, exportDirectory: directory)
            try data.write(to: fileURL)
            log("✓ Exported \(format.rawValue): \(note.title)", item: note.id)
        } else {
            // Generate content based on format
            let content = try await generateContent(for: note, format: format, attachmentPaths: attachmentPaths, exportDirectory: directory, folderName: folderName, accountName: accountName)

            // Write to file
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            log("✓ Exported note: \(note.title)", item: note.id)
            if format == .enex,
               let warning = ENEXLimits.oversizeWarning(title: note.title, byteCount: content.utf8.count) {
                log(warning, item: note.id, isWarning: true)
            }
        }

        // Set file timestamps to match note's creation and modification dates.
        // The note itself was written, so a volume that refuses dates (some
        // network shares) is worth a warning, not a failed note.
        do {
            try setExportFileTimestamps(fileURL, creationDate: note.creationDate, modificationDate: note.modificationDate)
        } catch {
            log("⚠︎ Could not set file dates for \(note.title): \(error.localizedDescription)")
        }

        // Record in sync manifest if tracking
        if let syncTracker = syncTracker, let rootURL = outputRootURL {
            // Compute relative path from output root
            let relativePath = fileURL.path.replacingOccurrences(of: rootURL.path + "/", with: "")
            let attachmentRelPaths = attachmentPaths.values.map { path in
                // attachmentPaths values are relative to the note's directory, make them relative to root
                let noteDir = directory.path.replacingOccurrences(of: rootURL.path + "/", with: "")
                return noteDir.isEmpty ? path : "\(noteDir)/\(path)"
            }
            await syncTracker.recordExport(
                noteId: note.id,
                modificationDate: note.modificationDate,
                exportedPath: relativePath,
                attachmentPaths: attachmentRelPaths
            )
        }

        // The same folder exportNoteAttachments wrote into.
        let attachmentFolderURL: URL? = attachmentPaths.isEmpty ? nil : attachmentExportLocation(
            sharedDump: activeConfigurations.sharedAttachmentsFolder,
            outputRoot: outputRootURL ?? directory,
            noteDirectory: directory,
            noteBaseName: uniqueBaseName,
            filename: "placeholder"
        ).directory
        return ExportNoteOutput(fileURL: fileURL, attachmentFolderURL: attachmentFolderURL)
    }

    // MARK: - Retry

    /// Export some of the finished run's failed or cancelled notes again,
    /// with the run's format, settings and output root, into the paths the
    /// run gave them. Their tree rows, the progress line and the log update
    /// as in a run, and a sync's manifest records the notes that now exist.
    ///
    /// Does nothing while an export or another retry is running, for an
    /// archive or Single File run, or when none of `noteIds` failed or was
    /// cancelled.
    func retryNotes(_ noteIds: [String]) async {
        guard let context = retryContext, !isBusy else { return }
        if context.isSync, Self.syncManifestBytes(in: context.outputURL) != syncManifestOnDiskAfterRun {
            // Saving the run's manifest now would drop what the later sync
            // recorded, and the run's paths may no longer be right.
            retryContext = nil
            statusTree.setRetryAvailable(false)
            log("⚠︎ The output folder was synced again after this export, so its failed notes cannot be retried. Run the export again.")
            Logger.noteExport.info("Retry refused: the sync manifest changed since the run")
            return
        }
        let requested = Set(noteIds)
        let candidates = context.placements.filter { placement in
            guard requested.contains(placement.note.id) else { return false }
            let status = statusTree.status(of: placement.note.id)
            return status == .failed || status == .cancelled
        }
        let resetIds = Set(statusTree.prepareRetry(candidates.map(\.note.id)))
        let placements = candidates.filter { resetIds.contains($0.note.id) }
        guard !placements.isEmpty else { return }

        isRetrying = true
        // The run's settings, not whatever the settings say now. The user's
        // `configurations` are left alone, so nothing the view saves on a
        // settings change can pick up the run's.
        retryConfigurations = context.configurations
        // The run's link targets, so links to and from these notes resolve
        // to the same files they did in the run.
        internalLinkMap = context.internalLinkMap
        defer {
            internalLinkMap = [:]
            retryConfigurations = nil
            isRetrying = false
            rememberSyncManifestOnDisk()
        }

        shouldCancel = false
        failedNotesCount = 0
        failedAttachmentsCount = 0
        let count = placements.count
        let noun = count == 1 ? "note" : "notes"
        exportState = .exporting(ExportProgress(current: 0, total: count, message: "Retrying \(count) \(noun)..."))
        log("Retrying \(count) \(noun)")
        Logger.noteExport.info("Retrying \(count) notes")

        let outputURL = context.outputURL
        let format = context.format
        do {
            // The folders may have been removed since, or never made if the
            // run failed early.
            for placement in placements {
                try FileManager.default.createDirectory(at: placement.folderURL, withIntermediateDirectories: true)
            }

            // The manifest the run worked from, not the one on disk: a
            // cancelled or failed sync never saved its own, so the disk copy
            // can still list a moved note at the path the run gave up (and
            // whose name the run may have handed to another note), and lacks
            // the notes the run wrote. A retried note that was synced before
            // is written over its old file.
            let syncTracker = context.syncTracker
            let manifest: SyncManifest? = await syncTracker?.getManifest()

            try await exportNotesConcurrently(
                placements,
                format: format,
                includeAttachments: context.includeAttachments,
                totalNotes: count,
                startTime: Date(),
                syncTracker: syncTracker,
                syncManifest: manifest,
                outputRootURL: outputURL
            )

            // Saved even when cancelled: it only gains notes whose files were
            // written, and leaving them out would have the next sync write
            // them a second time beside the first. That includes the run's
            // own notes when the run never got to save it.
            if let syncTracker {
                await syncTracker.finishRun(pruned: [])
                try await syncTracker.getManifest().save(to: outputURL)
                log("✓ Sync manifest saved")
            }

            guard !shouldCancel else {
                statusTree.finishCancelled()
                exportState = .cancelled
                Logger.noteExport.info("Retry cancelled by user")
                return
            }

            // Writing the notes moved their folders' dates.
            do {
                try setExportFolderTimestamps(hierarchy: context.hierarchy, outputURL: outputURL)
            } catch {
                log("⚠︎ Could not set folder dates: \(error.localizedDescription)")
                Logger.noteExport.warning("Folder timestamps failed: \(error.localizedDescription)")
            }
            if format == .html && activeConfigurations.html.writeFolderIndexes {
                try writeHTMLFolderIndexes(underRoot: outputURL)
            }

            lastExportArtifactURL = outputURL
            statusTree.setArtifact(outputURL)
            finishRetry()
        } catch {
            exportState = .error(error.localizedDescription)
            statusTree.finishFailed(error.localizedDescription)
            Logger.noteExport.error("Retry failed: \(error.localizedDescription)")
        }
    }

    /// Settle the run after a retry from the whole tree, not just the notes
    /// retried: notes a cancelled run never reached and that were not retried
    /// still leave it cancelled.
    private func finishRetry() {
        let overall = statusTree.overallCounts
        if overall[.cancelled] > 0 {
            statusTree.finishCancelled()
            exportState = .cancelled
        } else {
            exportState = .completed(ExportStatistics(
                successfulNotes: overall[.succeeded] + overall[.warning],
                failedNotes: overall[.failed],
                failedAttachments: statusTree.totalFailedAttachments,
                completionDate: Date()
            ))
            statusTree.finishCompleted()
        }
        Logger.noteExport.info("Retry finished: \(overall[.failed]) failed, \(overall[.cancelled]) cancelled notes in the run")
    }

    /// Cancel the current export operation
    func cancelExport() {
        shouldCancel = true
    }

    /// True while an export or a retry is running, including a cancelled
    /// export that is still draining its in-flight notes.
    var isBusy: Bool {
        exportState.isExporting || isRetrying || isRunningExport
    }

    /// Whether there is a finished run the export sheet can show again:
    /// one that completed, was cancelled or failed, and is not being
    /// retried. Closing the sheet keeps the run; only a new export (or
    /// `clearLastRun`) drops it.
    var hasFinishedRun: Bool {
        guard !isRetrying, !isRunningExport else { return false }
        switch exportState {
        case .completed, .cancelled, .error:
            return true
        case .idle, .exporting:
            return false
        }
    }

    /// Forget the last run: its state, log, status tree, artifact and what a
    /// retry would need. Refused while an export or a retry is running, since
    /// that run still writes into all of these.
    func clearLastRun() {
        guard !isBusy else {
            Logger.noteExport.warning("Clearing the last run was requested while one is running; ignored")
            return
        }
        clearRunState()
        statusTree.reset()
        statusTreePrepared = false
        exportState = .idle
    }

    /// Everything a run leaves behind except its status tree and state, which
    /// the callers handle themselves (exportNotes keeps a prepared tree).
    private func clearRunState() {
        retryContext = nil
        statusTree.setRetryAvailable(false)
        shouldCancel = false
        exportLog = []
        failedNotesCount = 0
        failedAttachmentsCount = 0
        lastExportArtifactURL = nil
    }

    /// Prune manifest entries for notes that have left Apple Notes, and delete
    /// their exported files.
    ///
    /// Only ever called with the full library. `libraryNoteIds` is nil when the
    /// library could not be read, and pruning is then skipped entirely: judging
    /// "deleted" against this run's selection would delete the exported files of
    /// every note the user simply did not select.
    private func pruneIfLibraryKnown(
        tracker: SyncManifestTracker,
        libraryNoteIds: Set<String>?,
        selected: [NotesNote],
        outputRoot: URL
    ) async -> [SyncManifest.PrunedNote] {
        guard let presentIds = prunePresentNoteIds(
            libraryNoteIds: libraryNoteIds,
            selectedNoteIds: selected.map(\.id)
        ) else {
            if libraryNoteIds?.isEmpty == true {
                log("⚠︎ The library read came back empty; deleted notes will not be pruned this run.")
            }
            return []
        }

        let outcome = await pruneDeletedExports(
            tracker: tracker, presentNoteIds: presentIds, outputRoot: outputRoot
        )
        for pruned in outcome.removed {
            log("✓ Pruned deleted note: \(pruned.entry.exportedPath)")
        }
        for failure in outcome.failed {
            log("⚠︎ Could not remove \(failure.paths.joined(separator: ", ")); will retry on the next sync")
            Logger.noteExport.warning("Prune failed for \(failure.paths.count) file(s)")
        }
        return outcome.removed
    }

    /// Add a log entry (thread-safe)
    private func log(_ message: String) {
        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        logLock.lock()
        defer { logLock.unlock() }
        exportLog.append("[\(timestamp)] \(message)")
    }

    /// Log a line that belongs to one note, and keep it with that note in the
    /// status tree so its detail popover can show it.
    ///
    /// A warning line gets the warning marker if it has none, so the Errors
    /// Only filter keeps it (attachment timestamp warnings arrive unmarked).
    private func log(_ message: String, item noteId: String, isWarning: Bool = false) {
        let line = isWarning ? ExportLogLine.warning(message) : message
        log(line)
        statusTree.addMessage(line, for: noteId, isWarning: isWarning)
    }

    // MARK: - Content Generation

    /// Generate content for a note in the specified format
    /// Render one note as text in the given format.
    ///
    /// This used to be a switch of its own, parallel to the CLI's. They drifted:
    /// the app's honoured `concatenating` for ENEX only, so a Single File XML or
    /// OPML export nested a whole document per note inside the wrapper, and the
    /// per-format HTML settings were spelled out again in each case.
    private func generateContent(
        for note: NotesNote,
        format: ExportFormat,
        attachmentPaths: [String: String] = [:],
        exportDirectory: URL? = nil,
        folderName: String? = nil,
        accountName: String? = nil,
        concatenating: Bool = false
    ) async throws -> String {
        if format.isBinaryFormat {
            fatalError("Binary format \(format.rawValue) should not use generateContent(). Use generateBinaryContent() instead.")
        }
        let html = try await generateHTML(
            for: note,
            attachmentPaths: attachmentPaths,
            exportDirectory: exportDirectory,
            targetFormat: format
        )
        // PDF is rendered from this HTML rather than converted from it.
        if format == .html || format == .pdf { return html }
        let enrichedNote = noteWithBody(note, html: html)

        // A .enex is a single document, so a link to a sibling file does not
        // survive the import. Anything the markup links to travels inside the
        // note as a resource, the way images already do.
        let resources = format == .enex
            ? linkedAttachmentResources(linkedIn: html, paths: attachmentPaths, outputRoot: exportDirectory)
            : []

        return generateExportTextContent(
            for: enrichedNote,
            format: format,
            folderName: folderName,
            accountName: accountName,
            concatenating: concatenating,
            attachmentResources: resources,
            rtfFontFamily: activeConfigurations.rtf.fontFamily.rtfFontName,
            rtfFontSize: activeConfigurations.rtf.fontSizePoints,
            latexTemplate: activeConfigurations.latex.template
        )
    }

    /// Generate binary content for ZIP-based formats (DOCX, ODT, EPUB)
    private func generateBinaryContent(for note: NotesNote, format: ExportFormat, attachmentPaths: [String: String] = [:], exportDirectory: URL? = nil) async throws -> Data {
        // Force inline base64 image embedding so the DOCX/ODT converters
        // can extract image bytes from the HTML and package them inside
        // the ZIP regardless of the user's HTML preferences.
        var binaryHTMLConfig = activeConfigurations.html
        binaryHTMLConfig.embedImagesInline = true
        binaryHTMLConfig.linkEmbeddedImages = false

        let html = try await generateHTML(
            for: note,
            config: binaryHTMLConfig,
            attachmentPaths: attachmentPaths,
            exportDirectory: exportDirectory
        )
        let noteWithHTML = noteWithBody(note, html: html)

        switch format {
        case .docx:
            return noteWithHTML.toDOCX(configuration: activeConfigurations.docx)
        case .odt:
            return noteWithHTML.toODT(configuration: activeConfigurations.docx)
        case .epub:
            return noteWithHTML.toEPUB()
        default:
            fatalError("Format \(format.rawValue) is not a binary format")
        }
    }

    /// Create a copy of a note with the given HTML body set
    private func noteWithBody(_ note: NotesNote, html: String) -> NotesNote {
        return NotesNote(
            id: note.id,
            title: note.title,
            plaintext: note.plaintext,
            htmlBody: html,
            creationDate: note.creationDate,
            modificationDate: note.modificationDate,
            folderId: note.folderId,
            accountId: note.accountId,
            attachments: note.attachments,
            identifier: note.identifier,
            isDeleted: note.isDeleted
        )
    }

    // MARK: - Content Generation

    private func generateHTML(
        for note: NotesNote,
        config: HTMLConfiguration? = nil,
        forPDF: Bool = false,
        attachmentPaths: [String: String] = [:],
        exportDirectory: URL? = nil,
        targetFormat: ExportFormat? = nil,
        pdfPageSize: CGSize? = nil,
        pdfMargins: NSEdgeInsets? = nil
    ) async throws -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        // Use provided config or default from configurations
        // Shared with the CLI so the two cannot disagree about, say, whether
        // Markdown carries its images inline.
        let htmlConfig = config
            ?? targetFormat.map { htmlConfiguration(for: $0, base: activeConfigurations.html) }
            ?? activeConfigurations.html

        // Generate HTML on-demand during export if not already present
        let htmlBody: String
        if let existingHTML = note.htmlBody {
            htmlBody = existingHTML
        } else {
            // Generate HTML from protobuf during export
            do {
                htmlBody = try await repository.generateHTML(forNoteId: note.id)
            } catch {
                // Fallback to plaintext if HTML generation fails (corrupted protobuf, etc.)
                Logger.noteExport.warning("Failed to generate HTML for note \(note.id), falling back to plaintext: \(error)")
                htmlBody = plaintextFallbackHTMLDocument(plaintext: note.plaintext)
            }
        }

        // Rewrite applenotes:note/UUID internal links to real relative paths.
        var linkRewrittenBody = htmlBody
        if let currentPath = internalLinkMap[note.id], !internalLinkMap.isEmpty {
            linkRewrittenBody = rewriteInternalLinks(
                html: htmlBody,
                currentNoteRelativePath: currentPath,
                noteIdToRelativePath: internalLinkMap
            )
        }

        // Strip the NoteHTMLGenerator's outer <html><body>...</body></html> wrapper
        // since we wrap the content in our own full HTML document below.
        var processedHTML = linkRewrittenBody

        // Only process attachments if we have a database connection and attachments to process
        if !note.attachments.isEmpty {
            processedHTML = await repository.processAttachmentHTML(
                linkRewrittenBody,
                attachments: note.attachments,
                attachmentPaths: attachmentPaths,
                exportDirectory: exportDirectory?.path,
                embedImages: htmlConfig.embedImagesInline,
                linkEmbeddedImages: htmlConfig.linkEmbeddedImages
            )
        }

        // The note's own markup carries an <html><body> wrapper, which has to
        // come off before it is embedded in the document built below. This used
        // to run *before* attachment processing and was then overwritten by it,
        // so any note with an attachment kept a nested <html><body>.
        processedHTML = extractHTMLBody(processedHTML)

        // Build CSS for font and margin
        let fontFamily = htmlConfig.fontFamily.cssFontStack
        let fontSize = "\(htmlConfig.fontSizePoints)pt"

        // For PDF, margins are handled by PDFConfiguration (set body margin to 0)
        // For HTML export, use the configured margin value
        let marginValue = forPDF ? "0" : "\(htmlConfig.marginSize)\(htmlConfig.marginUnit.displayName)"

        return noteHTMLDocument(
            title: note.title,
            created: dateFormatter.string(from: note.creationDate),
            modified: dateFormatter.string(from: note.modificationDate),
            fontFamily: fontFamily,
            fontSize: fontSize,
            margin: marginValue,
            imageConstraint: imageHeightConstraint(
                forPDF: forPDF, pageSize: pdfPageSize, margins: pdfMargins),
            body: processedHTML
        )
    }

    // MARK: - Helper Methods

    /// Generate CSS constraint for image height in PDFs

    /// Organize notes by account and folder hierarchy
    private func organizeNotesByHierarchy(_ notes: [NotesNote]) async throws -> [String: [String: [NotesNote]]] {
        let accounts = try await repository.fetchAccounts()
        let folders = try await repository.fetchFolders()
        return Self.groupNotesForExport(notes, accounts: accounts, folders: folders)
    }

    /// Notes by account name, then export folder path.
    static func groupNotesForExport(
        _ notes: [NotesNote],
        accounts: [NotesAccount],
        folders: [NotesFolder]
    ) -> [String: [String: [NotesNote]]] {
        var hierarchy: [String: [String: [NotesNote]]] = [:]

        var accountLookup: [String: String] = [:]
        for account in accounts { accountLookup[account.id] = account.name }

        var folderLookup: [String: NotesFolder] = [:]
        for folder in folders { folderLookup[folder.id] = folder }

        for note in notes {
            let accountKey = sanitizeExportFilename(accountLookup[note.accountId] ?? unknownAccountName)
            let folderPath = buildExportFolderPath(folderId: note.folderId, folderLookup: folderLookup, accountId: note.accountId, isDeleted: note.isDeleted)
            hierarchy[accountKey, default: [:]][folderPath, default: []].append(note)
        }

        return hierarchy
    }

    /// Lay out the export tree and show the empty progress bar before the
    /// export sheet opens, from the library as the note selector loaded it.
    /// No database read, so the sheet opens with its tree already there.
    /// Does nothing while an export or a retry is running.
    func prepareStatusTree(
        for notes: [NotesNote],
        accounts: [NotesAccount],
        folders: [NotesFolder],
        outputRoot: URL
    ) {
        guard !isBusy else { return }
        // The sheet is about to show this export, not the last one.
        clearLastRun()
        let hierarchy = Self.groupNotesForExport(notes, accounts: accounts, folders: folders)
        statusTree.build(from: flattenExportHierarchy(hierarchy, outputRoot: outputRoot))
        statusTreePrepared = true
        exportState = .exporting(ExportProgress(current: 0, total: notes.count, message: "Preparing export..."))
    }

    /// The line under the progress bar. Until the estimator has enough to
    /// go on, the line says an estimate is coming rather than leaving it out.
    static func progressMessage(completed: Int, total: Int, remaining: TimeInterval?) -> String {
        let base = "Exporting notes \(completed) of \(total)"
        guard completed < total else { return base }
        guard let remaining else { return "\(base) (estimating time remaining…)" }
        return "\(base) (\(ExportTimeEstimator.describe(remaining)) remaining)"
    }

}
