//
//  MarkdownExportTests.swift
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
import Foundation
@testable import Apple_Notes_Exporter

final class MarkdownExportTests: XCTestCase {

    private func sampleNote(html: String) -> NotesNote {
        NotesNote(
            id: "test-note",
            title: "Test",
            plaintext: "",
            htmlBody: html,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
            folderId: "folder",
            accountId: "account",
            attachments: []
        )
    }

    func testMarkdownDecodesHTMLEntitiesAfterStrippingTags() {
        let note = sampleNote(
            html: "<html><body><p>Tom &amp; Jerry: &lt;example&gt; &quot;quoted&quot; &#169; &#x1F600;</p></body></html>"
        )

        XCTAssertEqual(
            note.toMarkdown(),
            "Tom & Jerry: <example> \"quoted\" © 😀"
        )
    }

    func testPlainTextDropsImagesRatherThanEmittingBase64() {
        // Regression: plain text stripped only a fixed list of tags, so an
        // <img> survived whole and a TXT export of a note with an inline image
        // contained the entire base64 data URI.
        let note = sampleNote(
            html: "<html><body><p>Before</p><img src=\"data:image/jpeg;base64,/9j/4AAQSkZJRg==\" alt=\"x\"><p>After</p></body></html>"
        )
        let text = note.toPlainText()

        XCTAssertFalse(text.contains("base64"))
        XCTAssertFalse(text.contains("<img"))
        XCTAssertTrue(text.contains("Before"))
        XCTAssertTrue(text.contains("After"))
    }

    func testPlainTextStripsStructuralTagsAndDecodesEntities() {
        // The note's own markup nests inside the export wrapper, so a second
        // <html><body> pair reaches the converter and must not be left behind.
        let note = sampleNote(
            html: "<html><body><html><body><p>Rack Hardware &amp; Patch Cables</p></body></html></body></html>"
        )

        XCTAssertEqual(note.toPlainText(), "Rack Hardware & Patch Cables")
    }

    func testPlainTextKeepsLinkURLs() {
        let note = sampleNote(
            html: "<html><body><p>See <a href=\"https://example.com\">this</a></p></body></html>"
        )

        XCTAssertTrue(note.toPlainText().contains("this (https://example.com)"))
    }

    // MARK: - Inline color spans (#47)

    /// The shape NoteHTMLGenerator emits for a colored link split across two
    /// colors: one anchor, innermost spans.
    private let coloredLinkHTML = "<html><body><a href='https://example.com'>"
        + "<span style=\"color: #FF0000\">th</span><span style=\"color: #0000FF\">is</span>"
        + "</a></body></html>"

    func testStripInlineColorSpansKeepsTextAndAttachmentMarkers() {
        let marker = "<span data-attachment-id=\"A\" data-attachment-type=\"public.png\">&#xFFFC;</span>"
        let html = "<b><span style=\"color: #FF0000\">a &amp; b</span></b>\(marker)"
            + "<span style=\"color: #7A3EB1; background-color: rgba(175, 82, 222, 0.18)\">c</span>"
        XCTAssertEqual(stripInlineColorSpans(html), "<b>a &amp; b</b>\(marker)c")
        XCTAssertEqual(stripInlineColorSpans("<p>plain</p>"), "<p>plain</p>")
    }

    func testColoredLinkKeepsURLInTextFormats() {
        let note = sampleNote(html: coloredLinkHTML)
        XCTAssertTrue(note.toMarkdown().contains("[this](https://example.com)"))
        XCTAssertTrue(note.toPlainText().contains("this (https://example.com)"))
        XCTAssertTrue(note.toOrg().contains("[[https://example.com][this]]"))
    }

    func testColorSpansDoNotLeakIntoTextFormats() {
        let note = sampleNote(html: coloredLinkHTML)
        for (name, output) in [
            ("markdown", note.toMarkdown()), ("text", note.toPlainText()), ("org", note.toOrg()),
            ("rtf", note.toRTF()), ("latex", note.toLatex()),
        ] {
            XCTAssertFalse(output.contains("span"), "\(name) leaked a span")
            XCTAssertFalse(output.contains("color:"), "\(name) leaked a color style")
        }
    }

    func testBodyExtractionToleratesAttributesAndCase() {
        XCTAssertEqual(extractHTMLBody("<html><body class=\"x\" dir=\"rtl\"><p>Keep</p></body></html>"),
                       "<p>Keep</p>")
        XCTAssertEqual(extractHTMLBody("<BODY><p>Keep</p></BODY>"), "<p>Keep</p>")
        // No closing tag: take everything after the opening one rather than
        // giving up and handing back the whole document.
        XCTAssertEqual(extractHTMLBody("<body><p>Unclosed"), "<p>Unclosed")
        // No body at all: the input is already a fragment.
        XCTAssertEqual(extractHTMLBody("<p>Fragment</p>"), "<p>Fragment</p>")
    }

