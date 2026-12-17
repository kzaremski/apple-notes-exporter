//
//  ExportLogView.swift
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

/// The Details panel of the export sheet: the per-note status tree or the
/// flat log, chosen with a Tree/Log control that is remembered across
/// launches. Tree is the default.
///
/// This view observes nothing that changes during an export: the log pane
/// observes the view model and the tree pane observes only the status tree,
/// so a log line redraws the log and nothing else.
struct ExportDetailsView: View {
    @AppStorage("exportDetailsViewMode") private var viewMode: ViewMode = .tree
    @State private var errorsOnly = false

    enum ViewMode: String, CaseIterable {
        case tree = "Tree"
        case log = "Log"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("View", selection: $viewMode) {
                    ForEach(ViewMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .labelsHidden()
                .fixedSize()

                ExportRunSummary()
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Applies to both views.
                Toggle("Errors only", isOn: $errorsOnly)
                    .help("Show only notes that failed or exported with warnings")
            }

            Group {
                switch viewMode {
                case .log:
                    ExportLogPane(errorsOnly: errorsOnly)
                case .tree:
                    ExportStatusTreeView(errorsOnly: errorsOnly)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The tree draws its own border (see finderListStyle); the log
            // needs one to match.
            .border(viewMode == .log ? SwiftUI.Color(NSColor.separatorColor) : SwiftUI.Color.clear, width: 1)
        }
    }
}

// MARK: - Log Pane

/// The flat log. The only part of the panel that observes the view model.
@MainActor
struct ExportLogPane: View {
    @EnvironmentObject var exportViewModel: ExportViewModel
    let errorsOnly: Bool

    /// Errors Only keeps failures and warnings, the same set the tree
    /// view shows in that mode.
    var filteredLogEntries: [String] {
        guard errorsOnly else { return exportViewModel.exportLog }
        return exportViewModel.exportLog.filter(ExportLogLine.isErrorOrWarning)
    }

    var body: some View {
        // Use NSTextView for selectable text with color support
        SelectableLogView(logEntries: filteredLogEntries)
    }
}

// MARK: - Selectable Log View

struct SelectableLogView: NSViewRepresentable {
    let logEntries: [String]

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let textView = NSTextView()

        // Configure text view
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.textColor = NSColor.labelColor
        textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        // Configure scroll view
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }

        // Create attributed string with colors
        let attributedString = NSMutableAttributedString()

        for entry in logEntries {
            var color: NSColor = .labelColor

            // Determine color based on entry content (use adaptive colors for light/dark mode)
            if entry.contains("✓") {
                // Success: darker green for light mode, brighter green for dark mode
                color = NSColor.systemGreen
            } else if entry.contains("✗") {
                // Error: darker red for light mode, brighter red for dark mode
                color = NSColor.systemRed
            }

            let attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: color,
                .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            ]

            let line = NSAttributedString(string: entry + "\n", attributes: attributes)
            attributedString.append(line)
        }

        // Update text view
        textView.textStorage?.setAttributedString(attributedString)

        // Auto-scroll to bottom
        textView.scrollToEndOfDocument(nil)
    }
}
