//
//  AppIntents.swift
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
import AppIntents
import OSLog
import HtmlToPdf

// MARK: - Export Format Enum for App Intents

@available(macOS 13.0, *)
enum ExportFormatOption: String, AppEnum {
    case html = "HTML"
    case pdf = "PDF"
    case pdfVector = "PDFVECTOR"
    case tex = "TEX"
    case markdown = "MD"
    case anytype = "ANYTYPE"
    case rtf = "RTF"
    case txt = "TXT"
    case json = "JSON"
    case jsonl = "JSONL"
    case xml = "XML"
    case csv = "CSV"
    case opml = "OPML"
    case org = "ORG"
    case docx = "DOCX"
    case odt = "ODT"
    case epub = "EPUB"
    case enex = "ENEX"

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Export Format"

    static var caseDisplayRepresentations: [ExportFormatOption: DisplayRepresentation] = [
        .html: "HTML",
        .pdf: "PDF",
        .pdfVector: "Vector PDF",
        .tex: "LaTeX",
        .markdown: "Markdown",
        .anytype: "Anytype",
        .rtf: "RTF",
        .txt: "Plain Text",
        .json: "JSON",
        .jsonl: "JSON Lines",
        .xml: "XML",
        .csv: "CSV",
        .opml: "OPML",
        .org: "Org Mode",
        .docx: "Word (DOCX)",
        .odt: "OpenDocument (ODT)",
        .epub: "EPUB",
        .enex: "Evernote (ENEX)",
    ]

    /// Convert to the core ExportFormat type
    var toExportFormat: ExportFormat {
        ExportFormat(rawValue: self.rawValue)!
    }
}

// MARK: - Font Family

@available(macOS 13.0, *)
enum FontFamilyOption: String, AppEnum {
    case system, serif, sansSerif, monospace

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Font Family"

    static var caseDisplayRepresentations: [FontFamilyOption: DisplayRepresentation] = [
        .system: "System", .serif: "Serif", .sansSerif: "Sans-Serif", .monospace: "Monospace",
    ]

    var toHTMLFontFamily: HTMLConfiguration.FontFamily {
        switch self {
        case .system:    return .system
        case .serif:     return .serif
        case .sansSerif: return .sansSerif
        case .monospace: return .monospace
        }
    }
}

// MARK: - Filename Date Format

@available(macOS 13.0, *)
enum FilenameDateFormatOption: String, AppEnum {
    case iso
    case us
    case eu

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Date Format"

    static var caseDisplayRepresentations: [FilenameDateFormatOption: DisplayRepresentation] = [
        .iso: "ISO (2026-09-08)",
        .us: "US (09-08-2026)",
        .eu: "European (08-09-2026)",
    ]

    var toFilenameDateFormat: FilenameDateFormat {
        switch self {
        case .iso: return .iso
        case .us:  return .usDate
        case .eu:  return .euDate
        }
    }
}

// MARK: - DOCX/ODT Font

@available(macOS 13.0, *)
enum DOCXFontOption: String, AppEnum {
    case calibri, aptos, arial, helvetica, timesNewRoman, georgia, cambria, courierNew

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "DOCX/ODT Font"

    // Literal, not derived from wordFontName: Shortcuts reads these at build
    // time from the metadata, which cannot evaluate a computed property.
    static var caseDisplayRepresentations: [DOCXFontOption: DisplayRepresentation] = [
        .calibri: "Calibri",
        .aptos: "Aptos",
        .arial: "Arial",
        .helvetica: "Helvetica",
        .timesNewRoman: "Times New Roman",
        .georgia: "Georgia",
        .cambria: "Cambria",
        .courierNew: "Courier New",
    ]

    var toDOCXFontFamily: DOCXConfiguration.FontFamily {
        switch self {
        case .calibri:       return .calibri
        case .aptos:         return .aptos
        case .arial:         return .arial
        case .helvetica:     return .helvetica
        case .timesNewRoman: return .timesNewRoman
        case .georgia:       return .georgia
        case .cambria:       return .cambria
        case .courierNew:    return .courierNew
        }
    }
}

// MARK: - Page Size

@available(macOS 13.0, *)
enum PageSizeOption: String, AppEnum {
    case letter, a4, a5, legal, tabloid

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Page Size"

