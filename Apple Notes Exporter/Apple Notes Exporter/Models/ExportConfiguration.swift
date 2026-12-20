//
//  ExportConfiguration.swift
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
import HtmlToPdf

// MARK: - Base Configuration Protocol

protocol ExportConfigurable: Codable {
    static var defaultConfiguration: Self { get }
}

// MARK: - HTML Configuration

struct HTMLConfiguration: ExportConfigurable {
    var fontSizePoints: Double
    var fontFamily: FontFamily
    var marginSize: Double
    var marginUnit: MarginUnit
    var embedImagesInline: Bool
    var linkEmbeddedImages: Bool
    /// Write index.html in each exported HTML folder so the tree is browsable.
    var writeFolderIndexes: Bool

    enum CodingKeys: String, CodingKey {
        case fontSizePoints, fontFamily, marginSize, marginUnit
        case embedImagesInline, linkEmbeddedImages, writeFolderIndexes
    }

    init(
        fontSizePoints: Double,
        fontFamily: FontFamily,
        marginSize: Double,
        marginUnit: MarginUnit,
        embedImagesInline: Bool,
        linkEmbeddedImages: Bool,
        writeFolderIndexes: Bool = false
    ) {
        self.fontSizePoints = fontSizePoints
        self.fontFamily = fontFamily
        self.marginSize = marginSize
        self.marginUnit = marginUnit
        self.embedImagesInline = embedImagesInline
        self.linkEmbeddedImages = linkEmbeddedImages
        self.writeFolderIndexes = writeFolderIndexes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSizePoints = try c.decode(Double.self, forKey: .fontSizePoints)
        fontFamily = try c.decode(FontFamily.self, forKey: .fontFamily)
        marginSize = try c.decode(Double.self, forKey: .marginSize)
        marginUnit = try c.decode(MarginUnit.self, forKey: .marginUnit)
        embedImagesInline = try c.decodeIfPresent(Bool.self, forKey: .embedImagesInline) ?? true
        linkEmbeddedImages = try c.decodeIfPresent(Bool.self, forKey: .linkEmbeddedImages) ?? false
        writeFolderIndexes = try c.decodeIfPresent(Bool.self, forKey: .writeFolderIndexes) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontSizePoints, forKey: .fontSizePoints)
        try c.encode(fontFamily, forKey: .fontFamily)
        try c.encode(marginSize, forKey: .marginSize)
        try c.encode(marginUnit, forKey: .marginUnit)
        try c.encode(embedImagesInline, forKey: .embedImagesInline)
        try c.encode(linkEmbeddedImages, forKey: .linkEmbeddedImages)
        try c.encode(writeFolderIndexes, forKey: .writeFolderIndexes)
    }

    enum FontFamily: String, Codable, CaseIterable {
        case system = "System"
        case serif = "Serif"
        case sansSerif = "Sans-Serif"
        case monospace = "Monospace"

        var cssFontStack: String {
            switch self {
            case .system:
                return "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif"
            case .serif:
                return "Georgia, 'Times New Roman', Times, serif"
            case .sansSerif:
                return "Helvetica, Arial, 'Helvetica Neue', sans-serif"
            case .monospace:
                return "'SF Mono', Monaco, 'Courier New', Consolas, monospace"
            }
        }
    }

    enum MarginUnit: String, Codable, CaseIterable {
        case px, pt, em, rem, percent = "%"

        var displayName: String {
            self == .percent ? "%" : rawValue
        }
    }

    /// Convert margin settings to PDF EdgeInsets (in points)
    func toPDFEdgeInsets() -> HtmlToPdf.EdgeInsets {
        // Convert margin to points based on unit
        let marginInPoints: CGFloat
        switch marginUnit {
        case .pt:
            marginInPoints = CGFloat(marginSize)
        case .px:
            // Assuming 72 DPI: 1px ≈ 0.75pt
            marginInPoints = CGFloat(marginSize) * 0.75
        case .em, .rem:
            // Approximate: use font size as base (1em = font size)
            marginInPoints = CGFloat(marginSize * fontSizePoints)
        case .percent:
            // For PDF, percent doesn't make sense for margins
            // Default to 0.5 inches (36pt)
            marginInPoints = 36
        }

        return HtmlToPdf.EdgeInsets(
            top: marginInPoints,
            left: marginInPoints,
            bottom: marginInPoints,
            right: marginInPoints
        )
    }

    /// Convert margin settings to NSEdgeInsets (in points) for CSS calculations
    func toNSEdgeInsets() -> NSEdgeInsets {
        // Convert margin to points based on unit (same logic as toPDFEdgeInsets)
        let marginInPoints: CGFloat
        switch marginUnit {
        case .pt:
            marginInPoints = CGFloat(marginSize)
        case .px:
            // Assuming 72 DPI: 1px ≈ 0.75pt
            marginInPoints = CGFloat(marginSize) * 0.75
        case .em, .rem:
            // Approximate: use font size as base (1em = font size)
            marginInPoints = CGFloat(marginSize * fontSizePoints)
        case .percent:
            // For PDF, percent doesn't make sense for margins
            // Default to 0.5 inches (36pt)
            marginInPoints = 36
        }

        return NSEdgeInsets(
            top: marginInPoints,
            left: marginInPoints,
            bottom: marginInPoints,
            right: marginInPoints
        )
    }

    static var defaultConfiguration: HTMLConfiguration {
        HTMLConfiguration(
            fontSizePoints: 14,
            fontFamily: .system,
            marginSize: 36,  // 0.5 inches at 72 DPI
            marginUnit: .pt,
            embedImagesInline: true,
            linkEmbeddedImages: false,
            writeFolderIndexes: false
        )
    }
}

