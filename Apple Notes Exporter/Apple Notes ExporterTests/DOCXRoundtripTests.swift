//
//  DOCXRoundtripTests.swift
//  Apple Notes ExporterTests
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
//  Regression tests for issue #34 (corrupted DOCX / ODT). These don't fully
//  validate Word's strict parser, but they pin the structural invariants
//  that earlier versions broke: bare text outside <text:p>, missing
//  docProps, epoch-zero ZIP timestamps, missing Normal style, etc.
//

import XCTest
import Foundation
import Compression
@testable import Apple_Notes_Exporter

final class DOCXRoundtripTests: XCTestCase {

    private func sampleNote(html: String, title: String = "DOCX Sample") -> NotesNote {
        return NotesNote(
            id: "test-note-id",
            title: title,
            plaintext: "fallback text",
            htmlBody: html,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            folderId: "f1",
            accountId: "a1",
            attachments: []
        )
    }

    /// Read a single named entry from an in-memory ZIP (only LOC + DEFLATE/STORE).
    /// Minimal reader, just enough for these tests.
    private func readZIPEntry(_ archive: Data, named path: String) -> Data? {
        // Find End of Central Directory record
        let bytes = [UInt8](archive)
        guard bytes.count > 22 else { return nil }
        var eocdOffset = -1
        for i in stride(from: bytes.count - 22, through: max(0, bytes.count - 65557), by: -1) {
            if bytes[i] == 0x50, bytes[i+1] == 0x4b, bytes[i+2] == 0x05, bytes[i+3] == 0x06 {
                eocdOffset = i; break
            }
        }
        guard eocdOffset >= 0 else { return nil }

        func u16(_ off: Int) -> Int { return Int(bytes[off]) | (Int(bytes[off+1]) << 8) }
        func u32(_ off: Int) -> Int {
            return Int(bytes[off]) | (Int(bytes[off+1]) << 8) | (Int(bytes[off+2]) << 16) | (Int(bytes[off+3]) << 24)
        }

        let cdSize = u32(eocdOffset + 12)
        let cdOffset = u32(eocdOffset + 16)
        var cd = cdOffset
        let cdEnd = cdOffset + cdSize
        while cd < cdEnd {
            guard bytes[cd] == 0x50, bytes[cd+1] == 0x4b, bytes[cd+2] == 0x01, bytes[cd+3] == 0x02 else { return nil }
            let method = u16(cd + 10)
            let compressedSize = u32(cd + 20)
            let uncompressedSize = u32(cd + 24)
            let nameLen = u16(cd + 28)
            let extraLen = u16(cd + 30)
            let commentLen = u16(cd + 32)
            let localOffset = u32(cd + 42)
            let name = String(bytes: bytes[(cd+46)..<(cd+46+nameLen)], encoding: .utf8) ?? ""
            cd += 46 + nameLen + extraLen + commentLen
            if name != path { continue }
            // Local file header at localOffset
            let lhNameLen = u16(localOffset + 26)
            let lhExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + lhNameLen + lhExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= bytes.count else { return nil }
            let payload = Data(bytes[dataStart..<dataEnd])
            if method == 0 { return payload }
            if method == 8 {
                // Raw DEFLATE: prepend zlib header so Foundation's Compression can decode,
                // or use Compression API directly via COMPRESSION_ZLIB on raw deflate.
                return rawInflate(payload, expectedSize: uncompressedSize)
            }
            return nil
        }
        return nil
    }