    func testConvertersDoNotLeakTheDocumentWrapperWhenBodyHasAttributes() {
        // Regression: seven converters each matched the literal "<body>" and
        // returned the input unchanged on failure, so one attribute added to
        // the export template would push <!DOCTYPE>, <head> and <style>
        // through the escaper as if they were note text.
        let note = sampleNote(
            html: "<!DOCTYPE html><html><head><style>p{color:red}</style></head>"
                + "<body class=\"export\"><p>Keep</p></body></html>"
        )

        for (name, output) in [("markdown", note.toMarkdown()),
                               ("anytype", note.toAnytypeMarkdown()),
                               ("org", note.toOrg()),
                               ("plaintext", note.toPlainText())] {
            XCTAssertTrue(output.contains("Keep"), "\(name) lost the note text")
            XCTAssertFalse(output.contains("DOCTYPE"), "\(name) leaked the document wrapper")
            XCTAssertFalse(output.contains("color:red"), "\(name) leaked the stylesheet")
        }
    }

    func testRTFStillDecodesHTMLEntities() {
        let note = sampleNote(
            html: "<html><body><p>Tom &amp; Jerry &#169; &#x1F600;</p></body></html>"
        )
        let rtf = note.toRTF()

        XCTAssertTrue(rtf.contains("Tom & Jerry"))
        XCTAssertTrue(rtf.contains("\\u169?"))
        XCTAssertTrue(rtf.contains("\\u-10179?\\u-8704?"))
    }

    // MARK: - RTF text color (#47)

    private func generatedRTF(_ text: String, _ runs: [AttributeRun]) -> String {
        sampleNote(html: NoteHTMLColorTests.html(text, runs)).toRTF()
    }

    func testRTFColoredTextUsesColorTable() {
        let rtf = generatedRTF("abcde", [
            NoteHTMLColorTests.run(1, color: NoteHTMLColorTests.red),
            NoteHTMLColorTests.run(1),
            NoteHTMLColorTests.run(1, color: NoteHTMLColorTests.blue),
            NoteHTMLColorTests.run(1),
            NoteHTMLColorTests.run(1, color: NoteHTMLColorTests.red),
        ])
        XCTAssertTrue(rtf.contains("{\\fonttbl{\\f0\\fnil Helvetica;}}\n{\\colortbl;\\red255\\green0\\blue0;\\red0\\green0\\blue255;}\n"), rtf)
        XCTAssertTrue(rtf.contains("\\cf1 a\\cf0 b\\cf2 c\\cf0 d\\cf1 e\\cf0 "), rtf)
        XCTAssertEqual(rtf.components(separatedBy: "\\colortbl").count - 1, 1)
    }

    func testRTFColorNestsInsideBoldAndEscapesText() {
        let rtf = generatedRTF("{a}b", [
            NoteHTMLColorTests.run(3, weight: 1, color: NoteHTMLColorTests.red),
            NoteHTMLColorTests.run(1, weight: 1),
        ])
        XCTAssertTrue(rtf.contains("{\\b \\cf1 \\{a\\}\\cf0 b}"), rtf)
    }

    func testRTFPlainAndDefaultColoredNotesHaveNoColorTable() {
        let plain = sampleNote(html: "<html><body><b>ab</b>c</body></html>").toRTF()
        XCTAssertFalse(plain.contains("colortbl"))
        XCTAssertFalse(plain.contains("\\cf"))
        XCTAssertTrue(plain.hasPrefix("{\\rtf1\\ansi\\ansicpg1252\\deff0\n{\\fonttbl{\\f0\\fnil Helvetica;}}\n\\f0\\fs24 "), plain)
        let black = sampleNote(html: "<html><body><span style=\"color: #000000\">a</span><span style=\"color: white\">b</span></body></html>").toRTF()
        XCTAssertFalse(black.contains("colortbl"))
        XCTAssertTrue(black.contains("\\fs24 ab\n}"), black)
    }

    func testRTFNoteTextCannotForgeAColorMarker() {
        let rtf = sampleNote(html: "<html><body><span style=\"color: #FF0000\">x</span>&lt;rtfcf 1&gt;y&lt;/rtfcf&gt;</body></html>").toRTF()
        XCTAssertEqual(rtf.components(separatedBy: "\\cf1 ").count - 1, 1, rtf)
    }

    func testInlineTextColorParsesTheFormsTheWritersSee() {
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "color: #FF0000"), "FF0000")
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "color: rgba(255, 0, 0, 0.50)"), "FF8080")
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "COLOR:#0f0"), "00FF00")
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "color: rgb(10%, 20%, 90%)"), "1A33E6")
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "color: navy"), "000080")
        XCTAssertEqual(InlineTextColor.hex(fromStyle: "background-color: #FF0000; color: #00796B"), "00796B")
        XCTAssertNil(InlineTextColor.hex(fromStyle: "background-color: #FF0000"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: black"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: #1A1A1A"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: #FAFAFA"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: rgba(255, 0, 0, 0)"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: inherit"))
        XCTAssertNil(InlineTextColor.hex(fromStyle: "color: #12345"))
    }
}
