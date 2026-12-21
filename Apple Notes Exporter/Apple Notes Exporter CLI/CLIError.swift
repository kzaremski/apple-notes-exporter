//
//  CLIError.swift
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

// MARK: - CLI Errors

enum CLIError: Error {
    case databaseUnavailable
    case noNotesFound
    case invalidOutputDirectory(String)
    case unsupportedFormat(ExportFormat)
    case repositoryError(String)
    case fileSystemError(String)
    /// A --folder value matched no folder. Selecting nothing must not silently
    /// widen to selecting everything.
    case unknownFolder(requested: [String], available: [String])
    /// A --folder value is the id of a folder Apple Notes hides, given
    /// without --include-deleted. Its notes are Recently Deleted notes.
    case hiddenFolder(requested: [String])
    /// Two flags that cannot be used together.
    case incompatibleOptions(String)

    var exitCode: Int32 {
        switch self {
        case .databaseUnavailable:    return 2
        case .noNotesFound:           return 0   // not an error — empty result
        case .invalidOutputDirectory: return 2
        case .unsupportedFormat:      return 2
        case .repositoryError:        return 2
        case .fileSystemError:        return 1
        case .unknownFolder:          return 2
        case .hiddenFolder:           return 2
        case .incompatibleOptions:    return 2
        }
    }

    var errorCode: String {
        switch self {
        case .databaseUnavailable:       return "databaseUnavailable"
        case .noNotesFound:              return "noNotesFound"
        case .invalidOutputDirectory:    return "invalidOutputDirectory"
        case .unsupportedFormat:         return "unsupportedFormat"
        case .repositoryError:           return "repositoryError"
        case .fileSystemError:           return "fileSystemError"
        case .unknownFolder:             return "unknownFolder"
        case .hiddenFolder:              return "hiddenFolder"
        case .incompatibleOptions:       return "incompatibleOptions"
        }
    }

    var message: String {
        switch self {
        case .databaseUnavailable:
            return "Can't open the Notes database. This usually means Full Disk Access isn't granted to your terminal. Open System Settings > Privacy & Security > Full Disk Access, add Terminal (or iTerm), restart it, and try again."
        case .noNotesFound:
            return "No notes matched the given filters. Try 'notes-export list-notes' without filters to see what's available."
        case .invalidOutputDirectory(let path):
            return "Could not create or write to output directory: \(path). Check the path exists and you have write permission."
        case .unsupportedFormat(let format):
            return "Format '\(format.rawValue)' can't be exported in this context. This usually means the format was requested in a code path that doesn't handle it; file a bug if you see this."
        case .repositoryError(let detail):
            return "Failed while reading Notes: \(detail)"
        case .fileSystemError(let detail):
            return "Failed while writing to disk: \(detail)"
        case .incompatibleOptions(let detail):
            return detail
        case .hiddenFolder(let requested):
            return hiddenFolderFilterMessage(requested, remedy: "Add --include-deleted")
        case .unknownFolder(let requested, let available):
            let missing = requested.map { "'\($0)'" }.joined(separator: ", ")
            let plural = requested.count == 1 ? "No folder matches" : "No folders match"
            var text = "\(plural) \(missing). "
            text += "--folder takes an exact folder name or id; use --folder-contains for a substring match. "
            if available.isEmpty {
                text += "Run 'notes-export list-folders' to see what is available."
            } else {
                let shown = available.prefix(15).map { "'\($0)'" }.joined(separator: ", ")
                text += "Available folders: \(shown)"
                if available.count > 15 {
                    text += ", and \(available.count - 15) more (see 'notes-export list-folders')"
                }
                text += "."
            }
            return text
        }
    }
}
