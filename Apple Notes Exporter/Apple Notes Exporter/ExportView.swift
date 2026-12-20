//
//  ExportView.swift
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
import OSLog

/// One size for the sheets over the main window (the note selector, the
/// format options and the export sheet), so moving between them does not
/// resize the sheet.
enum SheetSize {
    static let width: CGFloat = 640
    static let height: CGFloat = 520
}

struct ExportView: View {
    @ObservedObject var sharedState: AppleNotesExporterState
    @EnvironmentObject var exportViewModel: ExportViewModel
    @AppStorage("outputPath") private var outputPath: String = ""
    /// Show the plain log in place of the tree. Remembered across exports.
    @AppStorage("exportShowLogText") private var showLogText = false
    /// Errors and warnings only, in the log text and what Copy copies.
    @State private var logErrorsOnly = false
    /// The tree's Show Only Problems. Kept here so it survives a trip to the
    /// log text and back.
    @State private var treeProblemsOnly = false


    var body: some View {
        VStack(spacing: 10) {
            Text("Exporting Notes")
                .font(.title)
                .frame(maxWidth: .infinity, alignment: .leading)

            // The tree follows the note being exported; the log is the same
            // run as text.
            Group {
                if showLogText {
                    ExportLogPane(errorsOnly: logErrorsOnly)
                        .border(SwiftUI.Color(NSColor.separatorColor), width: 1)
                } else {
                    ExportStatusTreeView(onlyProblems: $treeProblemsOnly, followsCurrentNote: true) { ids in
                        Task { await exportViewModel.retryNotes(ids) }
                    }
                }
            }
            // Takes whatever height the status and buttons leave.
            .frame(maxHeight: .infinity)

            // Export status
            VStack(alignment: .leading, spacing: 3) {
                if case .exporting(let progress) = exportViewModel.exportState {
                    progressBar(value: progress.percentage, message: progress.message)
                } else if case .idle = exportViewModel.exportState {
                    // The sheet opens a moment before the export task sets its
                    // first state. Show an empty bar rather than nothing.
                    progressBar(value: 0, message: "Preparing export...")
                } else if case .completed(let stats) = exportViewModel.exportState {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("Export completed successfully!")
                                .font(.headline)
                        }

                        // Show statistics
                        if stats.failedAttachments > 0 {
                            HStack {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundColor(.orange)
                                Text("\(stats.failedAttachments) attachment\(stats.failedAttachments == 1 ? "" : "s") failed")
                                    .font(.headline)
                                    .foregroundColor(.orange)
                            }
                        }

                        if stats.failedNotes > 0 {
                            HStack {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.red)
                                Text("\(stats.failedNotes) note\(stats.failedNotes == 1 ? "" : "s") failed")
                                    .font(.headline)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                } else if case .cancelled = exportViewModel.exportState {
                    HStack {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.orange)
                        Text("Export cancelled")
                            .font(.headline)
                    }
                } else if case .error(let message) = exportViewModel.exportState {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Export failed")
                                .font(.headline)
                            Text(message)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Action buttons
            HStack {
                Toggle("View log text", isOn: $showLogText)
                    .help("Show the export log as plain text instead of the tree")

                if showLogText {
                    Toggle("Only errors", isOn: $logErrorsOnly)
                        .help("Show only errors and warnings")

                    Button {
                        copyLog()
                    } label: {
                        // Small scale: the full-size clipboard glyph is taller
                        // than the text and stretched this button above the
                        // others in the row.
                        Image(systemName: "doc.on.clipboard")
                            .imageScale(.small)
                        Text(logErrorsOnly ? "Copy error log" : "Copy full log")
                    }
                    .help(logErrorsOnly ? "Copy the errors and warnings" : "Copy the whole export log")
                }

                Spacer()

                if case .completed = exportViewModel.exportState {
                    // Opening an archive hands it to Archive Utility, which
                    // expands it right back into a folder, and opening a single
                    // exported file launches whatever app owns the extension.
                    // Reveal anything that is not a folder instead.
                    let artifact = exportViewModel.lastExportArtifactURL
                        ?? (outputPath.isEmpty ? nil : URL(fileURLWithPath: outputPath))
                    let archive = artifact
                        .flatMap { ExportArchiveFormat(rawValue: $0.pathExtension.lowercased()) }
                    let isFolder = artifact.map(Self.isDirectory) ?? true

                    Button {
                        guard let artifact else { return }
                        if isFolder {
                            NSWorkspace.shared.open(artifact)
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([artifact])
                        }
                    } label: {
                        Image(systemName: archive?.systemImage ?? (isFolder ? "folder" : "doc.text"))
                        if let archive {
                            Text("Show \(archive.fileExtension.uppercased()) File in Finder")
                        } else {
                            Text(isFolder ? "Open Output Folder" : "Show File in Finder")
                        }
                    }
                    .disabled(artifact == nil)
                }

                if case .exporting = exportViewModel.exportState {
                    Button {
                        Logger.noteExport.info("User triggered export cancellation")
                        exportViewModel.cancelExport()
                    } label: {
                        Text(exportViewModel.shouldCancel ? "Cancelling..." : "Cancel Export")
                    }
                    .disabled(exportViewModel.shouldCancel)
                } else {
                    // Closes the sheet only. The run stays (tree, log,
                    // retry) for File > Show Last Export until the next
                    // export starts.
                    Button {
                        sharedState.showProgressWindow = false
                    } label: {
                        Text("Done")
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(15)
        .frame(width: SheetSize.width, height: SheetSize.height)
    }

    /// Copy the log as shown: all of it, or only errors and warnings.
    private func copyLog() {
        let lines = logErrorsOnly
            ? exportViewModel.exportLog.filter(ExportLogLine.isErrorOrWarning)
            : exportViewModel.exportLog
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private func progressBar(value: Double, message: String) -> some View {
        ProgressView(value: value) {
            Text(message)
                .font(.headline)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .progressViewStyle(LinearProgressViewStyle())
    }

    /// Whether the export landed as a folder rather than a single file, which
    /// decides between opening it and revealing it in Finder.
    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}

