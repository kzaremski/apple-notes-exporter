//
//  NoteHTMLColorTests.swift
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

import XCTest
@testable import Apple_Notes_Exporter

/// Text color and Sequoia highlight output from NoteHTMLGenerator (#47).
/// Notes are built by hand from protobuf types, so no NoteStore is needed.
final class NoteHTMLColorTests: XCTestCase {

    // MARK: - Builders

    static let red: (Float, Float, Float, Float) = (1, 0, 0, 1)
    static let blue: (Float, Float, Float, Float) = (0, 0, 1, 1)

    static func run(
        _ length: Int,
        weight: Int32 = 0,
        color: (Float, Float, Float, Float)? = nil,
        hasAlpha: Bool = true,
        emphasis: Int32? = nil,
        paragraphStyle: Int32? = nil,
        link: String = "",
        attachment: (id: String, uti: String)? = nil
    ) -> AttributeRun {
        var r = AttributeRun()
        r.length = Int32(length)
        if weight != 0 { r.fontWeight = weight }
        if let color = color {
            var c = Color()
            c.red = color.0
            c.green = color.1
            c.blue = color.2
            if hasAlpha { c.alpha = color.3 }
            r.color = c
        }
        if let emphasis = emphasis { r.emphasisStyle = emphasis }
        if let paragraphStyle = paragraphStyle {
            var p = ParagraphStyle()
            p.styleType = paragraphStyle
            r.paragraphStyle = p
        }
        if !link.isEmpty { r.link = link }
        if let attachment = attachment {
            var info = AttachmentInfo()
            info.attachmentIdentifier = attachment.id
            info.typeUti = attachment.uti
            r.attachmentInfo = info
        }
        return r
    }

    static func html(_ text: String, _ runs: [AttributeRun]) -> String {
        var note = Note()
        note.noteText = text
        note.attributeRun = runs
        return NoteHTMLGenerator(database: nil).generateHTML(from: note)
    }

    static func body(_ text: String, _ runs: [AttributeRun]) -> String {
        let full = html(text, runs)
        return String(full.dropFirst("<html><body>".count).dropLast("</body></html>".count))
    }