    private func rawInflate(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0 else { return Data() }
        var out = [UInt8](repeating: 0, count: expectedSize)
        let n = data.withUnsafeBytes { src -> Int in
            return out.withUnsafeMutableBufferPointer { dst -> Int in
                return compression_decode_buffer(dst.baseAddress!, expectedSize,
                                                 src.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                                 data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return Data(out.prefix(n))
    }

    // MARK: - DOCX

    func test_docx_has_docProps_and_valid_styles() throws {
        let note = sampleNote(html: "<h1>Title</h1><p>Hello.</p>")
        let data = note.toDOCX()

        // Must contain the parts Word's strict parser checks for
        let coreXML = try XCTUnwrap(readZIPEntry(data, named: "docProps/core.xml"))
        let coreStr = String(data: coreXML, encoding: .utf8) ?? ""
        XCTAssertTrue(coreStr.contains("<dc:title>DOCX Sample</dc:title>"))
        XCTAssertTrue(coreStr.contains("dcterms:created"))

        let appXML = try XCTUnwrap(readZIPEntry(data, named: "docProps/app.xml"))
        let appStr = String(data: appXML, encoding: .utf8) ?? ""
        XCTAssertTrue(appStr.contains("<Application>"))

        let styles = try XCTUnwrap(readZIPEntry(data, named: "word/styles.xml"))
        let stylesStr = String(data: styles, encoding: .utf8) ?? ""
        // Word requires a Normal style + docDefaults; without these, the file
        // opens with the "file is corrupt" recovery prompt.
        XCTAssertTrue(stylesStr.contains("<w:docDefaults>"), "styles.xml missing docDefaults")
        XCTAssertTrue(stylesStr.contains("w:styleId=\"Normal\""), "styles.xml missing Normal style")

        let contentTypes = try XCTUnwrap(readZIPEntry(data, named: "[Content_Types].xml"))
        let ctStr = String(data: contentTypes, encoding: .utf8) ?? ""
        XCTAssertTrue(ctStr.contains("docProps/core.xml"))
        XCTAssertTrue(ctStr.contains("docProps/app.xml"))
    }

    // MARK: - DOCX typography (#48)

    /// styles.xml exactly as it was written before typography became
    /// configurable. The default configuration must keep producing it.
    private static let legacyStylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
    <w:docDefaults>
    <w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault>
    <w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="259" w:lineRule="auto"/></w:pPr></w:pPrDefault>
    </w:docDefaults>
    <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
    <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="240" w:after="60"/></w:pPr><w:rPr><w:b/><w:sz w:val="48"/><w:szCs w:val="48"/></w:rPr></w:style>
    <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="200" w:after="60"/></w:pPr><w:rPr><w:b/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style>
    <w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="160" w:after="40"/></w:pPr><w:rPr><w:b/><w:sz w:val="28"/><w:szCs w:val="28"/></w:rPr></w:style>
    <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="720"/></w:pPr></w:style>
    </w:styles>
    """

    private func docx(_ family: DOCXConfiguration.FontFamily, _ size: Double) -> DOCXConfiguration {
        DOCXConfiguration(fontFamily: family, fontSizePoints: size)
    }

    func test_docx_default_styles_byte_identical() throws {
        XCTAssertEqual(DOCXStyles.stylesXML(for: .defaultConfiguration), Self.legacyStylesXML)

        // And through the full writer, with and without the explicit argument.
        let note = sampleNote(html: "<p>Hi.</p>")
        for data in [note.toDOCX(), note.toDOCX(configuration: .defaultConfiguration)] {
            let styles = try XCTUnwrap(readZIPEntry(data, named: "word/styles.xml"))
            XCTAssertEqual(String(data: styles, encoding: .utf8), Self.legacyStylesXML)
        }
    }

    func test_docx_custom_font_and_size() {
        let styles = DOCXStyles.stylesXML(for: docx(.arial, 9))
        XCTAssertTrue(styles.contains(#"<w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/>"#), styles)
        XCTAssertTrue(styles.contains(#"<w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/><w:sz w:val="18"/><w:szCs w:val="18"/>"#))
        // eastAsia stays out so CJK runs keep Word's own fallback font.
        XCTAssertFalse(styles.contains("eastAsia"))
        XCTAssertFalse(styles.contains("Calibri"))

        let multiWord = DOCXStyles.stylesXML(for: docx(.timesNewRoman, 12))
        XCTAssertTrue(multiWord.contains(#"w:ascii="Times New Roman""#))
    }

    func test_docx_headings_scale_with_body() {
        func headingSizes(_ config: DOCXConfiguration) -> [Int] {
            [48, 36, 28].map { DOCXStyles.headingHalfPoints(base: $0, for: config) }
        }
        XCTAssertEqual(headingSizes(docx(.calibri, 11)), [48, 36, 28])
        // round(48*9/11)=39, round(36*9/11)=29, round(28*9/11)=23
        XCTAssertEqual(headingSizes(docx(.calibri, 9)), [39, 29, 23])
        for size in headingSizes(docx(.calibri, 9)) { XCTAssertGreaterThan(size, 18) }
        // At the floor the smallest heading is still larger than the body.
        for size in headingSizes(docx(.calibri, 8)) { XCTAssertGreaterThan(size, 16) }

        let styles = DOCXStyles.stylesXML(for: docx(.calibri, 9))
        XCTAssertTrue(styles.contains(#"<w:sz w:val="39"/><w:szCs w:val="39"/>"#))
        XCTAssertTrue(styles.contains(#"<w:sz w:val="29"/><w:szCs w:val="29"/>"#))
        XCTAssertTrue(styles.contains(#"<w:sz w:val="23"/><w:szCs w:val="23"/>"#))
    }

    func test_docx_half_points_and_clamp() {
        XCTAssertEqual(DOCXStyles.bodyHalfPoints(for: docx(.calibri, 10.5)), 21)
        XCTAssertEqual(DOCXStyles.bodyHalfPoints(for: docx(.calibri, 4)), 16)
        XCTAssertEqual(DOCXStyles.bodyHalfPoints(for: docx(.calibri, 100)), 144)
        XCTAssertEqual(DOCXStyles.bodyHalfPoints(for: docx(.calibri, .infinity)), 22)
    }

    func test_docx_custom_config_keeps_structure() throws {
        let note = sampleNote(html: "<h1>Title</h1><p><b>Bold</b> text</p><ul><li>Item</li></ul>")
        let data = note.toDOCX(configuration: docx(.georgia, 9))

        let document = try XCTUnwrap(readZIPEntry(data, named: "word/document.xml"))
        let docStr = String(data: document, encoding: .utf8) ?? ""
        XCTAssertTrue(docStr.contains("<w:body>"))
        XCTAssertTrue(docStr.contains(#"<w:pStyle w:val="Heading1"/>"#), docStr)
        XCTAssertTrue(docStr.contains("<w:b/>"), docStr)
        XCTAssertTrue(docStr.contains("Item"), docStr)

        let styles = try XCTUnwrap(readZIPEntry(data, named: "word/styles.xml"))
        let stylesStr = String(data: styles, encoding: .utf8) ?? ""
        XCTAssertTrue(stylesStr.contains(#"w:ascii="Georgia""#))
        XCTAssertTrue(stylesStr.contains(#"<w:sz w:val="18"/>"#))
        XCTAssertTrue(stylesStr.contains("w:styleId=\"Normal\""))
    }

    func test_docx_zip_timestamps_not_epoch_zero() throws {
        let note = sampleNote(html: "<p>Hi.</p>")
        let data = note.toDOCX()
        // ZIP local file header for the first entry starts at offset 0.
        // mod time @ +10, mod date @ +12 (both UInt16 LE).
        let bytes = [UInt8](data)
        guard bytes.count > 14 else { return XCTFail("DOCX too short") }
        let modTime = UInt16(bytes[10]) | (UInt16(bytes[11]) << 8)
        let modDate = UInt16(bytes[12]) | (UInt16(bytes[13]) << 8)
        XCTAssertNotEqual(modDate, 0, "ZIP entry must have a non-zero MS-DOS date (Word rejects epoch zero)")
        // modTime can legitimately be 0 (midnight) so don't assert on it
        _ = modTime
    }

    // MARK: - DOCX/ODT page setup

    /// The end of word/document.xml exactly as it was written before page
    /// setup became configurable.
    private static let legacyDocumentTail = """
    <w:sectPr>
    <w:pgSz w:w="12240" w:h="15840"/>
    <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>
    </w:sectPr>
    </w:body>
    </w:document>
    """

    private static let legacyDocumentHead = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
    <w:body>

    """

    /// ODT styles.xml exactly as it was written before page setup existed.
    private static let legacyODTStylesXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" office:version="1.2">
    <office:font-face-decls>
    <style:font-face style:name="Calibri" svg:font-family="&apos;Calibri&apos;"/>
    </office:font-face-decls>
    <office:styles>
    <style:default-style style:family="paragraph"><style:text-properties style:font-name="Calibri" fo:font-family="&apos;Calibri&apos;" fo:font-size="11pt"/></style:default-style>
    </office:styles>
    </office:document-styles>
    """

    private func pageSetup(_ size: PDFConfiguration.PageSize = .letter,
                           landscape: Bool = false,
                           margin: Double = 72,
                           spacing: DOCXConfiguration.LineSpacing = .default) -> DOCXConfiguration {
        DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 11, pageSize: size,
                          orientation: landscape ? .landscape : .portrait,
                          marginPoints: margin, lineSpacing: spacing)
    }

    func test_docx_default_pageSetup_matchesTheLegacyDocument() throws {
        let note = sampleNote(html: "<p>Hi.</p>")
        // The default paper follows the region; Letter is what DOCX always wrote.
        for data in [note.toDOCX(configuration: pageSetup(.letter))] {
            let document = String(data: try XCTUnwrap(readZIPEntry(data, named: "word/document.xml")), encoding: .utf8) ?? ""
            XCTAssertTrue(document.hasPrefix(Self.legacyDocumentHead), document)
            XCTAssertTrue(document.hasSuffix(Self.legacyDocumentTail), document)
            XCTAssertEqual(document.components(separatedBy: "<w:sectPr>").count, 2, "exactly one sectPr")
            let styles = String(data: try XCTUnwrap(readZIPEntry(data, named: "word/styles.xml")), encoding: .utf8)
            XCTAssertEqual(styles, Self.legacyStylesXML)
        }
    }

    func test_docx_pageSize_orientation_and_margin_inTwips() {
        let a4 = DOCXStyles.sectionPropertiesXML(for: pageSetup(.a4))
        XCTAssertTrue(a4.contains(#"<w:pgSz w:w="11906" w:h="16838"/>"#), a4)

        let landscape = DOCXStyles.sectionPropertiesXML(for: pageSetup(.letter, landscape: true))
        XCTAssertTrue(landscape.contains(#"<w:pgSz w:w="15840" w:h="12240" w:orient="landscape"/>"#), landscape)

        let legal = DOCXStyles.sectionPropertiesXML(for: pageSetup(.legal, margin: 36))
        XCTAssertTrue(legal.contains(#"<w:pgSz w:w="12240" w:h="20160"/>"#), legal)
        XCTAssertTrue(legal.contains(#"<w:pgMar w:top="720" w:right="720" w:bottom="720" w:left="720" w:header="720" w:footer="720" w:gutter="0"/>"#), legal)

        // A margin narrower than half an inch pulls the header and footer in.
        let narrow = DOCXStyles.sectionPropertiesXML(for: pageSetup(margin: 18))
        XCTAssertTrue(narrow.contains(#"w:top="360" w:right="360" w:bottom="360" w:left="360" w:header="360" w:footer="360""#), narrow)

        // Out-of-range margins are clamped rather than written as given.
        let huge = DOCXStyles.sectionPropertiesXML(for: pageSetup(margin: 1000))
        XCTAssertTrue(huge.contains(#"w:top="2880""#), huge)
        let nan = DOCXStyles.sectionPropertiesXML(for: pageSetup(margin: .nan))
        XCTAssertTrue(nan.contains(#"w:top="1440""#), nan)

        for size in PDFConfiguration.PageSize.allCases {
            let xml = DOCXStyles.sectionPropertiesXML(for: pageSetup(size, landscape: true))
            let twips = size.docxTwips
            XCTAssertTrue(xml.contains(#"<w:pgSz w:w="\#(twips.height)" w:h="\#(twips.width)" w:orient="landscape"/>"#), xml)
        }
    }

    func test_docx_lineSpacing_inDocDefaults() {
        let expected: [(DOCXConfiguration.LineSpacing, Int)] = [
            (.default, 259), (.single, 240), (.oneFifteen, 276), (.oneAndAHalf, 360), (.double, 480)
        ]
        for (spacing, line) in expected {
            let styles = DOCXStyles.stylesXML(for: pageSetup(spacing: spacing))
            XCTAssertTrue(styles.contains(#"<w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="\#(line)" w:lineRule="auto"/></w:pPr></w:pPrDefault>"#), styles)
        }
    }

    func test_docx_customPageSetup_throughTheWriter() throws {
        let note = sampleNote(html: "<h1>Title</h1><p>Body</p>")
        let data = note.toDOCX(configuration: pageSetup(.a5, landscape: true, margin: 54, spacing: .double))
        let document = String(data: try XCTUnwrap(readZIPEntry(data, named: "word/document.xml")), encoding: .utf8) ?? ""
        // sectPr is the last child of w:body.
        XCTAssertTrue(document.hasSuffix("""
        <w:sectPr>
        <w:pgSz w:w="11906" w:h="8391" w:orient="landscape"/>
        <w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080" w:header="720" w:footer="720" w:gutter="0"/>
        </w:sectPr>
        </w:body>
        </w:document>
        """), document)
        XCTAssertTrue(document.contains("Title"))
        let styles = String(data: try XCTUnwrap(readZIPEntry(data, named: "word/styles.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(styles.contains(#"w:line="480""#))
    }

    func test_odt_default_pageSetup_writesTheRegionalPaper() throws {
        // Written even at the defaults, so the reader's own paper setting
        // does not override the chosen one.
        let note = sampleNote(html: "<p>Hi.</p>")
        let regional = String(data: try XCTUnwrap(readZIPEntry(note.toODT(), named: "styles.xml")), encoding: .utf8) ?? ""
        let paper = PDFConfiguration.PageSize.regionalDefault.odfLengths
        XCTAssertTrue(regional.contains(#"fo:page-width="\#(paper.width)" fo:page-height="\#(paper.height)""#), regional)

        for data in [note.toODT(configuration: pageSetup(.letter))] {
            let styles = String(data: try XCTUnwrap(readZIPEntry(data, named: "styles.xml")), encoding: .utf8) ?? ""
            XCTAssertTrue(styles.contains(#"fo:page-width="8.5in" fo:page-height="11in" style:print-orientation="portrait" fo:margin-top="1in" fo:margin-bottom="1in" fo:margin-left="1in" fo:margin-right="1in""#), styles)
            XCTAssertTrue(styles.contains(#"<style:master-page style:name="Standard" style:page-layout-name="PageLayout1"/>"#), styles)
            // Apart from the page sections, the styles are what they were.
            let withoutPage = styles.replacingOccurrences(
                of: #"\n<office:automatic-styles>[\s\S]*</office:master-styles>"#, with: "", options: .regularExpression)
            XCTAssertEqual(withoutPage, Self.legacyODTStylesXML)
            XCTAssertNoThrow(try XMLDocument(xmlString: styles, options: []))
        }
    }

    func test_odt_pageLayout_andMasterPage() throws {
        let styles = ODTStyles.stylesXML(for: pageSetup(.a4, landscape: true, margin: 54))
        XCTAssertTrue(styles.contains(#"<style:page-layout style:name="PageLayout1"><style:page-layout-properties fo:page-width="29.7cm" fo:page-height="21cm" style:print-orientation="landscape" fo:margin-top="0.75in" fo:margin-bottom="0.75in" fo:margin-left="0.75in" fo:margin-right="0.75in"/></style:page-layout>"#), styles)
        XCTAssertTrue(styles.contains(#"<style:master-page style:name="Standard" style:page-layout-name="PageLayout1"/>"#), styles)
        // ODF order: office:styles, then automatic styles, then master styles.
        let stylesEnd = try XCTUnwrap(styles.range(of: "</office:styles>"))
        let automatic = try XCTUnwrap(styles.range(of: "<office:automatic-styles>"))
        let master = try XCTUnwrap(styles.range(of: "<office:master-styles>"))
        XCTAssertLessThan(stylesEnd.lowerBound, automatic.lowerBound)
        XCTAssertLessThan(automatic.lowerBound, master.lowerBound)
        XCTAssertTrue(styles.hasSuffix("</office:master-styles>\n</office:document-styles>"), styles)
        // Parses as XML.
        XCTAssertNoThrow(try XMLDocument(xmlString: styles, options: []))

        // Any one change from the defaults writes the whole page layout.
        let letterMargin = ODTStyles.stylesXML(for: pageSetup(margin: 36))
        XCTAssertTrue(letterMargin.contains(#"fo:page-width="8.5in" fo:page-height="11in" style:print-orientation="portrait" fo:margin-top="0.5in""#), letterMargin)
        let a5 = ODTStyles.stylesXML(for: pageSetup(.a5))
        XCTAssertTrue(a5.contains(#"fo:page-width="14.8cm" fo:page-height="21cm""#), a5)
        XCTAssertTrue(a5.contains(#"fo:margin-top="1in""#), a5)
        XCTAssertEqual(ODTStyles.inches(points: 18), "0.25in")
        XCTAssertEqual(ODTStyles.inches(points: 100), "1.3889in")
    }

    func test_odt_lineSpacing_onTheDefaultParagraphStyle() throws {
        let styles = ODTStyles.stylesXML(for: pageSetup(spacing: .oneFifteen))
        XCTAssertTrue(styles.contains(#"<style:default-style style:family="paragraph"><style:paragraph-properties fo:line-height="115%"/><style:text-properties"#), styles)
        XCTAssertNoThrow(try XMLDocument(xmlString: styles, options: []))
        XCTAssertEqual(DOCXConfiguration.LineSpacing.single.odfLineHeight, "100%")
        XCTAssertEqual(DOCXConfiguration.LineSpacing.oneAndAHalf.odfLineHeight, "150%")
        XCTAssertEqual(DOCXConfiguration.LineSpacing.double.odfLineHeight, "200%")
        XCTAssertNil(DOCXConfiguration.LineSpacing.default.odfLineHeight)

        let data = sampleNote(html: "<p>Hi.</p>").toODT(configuration: pageSetup(.legal, spacing: .double))
        let packaged = String(data: try XCTUnwrap(readZIPEntry(data, named: "styles.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(packaged.contains(#"fo:line-height="200%""#), packaged)
        XCTAssertTrue(packaged.contains(#"fo:page-height="14in""#), packaged)
    }

    // MARK: - ODT

    func test_odt_no_bare_text_outside_paragraphs() throws {
        // Plain text not wrapped in any HTML tags must end up inside a <text:p>.
        let note = sampleNote(html: "Just some bare text without a wrapping paragraph.")
        let data = note.toODT()
        let content = try XCTUnwrap(readZIPEntry(data, named: "content.xml"))
        let s = String(data: content, encoding: .utf8) ?? ""

        // Pull out the office:text body.
        guard let bodyStart = s.range(of: "<office:text>"),
              let bodyEnd = s.range(of: "</office:text>") else {
            return XCTFail("missing office:text section")
        }
        let body = String(s[bodyStart.upperBound..<bodyEnd.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Body should be entirely <text:p>...</text:p> (and possibly tables).
        // No bare characters outside paragraphs.
        XCTAssertTrue(body.hasPrefix("<text:p"), "office:text body should start with <text:p>, got: \(body.prefix(80))")
        XCTAssertTrue(body.contains("Just some bare text without a wrapping paragraph."))
        XCTAssertTrue(body.contains("</text:p>"))
    }

    func test_odt_usesTheSharedFontSetting() throws {
        let note = sampleNote(html: "<h1>Title</h1><p>Body</p>")
        let configuration = DOCXConfiguration(fontFamily: .georgia, fontSizePoints: 14)
        let data = note.toODT(configuration: configuration)

        let styles = String(data: try XCTUnwrap(readZIPEntry(data, named: "styles.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(styles.contains("style:font-name=\"Georgia\""))
        XCTAssertTrue(styles.contains("fo:font-size=\"14pt\""))

        // Headings scale with the body exactly as DOCX does.
        let docx = DOCXStyles.headingHalfPointSizes(for: configuration)
        let content = String(data: try XCTUnwrap(readZIPEntry(data, named: "content.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(content.contains("fo:font-size=\"\(ODTStyles.points(halfPoints: docx.h1))\""))

        // styles.xml is declared, or LibreOffice ignores it.
        let manifest = String(data: try XCTUnwrap(readZIPEntry(data, named: "META-INF/manifest.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(manifest.contains("manifest:full-path=\"styles.xml\""))
    }

    func test_odt_defaultTypographyMatchesThePreviousHeadings() {
        // At the default 11pt the headings stay 24/18/14pt, as before.
        let sizes = ODTStyles.headingSizes(for: .defaultConfiguration)
        XCTAssertEqual(sizes.h1, "24pt")
        XCTAssertEqual(sizes.h2, "18pt")
        XCTAssertEqual(sizes.h3, "14pt")
        XCTAssertEqual(ODTStyles.points(halfPoints: 21), "10.5pt")
    }

    func test_odt_lists_inside_paragraphs() throws {
        let note = sampleNote(html: "<ul><li>one</li><li>two</li></ul>")
        let data = note.toODT()
        let content = try XCTUnwrap(readZIPEntry(data, named: "content.xml"))
        let s = String(data: content, encoding: .utf8) ?? ""
        XCTAssertTrue(s.contains("<text:p text:style-name=\"ListIndent\">"))
        XCTAssertTrue(s.contains("one"))
        XCTAssertTrue(s.contains("two"))
    }

    // MARK: - Image embedding (data: URI → ZIP entry)

    /// Minimal valid 2x2 PNG used to assert end-to-end image embedding.
    private static let tinyPNGBytes: [UInt8] = [
        0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A,
        0x00,0x00,0x00,0x0D,0x49,0x48,0x44,0x52,
        0x00,0x00,0x00,0x02,0x00,0x00,0x00,0x02,0x08,0x02,0x00,0x00,0x00,
        0xFD,0xD4,0x9A,0x73,
        0x00,0x00,0x00,0x16,0x49,0x44,0x41,0x54,
        0x78,0x9C,0x62,0xF8,0xCF,0xC0,0xF0,0x9F,0x81,0x81,0xE1,0x3F,
        0x03,0x03,0x03,0x03,0x00,0x18,0x37,0x05,0x9B,0x40,0xE1,0x82,0xE2,
        0x00,0x00,0x00,0x00,0x49,0x45,0x4E,0x44,0xAE,0x42,0x60,0x82
    ]

    func test_docx_embeds_base64_image_into_word_media() throws {
        let pngBase64 = Data(Self.tinyPNGBytes).base64EncodedString()
        let html = "<p>Before <img src=\"data:image/png;base64,\(pngBase64)\" alt=\"image\"/> after</p>"
        let note = sampleNote(html: html)
        let data = note.toDOCX()

        // The image bytes must land at word/media/image1.png
        let imageData = try XCTUnwrap(readZIPEntry(data, named: "word/media/image1.png"))
        XCTAssertEqual(imageData, Data(Self.tinyPNGBytes))

        // The document must reference the image via a w:drawing run
        let doc = try XCTUnwrap(readZIPEntry(data, named: "word/document.xml"))
        let docStr = String(data: doc, encoding: .utf8) ?? ""
        XCTAssertTrue(docStr.contains("<w:drawing>"), "document.xml is missing the <w:drawing> element")
        XCTAssertTrue(docStr.contains("r:embed=\""), "document.xml is missing the r:embed reference")

        // The rels and Content Types must declare the image
        let rels = try XCTUnwrap(readZIPEntry(data, named: "word/_rels/document.xml.rels"))
        let relsStr = String(data: rels, encoding: .utf8) ?? ""
        XCTAssertTrue(relsStr.contains("media/image1.png"))
        XCTAssertTrue(relsStr.contains("relationships/image"))

        let ct = try XCTUnwrap(readZIPEntry(data, named: "[Content_Types].xml"))
        let ctStr = String(data: ct, encoding: .utf8) ?? ""
        XCTAssertTrue(ctStr.contains("Extension=\"png\""))
    }

    func test_odt_embeds_base64_image_into_pictures_folder() throws {
        let pngBase64 = Data(Self.tinyPNGBytes).base64EncodedString()
        let html = "<p>Before <img src=\"data:image/png;base64,\(pngBase64)\" alt=\"image\"/> after</p>"
        let note = sampleNote(html: html)
        let data = note.toODT()

        // Bytes at Pictures/image1.png
        let imageData = try XCTUnwrap(readZIPEntry(data, named: "Pictures/image1.png"))
        XCTAssertEqual(imageData, Data(Self.tinyPNGBytes))

        // Manifest declares the entry (LibreOffice drops undeclared files)
        let manifest = try XCTUnwrap(readZIPEntry(data, named: "META-INF/manifest.xml"))
        let mStr = String(data: manifest, encoding: .utf8) ?? ""
        XCTAssertTrue(mStr.contains("Pictures/image1.png"))
        XCTAssertTrue(mStr.contains("image/png"))

        // content.xml emits the draw:frame referencing it
        let content = try XCTUnwrap(readZIPEntry(data, named: "content.xml"))
        let cStr = String(data: content, encoding: .utf8) ?? ""
        XCTAssertTrue(cStr.contains("<draw:frame"))
        XCTAssertTrue(cStr.contains("xlink:href=\"Pictures/image1.png\""))
    }

    // MARK: - Hyperlinks (<a href>)

    func test_docx_emits_hyperlink_relationships_for_anchor_tags() throws {
        let html = "<p>Visit <a href=\"https://example.com/foo\">example</a> please.</p>"
        let note = sampleNote(html: html)
        let data = note.toDOCX()

        let doc = try XCTUnwrap(readZIPEntry(data, named: "word/document.xml"))
        let docStr = String(data: doc, encoding: .utf8) ?? ""
        XCTAssertTrue(docStr.contains("<w:hyperlink r:id="), "expected <w:hyperlink r:id=...> in document.xml")
        XCTAssertTrue(docStr.contains("example"))

        let rels = try XCTUnwrap(readZIPEntry(data, named: "word/_rels/document.xml.rels"))
        let relsStr = String(data: rels, encoding: .utf8) ?? ""
        XCTAssertTrue(relsStr.contains("https://example.com/foo"))
        XCTAssertTrue(relsStr.contains("TargetMode=\"External\""))
        XCTAssertTrue(relsStr.contains("relationships/hyperlink"))
    }

    func test_odt_emits_text_a_for_anchor_tags() throws {
        let html = "<p>Visit <a href=\"https://example.com/foo\">example</a> please.</p>"
        let note = sampleNote(html: html)
        let data = note.toODT()

        let content = try XCTUnwrap(readZIPEntry(data, named: "content.xml"))
        let cStr = String(data: content, encoding: .utf8) ?? ""
        XCTAssertTrue(cStr.contains("<text:a"))
        XCTAssertTrue(cStr.contains("xlink:href=\"https://example.com/foo\""))
        XCTAssertTrue(cStr.contains("example"))
    }

    func test_singleQuotedNoteLinks_becomeHyperlinks() throws {
        // NoteHTMLGenerator writes <a href='...'>; those used to fall back to
        // plain underlined text in DOCX and ODT.
        let html = "<p><a href='https://example.com/q?a=1&amp;b=2'>quoted</a> <a href='#'>blocked</a>AFTERLINK</p><p>NEXTLINE</p>"
        let note = sampleNote(html: html)

        let docx = note.toDOCX()
        let doc = String(data: try XCTUnwrap(readZIPEntry(docx, named: "word/document.xml")), encoding: .utf8) ?? ""
        XCTAssertEqual(doc.components(separatedBy: "<w:hyperlink ").count - 1, 1)
        let rels = String(data: try XCTUnwrap(readZIPEntry(docx, named: "word/_rels/document.xml.rels")), encoding: .utf8) ?? ""
        XCTAssertTrue(rels.contains("https://example.com/q?a=1&amp;b=2"), rels)

        let content = String(data: try XCTUnwrap(readZIPEntry(note.toODT(), named: "content.xml")), encoding: .utf8) ?? ""
        XCTAssertTrue(content.contains("xlink:href=\"https://example.com/q?a=1&amp;b=2\">quoted</text:a>"), content)
        XCTAssertEqual(content.components(separatedBy: "<text:a ").count - 1, 1)

        // Text after a blocked link must not inherit its underline.
        for marker in ["AFTERLINK", "NEXTLINE"] {
            let docRun = try XCTUnwrap(doc.range(of: "<w:r>(?:(?!<w:r>).)*?\(marker)", options: .regularExpression), doc)
            XCTAssertFalse(doc[docRun].contains("<w:u "), "\(marker) is underlined in DOCX: \(doc[docRun])")
            XCTAssertTrue(content.contains(marker), content)
            XCTAssertNil(content.range(of: "text:style-name=\"Underline\">[^<]*\(marker)", options: .regularExpression),
                         "\(marker) is underlined in ODT: \(content)")
        }
    }

    // MARK: - Heading escape for attachment cards

    func test_docx_div_inside_heading_drops_heading_style() throws {
        // Apple Notes wraps attachment cards in <h1>. The card content
        // should NOT inherit Heading1 style.
        let html = "<h1>Title<br></h1><h1><div>card body text</div></h1>"
        let note = sampleNote(html: html)
        let data = note.toDOCX()
        let doc = try XCTUnwrap(readZIPEntry(data, named: "word/document.xml"))
        let docStr = String(data: doc, encoding: .utf8) ?? ""

        // Find the <w:p>…</w:p> chunk that contains the card text and
        // assert it doesn't declare a Heading1 paragraph style.
        var paragraphContainingCard: String? = nil
        var cursor = docStr.startIndex
        while let pOpen = docStr.range(of: "<w:p", range: cursor..<docStr.endIndex) {
            // Find the matching </w:p>
            guard let pClose = docStr.range(of: "</w:p>", range: pOpen.upperBound..<docStr.endIndex) else { break }
            let chunk = String(docStr[pOpen.lowerBound..<pClose.upperBound])
            if chunk.contains("card body text") {
                paragraphContainingCard = chunk
                break
            }
            cursor = pClose.upperBound
        }

        let chunk = try XCTUnwrap(paragraphContainingCard, "card text not found in any paragraph")
        XCTAssertFalse(chunk.contains("w:pStyle w:val=\"Heading1\""),
                       "card paragraph should not carry Heading1 style: \(chunk)")
    }

    func test_image_alt_image_does_not_render_as_redundant_alt() {
        // Cosmetic fix: alt="image" should render as [Image], not [Image: image].
        let note = sampleNote(html: "<p>Before <img alt=\"image\" src=\"x.jpg\"/> after</p>")
        let docx = note.toDOCX()
        let odt = note.toODT()

        if let docDataDOCX = readZIPEntry(docx, named: "word/document.xml") {
            let s = String(data: docDataDOCX, encoding: .utf8) ?? ""
            XCTAssertFalse(s.contains("[Image: image]"), "DOCX should not contain redundant '[Image: image]' placeholder")
            XCTAssertTrue(s.contains("[Image]"))
        } else { XCTFail("Couldn't read DOCX document.xml") }

        if let contentODT = readZIPEntry(odt, named: "content.xml") {
            let s = String(data: contentODT, encoding: .utf8) ?? ""
            XCTAssertFalse(s.contains("[Image: image]"))
            XCTAssertTrue(s.contains("[Image]"))
        } else { XCTFail("Couldn't read ODT content.xml") }
    }

    // MARK: - EPUB (Apple Books / OCF)

    func test_epub_mimetype_is_first_stored_and_at_offset_38() throws {
        let note = sampleNote(html: "<html><body><p>Hi</p></body></html>", title: "EPUB Sample")
        let data = note.toEPUB()
        let bytes = [UInt8](data)
        guard bytes.count >= 58 else {
            return XCTFail("EPUB too short to contain an OCF mimetype entry")
        }

        XCTAssertEqual(Array(bytes[0..<4]), [0x50, 0x4b, 0x03, 0x04], "local file header signature")
        let versionNeeded = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
        XCTAssertEqual(versionNeeded, 10, "mimetype must use ZIP 1.0 (version needed 10)")
        let method = UInt16(bytes[8]) | (UInt16(bytes[9]) << 8)
        XCTAssertEqual(method, 0, "mimetype must be stored, not deflated")
        let dosTime = UInt16(bytes[10]) | (UInt16(bytes[11]) << 8)
        let dosDate = UInt16(bytes[12]) | (UInt16(bytes[13]) << 8)
        XCTAssertEqual(dosTime, 0)
        XCTAssertEqual(dosDate, 0)
        let nameLen = Int(bytes[26]) | (Int(bytes[27]) << 8)
        let extraLen = Int(bytes[28]) | (Int(bytes[29]) << 8)
        XCTAssertEqual(nameLen, 8)
        XCTAssertEqual(extraLen, 0, "OCF forbids an extra field on mimetype")
        XCTAssertEqual(String(bytes: bytes[30..<38], encoding: .utf8), "mimetype")
        XCTAssertEqual(String(bytes: bytes[38..<58], encoding: .ascii), "application/epub+zip")
    }

    func test_epub_identifier_uses_uuid_when_present() throws {
        var note = sampleNote(html: "<html><body><p>Hi</p></body></html>")
        note.identifier = "1D1D6543-DF39-9275-9A7A-827DB983EFC0"
        let data = note.toEPUB()
        let opf = try XCTUnwrap(readZIPEntry(data, named: "OEBPS/content.opf"))
        let s = String(data: opf, encoding: .utf8) ?? ""
        XCTAssertTrue(s.contains("<dc:identifier id=\"uid\">urn:uuid:1d1d6543-df39-9275-9a7a-827db983efc0</dc:identifier>"))
        XCTAssertFalse(s.contains("urn:uuid:test-note-id"))
    }

    func test_epub_identifier_falls_back_to_ane_uri() throws {
        let note = sampleNote(html: "<html><body><p>Hi</p></body></html>")
        let data = note.toEPUB()
        let opf = try XCTUnwrap(readZIPEntry(data, named: "OEBPS/content.opf"))
        let s = String(data: opf, encoding: .utf8) ?? ""
        XCTAssertTrue(s.contains("<dc:identifier id=\"uid\">urn:ane:note:test-note-id</dc:identifier>"))
        XCTAssertFalse(s.contains("urn:uuid:test-note-id"))
    }

    func test_epub_chapter_keeps_color_spans_and_parses() throws {
        // The markup NoteHTMLGenerator emits for colored and highlighted text
        // (#47): innermost spans with double-quoted style attributes.
        let html = "<html><body><b><span style=\"color: #FF0000\">red</span>"
            + "<span style=\"color: #00796B; background-color: rgba(0, 199, 190, 0.18)\">mint</span></b>"
            + "<br><span style=\"color: rgba(0, 0, 255, 0.50)\">a &amp; b</span></body></html>"
        let note = sampleNote(html: html)
        let chapter = try XCTUnwrap(readZIPEntry(note.toEPUB(), named: "OEBPS/chapter1.xhtml"))
        let s = String(data: chapter, encoding: .utf8) ?? ""
        XCTAssertTrue(s.contains("<span style=\"color: #FF0000\">red</span>"))
        XCTAssertTrue(s.contains("background-color: rgba(0, 199, 190, 0.18)"))
        XCTAssertTrue(XMLParser(data: chapter).parse(), "chapter XHTML with color spans should be well-formed")
    }

    func test_epub_chapter_closes_void_tags_and_numeric_nbsp() throws {
        let html = "<html><body><p>Hi<br>there&nbsp;x<img src=\"a.png\" alt=\"a\"></p></body></html>"
        let note = sampleNote(html: html)
        let data = note.toEPUB()
        let chapter = try XCTUnwrap(readZIPEntry(data, named: "OEBPS/chapter1.xhtml"))
        let s = String(data: chapter, encoding: .utf8) ?? ""
        XCTAssertTrue(s.contains("<br />"))
        XCTAssertTrue(s.contains("<img src=\"a.png\" alt=\"a\" />"))
        XCTAssertTrue(s.contains("&#160;"))
        XCTAssertFalse(s.contains("&nbsp;"))
        XCTAssertTrue(s.contains("xmlns=\"http://www.w3.org/1999/xhtml\""))
    }

    // MARK: - Text color (#47)

    /// HTML the way the app builds it: through NoteHTMLGenerator from
    /// hand-built attribute runs, so these are true round trips.
    private func generatedNote(_ text: String, _ runs: [AttributeRun]) -> NotesNote {
        sampleNote(html: NoteHTMLColorTests.html(text, runs))
    }

    private func documentXML(_ note: NotesNote) throws -> String {
        let data = try XCTUnwrap(readZIPEntry(note.toDOCX(), named: "word/document.xml"))
        XCTAssertTrue(XMLParser(data: data).parse(), "document.xml should be well-formed")
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func contentXML(_ note: NotesNote) throws -> String {
        let data = try XCTUnwrap(readZIPEntry(note.toODT(), named: "content.xml"))
        XCTAssertTrue(XMLParser(data: data).parse(), "content.xml should be well-formed")
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// The `<w:r>...</w:r>` whose text is exactly `text`.
    private func docxRun(containing text: String, in xml: String) -> String? {
        guard let t = xml.range(of: ">\(text)</w:t></w:r>"),
              let start = xml[..<t.lowerBound].range(of: "<w:r>", options: .backwards) else { return nil }
        return String(xml[start.lowerBound..<t.upperBound])
    }

    private static let red = NoteHTMLColorTests.red
    private static let blue = NoteHTMLColorTests.blue
    private static func run(_ length: Int, weight: Int32 = 0, color: (Float, Float, Float, Float)? = nil,
                            hasAlpha: Bool = true, link: String = "") -> AttributeRun {
        NoteHTMLColorTests.run(length, weight: weight, color: color, hasAlpha: hasAlpha, link: link)
    }

    func test_docx_coloredText_carriesRunColor() throws {
        let xml = try documentXML(generatedNote("redplain", [Self.run(3, color: Self.red), Self.run(5)]))
        let red = try XCTUnwrap(docxRun(containing: "red", in: xml))
        XCTAssertTrue(red.contains("<w:rPr><w:color w:val=\"FF0000\"/></w:rPr>"), red)
        let plain = try XCTUnwrap(docxRun(containing: "plain", in: xml))
        XCTAssertFalse(plain.contains("w:color"), plain)
    }

    func test_docx_plainNote_hasNoColor() throws {
        let xml = try documentXML(generatedNote("ab", [Self.run(1, weight: 1), Self.run(1)]))
        XCTAssertFalse(xml.contains("<w:color"))
    }

    func test_docx_defaultColors_stayDefault() throws {
        // Near-black and near-white are the HTML export's "default" colors.
        let xml = try documentXML(generatedNote("abc", [
            Self.run(1, color: (0, 0, 0, 1)), Self.run(1, color: (0.1, 0.1, 0.1, 1)), Self.run(1, color: (1, 1, 1, 1)),
        ]))
        XCTAssertFalse(xml.contains("<w:color"))
    }

    func test_docx_nestedColorBoldAndLinks() throws {
        // Bold spanning two colors, then a colored link and a plain link.
        let xml = try documentXML(generatedNote("abcdef", [
            Self.run(1, weight: 1, color: Self.red),
            Self.run(1, weight: 1, color: Self.blue),
            Self.run(2, color: Self.red, link: "https://example.com/a"),
            Self.run(2, link: "https://example.com/b"),
        ]))
        let a = try XCTUnwrap(docxRun(containing: "a", in: xml))
        XCTAssertTrue(a.contains("<w:b/><w:color w:val=\"FF0000\"/>"), a)
        let b = try XCTUnwrap(docxRun(containing: "b", in: xml))
        XCTAssertTrue(b.contains("<w:b/><w:color w:val=\"0000FF\"/>"), b)
        // The note colored this link, so its color replaces the link blue.
        let cd = try XCTUnwrap(docxRun(containing: "cd", in: xml))
        XCTAssertTrue(cd.contains("<w:color w:val=\"FF0000\"/><w:u w:val=\"single\"/>"), cd)
        XCTAssertFalse(cd.contains("0563C1"))
        let ef = try XCTUnwrap(docxRun(containing: "ef", in: xml))
        XCTAssertTrue(ef.contains("<w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/>"), ef)
        XCTAssertEqual(xml.components(separatedBy: "<w:hyperlink ").count - 1, 2)
    }

    func test_docx_cssColorForms() throws {
        let html = "<html><body><span style=\"color: rgba(0, 0, 255, 0.50)\">half</span>"
            + "<span style=\"color:#0a0\">short</span><span style='color: rgb(200, 100, 0)'>func</span>"
            + "<span style=\"color: red\">named</span><span style=\"color: black\">black</span>"
            + "<span style=\"color: #7A3EB1; background-color: rgba(175, 82, 222, 0.18)\">hl</span>"
            + "<span data-attachment-id=\"A\" data-attachment-type=\"public.png\">att</span>after</body></html>"
        let xml = try documentXML(sampleNote(html: html))
        XCTAssertTrue(try XCTUnwrap(docxRun(containing: "half", in: xml)).contains("w:val=\"8080FF\""))
        XCTAssertTrue(try XCTUnwrap(docxRun(containing: "short", in: xml)).contains("w:val=\"00AA00\""))
        XCTAssertTrue(try XCTUnwrap(docxRun(containing: "func", in: xml)).contains("w:val=\"C86400\""))
        XCTAssertTrue(try XCTUnwrap(docxRun(containing: "named", in: xml)).contains("w:val=\"FF0000\""))
        XCTAssertFalse(try XCTUnwrap(docxRun(containing: "black", in: xml)).contains("w:color"))
        // A highlight keeps its text color; the background is not exported.
        XCTAssertTrue(try XCTUnwrap(docxRun(containing: "hl", in: xml)).contains("w:val=\"7A3EB1\""))
        XCTAssertFalse(try XCTUnwrap(docxRun(containing: "att", in: xml)).contains("w:color"))
        XCTAssertFalse(try XCTUnwrap(docxRun(containing: "after", in: xml)).contains("w:color"))
    }

    func test_odt_coloredText_declaresOneStylePerColor() throws {
        let xml = try contentXML(generatedNote("abcde", [
            Self.run(1, color: Self.red), Self.run(1), Self.run(1, color: Self.blue),
            Self.run(1), Self.run(1, color: Self.red),
        ]))
        XCTAssertTrue(xml.contains("<style:style style:name=\"TextColor1\" style:family=\"text\"><style:text-properties fo:color=\"#ff0000\"/></style:style>"))
        XCTAssertTrue(xml.contains("<style:style style:name=\"TextColor2\" style:family=\"text\"><style:text-properties fo:color=\"#0000ff\"/></style:style>"))
        XCTAssertFalse(xml.contains("TextColor3"))
        XCTAssertTrue(xml.contains("<text:span text:style-name=\"TextColor1\">a</text:span>b<text:span text:style-name=\"TextColor2\">c</text:span>d<text:span text:style-name=\"TextColor1\">e</text:span>"), xml)
        // Declared inside office:automatic-styles, before the body.
        let styles = try XCTUnwrap(xml.range(of: "</office:automatic-styles>"))
        XCTAssertLessThan(try XCTUnwrap(xml.range(of: "style:name=\"TextColor1\"")).lowerBound, styles.lowerBound)
    }

    func test_odt_sameColorWithAndWithoutBold_twoStyles() throws {
        let xml = try contentXML(generatedNote("ab", [Self.run(1, color: Self.red), Self.run(1, weight: 1, color: Self.red)]))
        XCTAssertTrue(xml.contains("<text:span text:style-name=\"TextColor1\">a</text:span><text:span text:style-name=\"TextColor2\">b</text:span>"), xml)
        XCTAssertTrue(xml.contains("fo:color=\"#ff0000\"/>"))
        XCTAssertTrue(xml.contains("fo:color=\"#ff0000\" fo:font-weight=\"bold\"/>"))
    }

    func test_odt_plainNote_hasNoColorStyles() throws {
        let xml = try contentXML(generatedNote("ab", [Self.run(1, weight: 1), Self.run(1, color: (0, 0, 0, 1))]))
        XCTAssertFalse(xml.contains("TextColor"))
        XCTAssertFalse(xml.contains("fo:color"))
    }

    func test_odt_nestedColorBoldAndLinks() throws {
        let xml = try contentXML(generatedNote("abcdef", [
            Self.run(2, weight: 1, color: Self.red),
            Self.run(2, color: Self.blue, link: "https://example.com/a"),
            Self.run(2, link: "https://example.com/b"),
        ]))
        // Color and formatting share one flat style: no nested spans.
        XCTAssertTrue(xml.contains("<text:span text:style-name=\"TextColor1\">ab</text:span>"), xml)
        XCTAssertTrue(xml.contains("<style:style style:name=\"TextColor1\" style:family=\"text\"><style:text-properties fo:color=\"#ff0000\" fo:font-weight=\"bold\"/></style:style>"), xml)
        XCTAssertTrue(xml.contains("<style:style style:name=\"TextColor2\" style:family=\"text\"><style:text-properties fo:color=\"#0000ff\"/></style:style>"), xml)
        XCTAssertFalse(xml.contains("</text:span></text:span>"), xml)
        XCTAssertTrue(xml.contains("xlink:href=\"https://example.com/a\"><text:span text:style-name=\"TextColor2\">cd</text:span></text:a>"), xml)
        // The uncolored link keeps the link style the reader gives it.
        XCTAssertTrue(xml.contains("xlink:href=\"https://example.com/b\">ef</text:a>"), xml)
    }
}
