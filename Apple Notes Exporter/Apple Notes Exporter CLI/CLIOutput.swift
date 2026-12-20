//
//  CLIOutput.swift
//  Apple Notes Exporter CLI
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

// MARK: - Output Helpers

enum CLIOutput {

    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    /// Write an Encodable value as pretty-printed JSON to stdout.
    static func writeJSON<T: Encodable>(_ value: T) {
        do {
            let data = try encoder.encode(value)
            print(String(data: data, encoding: .utf8) ?? "{}")
        } catch {
            writeError(CLIError.repositoryError("JSON encoding failed: \(error.localizedDescription)"))
        }
    }

    /// Write a structured JSON error object to stderr and exit.
    static func writeError(_ error: CLIError) {
        let payload: [String: String] = [
            "error": error.errorCode,
            "message": error.message
        ]
        if let data = try? encoder.encode(payload),
           let str = String(data: data, encoding: .utf8) {
            writeStderr(str)
        }
    }

    /// Write a plain-text progress line to stderr (visible but not captured by JSON consumers).
    static func writeProgress(_ current: Int, _ total: Int, note: String? = nil) {
        if let note = note {
            fputs("\(plainProgressLine(current: current, total: total)) \(note)\n", stderr)
        } else {
            fputs(plainProgressLine(current: current, total: total) + "\n", stderr)
        }
    }

    /// Write an arbitrary message to stderr. While a live progress line is
    /// on screen the message goes above it, so the two do not run together.
    static func writeStderr(_ message: String) {
        if let reporter = liveProgressReporter {
            reporter.printAbove(message)
        } else {
            fputs(message + "\n", stderr)
        }
    }

    // MARK: Progress lines

    /// "[12/340]": the progress line when stderr is not a terminal, one per
    /// update, unchanged from before the time estimate.
    static func plainProgressLine(current: Int, total: Int) -> String {
        "[\(current)/\(total)]"
    }

    /// The live progress line on a terminal, worded like the app's:
    /// "[12/340] about 4 min remaining". Until the estimator has enough to go
    /// on it says an estimate is coming; once every note is done it is the
    /// count alone.
    static func liveProgressLine(current: Int, total: Int, remaining: TimeInterval?) -> String {
        let base = plainProgressLine(current: current, total: total)
        guard current < total else { return base }
        guard let remaining else { return "\(base) estimating time remaining\u{2026}" }
        return "\(base) \(ExportTimeEstimator.describe(remaining)) remaining"
    }

    private static let liveProgressLock = NSLock()
    private static var _liveProgressReporter: CLIProgressReporter?

    /// The reporter drawing a live line on stderr, if any; writeStderr and
    /// writeError print above its line.
    static var liveProgressReporter: CLIProgressReporter? {
        get { liveProgressLock.lock(); defer { liveProgressLock.unlock() }; return _liveProgressReporter }
        set { liveProgressLock.lock(); _liveProgressReporter = newValue; liveProgressLock.unlock() }
    }
}

// MARK: - Progress Reporter

/// Turns the export engine's progress events into stderr output.
///
/// On a terminal it keeps one line, rewritten in place, with the count and
/// the time left from the same ExportTimeEstimator the app uses. The time
/// shown changes at most once per ExportTimeEstimator.displayInterval, so it
/// does not flicker as notes finish. Anywhere else (a pipe, a file, a log) it
/// prints one "[n/total]" line per update, as the CLI always has. MCP and
/// Shortcuts do not use it: stdout is the MCP server's JSON-RPC channel.
final class CLIProgressReporter: @unchecked Sendable {

    enum Mode: Equatable {
        /// One "[n/total]" line per update.
        case lines
        /// One line rewritten in place, with the time left.
        case live
    }

    /// Live only on a terminal that understands the erase-line escape.
    static func mode(stderrIsTerminal: Bool, environment: [String: String]) -> Mode {
        guard stderrIsTerminal, let term = environment["TERM"], !term.isEmpty, term != "dumb" else {
            return .lines
        }
        return .live
    }

    /// The mode for this process's stderr.
    static func currentMode() -> Mode {
        mode(stderrIsTerminal: isatty(STDERR_FILENO) != 0, environment: ProcessInfo.processInfo.environment)
    }

    /// Return to the start of the line and erase it.
    static let clearLine = "\r\u{1B}[K"

    let mode: Mode
    private let write: (String) -> Void
    private let lock = NSLock()
    private var estimator: ExportTimeEstimator?
    /// The time left on screen and when it was last changed.
    private var shownRemaining: TimeInterval?
    private var remainingUpdatedAt: TimeInterval?
    /// The live line currently on screen, if any.
    private var shownLine: String?

    init(mode: Mode, write: @escaping (String) -> Void = { fputs($0, stderr) }) {
        self.mode = mode
        self.write = write
    }

    func report(_ event: CLIExportEngine.ProgressEvent) {
        lock.lock(); defer { lock.unlock() }
        switch mode {
        case .lines:
            write(CLIOutput.plainProgressLine(current: event.current, total: event.total) + "\n")
        case .live:
            var estimator = self.estimator ?? ExportTimeEstimator(totalWork: event.totalWork)
            if let cost = event.finishedCost {
                estimator.noteFinished(cost: cost, elapsed: event.elapsed)
            }
            let remaining = estimator.remaining(elapsed: event.elapsed)
            self.estimator = estimator
            if remainingUpdatedAt.map({ event.elapsed - $0 >= ExportTimeEstimator.displayInterval }) ?? true {
                shownRemaining = remaining
                remainingUpdatedAt = event.elapsed
            }
            let line = CLIOutput.liveProgressLine(
                current: event.current, total: event.total, remaining: shownRemaining
            )
            guard line != shownLine else { return }
            write(Self.clearLine + line)
            shownLine = line
        }
    }

    /// Print a message on its own line above the live line, then redraw it.
    func printAbove(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        if let shownLine {
            write(Self.clearLine + message + "\n" + shownLine)
        } else {
            write(message + "\n")
        }
    }

    /// Erase the live line, so what follows starts on a clean line.
    func finish() {
        lock.lock(); defer { lock.unlock() }
        if shownLine != nil { write(Self.clearLine) }
        shownLine = nil
    }
}

// MARK: - ExportFormat CLI Extension

extension ExportFormat {
    /// Initialize from a CLI string (case-insensitive, accepts aliases).
    init?(cliString: String) {
        switch cliString.lowercased() {
        case "html":                 self = .html
        case "md", "markdown":       self = .markdown
        case "anytype":             self = .anytype
        case "rtf":                  self = .rtf
        case "txt", "text":          self = .txt
        case "tex", "latex":         self = .tex
        case "pdf":                  self = .pdf
        case "pdf-vector", "pdfvector", "vector-pdf":
                                     self = .pdfVector
        case "json":                 self = .json
        case "jsonl", "ndjson":      self = .jsonl
        case "xml":                  self = .xml
        case "csv":                  self = .csv
        case "opml":                 self = .opml
        case "org":                  self = .org
        case "docx", "word":         self = .docx
        case "odt":                  self = .odt
        case "epub":                 self = .epub
        case "enex", "evernote":     self = .enex
        default:                     return nil
        }
    }
}