    private func count(_ needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    private let redSpan = "<span style=\"color: #FF0000\">"
    private let blueSpan = "<span style=\"color: #0000FF\">"

    // MARK: - Basic spans

    func test_coloredRun_emitsInnermostSpan() {
        let out = Self.body("ab", [Self.run(1, color: Self.red), Self.run(1)])
        XCTAssertEqual(out, "\(redSpan)a</span>b")
    }

    func test_noColor_outputIsUnchanged() {
        // Plain notes must render byte for byte as they did before color
        // support, which keeps every derived format stable.
        let out = Self.html("ab\nc", [Self.run(2, weight: 1), Self.run(2)])
        XCTAssertEqual(out, "<html><body><b>ab</b><br>c</body></html>")
    }

    func test_nearBlackAndNearWhite_renderLikeNoColor() {
        let plain = Self.html("abc", [Self.run(3)])
        XCTAssertEqual(Self.html("abc", [Self.run(3, color: (0, 0, 0, 1))]), plain)
        XCTAssertEqual(Self.html("abc", [Self.run(3, color: (0.1, 0.1, 0.1, 1))]), plain)
        XCTAssertEqual(Self.html("abc", [Self.run(3, color: (1, 1, 1, 1))]), plain)
        XCTAssertEqual(Self.html("abc", [Self.run(3, color: (0.95, 0.95, 0.95, 1))]), plain)
    }

    // MARK: - Structure is preserved across color boundaries

    func test_boldSplitAcrossColors_singleBoldWrapper() {
        let out = Self.body("ab", [Self.run(1, weight: 1, color: Self.red), Self.run(1, weight: 1, color: Self.blue)])
        XCTAssertEqual(out, "<b>\(redSpan)a</span>\(blueSpan)b</span></b>")
        XCTAssertEqual(count("<b>", in: out), 1)
    }

    func test_headingSplitAcrossColors_singleH1() {
        let out = Self.body("ab", [
            Self.run(1, color: Self.red, paragraphStyle: 0),
            Self.run(1, color: Self.blue, paragraphStyle: 0),
        ])
        XCTAssertEqual(count("<h1>", in: out), 1)
        XCTAssertEqual(out, "<h1>\(redSpan)a</span>\(blueSpan)b</span></h1>")
    }

    func test_codeBlockSplitAcrossColors_singlePre() {
        let out = Self.body("ab", [
            Self.run(1, color: Self.red, paragraphStyle: 4),
            Self.run(1, color: Self.blue, paragraphStyle: 4),
        ])
        XCTAssertEqual(count("<pre", in: out), 1)
        XCTAssertEqual(count("</pre>", in: out), 1)
    }

    func test_linkSplitAcrossColors_singleAnchor() {
        let out = Self.body("ab", [
            Self.run(1, color: Self.red, link: "https://example.com"),
            Self.run(1, color: Self.blue, link: "https://example.com"),
        ])
        XCTAssertEqual(out, "<a href='https://example.com'>\(redSpan)a</span>\(blueSpan)b</span></a>")
    }

    // MARK: - Coalescing

    func test_sameColor_coalescesIntoOneSpan() {
        // Two runs that differ only in a field the generator ignores still
        // merge, and their equal colors produce one span.
        var second = Self.run(2, color: Self.red)
        second.superscript = 1
        let out = Self.body("abcd", [Self.run(2, color: Self.red), second])
        XCTAssertEqual(out, "\(redSpan)abcd</span>")
    }

    func test_floatNoise_coalescesIntoOneSpan() {
        let out = Self.body("abcd", [
            Self.run(2, color: (0.5, 0.2, 0.7, 1)),
            Self.run(2, color: (0.50001, 0.2, 0.7, 1)),
        ])
        XCTAssertEqual(count("<span", in: out), 1)
        XCTAssertEqual(out, "<span style=\"color: #8033B2\">abcd</span>")
    }

    // MARK: - Newlines

    func test_coloredSpanAcrossNewline_inList_staysInsideEachItem() {
        let out = Self.body("one\ntwo\n", [Self.run(8, color: Self.red, paragraphStyle: 100)])
        XCTAssertEqual(out, "<ul><li>\(redSpan)one</span></li><li>\(redSpan)two</span></li></ul>")
    }

    func test_coloredSpanAcrossNewline_nonList_brOutsideSpans() {
        let out = Self.body("a\nb", [Self.run(3, color: Self.red)])
        XCTAssertEqual(out, "\(redSpan)a</span><br>\(redSpan)b</span>")
    }

    // MARK: - Escaping and UTF-16

    func test_coloredText_isEscaped() {
        let out = Self.body("<&>", [Self.run(3, color: Self.red)])
        XCTAssertEqual(out, "\(redSpan)&lt;&amp;&gt;</span>")
    }

    func test_emojiInsideColoredRuns_slicesOnUTF16() {
        // The emoji is two UTF-16 code units; run lengths are UTF-16 based.
        let out = Self.body("x\u{1F600}y", [
            Self.run(1, color: Self.red),
            Self.run(2, color: Self.blue),
            Self.run(1),
        ])
        XCTAssertEqual(out, "\(redSpan)x</span>\(blueSpan)\u{1F600}</span>y")
    }

    func test_emojiInsideMergedRun_slicesOnUTF16() {
        // Same as above, but all three runs condense into one run with three
        // color segments, which exercises renderColoredText's slicing.
        let out = Self.body("x\u{1F600}y", [
            Self.run(1, weight: 1, color: Self.red),
            Self.run(2, weight: 1, color: Self.blue),
            Self.run(1, weight: 1),
        ])
        XCTAssertEqual(out, "<b>\(redSpan)x</span>\(blueSpan)\u{1F600}</span>y</b>")
    }

    // MARK: - Attachments

    func test_attachmentRun_isNotWrapped() throws {
        let out = Self.body("a\u{FFFC}b", [
            Self.run(1, color: Self.red),
            Self.run(1, color: Self.red, attachment: (id: "ATT-1", uti: "public.png")),
            Self.run(1, color: Self.red),
        ])
        let marker = "<span data-attachment-id=\"ATT-1\" data-attachment-type=\"public.png\">&#xFFFC;</span>"
        XCTAssertEqual(out, "\(redSpan)a</span>\(marker)\(redSpan)b</span>")

        // The same pattern HTMLAttachmentProcessor uses to find markers.
        let pattern = #"<span\s+data-attachment-id="([^"]+)"\s+data-attachment-type="([^"]+)">.*?</span>"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        let ns = out as NSString
        let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first.map { ns.substring(with: $0.range(at: 1)) }, "ATT-1")
    }

    // MARK: - Color conversion

    private func css(_ r: Float, _ g: Float, _ b: Float, _ a: Float, hasAlpha: Bool = true) -> String? {
        NoteHTMLGenerator.inlineStyle(for: Self.run(1, color: (r, g, b, a), hasAlpha: hasAlpha))
    }

    func test_cssColor_opaqueIsHex() {
        XCTAssertEqual(css(1, 0, 0, 1), "color: #FF0000")
        XCTAssertEqual(css(0.2, 0.4, 0.6, 1), "color: #336699")
    }

    func test_cssColor_translucentIsRGBA() {
        XCTAssertEqual(css(1, 0, 0, 0.5), "color: rgba(255, 0, 0, 0.50)")
    }

    func test_cssColor_transparentIsNil() {
        XCTAssertNil(css(1, 0, 0, 0))
        XCTAssertNil(css(1, 0, 0, 0.005))
    }

