//
//  ListFoldersCommand.swift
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

import ArgumentParser
import Foundation

// MARK: - list-folders

struct ListFoldersCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list-folders",
        abstract: "List folders across all accounts, or within a specific account.",
        discussion: """
        Folders Apple Notes does not show (deleted folders, folders inside a \
        deleted folder, folders of a deleted account, and the Recently Deleted \
        folder) are left out. --include-hidden lists them too, with the reason \
        each one is hidden. --diagnose prints only counts (no folder names) \
        that are safe to paste into a bug report.
        """
    )

    @Option(name: .long, help: "Filter folders by account name (partial match, case-insensitive).")
    var account: String?

    @Flag(name: .long, help: "Also list folders Apple Notes does not show, with the reason each is hidden.")
    var includeHidden: Bool = false

    @Flag(name: .long, help: "Print name-free folder counts for a bug report instead of the folder list. Covers the whole library.")
    var diagnose: Bool = false

    @OptionGroup var dbOptions: DatabaseOptions
    @OptionGroup var formatOptions: FormatOptions

    func run() async throws {
        let engine = CLIExportEngine(databasePath: dbOptions.resolvedDB)

        if diagnose {
            let report: FolderVisibilityReport
            do {
                report = try await engine.fetchFolderVisibility()
            } catch {
                CLIOutput.writeError(.databaseUnavailable)
                throw ExitCode(CLIError.databaseUnavailable.exitCode)
            }
            printDiagnostics(FolderDiagnostics(report: report))
            return
        }

        let accounts: [NotesAccount]
        let records: [FolderVisibilityRecord]
        do {
            async let a = engine.fetchAccounts()
            if includeHidden {
                async let r = engine.fetchFolderVisibility()
                let (fetchedAccounts, report) = try await (a, r)
                accounts = fetchedAccounts
                records = report.records
            } else {
                async let f = engine.fetchFolders()
                let (fetchedAccounts, folders) = try await (a, f)
                accounts = fetchedAccounts
                records = folders.map { FolderVisibilityRecord(folder: $0) }
            }
        } catch {
            CLIOutput.writeError(.databaseUnavailable)
            throw ExitCode(CLIError.databaseUnavailable.exitCode)
        }

        // Build account lookup
        var accountLookup: [String: String] = [:]
        for acct in accounts { accountLookup[acct.id] = acct.name }

        // Filter by account if requested
        let filtered: [FolderVisibilityRecord]
        if let accountFilter = account?.lowercased() {
            let matchingAccountIds = accounts
                .filter { $0.name.lowercased().contains(accountFilter) }
                .map { $0.id }
            filtered = records.filter { matchingAccountIds.contains($0.folder.accountId) }
        } else {
            filtered = records
        }

        if formatOptions.isJSON {
            struct FolderJSON: Encodable {
                let id: String
                let name: String
                let parentId: String?
                let accountId: String
                let accountName: String
                // Only present with --include-hidden, so the default output
                // keeps its existing shape.
                let hidden: Bool?
                let hiddenReasons: [String]?
            }
            struct Output: Encodable {
                let folders: [FolderJSON]
                let count: Int
            }
            let output = Output(
                folders: filtered.map { record in
                    let folder = record.folder
                    return FolderJSON(
                        id: folder.id,
                        name: folder.name,
                        parentId: folder.parentId,
                        accountId: folder.accountId,
                        accountName: accountLookup[folder.accountId] ?? "Unknown",
                        hidden: includeHidden ? record.isHidden : nil,
                        hiddenReasons: includeHidden ? record.hiddenReason.names : nil
                    )
                },
                count: filtered.count
            )
            CLIOutput.writeJSON(output)
        } else {
            for record in filtered {
                let folder = record.folder
                let accountName = accountLookup[folder.accountId] ?? "Unknown"
                let parentInfo = folder.parentId.map { " (parent: \($0))" } ?? ""
                let reasonInfo = includeHidden ? "\t\(record.isHidden ? "hidden" : "shown"): \(record.hiddenReason.label)" : ""
                print("\(folder.id)\t\(folder.name)\t[\(accountName)]\(parentInfo)\(reasonInfo)")
            }
            print("Total: \(filtered.count)")
        }
    }

    private func printDiagnostics(_ diagnostics: FolderDiagnostics) {
        if formatOptions.isJSON {
            CLIOutput.writeJSON(diagnostics)
            return
        }
        func table(_ title: String, _ counts: [String: Int]) {
            print("\(title):")
            for key in counts.keys.sorted() {
                print("  \(key)\t\(counts[key]!)")
            }
        }
        print("Schema version: \(diagnostics.schemaVersion.map { String($0) } ?? "unknown")")
        print("Visibility query: \(diagnostics.visibilityAvailable ? "full" : "fallback (minimal)")")
        print("Columns:")
        for name in DatabaseNotesRepository.folderStateColumns {
            if let present = diagnostics.columns[name] {
                print("  \(name)\t\(present ? "yes" : "no")")
            }
        }
        print("Folders: \(diagnostics.totalFolders) total, \(diagnostics.visibleFolders) shown, \(diagnostics.hiddenFolders) hidden")
        table("Reason combinations", diagnostics.reasonCombinations)
        table("Reason counts", diagnostics.reasonCounts)
        table("ZFOLDERTYPE", diagnostics.folderTypes)
        table("Parent", diagnostics.parentStates)
        table("Owner", diagnostics.ownerStates)
        print("Folders sharing a title with another folder: \(diagnostics.foldersWithDuplicateTitles)")
    }
}
