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

struct ExportView: View {
    @ObservedObject var sharedState: AppleNotesExporterState
    @EnvironmentObject var exportViewModel: ExportViewModel
    @AppStorage("outputPath") private var outputPath: String = ""
    /// Whether the Details panel (status tree and log) is open. Remembered, so
    /// someone who always watches the tree does not have to open it each time.
    @AppStorage("exportShowDetails") private var showDetails = false

    /// Sheet width with the panel closed and open. Open leaves room for long
    /// note titles next to their status.
    private static let compactWidth: CGFloat = 400
    private static let expandedWidth: CGFloat = 640
    private static let detailsHeight: CGFloat = 380

    var body: some View {
        VStack(spacing: 10) {
            // Export status
            VStack(alignment: .leading, spacing: 3) {
                Text("Exporting Notes")
                    .font(.title)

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

            if showDetails {
                ExportDetailsView()
                    .frame(height: Self.detailsHeight)
                    .transition(.opacity)
            }

            // Action buttons
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showDetails.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(showDetails ? 90 : 0))
                    Text("Details")
                }
                .help(showDetails ? "Hide the per-note status and log" : "Show the per-note status and log")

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

                Spacer()

                if case .exporting = exportViewModel.exportState {
                    Button {
                        Logger.noteExport.info("User triggered export cancellation")
                        exportViewModel.cancelExport()
                    } label: {
                        Text(exportViewModel.shouldCancel ? "Cancelling..." : "Cancel Export")
                    }
                    .disabled(exportViewModel.shouldCancel)
                } else {
                    Button {
                        exportViewModel.reset()
                        sharedState.showProgressWindow = false
                    } label: {
                        Text("Done")
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(15)
        .frame(width: showDetails ? Self.expandedWidth : Self.compactWidth)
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