// MARK: - PDF Configuration

struct PDFConfiguration: ExportConfigurable {
    var htmlConfiguration: HTMLConfiguration
    var pageSize: PageSize

    enum PageSize: String, Codable, CaseIterable {
        case letter = "Letter"
        case a4 = "A4"
        case a5 = "A5"
        case legal = "Legal"
        case tabloid = "Tabloid"

        /// Regions whose usual paper is US Letter, from CLDR's paperSize data
        /// (common/supplemental/supplementalData.xml). Everywhere else is A4.
        static let letterRegions: Set<String> = [
            "BZ", "CA", "CL", "CO", "CR", "GT", "MX", "NI", "PA", "PH", "PR", "SV", "US", "VE",
        ]

        /// The usual paper for a region code; A4 when the region is unknown.
        static func regionalDefault(region: String?) -> PageSize {
            guard let region else { return .a4 }
            return letterRegions.contains(region.uppercased()) ? .letter : .a4
        }

        /// The usual paper for the user's region, the default for every page
        /// size setting (PDF, Vector PDF, DOCX and ODT).
        static var regionalDefault: PageSize {
            let region: String?
            if #available(macOS 13, *) {
                region = Locale.current.region?.identifier
            } else {
                region = Locale.current.regionCode
            }
            return regionalDefault(region: region)
        }

        var dimensions: (width: CGFloat, height: CGFloat) {
            switch self {
            case .letter:
                return (612, 792)  // 8.5" x 11"
            case .a4:
                return (595, 842)  // 210mm x 297mm
            case .a5:
                return (420, 595)  // 148mm x 210mm
            case .legal:
                return (612, 1008) // 8.5" x 14"
            case .tabloid:
                return (792, 1224) // 11" x 17"
            }
        }
    }

    /// Page sizes as named on the command line, case-insensitively.
    ///
    /// Shared by the PDF and Vector PDF exports so `--page-size legal` means
    /// the same thing whichever one is running.
    static func pageSize(argument: String) -> PageSize? {
        PageSize.allCases.first { $0.rawValue.lowercased() == argument.lowercased() }
    }

    /// The page size names the CLI help and MCP schemas advertise.
    static var pageSizeTokens: [String] {
        PageSize.allCases.map { $0.rawValue.lowercased() }
    }

    static var advertisedPageSizes: String {
        pageSizeTokens.joined(separator: ", ")
    }

    static var defaultConfiguration: PDFConfiguration {
        PDFConfiguration(
            htmlConfiguration: .defaultConfiguration,
            pageSize: .regionalDefault
        )
    }
}

// MARK: - Vector PDF Configuration

/// Settings for vector handwriting export.
///
/// Deliberately not a `PDFConfiguration`: nothing in this path renders HTML, so
/// the font, margin-unit and image-embedding knobs the HTML-to-PDF pipeline
/// needs have no meaning here, and the two would only be confusing if merged.
struct PDFVectorConfiguration: ExportConfigurable {
    var pageSize: PDFConfiguration.PageSize
    var orientation: Orientation
    /// Page margin in points.
    var margin: Double
    /// Trim the blank canvas around writing and scale what is left to the
    /// full text width. This is what makes the handwriting bigger on the page
    /// than it was in Notes rather than smaller.
    var maximizeContent: Bool
    /// Break pages between strokes instead of at a fixed offset, so no line of
    /// writing is cut in half.
    var avoidSplittingStrokes: Bool
    /// Ceiling on the magnification `maximizeContent` applies, so a two-word
    /// note does not fill a page with two enormous words.
    var maximumScale: Double
    /// How much canvas each page carries.
    var splitMode: SplitMode
    /// Which iPad the `.iPadScreen` split imitates.
    var iPadModel: IPadModel
    var iPadOrientation: Orientation

    enum Orientation: String, Codable, CaseIterable {
        case portrait = "Portrait"
        case landscape = "Landscape"
    }

    enum SplitMode: String, Codable, CaseIterable {
        /// Fill each sheet of paper with as much writing as it holds. The
        /// right choice for Letter or A4: nothing is wasted.
        case fitPage = "Fit Page"
        /// Give each page exactly one iPad screen's worth of canvas, so the
        /// pages break where they would on the iPad the note was written on.
        /// Leaves bands of white when the paper is a different shape.
        case iPadScreen = "iPad Screen"

        var displayName: String { rawValue }

        var blurb: String {
            switch self {
            case .fitPage:
                return "Fit as much writing on each page as it will hold."
            case .iPadScreen:
                return "One iPad screen of canvas per page, letterboxed to fit the paper."
            }
        }
    }

    /// Screen sizes in logical points. Exact values differ a little between
    /// models; only the shape matters here, since the page is scaled to it.
    enum IPadModel: String, Codable, CaseIterable {
        case elevenInch = "11-inch"
        case thirteenInch = "13-inch"