    func test_cssColor_missingAlphaMeansOpaque() {
        XCTAssertEqual(css(1, 0, 0, 0, hasAlpha: false), "color: #FF0000")
    }

    func test_cssColor_nonFiniteIsNil() {
        XCTAssertNil(css(.nan, 0, 0, 1))
        XCTAssertNil(css(1, .infinity, 0, 1))
        XCTAssertNil(css(1, 0, 0, .nan))
    }

    func test_cssColor_outOfRangeClamps() {
        XCTAssertEqual(css(1.2, -0.5, 0.2, 1), "color: #FF0033")
    }

    func test_cssColor_nearBlackAndNearWhiteSuppressed() {
        XCTAssertNil(css(0, 0, 0, 1))
        XCTAssertNil(css(0.11, 0.11, 0.12, 1))
        XCTAssertNil(css(1, 1, 1, 1))
        XCTAssertNil(css(0.97, 0.97, 0.97, 1))
        // A dark but clearly colored value is kept.
        XCTAssertEqual(css(0.5, 0, 0, 1), "color: #800000")
    }

    func test_noColorField_isNil() {
        XCTAssertNil(NoteHTMLGenerator.inlineStyle(for: Self.run(1)))
    }

    // MARK: - Emphasis (Sequoia highlights)

    func test_emphasis1Through5_emitColorAndBackground() {
        for style in Int32(1)...5 {
            let value = NoteHTMLGenerator.inlineStyle(for: Self.run(1, emphasis: style))
            XCTAssertNotNil(value, "emphasis \(style)")
            XCTAssertTrue(value?.hasPrefix("color: #") ?? false, "emphasis \(style)")
            XCTAssertTrue(value?.contains("background-color: rgba(") ?? false, "emphasis \(style)")
        }
    }

    func test_unknownEmphasis_isIgnored() {
        XCTAssertNil(NoteHTMLGenerator.inlineStyle(for: Self.run(1, emphasis: 0)))
        XCTAssertNil(NoteHTMLGenerator.inlineStyle(for: Self.run(1, emphasis: 99)))
        // An unknown emphasis does not hide an explicit font color.
        XCTAssertEqual(NoteHTMLGenerator.inlineStyle(for: Self.run(1, color: Self.red, emphasis: 99)), "color: #FF0000")
    }

    func test_emphasis_overridesColor() {
        let value = NoteHTMLGenerator.inlineStyle(for: Self.run(1, color: Self.red, emphasis: 5))
        XCTAssertEqual(value, NoteHTMLGenerator.emphasisPalette[5])
    }

    func test_emphasis_rendersAsSpan() throws {
        let style = try XCTUnwrap(NoteHTMLGenerator.emphasisPalette[1])
        let out = Self.body("hi", [Self.run(2, emphasis: 1)])
        XCTAssertEqual(out, "<span style=\"\(style)\">hi</span>")
    }

    // MARK: - Downstream formats

    private func exportNote(html: String) -> NotesNote {
        NotesNote(
            id: "color-note", title: "Color", plaintext: "", htmlBody: html,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            folderId: "folder", accountId: "account", attachments: []
        )
    }

    func test_markdown_boldSplitAcrossColors_isOneEmphasis() {
        let html = Self.html("ab", [Self.run(1, weight: 1, color: Self.red), Self.run(1, weight: 1, color: Self.blue)])
        let markdown = exportNote(html: html).toMarkdown()
        XCTAssertTrue(markdown.contains("**ab**"), markdown)
        XCTAssertFalse(markdown.contains("**a****b**"), markdown)
        XCTAssertFalse(markdown.contains("span"), markdown)
        XCTAssertFalse(markdown.contains("color:"), markdown)
    }

    func test_markdownAndText_coloredLinkKeepsURL() {
        let html = Self.html("ab", [
            Self.run(1, color: Self.red, link: "https://example.com"),
            Self.run(1, emphasis: 2, link: "https://example.com"),
        ])
        let note = exportNote(html: html)
        XCTAssertTrue(note.toMarkdown().contains("[ab](https://example.com)"))
        XCTAssertTrue(note.toPlainText().contains("ab (https://example.com)"))
        XCTAssertFalse(note.toPlainText().contains("span"))
    }

    func test_enex_keepsColorStyle_andParses() throws {
        let html = Self.html("ab", [Self.run(1, color: Self.red), Self.run(1, emphasis: 4)])
        let enex = exportNote(html: html).toENEX()
        XCTAssertTrue(enex.contains("color: #FF0000"), "font color should survive ENML sanitizing")
        XCTAssertTrue(enex.contains("background-color: rgba(0, 199, 190, 0.18)"), "highlight should survive ENML sanitizing")
        let parser = XMLParser(data: Data(enex.utf8))
        XCTAssertTrue(parser.parse(), "ENEX with colored spans should be well-formed XML")
    }
}
