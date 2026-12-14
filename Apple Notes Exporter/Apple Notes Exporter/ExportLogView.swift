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

/// The Export Log window. Shows either the flat log or the per-note status
/// tree, chosen with a Tree/Log control that is remembered across launches.
///
/// This view observes nothing that changes during an export: the log pane
/// observes the view model and the tree pane observes only the status tree,
/// so a log line redraws the log and nothing else.
struct ExportLogView: View {
    var onClose: () -> Void

    @State private var logFilter: LogFilter = .all
    @AppStorage("exportLogViewMode") private var viewMode: ViewMode = .log

    enum LogFilter: String, CaseIterable {
        case all = "Show All"
        case errorsOnly = "Show Errors Only"
    }

    enum ViewMode: String, CaseIterable {
        case tree = "Tree"
        case log = "Log"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Export Log")
                    .font(.title)

                Spacer()

                Picker("View", selection: $viewMode) {
                    ForEach(ViewMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .labelsHidden()
                .fixedSize()
            }

            Group {
                switch viewMode {
                case .log:
                    ExportLogPane(errorsOnly: logFilter == .errorsOnly)
                case .tree:
                    ExportStatusTreeView(errorsOnly: logFilter == .errorsOnly)
                }
            }
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(SwiftUI.Color.gray.opacity(0.3), lineWidth: 1)
            )

            // Filter controls and close button below the log. The filter
            // applies to both views.
            HStack {
                // Radio buttons horizontally on the left
                HStack(spacing: 15) {
                    ForEach(LogFilter.allCases, id: \.self) { filter in
                        Button(action: {
                            logFilter = filter
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: logFilter == filter ? "circle.inset.filled" : "circle")
                                    .font(.system(size: 12))
                                Text(filter.rawValue)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Button {
                    onClose()
                } label: {
                    Text("Close")
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 400)
    }
}

// MARK: - Log Pane

/// The flat log. The only part of the window that observes the view model.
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

// MARK: - Esc Key Monitor

/// Closes one window on Esc, even while its read-only log text view has focus.
///
/// The monitor used to be added on every appear of the view and never
/// removed, so each reopening of the window stacked another one, and it
/// swallowed Esc in every window of the app. It is now tied to the window
/// itself: it only acts on key events aimed at that window (so Esc in the
/// details popover, which has a window of its own, still closes just the
/// popover), and it removes itself when the window closes. It does not rely
/// on SwiftUI sending onDisappear for a hosting view in a closed window.
/// Both callbacks run on the main thread: local event monitors always do,
/// and willCloseNotification is posted on the main thread.
final class EscKeyMonitor {
    private var keyMonitor: Any?
    private var closeObserver: NSObjectProtocol?

    /// Install a monitor for `window`. The monitor keeps itself alive until
    /// the window closes, so the caller does not need to hold on to it.
    static func install(on window: NSWindow) {
        let monitor = EscKeyMonitor()
        monitor.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard event.keyCode == 53, // Esc key
                  let window = window,
                  event.window === window,
                  window.attachedSheet == nil else {
                return event
            }
            window.performClose(nil)
            return nil
        }
        // The observer block owns the monitor until the window closes.
        monitor.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: nil
        ) { _ in
            monitor.remove()
        }
    }

    private func remove() {
        if let keyMonitor = keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let closeObserver = closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        closeObserver = nil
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