        var points: (width: Double, height: Double) {
            switch self {
            case .elevenInch:   return (834, 1194)
            case .thirteenInch: return (1024, 1366)
            }
        }

        var displayName: String { rawValue }
    }

    /// Page dimensions with the orientation applied.
    var pageDimensions: (width: CGFloat, height: CGFloat) {
        let base = pageSize.dimensions
        switch orientation {
        case .portrait:  return base
        case .landscape: return (base.height, base.width)
        }
    }

    enum CodingKeys: String, CodingKey {
        case pageSize, orientation, margin, maximizeContent, avoidSplittingStrokes, maximumScale
        case splitMode, iPadModel, iPadOrientation
    }

    init(pageSize: PDFConfiguration.PageSize,
         orientation: Orientation = .portrait,
         margin: Double = 28,
         maximizeContent: Bool = true,
         avoidSplittingStrokes: Bool = true,
         maximumScale: Double = 4,
         splitMode: SplitMode = .fitPage,
         iPadModel: IPadModel = .elevenInch,
         iPadOrientation: Orientation = .portrait) {
        self.pageSize = pageSize
        self.orientation = orientation
        self.margin = margin
        self.maximizeContent = maximizeContent
        self.avoidSplittingStrokes = avoidSplittingStrokes
        self.maximumScale = maximumScale
        self.splitMode = splitMode
        self.iPadModel = iPadModel
        self.iPadOrientation = iPadOrientation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pageSize = try c.decodeIfPresent(PDFConfiguration.PageSize.self, forKey: .pageSize)
            ?? PDFVectorConfiguration.defaultConfiguration.pageSize
        orientation = try c.decodeIfPresent(Orientation.self, forKey: .orientation) ?? .portrait
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? 28
        maximizeContent = try c.decodeIfPresent(Bool.self, forKey: .maximizeContent) ?? true
        avoidSplittingStrokes = try c.decodeIfPresent(Bool.self, forKey: .avoidSplittingStrokes) ?? true
        maximumScale = try c.decodeIfPresent(Double.self, forKey: .maximumScale) ?? 4
        splitMode = try c.decodeIfPresent(SplitMode.self, forKey: .splitMode) ?? .fitPage
        iPadModel = try c.decodeIfPresent(IPadModel.self, forKey: .iPadModel) ?? .elevenInch
        iPadOrientation = try c.decodeIfPresent(Orientation.self, forKey: .iPadOrientation) ?? .portrait
    }

    static var defaultConfiguration: PDFVectorConfiguration {
        PDFVectorConfiguration(pageSize: PDFConfiguration.defaultConfiguration.pageSize)
    }

    /// How a `--split` argument names a split. One token carries the mode and,
    /// for the iPad splits, which iPad and which way up, because those three
    /// are only meaningful together.
    enum SplitToken: String, CaseIterable {
        case fitPage = "fit-page"
        case iPad11Portrait = "ipad-11-portrait"
        case iPad11Landscape = "ipad-11-landscape"
        case iPad13Portrait = "ipad-13-portrait"
        case iPad13Landscape = "ipad-13-landscape"

        /// Accepts the advertised spelling plus the obvious short forms. The
        /// CLI switches over arbitrary user text, so this cannot be
        /// exhaustive; `advertisedTokens` is what we print.
        init?(argument: String) {
            switch argument.lowercased() {
            case "fit-page", "fit", "page":     self = .fitPage
            case "ipad-11-portrait", "ipad-11": self = .iPad11Portrait
            case "ipad-11-landscape":           self = .iPad11Landscape
            case "ipad-13-portrait", "ipad-13": self = .iPad13Portrait
            case "ipad-13-landscape":           self = .iPad13Landscape
            default:                            return nil
            }
        }

        /// Derived rather than written out, so a token added here reaches the
        /// help text and the error message without being listed again.
        static var advertisedTokens: String {
            allCases.map(\.rawValue).joined(separator: ", ")
        }
    }

    /// Adopt the split a token names.
    ///
    /// Exhaustive on purpose: a token added to `SplitToken` has to say what it
    /// means here rather than silently falling back to filling the page.
    mutating func apply(_ token: SplitToken) {
        switch token {
        case .fitPage:
            splitMode = .fitPage
        case .iPad11Portrait:
            splitMode = .iPadScreen; iPadModel = .elevenInch;   iPadOrientation = .portrait
        case .iPad11Landscape:
            splitMode = .iPadScreen; iPadModel = .elevenInch;   iPadOrientation = .landscape
        case .iPad13Portrait:
            splitMode = .iPadScreen; iPadModel = .thirteenInch; iPadOrientation = .portrait
        case .iPad13Landscape:
            splitMode = .iPadScreen; iPadModel = .thirteenInch; iPadOrientation = .landscape
        }
    }

    /// Height-to-width ratio of one page of canvas, or nil to fill the page.
    var sliceAspectRatio: Double? {
        guard splitMode == .iPadScreen else { return nil }
        let screen = iPadModel.points
        switch iPadOrientation {
        case .portrait:  return screen.height / screen.width
        case .landscape: return screen.width / screen.height
        }
    }