    static var caseDisplayRepresentations: [PageSizeOption: DisplayRepresentation] = [
        .letter: "Letter", .a4: "A4", .a5: "A5", .legal: "Legal", .tabloid: "Tabloid",
    ]

    var toPageSize: PDFConfiguration.PageSize {
        switch self {
        case .letter:  return .letter
        case .a4:      return .a4
        case .a5:      return .a5
        case .legal:   return .legal
        case .tabloid: return .tabloid
        }
    }
}

// MARK: - Vector PDF Split

/// One case per `PDFVectorConfiguration.SplitToken`, like `--split`: the iPad
/// split is only meaningful together with which iPad and which way up.
@available(macOS 13.0, *)
enum VectorSplitOption: String, AppEnum {
    case fitPage, iPad11Portrait, iPad11Landscape, iPad13Portrait, iPad13Landscape

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Vector PDF Split"

    static var caseDisplayRepresentations: [VectorSplitOption: DisplayRepresentation] = [
        .fitPage: "Fit Page",
        .iPad11Portrait: "11-inch iPad, Portrait",
        .iPad11Landscape: "11-inch iPad, Landscape",
        .iPad13Portrait: "13-inch iPad, Portrait",
        .iPad13Landscape: "13-inch iPad, Landscape",
    ]

    var toSplitToken: PDFVectorConfiguration.SplitToken {
        switch self {
        case .fitPage:         return .fitPage
        case .iPad11Portrait:  return .iPad11Portrait
        case .iPad11Landscape: return .iPad11Landscape
        case .iPad13Portrait:  return .iPad13Portrait
        case .iPad13Landscape: return .iPad13Landscape
        }
    }
}

// MARK: - Shortcut Configuration

/// The export options a Shortcut sets on every run, whatever the app saved.
///
/// These describe this particular export (where it goes, in what shape, with
/// or without attachments), so they always come from the Shortcut's own
/// parameters. The app's saved destination, incremental sync, attachment and
/// filename settings belong to its export sheet and are never read here.
struct ShortcutGeneralOptions: Equatable {
    var includeAttachments = false
    var sharedAttachmentsFolder = false
    var addDateToFilename = false
    var filenameDateFormat: FilenameDateFormat = .iso
    var concatenateOutput = false
    var incrementalSync = false
    var writeHTMLFolderIndexes = false
}

/// Format settings a Shortcut sets explicitly. Nil leaves the base value, which
/// is the app's saved option or the built-in default. Core types rather than
/// the AppEnums so the builder needs no macOS 13 gate and is testable.
struct ShortcutFormatOverrides: Equatable {
    var htmlFontFamily: HTMLConfiguration.FontFamily?
    var htmlFontSize: Double?
    var docxFont: DOCXConfiguration.FontFamily?
    var docxFontSize: Double?
    /// Applies to PDF and Vector PDF, like the CLI's --page-size.
    var pageSize: PDFConfiguration.PageSize?
    var vectorSplit: PDFVectorConfiguration.SplitToken?
}

struct ShortcutOptionError: Error, Equatable {
    let message: String
}

enum ShortcutExportConfiguration {
    /// Build the configurations a Shortcut export runs with.
    ///
    /// Format options (HTML, PDF, Vector PDF, LaTeX, RTF, DOCX/ODT) start from
    /// what the app saved in `defaults` when `useAppFormatOptions` is on, and
    /// from the defaults when it is off or nothing decodable is saved. The
    /// general options and then the overrides are applied on top, so an
    /// explicit parameter always wins. Invalid values are rejected with the
    /// same message the CLI prints for them.
    static func build(
        useAppFormatOptions: Bool,
        defaults: UserDefaults,
        general: ShortcutGeneralOptions,
        overrides: ShortcutFormatOverrides
    ) -> Result<ExportConfigurations, ShortcutOptionError> {
        let saved = useAppFormatOptions ? ExportConfigurations.load(from: defaults) : nil
        let base = saved ?? .default

        var configs = ExportConfigurations.default
        configs.html = base.html
        configs.pdf = base.pdf
        configs.pdfVector = base.pdfVector
        configs.latex = base.latex
        configs.rtf = base.rtf
        configs.docx = base.docx

        configs.includeAttachments = general.includeAttachments
        configs.sharedAttachmentsFolder = general.sharedAttachmentsFolder
        configs.addDateToFilename = general.addDateToFilename
        configs.filenameDateFormat = general.filenameDateFormat
        configs.concatenateOutput = general.concatenateOutput
        configs.incrementalSync = general.incrementalSync
        configs.html.writeFolderIndexes = general.writeHTMLFolderIndexes

        if let family = overrides.htmlFontFamily { configs.html.fontFamily = family }
        if let size = overrides.htmlFontSize { configs.html.fontSizePoints = size }
        if let pageSize = overrides.pageSize {
            configs.pdf.pageSize = pageSize
            configs.pdfVector.pageSize = pageSize
        }
        if let split = overrides.vectorSplit { configs.pdfVector.apply(split) }
        if let message = configs.docx.apply(font: overrides.docxFont?.cliToken, size: overrides.docxFontSize) {
            return .failure(ShortcutOptionError(message: message))
        }
        return .success(configs)
    }
}

