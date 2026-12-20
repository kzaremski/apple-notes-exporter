//
//  ExportCommand.swift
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

// MARK: - export

struct ExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export notes to files, preserving the account/folder hierarchy.",
        discussion: """
        Creates one file per note under <output>/<account>/<folder>/, plus
        an optional "<note> (Attachments)/" folder for any images, PDFs,
        drawings, and other attachments.

        Supported formats (\(ExportFormat.allCases.count)):
          Documents:  html, pdf, pdf-vector, markdown, rtf, txt, tex, docx, odt, epub
          Data:       json, jsonl, xml, csv
          Outlines:   opml, org
          Interchange: enex, anytype
        PDF uses headless WebKit and may take a few seconds per note.
        PDF-VECTOR redraws Apple Pencil handwriting as vector art instead of
        the low-resolution image Notes keeps for it, splitting the canvas
        across pages. Notes without handwriting fall back to plain PDF.
        --page-size and --landscape set the paper; --split sets how much
        canvas each page carries, e.g. --split ipad-11-portrait for one
        11-inch iPad screen per page.
        DOCX and ODT use their own --docx-font and --docx-font-size (Calibri
        11pt by default); headings scale with the body size.

        Incremental sync (--incremental) writes a sync manifest to the
        output directory so subsequent runs only re-export changed notes.
        Use --reset-sync to force a full re-export, for example after changing
        fonts, since unchanged notes are otherwise skipped.

        --zip and --tar deliver the same export as one archive. Pass --output
        ending in .zip or .tar to name it, or a directory to get
        "Apple Notes Export.<ext>" inside. File dates are preserved either way.

        --concatenate joins every note into one file. Pass --output ending in
        the format's extension to name that file, or a directory to get
        "Exported Notes.<ext>" inside.
        """
    )

    // Required
    @Option(name: .shortAndLong, help: "Output directory (will be created if it does not exist).")
    var output: String

    @Option(name: .shortAndLong, help: "Export format: \(ExportFormat.advertisedTokens).")
    var format: String = "markdown"

    // Note selection filters
    @Option(name: .long, help: "Export these note IDs (comma-separated). Combined with --folder as a union.")
    var notes: String?

    @Option(name: .long, help: "Filter by account name (partial match, case-insensitive).")
    var account: String?

    @Option(name: .long, help: "Folder name (exact, case-insensitive) or folder id. Repeat or comma-separate to select several. Includes subfolders unless --no-subfolders. A hidden folder id (list-folders --include-hidden) needs --include-deleted.")
    var folder: [String] = []

    @Flag(name: .long, help: "Treat --folder as a case-insensitive substring instead of an exact name.")
    var folderContains: Bool = false

    @Flag(name: .long, help: "Do not include notes in subfolders of --folder.")
    var noSubfolders: Bool = false

    @Flag(name: .long, help: "Include Recently Deleted notes. Also implied by --folder 'Recently Deleted'.")
    var includeDeleted: Bool = false

    @Option(name: .long, help: "Filter notes whose title contains this string (case-insensitive).")
    var titleContains: String?

    @Option(name: .long, help: "Include notes modified after this ISO 8601 date.")
    var modifiedAfter: String?

    @Option(name: .long, help: "Include notes modified before this ISO 8601 date.")
    var modifiedBefore: String?

    // Export options
    @Flag(name: .long, help: "Skip exporting attachments.")
    var noAttachments: Bool = false

    @Flag(name: .long, help: "Write all attachments under <output>/Attachments/ instead of a folder beside each note.")
    var sharedAttachments: Bool = false

    @Flag(name: .customLong("html-indexes"), inversion: .prefixedNo, help: "Write index.html in each HTML folder (off by default).")
    var htmlIndexes: Bool = false

    @Flag(name: .long, help: "Add creation date prefix to filenames.")
    var addDatePrefix: Bool = false

    @Option(name: .long, help: "Date format for prefix: iso (yyyy-MM-dd), us (MM-dd-yyyy), eu (dd-MM-yyyy).")
    var dateFormat: String = "iso"

    @Flag(name: .long, help: "Concatenate all notes into a single output file.")
    var concatenate: Bool = false

    @Flag(name: .long, help: "Deliver the export as a single .zip. --output may name the archive or a folder to put one in. Not compatible with --incremental.")
    var zip: Bool = false

    @Flag(name: .long, help: "Deliver the export as a single .tar. Same as --zip but uncompressed; file dates are preserved either way.")
    var tar: Bool = false

    @Flag(name: .long, help: "Incremental sync: only export new or changed notes.")
    var incremental: Bool = false

    @Flag(name: .long, help: "Delete the sync manifest before exporting, forcing a full re-export. Only effective with --incremental.")
    var resetSync: Bool = false

    // HTML/content styling
    @Option(name: .long, help: "Font family: system (default), serif, sans-serif, monospace.")
    var fontFamily: String = "system"

    @Option(name: .long, help: "Font size in points (default: 14).")
    var fontSize: Double = 14.0

    // Page setup, for pdf and pdf-vector
    @Option(name: .long, help: "Page size for pdf and pdf-vector: \(PDFConfiguration.advertisedPageSizes). Defaults to letter in the US, a4 elsewhere.")
    var pageSize: String?

    @Flag(name: .long, help: "Lay pdf-vector pages out on their side.")
    var landscape: Bool = false

    // DOCX typography. Separate from --font-family/--font-size, whose 14pt
    // default would otherwise move DOCX off its 11pt body.
    @Option(name: .long, help: "Body font for docx and odt: \(DOCXConfiguration.FontFamily.advertisedTokens). Default: calibri.")
    var docxFont: String?

    @Option(name: .long, help: "Body font size in points for docx and odt, 8 to 72; headings scale with it. Default: 11.")
    var docxFontSize: Double?

    // DOCX/ODT page setup. Separate from --page-size/--landscape, which keep
    // meaning pdf and pdf-vector only.
    @Option(name: .long, help: "Page size for docx and odt: \(PDFConfiguration.advertisedPageSizes). Default: letter.")
    var docxPageSize: String?

    @Flag(name: .long, help: "Lay docx and odt pages out on their side.")
    var docxLandscape: Bool = false

    @Option(name: .long, help: "Page margin on all sides for docx and odt, in points or with a unit (1in, 2.5cm, 20mm), 0.25in to 2in. Default: 1in.")
    var docxMargin: String?

    @Option(name: .long, help: "Line spacing for docx and odt: \(DOCXConfiguration.LineSpacing.advertisedTokens). Default: default (Word's 1.08; odt leaves it to the opening app).")
    var docxLineSpacing: String?

    @Option(name: .long, help: "How pdf-vector splits a canvas across pages: \(PDFVectorConfiguration.SplitToken.advertisedTokens). fit-page (the default) fills each sheet; the ipad ones put one iPad screen of canvas on each page.")
    var split: String?

    // Output control
    @Flag(name: .shortAndLong, help: "Print per-note progress to stderr.")
    var verbose: Bool = false

    @OptionGroup var dbOptions: DatabaseOptions

    func run() async throws {
        // Validate format
        guard let exportFormat = ExportFormat(cliString: format) else {
            CLIOutput.writeError(.repositoryError("Unknown format '\(format)'. Valid formats: \(ExportFormat.advertisedTokens)."))
            throw ExitCode(2)
        }

        if concatenate, let reason = exportFormat.concatenationUnavailableReason {
            CLIOutput.writeError(.incompatibleOptions(
                "--concatenate is not available for \(exportFormat.cliToken): \(reason)"
            ))
            throw ExitCode(2)
        }

        // A sync manifest has to persist between runs in a folder, so it
        // cannot travel inside an archive.
        if zip && tar {
            CLIOutput.writeError(.incompatibleOptions("--zip and --tar both produce one archive; pick one."))
            throw ExitCode(2)
        }
        let archiveFormat: ExportArchiveFormat? = zip ? .zip : (tar ? .tar : nil)
        if archiveFormat != nil && incremental {
            CLIOutput.writeError(.incompatibleOptions(
                "--zip and --tar cannot be combined with --incremental: the sync manifest has to persist in a folder between runs."
            ))
            throw ExitCode(2)
        }

        // Resolve the destination. With --zip the export is staged in a folder
        // beside the archive and the archive replaces it at the end, so the
        // directory the user pointed at never holds loose note files.
        let destinationURL = URL(fileURLWithPath: (output as NSString).expandingTildeInPath).standardizedFileURL
        let archiveURL: URL?
        let outputURL: URL
        if let archiveFormat {
            let locations = archiveExportLocations(destination: destinationURL, format: archiveFormat)
            archiveURL = locations.archive
            outputURL = locations.staging
        } else {
            archiveURL = nil
            outputURL = destinationURL
        }
        // A name ending in an extension this app produces, but not the one
        // being written, is a mistake rather than a directory: without this it
        // silently becomes a folder called "Notes.md" holding a .txt file.
        if concatenate && archiveFormat == nil {
            let ext = outputURL.pathExtension.lowercased()
            if exportProducedExtensions.contains(ext) && ext != exportFormat.fileExtension {
                CLIOutput.writeError(.incompatibleOptions(
                    "--output ends in .\(ext) but the format is \(exportFormat.rawValue). Name it .\(exportFormat.fileExtension), or pass a directory to get \(concatenatedFileBaseName).\(exportFormat.fileExtension) inside it."
                ))
                throw ExitCode(2)
            }
        }

        // With --concatenate the destination may name the file itself, in which
        // case the directory to create is the one containing it.
        let directoryToCreate = (concatenate && archiveFormat == nil
            && outputURL.pathExtension.lowercased() == exportFormat.fileExtension)
            ? outputURL.deletingLastPathComponent()
            : outputURL
        do {
            try FileManager.default.createDirectory(at: directoryToCreate, withIntermediateDirectories: true)
        } catch {
            CLIOutput.writeError(.invalidOutputDirectory(output))
            throw ExitCode(2)
        }

        // Build configurations
        var configs = ExportConfigurations.default
        configs.includeAttachments = !noAttachments
        configs.sharedAttachmentsFolder = sharedAttachments
        configs.addDateToFilename = addDatePrefix
        configs.concatenateOutput = concatenate
        configs.incrementalSync = incremental

        // Delete sync manifest when --reset-sync is requested (must happen before engine loads it)
        if resetSync {
            let manifestURL = outputURL.appendingPathComponent(SyncManifest.filename)
            try? FileManager.default.removeItem(at: manifestURL)
            if verbose { CLIOutput.writeStderr("Sync manifest deleted; next export will be a full re-export.") }
        }

        // Map date format
        switch dateFormat.lowercased() {
        case "us":   configs.filenameDateFormat = .usDate
        case "eu":   configs.filenameDateFormat = .euDate
        default:     configs.filenameDateFormat = .iso
        }

        // Map font family (handle hyphenated names like "sans-serif" → "Sans-Serif")
        let normalizedFontFamily = fontFamily.split(separator: "-")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: "-")
        if let ff = HTMLConfiguration.FontFamily(rawValue: normalizedFontFamily) {
            configs.html = HTMLConfiguration(
                fontSizePoints: fontSize,
                fontFamily: ff,
                marginSize: configs.html.marginSize,
                marginUnit: configs.html.marginUnit,
                embedImagesInline: configs.html.embedImagesInline,
                linkEmbeddedImages: configs.html.linkEmbeddedImages,
                writeFolderIndexes: htmlIndexes
            )
        } else {
            configs.html = HTMLConfiguration(
                fontSizePoints: fontSize,
                fontFamily: .system,
                marginSize: configs.html.marginSize,
                marginUnit: configs.html.marginUnit,
                embedImagesInline: configs.html.embedImagesInline,
                linkEmbeddedImages: configs.html.linkEmbeddedImages,
                writeFolderIndexes: htmlIndexes
            )
        }

        // Page setup. Rejected rather than ignored: a misspelled --split would
        // otherwise silently produce a differently paginated export.
        if let pageSize {
            guard let size = PDFConfiguration.pageSize(argument: pageSize) else {
                CLIOutput.writeError(.incompatibleOptions(
                    "Unknown page size '\(pageSize)'. Valid sizes: \(PDFConfiguration.advertisedPageSizes)."))
                throw ExitCode(2)
            }
            configs.pdf.pageSize = size
            configs.pdfVector.pageSize = size
        }
        configs.pdfVector.orientation = landscape ? .landscape : .portrait
        if let split {
            guard let token = PDFVectorConfiguration.SplitToken(argument: split) else {
                CLIOutput.writeError(.incompatibleOptions(
                    "Unknown split '\(split)'. Valid splits: \(PDFVectorConfiguration.SplitToken.advertisedTokens)."))
                throw ExitCode(2)
            }
            configs.pdfVector.apply(token)
        }

        if let message = configs.docx.apply(font: docxFont, size: docxFontSize)
            ?? configs.docx.apply(pageSize: docxPageSize,
                                  landscape: docxLandscape ? true : nil,
                                  margin: docxMargin,
                                  lineSpacing: docxLineSpacing) {
            CLIOutput.writeError(.incompatibleOptions(message))
            throw ExitCode(2)
        }

        let engine = CLIExportEngine(databasePath: dbOptions.resolvedDB, configurations: configs)

        // Fetch all notes then apply filters
        let (accounts, folders, allNotes): ([NotesAccount], [NotesFolder], [NotesNote])
        do {
            async let a = engine.fetchAccounts()
            async let f = engine.fetchFolders()
            async let n = engine.fetchNotes(includeDeleted: includeDeleted || parseListArgument(folder).contains { isRecentlyDeletedFolderName($0) })
            (accounts, folders, allNotes) = try await (a, f, n)
        } catch {
            CLIOutput.writeError(.databaseUnavailable)
            throw ExitCode(CLIError.databaseUnavailable.exitCode)
        }

        // Hidden folders (list-folders --include-hidden) may be named by id.
        // Only fetched when there is a folder filter to check.
        let hiddenFolders = folder.isEmpty
            ? []
            : ((try? await engine.fetchFolderVisibility())?.hiddenFolders ?? [])
        // A mistyped --folder must not fall through to "no filter" and export
        // the whole library. Fail before doing any work.
        let unmatched = unmatchedFolderFilters(
            filters: folder,
            folders: folders,
            matchContains: folderContains,
            hiddenFolders: hiddenFolders
        )
        if !unmatched.isEmpty {
            CLIOutput.writeError(.unknownFolder(
                requested: unmatched,
                available: folders.map(\.name).sorted()
            ))
            throw ExitCode(CLIError.unknownFolder(requested: unmatched, available: []).exitCode)
        }
        let wantsTrash = parseListArgument(folder).contains { isRecentlyDeletedFolderName($0) }
        let hiddenRequested = hiddenFolderFilters(
            filters: folder, folders: folders, hiddenFolders: hiddenFolders, matchContains: folderContains)
        if !hiddenRequested.isEmpty && !includeDeleted && !wantsTrash {
            CLIOutput.writeError(.hiddenFolder(requested: hiddenRequested))
            throw ExitCode(CLIError.hiddenFolder(requested: hiddenRequested).exitCode)
        }

        var filtered = applyNoteSelection(
            notes: allNotes,
            folders: folders,
            folderFilters: folder,
            matchContains: folderContains,
            includeSubfolders: !noSubfolders,
            includeDeleted: includeDeleted,
            noteIds: notes.map { [$0] } ?? [],
            hiddenFolders: hiddenFolders
        )

        if let accountFilter = account?.lowercased() {
            let matchingIds = accounts.filter { $0.name.lowercased().contains(accountFilter) }.map { $0.id }
            filtered = filtered.filter { matchingIds.contains($0.accountId) }
        }

        if let tc = titleContains?.lowercased() {
            filtered = filtered.filter { $0.title.lowercased().contains(tc) }
        }

        if let dateStr = modifiedAfter, let date = parseDate(dateStr) {
            filtered = filtered.filter { $0.modificationDate > date }
        }
        if let dateStr = modifiedBefore, let date = parseDate(dateStr) {
            filtered = filtered.filter { $0.modificationDate < date }
        }

        // Incremental mode still needs to run even with zero matching notes,
        // so the engine can prune entries for notes that have been deleted.
        if filtered.isEmpty && !incremental {
            CLIOutput.writeJSON(
                CLIExportEngine.ExportResult(
                    success: true,
                    exported: 0,
                    skipped: 0,
                    failed: 0,
                    failedAttachments: 0,
                    outputDirectory: outputURL.path,
                    format: exportFormat.fileExtension,
                    durationSeconds: 0.0
                )
            )
            return
        }

        if verbose {
            let plural = filtered.count == 1 ? "note" : "notes"
            CLIOutput.writeStderr("Exporting \(filtered.count) \(plural) as .\(exportFormat.fileExtension) -> \(outputURL.path)")
        }

        do {
            let result = try await engine.exportNotes(
                filtered,
                toDirectory: outputURL,
                format: exportFormat,
                includeAttachments: !noAttachments,
                verbose: verbose,
                allKnownNoteIds: Set(allNotes.map(\.id)),
                progressHandler: { current, total in
                    CLIOutput.writeProgress(current, total)
                }
            )
            var reported = result
            if let archiveURL {
                if verbose { CLIOutput.writeStderr("Creating \(archiveURL.lastPathComponent)...") }
                do {
                    try createArchive(archiveFormat ?? .zip, at: outputURL, to: archiveURL)
                    try? FileManager.default.removeItem(at: outputURL)
                } catch {
                    try? FileManager.default.removeItem(at: outputURL)
                    CLIOutput.writeError(.fileSystemError("Could not write \(archiveURL.path): \(error.localizedDescription)"))
                    throw ExitCode(1)
                }
                reported = CLIExportEngine.ExportResult(
                    success: result.success,
                    exported: result.exported,
                    skipped: result.skipped,
                    failed: result.failed,
                    failedAttachments: result.failedAttachments,
                    pruned: result.pruned,
                    outputDirectory: archiveURL.path,
                    format: result.format,
                    durationSeconds: result.durationSeconds,
                    formatChange: result.formatChange
                )
            }
            CLIOutput.writeJSON(reported)
            if reported.failed > 0 {
                throw ExitCode(1)
            }
        } catch let error as CLIError {
            if archiveFormat != nil { try? FileManager.default.removeItem(at: outputURL) }
            CLIOutput.writeError(error)
            throw ExitCode(error.exitCode)
        }
    }

    // MARK: - Date Parsing

    private func parseDate(_ string: String) -> Date? {
        let isoFull = ISO8601DateFormatter()
        isoFull.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFull.date(from: string) { return date }

        let isoBasic = ISO8601DateFormatter()
        if let date = isoBasic.date(from: string) { return date }

        let dateOnly = DateFormatter()
        dateOnly.dateFormat = "yyyy-MM-dd"
        dateOnly.timeZone = TimeZone(identifier: "UTC")
        return dateOnly.date(from: string)
    }
}