    /// Bridge to the renderer, which knows nothing about user defaults.
    ///
    /// Values are clamped here rather than trusted: the GUI steppers keep them
    /// sane, but the CLI, MCP and Shortcuts all reach the same settings, and a
    /// margin wider than half the page would leave a negative text column.
    func renderOptions() -> PaperVectorPDFOptions {
        let size = pageDimensions
        let safeMargin = max(0, min(margin, Double(min(size.width, size.height)) / 3))
        return PaperVectorPDFOptions(
            pageSize: CGSize(width: size.width, height: size.height),
            margin: safeMargin,
            maximizeContent: maximizeContent,
            cropToContent: maximizeContent,
            breakAtWhitespace: avoidSplittingStrokes,
            maximumScale: max(1, maximumScale),
            sliceAspectRatio: sliceAspectRatio
        )
    }
}

// MARK: - LaTeX Configuration

struct LaTeXConfiguration: ExportConfigurable {
    var template: String

    static var defaultConfiguration: LaTeXConfiguration {
        LaTeXConfiguration(template: defaultTemplate)
    }

    static let defaultTemplate = """
\\documentclass[11pt,a4paper]{article}
\\usepackage[utf8]{inputenc}
\\usepackage[T1]{fontenc}
\\usepackage{lmodern}
\\usepackage{geometry}
\\usepackage{graphicx}
\\usepackage{hyperref}
\\usepackage{xcolor}

\\geometry{margin=1in}

\\title{APPLE_NOTES_EXPORTER_NOTE_TITLE}
\\author{APPLE_NOTES_EXPORTER_USER_FULL_NAME}
\\date{APPLE_NOTES_EXPORTER_NOTE_MODIFICATION_DATE}

\\begin{document}

\\maketitle

APPLE_NOTES_EXPORTER_NOTE_CONTENT

\\vfill
\\footnotesize
Created: APPLE_NOTES_EXPORTER_NOTE_CREATION_DATE

\\end{document}
"""

    // Available placeholders for template
    static let placeholders = [
        "APPLE_NOTES_EXPORTER_NOTE_CONTENT",
        "APPLE_NOTES_EXPORTER_NOTE_TITLE",
        "APPLE_NOTES_EXPORTER_NOTE_CREATION_DATE",
        "APPLE_NOTES_EXPORTER_NOTE_MODIFICATION_DATE",
        "APPLE_NOTES_EXPORTER_USER_FULL_NAME"
    ]
}

// MARK: - RTF Configuration

struct RTFConfiguration: ExportConfigurable {
    var fontFamily: FontFamily
    var fontSizePoints: Double

    enum FontFamily: String, Codable, CaseIterable {
        case system = "System"
        case serif = "Serif"
        case sansSerif = "Sans-Serif"
        case monospace = "Monospace"

        var rtfFontName: String {
            switch self {
            case .system:
                return "Helvetica"
            case .serif:
                return "Times New Roman"
            case .sansSerif:
                return "Helvetica"
            case .monospace:
                return "Courier New"
            }
        }
    }

    static var defaultConfiguration: RTFConfiguration {
        RTFConfiguration(fontFamily: .system, fontSizePoints: 12)
    }
}

// MARK: - DOCX Configuration

/// Body typography and page setup for DOCX and ODT output. Typography is
/// written into word/styles.xml (styles.xml for ODT), so it applies to every
/// paragraph that does not set its own font.
struct DOCXConfiguration: ExportConfigurable, Equatable {
    var fontFamily: FontFamily
    var fontSizePoints: Double
    /// Paper size. Letter is what DOCX has always written.
    var pageSize: PDFConfiguration.PageSize
    var orientation: PDFVectorConfiguration.Orientation
    /// One margin on all four sides, in points.
    var marginPoints: Double
    var lineSpacing: LineSpacing

    /// One range shared by the model clamp, the GUI stepper, the CLI and MCP
    /// validation: a quarter inch to two inches. Two inches on both sides
    /// still leaves text room on A5 in landscape.
    static let marginRange: ClosedRange<Double> = 18...144
    static let defaultMarginPoints: Double = 72
    /// Letter or A4 by region, as for PDF.
    static var defaultPageSize: PDFConfiguration.PageSize { .regionalDefault }

    init(fontFamily: FontFamily,
         fontSizePoints: Double,
         pageSize: PDFConfiguration.PageSize = DOCXConfiguration.defaultPageSize,
         orientation: PDFVectorConfiguration.Orientation = .portrait,
         marginPoints: Double = DOCXConfiguration.defaultMarginPoints,
         lineSpacing: LineSpacing = .default) {
        self.fontFamily = fontFamily
        self.fontSizePoints = fontSizePoints
        self.pageSize = pageSize
        self.orientation = orientation
        self.marginPoints = marginPoints
        self.lineSpacing = lineSpacing
    }

    enum CodingKeys: String, CodingKey {
        case fontFamily, fontSizePoints, pageSize, orientation, marginPoints, lineSpacing
    }