// MARK: - Export Notes Intent

@available(macOS 13.0, *)
struct ExportNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "Export Apple Notes"
    static var description = IntentDescription(
        "Export Apple Notes to any supported file format, with the same options as the command line tool.",
        categoryName: "Export"
    )

    @Parameter(title: "Format", description: "The file format to export notes to.")
    var format: ExportFormatOption

    @Parameter(title: "Output", description: "Destination directory, or the .zip to create when Zip Archive is on.")
    var outputPath: String

    // MARK: Selection

    @Parameter(title: "Folder", description: "Only export notes from this folder: an exact name or folder id. Leave empty for all folders.", default: nil)
    var folderFilter: String?

    @Parameter(title: "Match Folder by Substring", description: "Treat Folder as a substring instead of an exact name.", default: false)
    var folderContains: Bool

    @Parameter(title: "Include Subfolders", description: "Include notes in subfolders of the chosen folder.", default: true)
    var includeSubfolders: Bool

    @Parameter(title: "Account", description: "Only export notes from this account. Leave empty for all accounts.", default: nil)
    var accountFilter: String?

    @Parameter(title: "Note IDs", description: "Export these specific notes by id, in addition to anything the folder filter selects. Leave empty to use the filters alone.", default: nil)
    var noteIDs: [String]?

    @Parameter(title: "Title Contains", description: "Only export notes whose title contains this text.", default: nil)
    var titleContains: String?

    @Parameter(title: "Modified After", description: "Only export notes modified after this date.")
    var modifiedAfter: Date?

    @Parameter(title: "Modified Before", description: "Only export notes modified before this date.")
    var modifiedBefore: Date?

    @Parameter(title: "Include Recently Deleted", description: "Include notes in Recently Deleted.", default: false)
    var includeDeleted: Bool

    // MARK: Output shape

    @Parameter(title: "Zip Archive", description: "Deliver the export as a single .zip. Cannot be combined with Incremental Sync.", default: false)
    var zipOutput: Bool

    @Parameter(title: "Tar Archive", description: "Deliver the export as a single .tar. Cannot be combined with Incremental Sync.", default: false)
    var tarOutput: Bool

    @Parameter(title: "Single File", description: "Join every note into one file. Not available for PDF, Vector PDF, DOCX, ODT, EPUB or Anytype.", default: false)
    var concatenate: Bool

    @Parameter(title: "Incremental Sync", description: "Only export notes that are new or changed since the last export to this folder.", default: false)
    var incremental: Bool

    @Parameter(title: "Reset Sync", description: "Discard the existing sync manifest first, forcing a full re-export.", default: false)
    var resetSync: Bool

    // MARK: Content

    @Parameter(title: "Include Attachments", description: "Export file attachments alongside notes.", default: false)
    var includeAttachments: Bool

    @Parameter(title: "Shared Attachments Folder", description: "Collect attachments under one Attachments folder instead of beside each note.", default: false)
    var sharedAttachments: Bool

    @Parameter(title: "HTML Folder Indexes", description: "Write an index.html in each folder so an HTML export is browsable.", default: false)
    var htmlIndexes: Bool

    @Parameter(title: "Date Prefix", description: "Prepend the creation date to filenames.", default: false)
    var datePrefix: Bool

    @Parameter(title: "Date Format", description: "Format for the filename date prefix.", default: .iso)
    var dateFormat: FilenameDateFormatOption

    // MARK: Format options

    @Parameter(title: "Use App's Format Options", description: "Start from the format options saved in the app (fonts, page setup, LaTeX template and so on). Turn off to start from the defaults. The options below override either.", default: true)
    var useAppFormatOptions: Bool

    @Parameter(title: "Font Family", description: "Font family for HTML and PDF output. Leave empty to keep the app's or default font.", default: nil)
    var fontFamily: FontFamilyOption?

    @Parameter(title: "Font Size", description: "Font size in points for HTML and PDF output. Leave empty to keep the app's or default size.")
    var fontSize: Double?

    @Parameter(title: "DOCX/ODT Font", description: "Body font for DOCX and ODT output. Leave empty to keep the app's or default font.", default: nil)
    var docxFont: DOCXFontOption?

    @Parameter(title: "DOCX/ODT Font Size", description: "Body font size in points for DOCX and ODT output, 8 to 72. Leave empty to keep the app's or default size.")
    var docxFontSize: Double?

    @Parameter(title: "Page Size", description: "Paper size for PDF and Vector PDF output. Leave empty to keep the app's or default size.", default: nil)
    var pageSize: PageSizeOption?

    @Parameter(title: "Vector PDF Split", description: "How much handwriting canvas each Vector PDF page carries. Leave empty to keep the app's or default split.", default: nil)
    var vectorSplit: VectorSplitOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Export notes as \(\.$format) to \(\.$outputPath)") {
            \.$folderFilter
            \.$folderContains
            \.$includeSubfolders
            \.$accountFilter
            \.$noteIDs
            \.$titleContains
            \.$modifiedAfter
            \.$modifiedBefore
            \.$includeDeleted
            \.$zipOutput
            \.$tarOutput
            \.$concatenate
            \.$incremental
            \.$resetSync
            \.$includeAttachments
            \.$sharedAttachments
            \.$htmlIndexes
            \.$datePrefix
            \.$dateFormat
            \.$useAppFormatOptions
            \.$fontFamily
            \.$fontSize
            \.$docxFont
            \.$docxFontSize
            \.$pageSize
            \.$vectorSplit
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let exportFormat = format.toExportFormat

        if zipOutput && tarOutput {
            return .result(value: "Pick either Zip Archive or Tar Archive, not both.")
        }
        let archiveFormat: ExportArchiveFormat? = zipOutput ? .zip : (tarOutput ? .tar : nil)
        if archiveFormat != nil && incremental {
            return .result(value: "An archive cannot be combined with Incremental Sync: the sync manifest has to persist in a folder between runs.")
        }
        if concatenate, let reason = exportFormat.concatenationUnavailableReason {
            return .result(value: "Single File is not available for \(exportFormat.displayName): \(reason)")
        }

        // Built before anything touches the disk, so a rejected option
        // leaves no empty destination folder or deleted manifest behind.
        let configs: ExportConfigurations
        switch ShortcutExportConfiguration.build(
            useAppFormatOptions: useAppFormatOptions,
            defaults: .standard,
            general: ShortcutGeneralOptions(
                includeAttachments: includeAttachments,
                sharedAttachmentsFolder: sharedAttachments,
                addDateToFilename: datePrefix,
                filenameDateFormat: dateFormat.toFilenameDateFormat,
                concatenateOutput: concatenate,
                incrementalSync: incremental,
                writeHTMLFolderIndexes: htmlIndexes
            ),
            overrides: ShortcutFormatOverrides(
                htmlFontFamily: fontFamily?.toHTMLFontFamily,
                htmlFontSize: fontSize,
                docxFont: docxFont?.toDOCXFontFamily,
                docxFontSize: docxFontSize,
                pageSize: pageSize?.toPageSize,
                vectorSplit: vectorSplit?.toSplitToken
            )
        ) {
        case .success(let built): configs = built
        case .failure(let error): return .result(value: error.message)
        }

        let destinationURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath).standardizedFileURL

        // Zip stages into a folder beside the archive so the destination never
        // holds loose note files, matching the CLI and the app.
        let archiveURL: URL?
        let workingURL: URL
        if let archiveFormat {
            let locations = archiveExportLocations(destination: destinationURL, format: archiveFormat)
            archiveURL = locations.archive
            workingURL = locations.staging
        } else {
            archiveURL = nil
            workingURL = destinationURL
        }
        // With Single File the destination may name the file itself, in which
        // case the directory to create is the one containing it. Creating a
        // directory at the file's own path makes the later write collide with
        // it; the CLI and MCP have always done this and Shortcuts did not.
        let directoryToCreate = (concatenate && archiveFormat == nil
            && workingURL.pathExtension.lowercased() == exportFormat.fileExtension)
            ? workingURL.deletingLastPathComponent()
            : workingURL
        try FileManager.default.createDirectory(at: directoryToCreate, withIntermediateDirectories: true)

        if resetSync {
            try? FileManager.default.removeItem(at: workingURL.appendingPathComponent(SyncManifest.filename))
        }

        // Same engine the CLI and the MCP server use, rather than a third
        // export loop that only ever supported a handful of these options.
        let engine = CLIExportEngine(databasePath: defaultNotesDatabasePath(), configurations: configs)

        let folderTokens = folderFilter.map { $0.isEmpty ? [] : [$0] } ?? []
        let wantsTrash = includeDeleted || folderTokens.contains { isRecentlyDeletedFolderName($0) }

        let accounts = try await engine.fetchAccounts()
        let folders = try await engine.fetchFolders()
        let allNotes = try await engine.fetchNotes(includeDeleted: wantsTrash)

        let hiddenFolders = folderTokens.isEmpty
            ? []
            : ((try? await engine.fetchFolderVisibility())?.hiddenFolders ?? [])
        let unmatched = unmatchedFolderFilters(
            filters: folderTokens, folders: folders, matchContains: folderContains,
            hiddenFolders: hiddenFolders
        )
        if !unmatched.isEmpty {
            let names = folders.map(\.name).sorted().joined(separator: ", ")
            return .result(value: "No folder matches \(unmatched.joined(separator: ", ")). Available folders: \(names)")
        }
        let hiddenRequested = hiddenFolderFilters(
            filters: folderTokens, folders: folders, hiddenFolders: hiddenFolders, matchContains: folderContains)
        if !hiddenRequested.isEmpty && !wantsTrash {
            return .result(value: hiddenFolderFilterMessage(hiddenRequested, remedy: "Turn on Include Recently Deleted"))
        }

        var filtered = applyNoteSelection(
            notes: allNotes,
            folders: folders,
            folderFilters: folderTokens,
            matchContains: folderContains,
            includeSubfolders: includeSubfolders,
            includeDeleted: wantsTrash,
            noteIds: noteIDs ?? [],
            hiddenFolders: hiddenFolders
        )

        if let accountName = accountFilter, !accountName.isEmpty {
            let matchingIds = Set(accounts
                .filter { $0.name.localizedCaseInsensitiveContains(accountName) }
                .map { $0.id })
            filtered = filtered.filter { matchingIds.contains($0.accountId) }
        }
        if let tc = titleContains, !tc.isEmpty {
            filtered = filtered.filter { $0.title.localizedCaseInsensitiveContains(tc) }
        }
        if let after = modifiedAfter {
            filtered = filtered.filter { $0.modificationDate > after }
        }
        if let before = modifiedBefore {
            filtered = filtered.filter { $0.modificationDate < before }
        }

        guard !filtered.isEmpty || incremental else {
            return .result(value: "No notes matched the specified filters.")
        }

        do {
            let result = try await engine.exportNotes(
                filtered,
                toDirectory: workingURL,
                format: exportFormat,
                includeAttachments: includeAttachments,
                verbose: false,
                allKnownNoteIds: Set(allNotes.map(\.id)),
                progressHandler: { _, _ in }
            )

            var destination = workingURL.path
            if let archiveURL {
                do {
                    try createArchive(archiveFormat ?? .zip, at: workingURL, to: archiveURL)
                    try? FileManager.default.removeItem(at: workingURL)
                    destination = archiveURL.path
                } catch {
                    try? FileManager.default.removeItem(at: workingURL)
                    return .result(value: "Export finished but the archive could not be written: \(error.localizedDescription)")
                }
            }

            var summary = "\(result.exported) notes exported as \(exportFormat.rawValue) to \(destination)."
            if result.skipped > 0 { summary += " \(result.skipped) unchanged." }
            if result.failed > 0 { summary += " \(result.failed) failed." }
            if result.pruned > 0 { summary += " \(result.pruned) removed (no longer in Notes)." }
            if let change = result.formatChange { summary += " \(change.message)." }
            return .result(value: summary)
        } catch {
            if archiveURL != nil { try? FileManager.default.removeItem(at: workingURL) }
            Logger.noteExport.error("Shortcut export failed: \(error.localizedDescription)")
            return .result(value: "Export failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - List Accounts Intent

@available(macOS 13.0, *)
struct ListAccountsIntent: AppIntent {
    static var title: LocalizedStringResource = "List Apple Notes Accounts"
    static var description = IntentDescription(
        "List all available Apple Notes accounts.",
        categoryName: "Export"
    )

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let repo = DatabaseNotesRepository()
        let accounts = try await repo.fetchAccounts()
        let names = accounts.map { "\($0.name) (\($0.accountType.displayName))" }
        return .result(value: names)
    }
}

// MARK: - List Folders Intent

@available(macOS 13.0, *)
struct ListFoldersIntent: AppIntent {
    static var title: LocalizedStringResource = "List Apple Notes Folders"
    static var description = IntentDescription(
        "List all folders in Apple Notes, optionally filtered by account.",
        categoryName: "Export"
    )

    @Parameter(title: "Account", description: "Filter by account name (case-insensitive). Leave empty for all.", default: nil)
    var accountFilter: String?

    static var parameterSummary: some ParameterSummary {
        Summary("List folders") {
            \.$accountFilter
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let repo = DatabaseNotesRepository()
        let accounts = try await repo.fetchAccounts()
        let folders = try await repo.fetchFolders()

        var accountNames: [String: String] = [:]
        for account in accounts { accountNames[account.id] = account.name }

        var filtered = folders
        if let filter = accountFilter, !filter.isEmpty {
            let matchingIds = Set(accounts
                .filter { $0.name.localizedCaseInsensitiveCompare(filter) == .orderedSame }
                .map { $0.id })
            filtered = folders.filter { matchingIds.contains($0.accountId) }
        }

        let names = filtered.map { folder in
            let acctName = accountNames[folder.accountId] ?? "Unknown"
            return "\(acctName)/\(folder.name)"
        }
        return .result(value: names)
    }
}

// MARK: - App Shortcuts Provider

// MARK: - List Notes Intent

@available(macOS 13.0, *)
struct ListNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "List Apple Notes"
    static var description = IntentDescription(
        "List notes, optionally filtered by folder, account, title or modification date.",
        categoryName: "Export"
    )

    @Parameter(title: "Folder", description: "Only list notes in this folder: an exact name or folder id.", default: nil)
    var folderFilter: String?

    @Parameter(title: "Match Folder by Substring", description: "Treat Folder as a substring instead of an exact name.", default: false)
    var folderContains: Bool

    @Parameter(title: "Include Subfolders", description: "Include notes in subfolders of the chosen folder.", default: true)
    var includeSubfolders: Bool

    @Parameter(title: "Account", description: "Only list notes from this account.", default: nil)
    var accountFilter: String?

    @Parameter(title: "Title Contains", description: "Only list notes whose title contains this text.", default: nil)
    var titleContains: String?

    @Parameter(title: "Modified After", description: "Only list notes modified after this date.")
    var modifiedAfter: Date?

    @Parameter(title: "Modified Before", description: "Only list notes modified before this date.")
    var modifiedBefore: Date?

    @Parameter(title: "Include Recently Deleted", description: "Include notes in Recently Deleted.", default: false)
    var includeDeleted: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("List Apple Notes") {
            \.$folderFilter
            \.$folderContains
            \.$includeSubfolders
            \.$accountFilter
            \.$titleContains
            \.$modifiedAfter
            \.$modifiedBefore
            \.$includeDeleted
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let repo = DatabaseNotesRepository()
        let folderTokens = folderFilter.map { $0.isEmpty ? [] : [$0] } ?? []
        let wantsTrash = includeDeleted || folderTokens.contains { isRecentlyDeletedFolderName($0) }

        let accounts = try await repo.fetchAccounts()
        let folders = try await repo.fetchFolders()
        let allNotes = try await repo.fetchNotes(includeDeleted: wantsTrash)

        let hiddenFolders = folderTokens.isEmpty
            ? []
            : ((try? await repo.fetchFolderVisibility())?.hiddenFolders ?? [])
        let unmatched = unmatchedFolderFilters(
            filters: folderTokens, folders: folders, matchContains: folderContains,
            hiddenFolders: hiddenFolders
        )
        if !unmatched.isEmpty {
            return .result(value: ["No folder matches \(unmatched.joined(separator: ", "))."])
        }
        let hiddenRequested = hiddenFolderFilters(
            filters: folderTokens, folders: folders, hiddenFolders: hiddenFolders, matchContains: folderContains)
        if !hiddenRequested.isEmpty && !wantsTrash {
            return .result(value: [hiddenFolderFilterMessage(hiddenRequested, remedy: "Turn on Include Recently Deleted")])
        }

        var filtered = applyNoteSelection(
            notes: allNotes,
            folders: folders,
            folderFilters: folderTokens,
            matchContains: folderContains,
            includeSubfolders: includeSubfolders,
            includeDeleted: wantsTrash,
            noteIds: [],
            hiddenFolders: hiddenFolders
        )
        if let accountName = accountFilter, !accountName.isEmpty {
            let ids = Set(accounts.filter { $0.name.localizedCaseInsensitiveContains(accountName) }.map { $0.id })
            filtered = filtered.filter { ids.contains($0.accountId) }
        }
        if let tc = titleContains, !tc.isEmpty {
            filtered = filtered.filter { $0.title.localizedCaseInsensitiveContains(tc) }
        }
        if let after = modifiedAfter { filtered = filtered.filter { $0.modificationDate > after } }
        if let before = modifiedBefore { filtered = filtered.filter { $0.modificationDate < before } }

        return .result(value: filtered.map(\.title))
    }
}

// MARK: - Sync Status Intent

@available(macOS 13.0, *)
struct SyncStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Apple Notes Sync Status"
    static var description = IntentDescription(
        "Report the incremental sync state of a previously exported folder. Does not read the Notes database.",
        categoryName: "Export"
    )

    @Parameter(title: "Output Folder", description: "The folder a previous incremental export wrote to.")
    var outputPath: String

    static var parameterSummary: some ParameterSummary {
        Summary("Sync status of \(\.$outputPath)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let url = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath).standardizedFileURL
        guard let manifest = SyncManifest.load(from: url) else {
            return .result(value: "No sync manifest in \(url.path). That folder has not been used for an incremental export.")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        var summary = "\(manifest.notes.count) notes tracked, last synced \(formatter.string(from: manifest.lastSync))."
        if let run = manifest.history.last {
            summary += " Last run: \(run.added.count) added, \(run.updated.count) updated, \(run.deleted.count) deleted."
        }
        return .result(value: summary)
    }
}

@available(macOS 13.0, *)
struct ANEShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ExportNotesIntent(),
            phrases: [
                "Export notes with \(.applicationName)",
                "Export Apple Notes with \(.applicationName)",
                "Back up notes with \(.applicationName)",
            ],
            shortTitle: "Export Notes",
            systemImageName: "square.and.arrow.up"
        )
        AppShortcut(
            intent: ListNotesIntent(),
            phrases: [
                "List notes in \(.applicationName)",
                "List Apple Notes with \(.applicationName)",
            ],
            shortTitle: "List Notes",
            systemImageName: "doc.text.magnifyingglass"
        )
        AppShortcut(
            intent: SyncStatusIntent(),
            phrases: [
                "Check sync status in \(.applicationName)",
            ],
            shortTitle: "Sync Status",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: ListAccountsIntent(),
            phrases: [
                "List accounts in \(.applicationName)",
            ],
            shortTitle: "List Accounts",
            systemImageName: "person.2"
        )
        AppShortcut(
            intent: ListFoldersIntent(),
            phrases: [
                "List folders in \(.applicationName)",
            ],
            shortTitle: "List Folders",
            systemImageName: "folder"
        )
    }
}
