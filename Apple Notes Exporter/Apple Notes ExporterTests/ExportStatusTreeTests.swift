//
//  ExportStatusTreeTests.swift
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
import Combine
@testable import Apple_Notes_Exporter

@MainActor
final class ExportStatusTreeTests: XCTestCase {

    private typealias Entry = (noteId: String, title: String, folderName: String, accountName: String)

    /// iCloud/A holds n1 and n2, iCloud/A/B holds n3, On My Mac (no folder) holds n4.
    private func makeTree() -> ExportStatusTree {
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        let entries: [Entry] = [
            (noteId: "n1", title: "One", folderName: "A", accountName: "iCloud"),
            (noteId: "n2", title: "Two", folderName: "A", accountName: "iCloud"),
            (noteId: "n3", title: "Three", folderName: "A/B", accountName: "iCloud"),
            (noteId: "n4", title: "Four", folderName: "", accountName: "On My Mac"),
        ]
        tree.build(entries: entries)
        return tree
    }

    private var account: String { ExportStatusTree.accountNodeId("iCloud") }
    private var folderA: String { ExportStatusTree.folderNodeId(account: "iCloud", path: "A") }
    private var folderB: String { ExportStatusTree.folderNodeId(account: "iCloud", path: "A/B") }

    // MARK: - Building

    func test_build_nestsFoldersUnderOneAccount() {
        let tree = makeTree()
        XCTAssertEqual(tree.rootIds, [account, ExportStatusTree.accountNodeId("On My Mac")])
        XCTAssertEqual(tree.node(account)?.childIds, [folderA])
        XCTAssertEqual(tree.node(folderA)?.childIds, ["n1", "n2", folderB])
        XCTAssertEqual(tree.node(folderB)?.childIds, ["n3"])
        XCTAssertEqual(tree.node(folderB)?.name, "B")
        XCTAssertEqual(tree.node(ExportStatusTree.accountNodeId("On My Mac"))?.childIds, ["n4"])
        XCTAssertEqual(tree.counts(for: account).total, 3)
        XCTAssertEqual(tree.counts(for: folderA)[.pending], 3)
        XCTAssertEqual(tree.counts(for: folderB)[.pending], 1)
        XCTAssertEqual(tree.status(of: "n1"), .pending)
    }

    // MARK: - Following the current note

    func test_currentNote_isTheLastToStartExporting() {
        let tree = makeTree()
        XCTAssertNil(tree.currentNoteId)
        tree.setStatus("n1", .exporting)
        XCTAssertEqual(tree.currentNoteId, "n1")
        tree.setStatus("n3", .exporting)
        XCTAssertEqual(tree.currentNoteId, "n3")
        // Finishing does not move it: the tree stays on the last one.
        tree.setStatus("n3", .succeeded)
        XCTAssertEqual(tree.currentNoteId, "n3")
        tree.reset()
        XCTAssertNil(tree.currentNoteId)
    }

    func test_summaryStatus_putsProblemsFirstThenProgress() {
        let tree = makeTree()
        XCTAssertEqual(tree.counts(for: folderA).summaryStatus, .pending)
        tree.setStatus("n1", .exporting)
        XCTAssertEqual(tree.counts(for: folderA).summaryStatus, .exporting)
        tree.setStatus("n3", .exporting)
        tree.setStatus("n3", .failed)
        // A failure deep down shows on every container above it, mid-run.
        XCTAssertEqual(tree.counts(for: folderB).summaryStatus, .failed)
        XCTAssertEqual(tree.counts(for: account).summaryStatus, .failed)
        let otherAccount = ExportStatusTree.accountNodeId("On My Mac")
        tree.setStatus("n4", .exporting)
        tree.setStatus("n4", .succeeded)
        XCTAssertEqual(tree.counts(for: otherAccount).summaryStatus, .succeeded)
        XCTAssertNil(ExportStatusCounts().summaryStatus)
    }

    func test_replaceLayout_swapsNotesButKeepsTheRun() {
        let tree = makeTree()
        tree.addMessage("library re-read", for: folderA)
        // n2 deleted since the library loaded, n5 created since.
        tree.replaceLayout(entries: [
            (noteId: "n1", title: "One", folderName: "A", accountName: "iCloud"),
            (noteId: "n5", title: "Five", folderName: "A", accountName: "iCloud"),
        ])
        XCTAssertEqual(tree.rootIds, [account])
        XCTAssertEqual(tree.node(folderA)?.childIds, ["n1", "n5"])
        XCTAssertNil(tree.node("n2"))
        XCTAssertEqual(tree.counts(for: account).total, 2)
        XCTAssertEqual(tree.status(of: "n5"), .pending)
        XCTAssertEqual(tree.messages(for: folderA), ["library re-read"])
        if case .running = tree.runStatus {} else { XCTFail("the run is still going") }
    }