    /// Every key is optional so settings saved before any of them existed
    /// still decode, picking up the default for whatever is missing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = DOCXConfiguration.defaultConfiguration
        fontFamily = try c.decodeIfPresent(FontFamily.self, forKey: .fontFamily) ?? fallback.fontFamily
        fontSizePoints = try c.decodeIfPresent(Double.self, forKey: .fontSizePoints) ?? fallback.fontSizePoints
        pageSize = try c.decodeIfPresent(PDFConfiguration.PageSize.self, forKey: .pageSize) ?? fallback.pageSize
        orientation = try c.decodeIfPresent(PDFVectorConfiguration.Orientation.self, forKey: .orientation) ?? fallback.orientation
        marginPoints = try c.decodeIfPresent(Double.self, forKey: .marginPoints) ?? fallback.marginPoints
        lineSpacing = try c.decodeIfPresent(LineSpacing.self, forKey: .lineSpacing) ?? fallback.lineSpacing
    }

    /// Line spacing for body paragraphs. `.default` is what the writers have
    /// always produced: Word's 1.08 (w:line="259") in DOCX and the opening
    /// app's own default in ODT, which carries no line height.
    enum LineSpacing: String, Codable, CaseIterable {
        case `default`
        case single
        case oneFifteen = "1.15"
        case oneAndAHalf = "1.5"
        case double

        var displayName: String {
            switch self {
            case .default:     return "Default (1.08)"
            case .single:      return "Single"
            case .oneFifteen:  return "1.15"
            case .oneAndAHalf: return "1.5"
            case .double:      return "Double"
            }
        }

        /// Token accepted by --docx-line-spacing and docx_line_spacing.
        var cliToken: String { rawValue }

        /// w:line in 240ths of a line, with w:lineRule="auto".
        var wordLine: Int {
            switch self {
            case .default:     return 259
            case .single:      return 240
            case .oneFifteen:  return 276
            case .oneAndAHalf: return 360
            case .double:      return 480
            }
        }

        /// fo:line-height for the ODT default paragraph style, or nil to
        /// leave it out as before.
        var odfLineHeight: String? {
            switch self {
            case .default:     return nil
            case .single:      return "100%"
            case .oneFifteen:  return "115%"
            case .oneAndAHalf: return "150%"
            case .double:      return "200%"
            }
        }

        /// Case-insensitive lookup by token, plus the numeric spellings
        /// "1", "1.0", "1.08" and "2".
        init?(token: String) {
            let wanted = token.trimmingCharacters(in: .whitespaces).lowercased()
            switch wanted {
            case "1", "1.0":  self = .single; return
            case "1.08":      self = .default; return
            case "2", "2.0":  self = .double; return
            default: break
            }
            guard let match = Self.allCases.first(where: { $0.cliToken == wanted }) else { return nil }
            self = match
        }

        static var advertisedTokens: String {
            allCases.map(\.cliToken).joined(separator: ", ")
        }
    }

    /// A margin argument in points ("72", "72pt") or with a unit ("1in",
    /// "2.5cm", "20mm"). Returns points, or nil when it does not parse.
    static func marginPoints(argument: String) -> Double? {
        let text = argument.trimmingCharacters(in: .whitespaces).lowercased()
        let units: [(suffix: String, points: Double)] = [
            ("pt", 1), ("in", 72), ("cm", 72 / 2.54), ("mm", 72 / 25.4)
        ]
        for unit in units where text.hasSuffix(unit.suffix) {
            let number = text.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number), value.isFinite else { return nil }
            return value * unit.points
        }
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    /// A margin given as a JSON number (MCP) in the form the CLI's
    /// --docx-margin takes, so error messages quote it the same way: 200
    /// becomes "200", not "200.0".
    static func marginArgument(points: Double) -> String {
        if points.isFinite, points.rounded() == points, abs(points) < 1e15 {
            return String(Int(points))
        }
        return String(points)
    }

    /// Apply the CLI or MCP page setup arguments. Both front ends call this
    /// so they accept and reject exactly the same values. Returns an error
    /// message, leaving the configuration untouched, when any is invalid.
    mutating func apply(pageSize: String?, landscape: Bool?, margin: String?, lineSpacing: String?) -> String? {
        var updated = self
        if let pageSize {
            guard let size = PDFConfiguration.pageSize(argument: pageSize) else {
                return "Unknown DOCX/ODT page size '\(pageSize)'. Valid sizes: \(PDFConfiguration.advertisedPageSizes)."
            }
            updated.pageSize = size
        }
        if let landscape {
            updated.orientation = landscape ? .landscape : .portrait
        }
        if let margin {
            guard let points = Self.marginPoints(argument: margin), Self.marginRange.contains(points) else {
                return "DOCX/ODT margin must be between \(Int(Self.marginRange.lowerBound)) and \(Int(Self.marginRange.upperBound)) points (0.25in to 2in); got '\(margin)'."
            }
            updated.marginPoints = points
        }
        if let lineSpacing {
            guard let spacing = LineSpacing(token: lineSpacing) else {
                return "Unknown DOCX/ODT line spacing '\(lineSpacing)'. Valid values: \(LineSpacing.advertisedTokens)."
            }
            updated.lineSpacing = spacing
        }
        self = updated
        return nil
    }

    /// The margin actually written, kept inside `marginRange`. A non-finite
    /// value falls back to the default.
    var clampedMarginPoints: Double {
        guard marginPoints.isFinite else { return Self.defaultMarginPoints }
        return min(max(marginPoints, Self.marginRange.lowerBound), Self.marginRange.upperBound)
    }

    /// Font size range, shared the same way as `marginRange`. It matches the
    /// RTF stepper and covers the usual 9-12pt.
    static let sizeRange: ClosedRange<Double> = 8...72

    /// A closed list rather than free text: every name is a font Word and
    /// LibreOffice know, and nothing user-typed reaches the XML unescaped.
    enum FontFamily: String, Codable, CaseIterable {
        case calibri
        case aptos
        case arial
        case helvetica
        case timesNewRoman
        case georgia
        case cambria
        case courierNew

        /// The name written into w:rFonts.
        var wordFontName: String {
            switch self {
            case .calibri:       return "Calibri"
            case .aptos:         return "Aptos"
            case .arial:         return "Arial"
            case .helvetica:     return "Helvetica"
            case .timesNewRoman: return "Times New Roman"
            case .georgia:       return "Georgia"
            case .cambria:       return "Cambria"
            case .courierNew:    return "Courier New"
            }
        }

        var displayName: String { wordFontName }

        /// Token accepted by --docx-font and the MCP docx_font argument.
        var cliToken: String {
            switch self {
            case .calibri:       return "calibri"
            case .aptos:         return "aptos"
            case .arial:         return "arial"
            case .helvetica:     return "helvetica"
            case .timesNewRoman: return "times-new-roman"
            case .georgia:       return "georgia"
            case .cambria:       return "cambria"
            case .courierNew:    return "courier-new"
            }
        }

        /// Case-insensitive lookup by CLI token or by display name.
        init?(token: String) {
            let wanted = token.trimmingCharacters(in: .whitespaces).lowercased()
            guard let match = Self.allCases.first(where: {
                $0.cliToken == wanted || $0.wordFontName.lowercased() == wanted
            }) else { return nil }
            self = match
        }

        /// Comma-separated tokens for help text and error messages.
        static var advertisedTokens: String {
            allCases.map(\.cliToken).joined(separator: ", ")
        }
    }

    /// Apply the CLI or MCP font and size arguments. Both front ends call this
    /// so they accept and reject exactly the same values. Returns an error
    /// message, leaving the configuration untouched, when either is invalid.
    mutating func apply(font: String?, size: Double?) -> String? {
        var updated = self
        if let font {
            guard let family = FontFamily(token: font) else {
                return "Unknown DOCX/ODT font '\(font)'. Valid fonts: \(FontFamily.advertisedTokens)."
            }
            updated.fontFamily = family
        }
        if let size {
            guard size.isFinite, Self.sizeRange.contains(size) else {
                return "DOCX/ODT font size must be between \(Int(Self.sizeRange.lowerBound)) and \(Int(Self.sizeRange.upperBound)) points; got \(size)."
            }
            updated.fontSizePoints = size
        }
        self = updated
        return nil
    }

    /// The size actually written, kept inside `sizeRange`. A non-finite value
    /// falls back to the default rather than producing an invalid w:sz.
    var clampedSize: Double {
        guard fontSizePoints.isFinite else { return Self.defaultConfiguration.fontSizePoints }
        return min(max(fontSizePoints, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
    }

    static var defaultConfiguration: DOCXConfiguration {
        DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 11)
    }
}

extension PDFConfiguration.PageSize {
    /// Exact paper size in twips (1/20 pt) for w:pgSz, portrait. Not derived
    /// from `dimensions`, which rounds the metric sizes to whole points.
    var docxTwips: (width: Int, height: Int) {
        switch self {
        case .letter:  return (12240, 15840)
        case .a4:      return (11906, 16838)
        case .a5:      return (8391, 11906)
        case .legal:   return (12240, 20160)
        case .tabloid: return (15840, 24480)
        }
    }

    /// Exact paper size as ODF lengths for fo:page-width/height, portrait.
    var odfLengths: (width: String, height: String) {
        switch self {
        case .letter:  return ("8.5in", "11in")
        case .a4:      return ("21cm", "29.7cm")
        case .a5:      return ("14.8cm", "21cm")
        case .legal:   return ("8.5in", "14in")
        case .tabloid: return ("11in", "17in")
        }
    }
}

// MARK: - Export Configuration Container

// MARK: - Filename Date Format

enum FilenameDateFormat: String, Codable, CaseIterable {
    case iso = "yyyy-MM-dd"
    case isoTime = "yyyy-MM-dd HHmm"
    case usDate = "MM-dd-yyyy"
    case usDateTime = "MM-dd-yyyy HHmm"
    case euDate = "dd-MM-yyyy"
    case euDateTime = "dd-MM-yyyy HHmm"

    var displayName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = rawValue
        let example = formatter.string(from: Date())
        return "\(rawValue) (\(example))"
    }
}

// MARK: - Export Configuration Container

/// Where and how an export is delivered: a layout (one tree of files, or one
/// joined file) inside a container (a plain folder, or an archive).
///
/// The two axes are independent. A single joined file inside a .zip is a
/// supported combination, so they cannot be collapsed into one enum.
struct ExportDestination: Codable, Equatable {
    enum Layout: String, Codable, CaseIterable {
        case tree
        case singleFile
    }

    enum Container: String, Codable, CaseIterable {
        case folder
        case zip
        case tar
    }

    var layout: Layout = .tree
    var container: Container = .folder