    func test_ancestorIds_runOutermostFirst() {
        let tree = makeTree()
        XCTAssertEqual(tree.ancestorIds(of: "n3"), [account, folderA, folderB])
        XCTAssertEqual(tree.ancestorIds(of: "n1"), [account, folderA])
        XCTAssertEqual(tree.ancestorIds(of: account), [])
    }

    func test_build_ignoresDuplicateNoteIds() {
        let tree = makeTree()
        tree.build(entries: [(noteId: "n1", title: "One", folderName: "A", accountName: "iCloud")])
        XCTAssertEqual(tree.counts(for: account).total, 3)
        XCTAssertEqual(tree.node(folderA)?.childIds.filter { $0 == "n1" }.count, 1)
    }

    // MARK: - Aggregates

    func test_finishingNotes_updatesEveryAncestor() {
        let tree = makeTree()
        tree.setStatus("n1", .exporting)
        tree.setStatus("n1", .succeeded)
        tree.setStatus("n3", .exporting)
        tree.setStatus("n3", .succeeded)

        XCTAssertEqual(tree.counts(for: folderB).finished, 1)
        XCTAssertEqual(tree.counts(for: folderA).finished, 2)
        XCTAssertEqual(tree.counts(for: folderA).total, 3)
        XCTAssertEqual(tree.counts(for: account).finished, 2)
        XCTAssertEqual(tree.counts(for: account)[.pending], 1)
        XCTAssertEqual(tree.counts(for: account)[.exporting], 0)
        XCTAssertEqual(tree.overallCounts.total, 4)
        XCTAssertEqual(tree.overallCounts[.succeeded], 2)
    }

    func test_transitions_moveCountsBetweenBuckets() {
        let tree = makeTree()
        tree.setStatus("n1", .exporting)
        tree.setStatus("n1", .failed)
        tree.setStatus("n2", .exporting)
        tree.setStatus("n2", .cancelled)
        tree.setStatus("n3", .processed)
        tree.setStatus("n3", .succeeded)

        let counts = tree.counts(for: folderA)
        XCTAssertEqual(counts[.failed], 1)
        XCTAssertEqual(counts[.cancelled], 1)
        XCTAssertEqual(counts[.succeeded], 1)
        XCTAssertEqual(counts[.exporting], 0)
        XCTAssertEqual(counts[.processed], 0)
        XCTAssertEqual(counts[.pending], 0)
        XCTAssertEqual(counts.total, 3)
        // Failed and cancelled; a success is not a problem.
        XCTAssertEqual(counts.problems, 2)
    }