    /// Exhaustive: a fourth container has to state its archive format rather
    /// than silently resolving to "no archive".
    var archiveFormat: ExportArchiveFormat? {
        switch container {
        case .folder: return nil
        case .zip:    return .zip
        case .tar:    return .tar
        }
    }

    var isConcatenated: Bool { layout == .singleFile }
}

struct ExportConfigurations: Codable {
    var html: HTMLConfiguration
    var pdf: PDFConfiguration
    var pdfVector: PDFVectorConfiguration
    var latex: LaTeXConfiguration
    var rtf: RTFConfiguration
    var docx: DOCXConfiguration

    // General export options
    var addDateToFilename: Bool = false
    var filenameDateFormat: FilenameDateFormat = .iso
    var includeAttachments: Bool = true
    /// When true, write every attachment under <output>/Attachments/ instead of
    /// a per-note " (Attachments)" folder beside the note file.
    var sharedAttachmentsFolder: Bool = false
    var incrementalSync: Bool = false

    /// How the export is delivered.
    ///
    /// Replaces three independent booleans that could express nonsense
    /// (`zipOutput && tarOutput`) and that four separate places each derived a
    /// precedence from by hand. It is deliberately two axes rather than one
    /// list of destinations: `--zip --concatenate` is a supported combination,
    /// one joined file inside an archive, which a single four-case enum would
    /// have made unrepresentable.
    var destination: ExportDestination = ExportDestination()

    // The booleans stay as accessors so call sites keep reading naturally,
    // but they now project a state that cannot be self-contradictory.

    var concatenateOutput: Bool {
        get { destination.layout == .singleFile }
        set { destination.layout = newValue ? .singleFile : .tree }
    }

    /// Deliver the export as a single .zip instead of a folder tree.
    var zipOutput: Bool {
        get { destination.container == .zip }
        set {
            if newValue { destination.container = .zip }
            else if destination.container == .zip { destination.container = .folder }
        }
    }

    /// Deliver the export as a single .tar instead of a folder tree.
    var tarOutput: Bool {
        get { destination.container == .tar }
        set {
            if newValue { destination.container = .tar }
            else if destination.container == .tar { destination.container = .folder }
        }
    }

    /// The archive being produced, or nil when writing a folder tree.
    var archiveFormat: ExportArchiveFormat? { destination.archiveFormat }

    /// Apply the PDF page setup arguments: the CLI's --page-size, --landscape
    /// and --split, or the MCP's page_size, landscape and split. Both front
    /// ends call this so they accept and reject the same values with the same
    /// messages. Returns an error message, leaving the configuration
    /// untouched, when any value is invalid.
    ///
    /// The page size is shared by PDF and Vector PDF; orientation and split
    /// apply to Vector PDF only, as they always have on the command line.
    /// Rejected rather than ignored: a misspelled split would otherwise
    /// silently produce a differently paginated export.
    mutating func applyPDFPageSetup(pageSize: String?, landscape: Bool?, split: String?) -> String? {
        var updated = self
        if let pageSize {
            guard let size = PDFConfiguration.pageSize(argument: pageSize) else {
                return "Unknown page size '\(pageSize)'. Valid sizes: \(PDFConfiguration.advertisedPageSizes)."
            }
            updated.pdf.pageSize = size
            updated.pdfVector.pageSize = size
        }
        if let landscape {
            updated.pdfVector.orientation = landscape ? .landscape : .portrait
        }
        if let split {
            guard let token = PDFVectorConfiguration.SplitToken(argument: split) else {
                return "Unknown split '\(split)'. Valid splits: \(PDFVectorConfiguration.SplitToken.advertisedTokens)."
            }
            updated.pdfVector.apply(token)
        }
        self = updated
        return nil
    }

    /// Apply every page setup and DOCX typography argument the CLI and the
    /// MCP export_notes tool take, in one place so both front ends map and
    /// validate them identically. Returns the first error message, leaving
    /// the configuration untouched, or nil once everything is applied.
    mutating func applyPageSetup(_ arguments: ExportPageSetupArguments) -> String? {
        var updated = self
        if let message = updated.applyPDFPageSetup(pageSize: arguments.pageSize,
                                                   landscape: arguments.landscape,
                                                   split: arguments.split)
            ?? updated.docx.apply(font: arguments.docxFont, size: arguments.docxFontSize)
            ?? updated.docx.apply(pageSize: arguments.docxPageSize,
                                  landscape: arguments.docxLandscape,
                                  margin: arguments.docxMargin,
                                  lineSpacing: arguments.docxLineSpacing) {
            return message
        }
        self = updated
        return nil
    }

    static var `default`: ExportConfigurations {
        ExportConfigurations(
            html: .defaultConfiguration,
            pdf: .defaultConfiguration,
            pdfVector: .defaultConfiguration,
            latex: .defaultConfiguration,
            rtf: .defaultConfiguration,
            docx: .defaultConfiguration
        )
    }

    // MARK: - UserDefaults Persistence

    static let userDefaultsKey = "ExportConfigurations"

    static func load() -> ExportConfigurations {
        load(from: .standard) ?? .default
    }