    func test_processed_canStillFail() {
        let tree = makeTree()
        tree.setStatus("n1", .processed)
        tree.resolveProcessed(as: .failed)
        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.counts(for: folderA)[.processed], 0)
    }

    // MARK: - Monotonic Status

    func test_terminalStatus_isNotDowngraded() {
        let tree = makeTree()
        tree.setStatus("n1", .exporting)
        tree.setStatus("n1", .cancelled)
        tree.setStatus("n1", .failed)
        tree.setStatus("n1", .exporting)
        XCTAssertEqual(tree.status(of: "n1"), .cancelled)
        XCTAssertEqual(tree.counts(for: folderA)[.cancelled], 1)
        XCTAssertEqual(tree.counts(for: folderA)[.failed], 0)
    }

    func test_processed_doesNotGoBackToExporting() {
        let tree = makeTree()
        tree.setStatus("n1", .processed)
        tree.setStatus("n1", .exporting)
        XCTAssertEqual(tree.status(of: "n1"), .processed)
    }

    func test_markRemaining_leavesFinishedNotesAlone() {
        let tree = makeTree()
        tree.setStatus("n1", .succeeded)
        tree.setStatus("n2", .failed)
        tree.setStatus("n3", .exporting)
        tree.markRemaining(as: .cancelled)

        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertEqual(tree.status(of: "n2"), .failed)
        XCTAssertEqual(tree.status(of: "n3"), .cancelled)
        XCTAssertEqual(tree.status(of: "n4"), .cancelled)
        XCTAssertEqual(tree.overallCounts.finished, 4)
    }

    func test_cancelThenLateFailure_staysCancelled() {
        // The order a real cancel produces: the run is settled first, then an
        // in-flight task throws CancellationError and reports.
        let tree = makeTree()
        tree.setStatus("n1", .exporting)
        tree.finishCancelled()
        tree.setStatus("n1", ExportStatusTree.terminalStatus(for: ExportError.pdfGenerationTimeout, cancelRequested: false))
        XCTAssertEqual(tree.status(of: "n1"), .cancelled)
        XCTAssertEqual(tree.runStatus, .cancelled)
    }

    // MARK: - Warnings

    func test_failedAttachment_turnsSuccessIntoWarning() {
        let tree = makeTree()
        tree.setStatus("n1", .exporting)
        tree.recordAttachmentFailures(2, for: "n1")
        tree.setStatus("n1", .succeeded)
        XCTAssertEqual(tree.status(of: "n1"), .warning)
        XCTAssertEqual(tree.failedAttachmentCount(for: "n1"), 2)
        XCTAssertEqual(tree.counts(for: folderA)[.warning], 1)
        XCTAssertEqual(tree.counts(for: folderA)[.succeeded], 0)
        XCTAssertTrue(tree.hasProblems(folderA))
        XCTAssertTrue(tree.hasProblems(account))
        XCTAssertFalse(tree.hasProblems(folderB))
    }

    func test_warningMessage_afterSuccess_turnsIntoWarning() {
        let tree = makeTree()
        tree.setStatus("n1", .succeeded)
        tree.addMessage("info line", for: "n1")
        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        tree.addMessage("size warning", for: "n1", isWarning: true)
        XCTAssertEqual(tree.status(of: "n1"), .warning)
        XCTAssertEqual(tree.counts(for: account)[.warning], 1)
        XCTAssertEqual(tree.counts(for: account)[.succeeded], 0)
        XCTAssertEqual(tree.messages(for: "n1"), ["info line", "size warning"])
    }

    func test_failedNote_withAttachmentFailure_staysFailed() {
        let tree = makeTree()
        tree.recordAttachmentFailures(1, for: "n1")
        tree.setStatus("n1", .failed)
        XCTAssertEqual(tree.status(of: "n1"), .failed)
    }

    // MARK: - Cancellation Mapping

    func test_terminalStatus_mapsCancellationToCancelled() {
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: CancellationError(), cancelRequested: false), .cancelled)
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: ExportError.pdfGenerationTimeout, cancelRequested: false), .failed)
    }

    func test_terminalStatus_unrelatedErrorAfterCancel_isFailed() {
        // A real failure that lands just after Cancel is still a failure.
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: ExportError.pdfGenerationTimeout, cancelRequested: true), .failed)
        let diskFull = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: diskFull, cancelRequested: true), .failed)
    }

    func test_terminalStatus_cancelledDomainErrorAfterCancel_isCancelled() {
        let userCancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        let urlCancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: userCancelled, cancelRequested: true), .cancelled)
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: urlCancelled, cancelRequested: true), .cancelled)
        XCTAssertEqual(ExportStatusTree.terminalStatus(for: userCancelled, cancelRequested: false), .failed)
    }

    // MARK: - Log Filter

    func test_errorsOnlyFilter_keepsWarningWithVariationSelector() {
        // The ENEX oversize line, as the log writes it: U+26A0 U+FE0E.
        let enexLine = "[12:00:00] \u{26A0}\u{FE0E} 'x' is 30 MB, over Evernote's 25 MB per-note limit"
        XCTAssertFalse(enexLine.contains("\u{26A0}"), "Character-level contains misses the warning")
        XCTAssertTrue(ExportLogLine.isErrorOrWarning(enexLine))
        XCTAssertTrue(ExportLogLine.isErrorOrWarning("[12:00:00] \u{2717} Failed to export note - x"))
        XCTAssertFalse(ExportLogLine.isErrorOrWarning("[12:00:00] \u{2713} Exported note: x"))
        XCTAssertFalse(ExportLogLine.isErrorOrWarning("[12:00:00] Cancelled export of note 'x'"))
    }

    func test_warningLine_getsMarkerOnce() {
        let marked = ExportLogLine.warning("Could not set timestamps on a.png: denied")
        XCTAssertTrue(marked.hasPrefix(ExportLogLine.warningMarker + " "))
        XCTAssertTrue(ExportLogLine.isErrorOrWarning(marked))
        XCTAssertEqual(ExportLogLine.warning(marked), marked)
        let failure = "\u{2717} Failed to export attachment - a.png"
        XCTAssertEqual(ExportLogLine.warning(failure), failure)
    }

    // MARK: - Run Outcome

    func test_singleFileWriteFailure_failsProcessedNotes() {
        let tree = makeTree()
        tree.setStatus("n1", .processed)
        tree.setStatus("n2", .processed)
        tree.setStatus("n3", .failed)
        tree.finishFailed("disk full")

        XCTAssertEqual(tree.runStatus, .failed("disk full"))
        XCTAssertEqual(tree.status(of: "n1"), .failed)
        XCTAssertEqual(tree.status(of: "n2"), .failed)
        XCTAssertEqual(tree.status(of: "n3"), .failed)
        // Never attempted, so not a failure of its own.
        XCTAssertEqual(tree.status(of: "n4"), .cancelled)
    }

    func test_finishCompleted_resolvesProcessedNotes() {
        let tree = makeTree()
        tree.setStatus("n1", .processed)
        tree.recordAttachmentFailures(1, for: "n2")
        tree.setStatus("n2", .processed)
        tree.finishCompleted()
        XCTAssertEqual(tree.runStatus, .completed)
        XCTAssertEqual(tree.status(of: "n1"), .succeeded)
        XCTAssertEqual(tree.status(of: "n2"), .warning)
    }

    func test_upToDateSync_reportsHeaderWithoutRows() {
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.finishUpToDate(unchangedCount: 12)
        XCTAssertEqual(tree.headerSummary, "12 unchanged notes not re-exported")
        XCTAssertEqual(tree.runStatus, .completed)
        XCTAssertTrue(tree.rootIds.isEmpty)
        XCTAssertNil(ExportStatusTree.unchangedSummary(0))
        XCTAssertEqual(ExportStatusTree.unchangedSummary(1), "1 unchanged note not re-exported")
    }

    func test_reset_clearsEverything() {
        let tree = makeTree()
        tree.setStatus("n1", .failed)
        tree.addMessage("boom", for: "n1")
        tree.setHeaderSummary("header")
        tree.finishFailed("x")
        tree.reset()

        XCTAssertTrue(tree.rootIds.isEmpty)
        XCTAssertNil(tree.node("n1"))
        XCTAssertNil(tree.status(of: "n1"))
        XCTAssertTrue(tree.messages(for: "n1").isEmpty)
        XCTAssertNil(tree.headerSummary)
        XCTAssertEqual(tree.runStatus, .running)
        XCTAssertEqual(tree.overallCounts.total, 0)
    }

    func test_messagesForUnknownItems_areDropped() {
        let tree = makeTree()
        tree.addMessage("stray", for: "nope")
        XCTAssertTrue(tree.messages(for: "nope").isEmpty)
    }

    // MARK: - Output Locations

    private func placement(_ id: String, folder: String, account: String, root: URL) -> NoteExportPlacement {
        let note = NotesNote(
            id: id, title: "Title \(id)", plaintext: "", htmlBody: nil,
            creationDate: Date(timeIntervalSince1970: 0), modificationDate: Date(timeIntervalSince1970: 0),
            folderId: "f", accountId: "a", attachments: [], isDeleted: false, isInHiddenFolder: false
        )
        var url = root.appendingPathComponent(account)
        if !folder.isEmpty { url = url.appendingPathComponent(folder) }
        return (note: note, folderURL: url, folderName: folder, accountName: account)
    }

    private func makeOutputRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-out-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func test_folderRun_recordsNoteFilesAndResolvesContainerFolders() throws {
        let root = try makeOutputRoot()
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.replaceLayout(with: [
            placement("n1", folder: "A", account: "iCloud", root: root),
            placement("n3", folder: "A/B", account: "iCloud", root: root),
        ])
        tree.beginOutput(kind: .folder)

        let folderBURL = root.appendingPathComponent("iCloud/A/B")
        // Nothing resolves until the folder is on disk.
        XCTAssertNil(tree.outputFolderURL(for: folderB))
        try FileManager.default.createDirectory(at: folderBURL, withIntermediateDirectories: true)
        XCTAssertEqual(tree.outputFolderURL(for: folderB)?.path, folderBURL.path)
        XCTAssertEqual(tree.outputFolderURL(for: folderA)?.path, root.appendingPathComponent("iCloud/A").path)
        XCTAssertEqual(tree.outputFolderURL(for: account)?.path, root.appendingPathComponent("iCloud").path)

        let file = folderBURL.appendingPathComponent("Three.md")
        let attachments = folderBURL.appendingPathComponent("Three (Attachments)")
        XCTAssertNil(tree.noteOutput(for: "n3"))
        XCTAssertNil(tree.revealURL(for: "n3"))
        tree.recordOutput(ExportNoteOutput(fileURL: file, attachmentFolderURL: attachments), for: "n3")
        XCTAssertEqual(tree.noteOutput(for: "n3"), ExportNoteOutput(fileURL: file, attachmentFolderURL: attachments))
        // Recorded, but not yet on disk: nothing to reveal.
        XCTAssertNil(tree.revealURL(for: "n3"))
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(tree.revealURL(for: "n3"), file)
        XCTAssertEqual(tree.revealURL(for: folderB)?.path, folderBURL.path)

        // Unknown ids and containers are ignored.
        tree.recordOutput(ExportNoteOutput(fileURL: file, attachmentFolderURL: nil), for: folderA)
        XCTAssertNil(tree.noteOutput(for: folderA))
        tree.recordOutput(ExportNoteOutput(fileURL: file, attachmentFolderURL: nil), for: "nope")
        XCTAssertNil(tree.noteOutput(for: "nope"))
    }

    func test_archiveRun_recordsOnlyTheArtifact() throws {
        let root = try makeOutputRoot()
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.replaceLayout(with: [placement("n1", folder: "A", account: "iCloud", root: root)])
        tree.beginOutput(kind: .archive)
        XCTAssertTrue(tree.producesSingleArtifact)

        // The staging folder exists mid-run, but is not offered.
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("iCloud/A"), withIntermediateDirectories: true)
        XCTAssertNil(tree.outputFolderURL(for: folderA))
        tree.recordOutput(ExportNoteOutput(
            fileURL: root.appendingPathComponent("iCloud/A/One.md"), attachmentFolderURL: nil), for: "n1")
        XCTAssertNil(tree.noteOutput(for: "n1"))
        XCTAssertNil(tree.revealURL(for: "n1"))

        let archive = root.appendingPathComponent("Exported Notes.zip")
        tree.setArtifact(archive)
        XCTAssertEqual(tree.artifactURL, archive)
        // Recorded, but not on disk: nothing to reveal.
        XCTAssertNil(tree.revealURL(for: "n1"))
        try Data("zip".utf8).write(to: archive)
        XCTAssertEqual(tree.revealURL(for: "n1"), archive)
        XCTAssertEqual(tree.revealURL(for: folderA), archive)
    }

    func test_singleArtifactRun_finderFallsBackToTheArtifactFolder() throws {
        let root = try makeOutputRoot()
        for kind: ExportRunOutputKind in [.archive, .singleFile] {
            let tree = ExportStatusTree(publishInterval: 0)
            tree.reset()
            tree.replaceLayout(with: [placement("n1", folder: "A", account: "iCloud", root: root)])
            tree.beginOutput(kind: kind, artifactFolderURL: root)

            // A cancelled or failed run has no artifact: every row offers
            // the folder it would have gone in.
            tree.finishCancelled()
            XCTAssertNil(tree.revealURL(for: "n1"), "\(kind)")
            XCTAssertEqual(tree.finderURL(for: "n1")?.path, root.path, "\(kind)")
            XCTAssertEqual(tree.finderURL(for: folderA)?.path, root.path, "\(kind)")
            XCTAssertEqual(tree.finderURL(for: account)?.path, root.path, "\(kind)")
            XCTAssertNil(tree.finderURL(for: "nope"), "\(kind)")

            // An artifact moved or deleted since the run: the folder again.
            let artifact = root.appendingPathComponent(kind == .archive ? "Gone.zip" : "Gone.md")
            tree.setArtifact(artifact)
            XCTAssertEqual(tree.finderURL(for: "n1")?.path, root.path, "\(kind)")
            try Data("x".utf8).write(to: artifact)
            XCTAssertEqual(tree.finderURL(for: "n1"), artifact, "\(kind)")
            try FileManager.default.removeItem(at: artifact)

            tree.reset()
            XCTAssertNil(tree.finderURL(for: "n1"))
        }

        // No fallback once the folder itself is gone.
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.replaceLayout(with: [placement("n1", folder: "A", account: "iCloud", root: root)])
        tree.beginOutput(kind: .archive, artifactFolderURL: root.appendingPathComponent("missing"))
        XCTAssertNil(tree.finderURL(for: "n1"))
    }

    func test_replaceLayout_keepsOutputKindAndArtifact() throws {
        let root = try makeOutputRoot()
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.build(from: [placement("n1", folder: "A", account: "iCloud", root: root)])
        tree.beginOutput(kind: .singleFile)
        tree.setArtifact(root.appendingPathComponent("All.md"))
        tree.replaceLayout(with: [placement("n2", folder: "A", account: "iCloud", root: root)])
        XCTAssertEqual(tree.outputKind, .singleFile)
        XCTAssertEqual(tree.artifactURL, root.appendingPathComponent("All.md"))

        tree.reset()
        XCTAssertEqual(tree.outputKind, .folder)
        XCTAssertNil(tree.artifactURL)
        XCTAssertNil(tree.outputFolderURL(for: folderA))
    }

    // MARK: - Context Menu and Retry

    func test_retryableNoteIds_collectOnlyFailedAndCancelledDescendants() {
        let tree = makeTree()
        tree.setStatus("n1", .failed)
        tree.setStatus("n2", .succeeded)
        tree.addMessage("x", for: "n3", isWarning: true)
        tree.setStatus("n3", .succeeded)  // becomes a warning
        tree.setStatus("n4", .cancelled)
        XCTAssertEqual(tree.status(of: "n3"), .warning)

        XCTAssertEqual(tree.retryableNoteIds(under: folderA), ["n1"])
        XCTAssertEqual(tree.retryableNoteIds(under: folderB), [])
        XCTAssertEqual(tree.retryableNoteIds(under: account), ["n1"])
        XCTAssertEqual(tree.retryableNoteIds(under: ExportStatusTree.accountNodeId("On My Mac")), ["n4"])
        XCTAssertEqual(tree.retryableNoteIds(under: "n2"), [])
        XCTAssertEqual(tree.retryableNoteIds(under: "n4"), ["n4"])

        tree.setStatus("n3", .failed)  // a final status is not downgraded
        XCTAssertEqual(tree.retryableNoteIds(under: folderA), ["n1"])
    }

    func test_containerIds_coverTheSubtree() {
        let tree = makeTree()
        XCTAssertEqual(tree.containerIds(under: account), [account, folderA, folderB])
        XCTAssertEqual(tree.containerIds(under: folderB), [folderB])
        XCTAssertEqual(tree.containerIds(under: "n1"), [])
    }

    func test_retryBlocker_coversRunningArchiveAndNothingToRetry() {
        let tree = makeTree()
        tree.beginOutput(kind: .folder)
        tree.setRetryAvailable(true)
        tree.setStatus("n1", .failed)
        // Still running.
        XCTAssertEqual(tree.retryBlocker(for: "n1"), "Retry is available once the export finishes")
        XCTAssertNotNil(tree.retryBlocker(for: folderA))

        tree.finishCompleted()
        XCTAssertNil(tree.retryBlocker(for: "n1"))
        XCTAssertNil(tree.retryBlocker(for: folderA))
        XCTAssertNil(tree.retryBlocker(for: account))
        XCTAssertEqual(tree.retryBlocker(for: "n2"), "Only failed or cancelled notes can be retried")
        XCTAssertNotNil(tree.retryBlocker(for: folderB))

        // Without a kept run to retry from.
        tree.setRetryAvailable(false)
        XCTAssertNotNil(tree.retryBlocker(for: "n1"))

        // Archive and Single File runs never retry, whatever the note did.
        for kind in [ExportRunOutputKind.archive, .singleFile] {
            let other = makeTree()
            other.beginOutput(kind: kind)
            other.setRetryAvailable(true)
            other.setStatus("n1", .failed)
            other.finishCompleted()
            XCTAssertEqual(other.retryBlocker(for: "n1"),
                           "Retry is not available for ZIP, TAR and Single File exports; run the export again")
            XCTAssertEqual(other.retryBlocker(for: folderA), other.retryBlocker(for: "n1"))
        }

        tree.reset()
        XCTAssertFalse(tree.retryAvailable)
    }

    func test_prepareRetry_resetsOnlyFailedAndCancelledNotes() {
        let tree = makeTree()
        let oldFile = URL(fileURLWithPath: "/tmp/does-not-matter/One.md")
        tree.recordOutput(ExportNoteOutput(fileURL: oldFile, attachmentFolderURL: nil), for: "n1")
        tree.recordOutput(ExportNoteOutput(fileURL: oldFile, attachmentFolderURL: nil), for: "n2")
        XCTAssertNotNil(tree.noteOutput(for: "n1"))
        tree.addMessage("✗ boom", for: "n1")
        tree.recordAttachmentFailures(1, for: "n1")
        tree.setStatus("n1", .failed)
        tree.setStatus("n2", .succeeded)
        tree.setStatus("n4", .cancelled)
        tree.finishCancelled()  // n3 never ran
        XCTAssertEqual(tree.runStatus, .cancelled)

        let reset = tree.prepareRetry(["n1", "n2", "n3", "nope"])
        XCTAssertEqual(reset, ["n1", "n3"])
        XCTAssertEqual(tree.status(of: "n1"), .pending)
        XCTAssertEqual(tree.status(of: "n2"), .succeeded)
        XCTAssertEqual(tree.status(of: "n3"), .pending)
        XCTAssertEqual(tree.status(of: "n4"), .cancelled)
        XCTAssertEqual(tree.messages(for: "n1"), [])
        XCTAssertEqual(tree.failedAttachmentCount(for: "n1"), 0)
        XCTAssertNil(tree.noteOutput(for: "n1"), "the old attempt's path survived the reset")
        XCTAssertNotNil(tree.noteOutput(for: "n2"), "a note that was not reset lost its path")
        XCTAssertEqual(tree.runStatus, .running)
        XCTAssertEqual(tree.counts(for: folderA)[.pending], 2)
        XCTAssertEqual(tree.counts(for: folderA)[.failed], 0)
        XCTAssertEqual(tree.counts(for: folderA)[.cancelled], 0)

        // The retried note now goes forward as usual, without the old
        // attachment failure turning it into a warning.
        tree.setStatus("n1", .exporting)
        XCTAssertEqual(tree.currentNoteId, "n1")
        tree.setStatus("n1", .succeeded)
        XCTAssertEqual(tree.status(of: "n1"), .succeeded)

        // Nothing to reset leaves the run as it was.
        let done = makeTree()
        done.finishCompleted()
        XCTAssertEqual(done.prepareRetry(["n1"]), [])
        XCTAssertEqual(done.runStatus, .completed)
    }

    // MARK: - Show Only Problems

    private var onMyMac: String { ExportStatusTree.accountNodeId("On My Mac") }

    func test_showOnlyProblems_offListsEverythingInTreeOrder() {
        let tree = makeTree()
        tree.setStatus("n1", .failed)
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: false), [account, onMyMac])
        XCTAssertEqual(tree.visibleChildIds(of: folderA, onlyProblems: false), ["n1", "n2", folderB])
        XCTAssertEqual(tree.visibleChildIds(of: "n1", onlyProblems: false), [])
        XCTAssertEqual(tree.visibleChildIds(of: "missing", onlyProblems: false), [])
    }

    func test_showOnlyProblems_keepsFailedCancelledAndWarningNotesUnderTheirContainers() {
        let tree = makeTree()
        tree.setStatus("n1", .succeeded)
        tree.addMessage("x", for: "n3", isWarning: true)
        tree.setStatus("n3", .succeeded)  // becomes a warning
        tree.setStatus("n4", .cancelled)
        XCTAssertEqual(tree.status(of: "n3"), .warning)

        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [account, onMyMac])
        XCTAssertEqual(tree.visibleChildIds(of: account, onlyProblems: true), [folderA])
        // n1 succeeded and n2 is still waiting; only the folder holding n3 stays.
        XCTAssertEqual(tree.visibleChildIds(of: folderA, onlyProblems: true), [folderB])
        XCTAssertEqual(tree.visibleChildIds(of: folderB, onlyProblems: true), ["n3"])
        XCTAssertEqual(tree.visibleChildIds(of: onMyMac, onlyProblems: true), ["n4"])
        XCTAssertTrue(tree.hasAnyProblems)

        // A failure shows next to the folder that holds the warning.
        tree.setStatus("n2", .failed)
        XCTAssertEqual(tree.visibleChildIds(of: folderA, onlyProblems: true), ["n2", folderB])
    }

    func test_showOnlyProblems_dropsWholeAccountsWithoutProblems() {
        let tree = makeTree()
        tree.setStatus("n1", .failed)
        tree.setStatus("n4", .succeeded)
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [account])
        XCTAssertEqual(tree.visibleChildIds(of: folderA, onlyProblems: true), ["n1"])
        XCTAssertTrue(tree.hasProblems(account))
        XCTAssertFalse(tree.hasProblems(onMyMac))
        XCTAssertFalse(tree.hasProblems(folderB))
    }

    func test_showOnlyProblems_isEmptyWhenNothingWentWrong() {
        let tree = makeTree()
        tree.setStatus("n1", .succeeded)
        tree.setStatus("n3", .processed)
        tree.setStatus("n4", .succeeded)
        // A warning logged mid-export is not a problem until the note ends with it.
        tree.setStatus("n2", .exporting)
        tree.addMessage("x", for: "n2", isWarning: true)
        XCTAssertFalse(tree.hasAnyProblems)
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [])
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: false).count, 2)

        tree.setStatus("n2", .succeeded)  // ends as a warning
        XCTAssertTrue(tree.hasAnyProblems)
        XCTAssertEqual(tree.visibleChildIds(of: folderA, onlyProblems: true), ["n2"])
    }

    func test_showOnlyProblems_retriedNotesLeaveTheFilter() {
        let tree = makeTree()
        tree.setStatus("n1", .failed)
        tree.setStatus("n4", .cancelled)
        tree.finishCompleted()
        tree.prepareRetry(["n1"])
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [onMyMac])
        tree.setStatus("n1", .exporting)
        tree.setStatus("n1", .failed)
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [account, onMyMac])

        tree.reset()
        XCTAssertFalse(tree.hasAnyProblems)
        XCTAssertEqual(tree.visibleChildIds(of: nil, onlyProblems: true), [])
    }

    func test_finderURL_fallsBackToNearestExistingFolder() throws {
        let root = try makeOutputRoot()
        let tree = ExportStatusTree(publishInterval: 0)
        tree.reset()
        tree.replaceLayout(with: [
            placement("n1", folder: "A", account: "iCloud", root: root),
            placement("n3", folder: "A/B", account: "iCloud", root: root),
        ])
        tree.beginOutput(kind: .folder)

        // Nothing under the root exists yet: the root itself.
        XCTAssertEqual(tree.finderURL(for: folderB)?.path, root.path)
        XCTAssertEqual(tree.finderURL(for: "n3")?.path, root.path)

        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("iCloud/A"), withIntermediateDirectories: true)
        XCTAssertEqual(tree.finderURL(for: folderB)?.path, root.appendingPathComponent("iCloud/A").path)
        // A note with no file shows its folder.
        XCTAssertEqual(tree.finderURL(for: "n1")?.path, root.appendingPathComponent("iCloud/A").path)

        let file = root.appendingPathComponent("iCloud/A/One.md")
        try Data("x".utf8).write(to: file)
        tree.recordOutput(ExportNoteOutput(fileURL: file, attachmentFolderURL: nil), for: "n1")
        XCTAssertEqual(tree.finderURL(for: "n1"), file)

        try FileManager.default.removeItem(at: root)
        XCTAssertNil(tree.finderURL(for: folderB))
    }

    // MARK: - Publishing

    func test_manyMutations_publishOnce() {
        let tree = ExportStatusTree(publishInterval: 0.1)
        let entries: [Entry] = (0..<1000).map {
            (noteId: "n\($0)", title: "Note \($0)", folderName: "F", accountName: "Acct")
        }
        var publishes = 0
        let cancellable = tree.objectWillChange.sink { publishes += 1 }
        defer { cancellable.cancel() }

        tree.build(entries: entries)
        for entry in entries {
            tree.setStatus(entry.noteId, .exporting)
            tree.setStatus(entry.noteId, .succeeded)
        }
        XCTAssertEqual(publishes, 0, "Nothing is published synchronously")

        let settled = expectation(description: "coalesced publish")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(publishes, 1)
    }

    // MARK: - Scale

    func test_largeExport_buildAndFinishStayLinear() {
        // 10k notes over 200 folders, three levels deep. A quadratic slip in
        // build or setStatus shows up here as a timeout-sized measurement.
        let entries: [Entry] = (0..<10_000).map { index in
            let folder = index % 200
            return (noteId: "note-\(index)", title: "Note \(index)",
                    folderName: "Top\(folder % 10)/Mid\(folder % 40)/Leaf\(folder)", accountName: "Acct")
        }
        measure {
            let tree = ExportStatusTree(publishInterval: 0)
            tree.reset()
            tree.build(entries: entries)
            for entry in entries {
                tree.setStatus(entry.noteId, .exporting)
                tree.setStatus(entry.noteId, .succeeded)
            }
            XCTAssertEqual(tree.overallCounts[.succeeded], 10_000)
        }
    }
}