    /// The configurations saved in `defaults`, or nil when nothing is saved
    /// or what is saved no longer decodes. Shortcuts uses the nil to tell
    /// "the app never saved options" apart from "the app saved the defaults".
    static func load(from defaults: UserDefaults) -> ExportConfigurations? {
        guard let data = defaults.data(forKey: userDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(ExportConfigurations.self, from: data)
    }

    func save() {
        save(to: .standard)
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }

    enum CodingKeys: String, CodingKey {
        case html, pdf, pdfVector, latex, rtf, docx
        case addDateToFilename, filenameDateFormat, includeAttachments
        case sharedAttachmentsFolder, incrementalSync
        case destination
        // Read-only now: settings saved before the destination became one
        // value still decode. Nothing writes them any more.
        case concatenateOutput, zipOutput, tarOutput
    }

    init(html: HTMLConfiguration, pdf: PDFConfiguration,
         pdfVector: PDFVectorConfiguration = .defaultConfiguration,
         latex: LaTeXConfiguration, rtf: RTFConfiguration,
         docx: DOCXConfiguration = .defaultConfiguration,
         addDateToFilename: Bool = false, filenameDateFormat: FilenameDateFormat = .iso,
         includeAttachments: Bool = true, sharedAttachmentsFolder: Bool = false,
         concatenateOutput: Bool = false, incrementalSync: Bool = false,
         zipOutput: Bool = false, tarOutput: Bool = false) {
        self.html = html
        self.pdf = pdf
        self.pdfVector = pdfVector
        self.latex = latex
        self.rtf = rtf
        self.docx = docx
        self.addDateToFilename = addDateToFilename
        self.filenameDateFormat = filenameDateFormat
        self.includeAttachments = includeAttachments
        self.sharedAttachmentsFolder = sharedAttachmentsFolder
        self.concatenateOutput = concatenateOutput
        self.incrementalSync = incrementalSync
        self.zipOutput = zipOutput
        self.tarOutput = tarOutput
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        html = try c.decode(HTMLConfiguration.self, forKey: .html)
        pdf = try c.decode(PDFConfiguration.self, forKey: .pdf)
        // Added after the first release, so settings saved by an older build
        // decode without it.
        pdfVector = try c.decodeIfPresent(PDFVectorConfiguration.self, forKey: .pdfVector) ?? .defaultConfiguration
        latex = try c.decode(LaTeXConfiguration.self, forKey: .latex)
        rtf = try c.decode(RTFConfiguration.self, forKey: .rtf)
        // Added for #48; settings saved by an older build decode without it.
        docx = try c.decodeIfPresent(DOCXConfiguration.self, forKey: .docx) ?? .defaultConfiguration
        addDateToFilename = try c.decodeIfPresent(Bool.self, forKey: .addDateToFilename) ?? false
        filenameDateFormat = try c.decodeIfPresent(FilenameDateFormat.self, forKey: .filenameDateFormat) ?? .iso
        includeAttachments = try c.decodeIfPresent(Bool.self, forKey: .includeAttachments) ?? true
        sharedAttachmentsFolder = try c.decodeIfPresent(Bool.self, forKey: .sharedAttachmentsFolder) ?? false
        incrementalSync = try c.decodeIfPresent(Bool.self, forKey: .incrementalSync) ?? false

        // Prefer the current key; fall back to the three legacy booleans so a
        // ZIP or Single File choice saved by an earlier build survives.
        if let stored = try c.decodeIfPresent(ExportDestination.self, forKey: .destination) {
            destination = stored
        } else {
            let legacyZip = try c.decodeIfPresent(Bool.self, forKey: .zipOutput) ?? false
            let legacyTar = try c.decodeIfPresent(Bool.self, forKey: .tarOutput) ?? false
            let legacySingle = try c.decodeIfPresent(Bool.self, forKey: .concatenateOutput) ?? false
            destination = ExportDestination(
                layout: legacySingle ? .singleFile : .tree,
                // zip won over tar when both were somehow set, so preserve that.
                container: legacyZip ? .zip : (legacyTar ? .tar : .folder)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(html, forKey: .html)
        try c.encode(pdf, forKey: .pdf)
        try c.encode(pdfVector, forKey: .pdfVector)
        try c.encode(latex, forKey: .latex)
        try c.encode(rtf, forKey: .rtf)
        try c.encode(docx, forKey: .docx)
        try c.encode(addDateToFilename, forKey: .addDateToFilename)
        try c.encode(filenameDateFormat, forKey: .filenameDateFormat)
        try c.encode(includeAttachments, forKey: .includeAttachments)
        try c.encode(sharedAttachmentsFolder, forKey: .sharedAttachmentsFolder)
        try c.encode(incrementalSync, forKey: .incrementalSync)
        // One key, one source of truth. The legacy booleans are still decoded
        // above but are no longer written, so they cannot come back and
        // contradict the destination.
        try c.encode(destination, forKey: .destination)
    }
}

/// The page setup and DOCX typography arguments of one export, as the CLI
/// flags or the MCP export_notes arguments give them. nil means not given.
struct ExportPageSetupArguments: Equatable {
    /// --page-size / page_size, for pdf and pdf-vector.
    var pageSize: String?
    /// --landscape / landscape, for pdf-vector.
    var landscape: Bool?
    /// --split / split, for pdf-vector.
    var split: String?
    var docxFont: String?
    var docxFontSize: Double?
    var docxPageSize: String?
    var docxLandscape: Bool?
    var docxMargin: String?
    var docxLineSpacing: String?
}
