//
//  NotesNote+Export.swift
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

import CryptoKit
import Foundation
import OSLog

// MARK: - Export Format Converters

extension NotesNote {

    // MARK: - Public Export Methods

    /// Convert note to plain text format
    /// Converts HTML to plain text, preserving structure without markdown syntax
    /// Includes tables (converted to plain text), links (with URLs in parentheses), hashtags
    /// Requires htmlBody to be available
    func toPlainText() -> String {
        return HTMLToPlainTextConverter.convert(htmlBody ?? "")
    }

    /// Convert note to Markdown format
    /// Preserves headings, lists, bold, italic, links, etc.
    /// Requires htmlBody to be available
    func toMarkdown() -> String {
        return HTMLToMarkdownConverter.convert(htmlBody ?? "")
    }

    /// Convert note to Markdown for Anytype's Markdown importer: YAML front
    /// matter it maps to properties, a leading `# Title` it takes the object
    /// name from, and link destinations it can resolve.
    ///
    /// `folderPath` is the export folder path ("Work/Projects"), built from
    /// sanitized folder names like the JSON, XML and CSV metadata. Either
    /// argument may be nil (MCP `get_note` passes neither); its keys are then
    /// left out rather than written empty.
    func toAnytypeMarkdown(folderPath: String? = nil, accountName: String? = nil) -> String {
        return AnytypeMarkdown.convert(self, folderPath: folderPath, accountName: accountName)
    }

    /// Convert note to RTF format
    /// Preserves formatting with RTF control codes
    /// Requires htmlBody to be available
    func toRTF(fontFamily: String = "Helvetica", fontSize: Double = 12) -> String {
        return HTMLToRTFConverter.convert(htmlBody ?? "", fontFamily: fontFamily, fontSize: fontSize)
    }

    /// Convert note to LaTeX format with template
    /// Preserves formatting with LaTeX commands and replaces placeholders
    /// Requires htmlBody to be available
    func toLatex(template: String = LaTeXConfiguration.defaultTemplate) -> String {
        let content = HTMLToLatexConverter.convert(htmlBody ?? "")

        // Date formatters
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .long
        dateFormatter.timeStyle = .short

        // Get user's full name from system
        let userName = NSFullUserName()

        // Replace all placeholders
        var output = template
        output = output.replacingOccurrences(of: "APPLE_NOTES_EXPORTER_NOTE_CONTENT", with: content)
        output = output.replacingOccurrences(of: "APPLE_NOTES_EXPORTER_NOTE_TITLE", with: title.latexEscaped)
        output = output.replacingOccurrences(of: "APPLE_NOTES_EXPORTER_NOTE_CREATION_DATE", with: dateFormatter.string(from: creationDate))
        output = output.replacingOccurrences(of: "APPLE_NOTES_EXPORTER_NOTE_MODIFICATION_DATE", with: dateFormatter.string(from: modificationDate))
        output = output.replacingOccurrences(of: "APPLE_NOTES_EXPORTER_USER_FULL_NAME", with: userName.latexEscaped)

        return output
    }

    /// Convert note to JSON format
    /// Includes title, body text, creation/modification dates, folder ID, account ID, and attachment manifest
    func toJSON(folderName: String? = nil, accountName: String? = nil) -> String {
        return HTMLToJSONConverter.convert(self, folderName: folderName, accountName: accountName)
    }

    /// Convert note to JSONL format (single line of JSON)
    /// Same structure as JSON but compact single-line output
    func toJSONL(folderName: String? = nil, accountName: String? = nil) -> String {
        return HTMLToJSONLConverter.convert(self, folderName: folderName, accountName: accountName)
    }

    /// Convert note to XML format
    /// Structured note data with title, body, dates, folder, account, attachments
    func toXML(folderName: String? = nil, accountName: String? = nil) -> String {
        return HTMLToXMLConverter.convert(self, folderName: folderName, accountName: accountName)
    }

    /// The `<note>` element alone; a concatenated export shares one root.
    func toXMLNoteElement(folderName: String? = nil, accountName: String? = nil) -> String {
        return HTMLToXMLConverter.noteElement(self, folderName: folderName, accountName: accountName)
    }

    /// This note as a single OPML `<outline>`; a concatenated export shares one
    /// `<opml>` document.
    func toOPMLOutline() -> String {
        return HTMLToOPMLConverter.noteOutline(self)
    }

    /// Convert note to CSV row format
    /// Returns a single CSV row: title, folder, account, created, modified, body, attachment count
    /// Call `csvHeader()` separately for the header row
    func toCSV(folderName: String? = nil, accountName: String? = nil) -> String {
        return HTMLToCSVConverter.convertRow(self, folderName: folderName, accountName: accountName)
    }

    /// Get CSV header row
    static func csvHeader() -> String {
        return HTMLToCSVConverter.header()
    }

    /// Convert note to OPML format
    /// Outline with note title as top-level element and headings as children
    func toOPML() -> String {
        return HTMLToOPMLConverter.convert(self)
    }

    /// Convert note to Org-mode format
    /// Emacs Org-mode with headings, markup, timestamps
    func toOrg() -> String {
        return HTMLToOrgConverter.convert(htmlBody ?? "", title: title, creationDate: creationDate, modificationDate: modificationDate)
    }

    /// Convert note to ENEX (Evernote export) format
    /// Compatible with Evernote, Joplin, and other importers
    func toENEX(attachmentResources: [ENEXResource] = []) -> String {
        return ENEXDocument.wrap(HTMLToENEXConverter.noteElement(self, attachmentResources: attachmentResources))
    }

    /// The `<note>` element alone, without the surrounding `<en-export>`
    /// document. Concatenated output needs every note under one root, so the
    /// wrapper is emitted once by the caller rather than once per note.
    func toENEXNoteElement(attachmentResources: [ENEXResource] = []) -> String {
        return HTMLToENEXConverter.noteElement(self, attachmentResources: attachmentResources)
    }

    /// Convert note to DOCX format (returns raw ZIP data)
    /// Microsoft Word Open XML format
    /// The configuration sets the body font and size written to styles.xml;
    /// the default reproduces the long-standing Calibri 11pt output exactly.
    func toDOCX(configuration: DOCXConfiguration = .defaultConfiguration) -> Data {
        return HTMLToDOCXConverter.convert(self, configuration: configuration)
    }

    /// Convert note to ODT format (returns raw ZIP data)
    /// OpenDocument Text format for LibreOffice
    func toODT(configuration: DOCXConfiguration = .defaultConfiguration) -> Data {
        return HTMLToODTConverter.convert(self, configuration: configuration)
    }

    /// Convert note to EPUB format (returns raw ZIP data)
    /// E-book format for readers
    func toEPUB() -> Data {
        return HTMLToEPUBConverter.convert(self)
    }
}

// MARK: - JSON Converter

private struct HTMLToJSONConverter {
    static func convert(_ note: NotesNote, folderName: String?, accountName: String?) -> String {
        let plainText = HTMLToPlainTextConverter.convert(note.htmlBody ?? "")
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let dict: [(String, String)] = [
            ("title", escapeJSON(note.title)),
            ("body", escapeJSON(plainText)),
            ("created", escapeJSON(isoFormatter.string(from: note.creationDate))),
            ("modified", escapeJSON(isoFormatter.string(from: note.modificationDate))),
            ("folder", escapeJSON(folderName ?? note.folderId)),
            ("account", escapeJSON(accountName ?? note.accountId)),
            ("attachment_count", "\(note.attachments.count)")
        ]

        // Build attachments array
        let attachmentEntries = note.attachments.map { attachment -> String in
            let parts = [
                "\"id\": \"\(escapeJSON(attachment.id))\"",
                "\"type\": \"\(escapeJSON(attachment.typeUTI))\"",
                "\"filename\": \(attachment.filename != nil ? "\"\(escapeJSON(attachment.filename!))\"" : "null")"
            ]
            return "{ \(parts.joined(separator: ", ")) }"
        }

        var lines: [String] = []
        lines.append("{")
        for (i, (key, value)) in dict.enumerated() {
            let comma = i < dict.count - 1 || !attachmentEntries.isEmpty ? "," : ""
            if key == "attachment_count" {
                lines.append("  \"\(key)\": \(value)\(comma)")
            } else {
                lines.append("  \"\(key)\": \"\(value)\"\(comma)")
            }
        }
        if !attachmentEntries.isEmpty {
            lines.append("  \"attachments\": [")
            for (i, entry) in attachmentEntries.enumerated() {
                let comma = i < attachmentEntries.count - 1 ? "," : ""
                lines.append("    \(entry)\(comma)")
            }
            lines.append("  ]")
        } else {
            // Replace trailing comma on attachment_count if no attachments array
            if let lastIdx = lines.indices.last {
                lines[lastIdx] = lines[lastIdx].replacingOccurrences(of: ",", with: "", options: .backwards, range: nil)
            }
        }
        lines.append("}")

        return lines.joined(separator: "\n")
    }

    static func escapeJSON(_ string: String) -> String {
        var result = string
        result = result.replacingOccurrences(of: "\\", with: "\\\\")
        result = result.replacingOccurrences(of: "\"", with: "\\\"")
        result = result.replacingOccurrences(of: "\n", with: "\\n")
        result = result.replacingOccurrences(of: "\r", with: "\\r")
        result = result.replacingOccurrences(of: "\t", with: "\\t")
        return result
    }
}

// MARK: - JSONL Converter

private struct HTMLToJSONLConverter {
    static func convert(_ note: NotesNote, folderName: String?, accountName: String?) -> String {
        let plainText = HTMLToPlainTextConverter.convert(note.htmlBody ?? "")
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let esc = HTMLToJSONConverter.escapeJSON

        let attachmentEntries = note.attachments.map { attachment -> String in
            let parts = [
                "\"id\":\"\(esc(attachment.id))\"",
                "\"type\":\"\(esc(attachment.typeUTI))\"",
                "\"filename\":\(attachment.filename != nil ? "\"\(esc(attachment.filename!))\"" : "null")"
            ]
            return "{\(parts.joined(separator: ","))}"
        }

        let parts: [String] = [
            "\"title\":\"\(esc(note.title))\"",
            "\"body\":\"\(esc(plainText))\"",
            "\"created\":\"\(esc(isoFormatter.string(from: note.creationDate)))\"",
            "\"modified\":\"\(esc(isoFormatter.string(from: note.modificationDate)))\"",
            "\"folder\":\"\(esc(folderName ?? note.folderId))\"",
            "\"account\":\"\(esc(accountName ?? note.accountId))\"",
            "\"attachment_count\":\(note.attachments.count)",
            "\"attachments\":[\(attachmentEntries.joined(separator: ","))]"
        ]

        return "{\(parts.joined(separator: ","))}"
    }
}

// MARK: - XML Converter

private struct HTMLToXMLConverter {
    /// A whole document for one note.
    static func convert(_ note: NotesNote, folderName: String?, accountName: String?) -> String {
        XMLNotesDocument.wrapSingle(noteElement(note, folderName: folderName, accountName: accountName))
    }

    /// The `<note>` element alone, so a concatenated export can put every note
    /// under one root instead of writing several documents into one file.
    static func noteElement(_ note: NotesNote, folderName: String?, accountName: String?) -> String {
        let plainText = HTMLToPlainTextConverter.convert(note.htmlBody ?? "")
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var lines: [String] = []
        lines.append("<note>")
        lines.append("  <title>\(escapeXML(note.title))</title>")
        lines.append("  <body>\(escapeXML(plainText))</body>")
        lines.append("  <created>\(isoFormatter.string(from: note.creationDate))</created>")
        lines.append("  <modified>\(isoFormatter.string(from: note.modificationDate))</modified>")
        lines.append("  <folder>\(escapeXML(folderName ?? note.folderId))</folder>")
        lines.append("  <account>\(escapeXML(accountName ?? note.accountId))</account>")
        lines.append("  <attachments count=\"\(note.attachments.count)\">")
        for attachment in note.attachments {
            lines.append("    <attachment>")
            lines.append("      <id>\(escapeXML(attachment.id))</id>")
            lines.append("      <type>\(escapeXML(attachment.typeUTI))</type>")
            if let filename = attachment.filename {
                lines.append("      <filename>\(escapeXML(filename))</filename>")
            }
            lines.append("    </attachment>")
        }
        lines.append("  </attachments>")
        lines.append("</note>")

        return lines.joined(separator: "\n")
    }

    static func escapeXML(_ string: String) -> String {
        var result = string
        result = result.replacingOccurrences(of: "&", with: "&amp;")
        result = result.replacingOccurrences(of: "<", with: "&lt;")
        result = result.replacingOccurrences(of: ">", with: "&gt;")
        result = result.replacingOccurrences(of: "\"", with: "&quot;")
        result = result.replacingOccurrences(of: "'", with: "&apos;")
        return result
    }
}

// MARK: - CSV Converter

private struct HTMLToCSVConverter {
    static func header() -> String {
        return "\"Title\",\"Folder\",\"Account\",\"Created\",\"Modified\",\"Body\",\"Attachment Count\""
    }

    static func convertRow(_ note: NotesNote, folderName: String?, accountName: String?) -> String {
        let plainText = HTMLToPlainTextConverter.convert(note.htmlBody ?? "")
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let fields = [
            escapeCSV(note.title),
            escapeCSV(folderName ?? note.folderId),
            escapeCSV(accountName ?? note.accountId),
            escapeCSV(dateFormatter.string(from: note.creationDate)),
            escapeCSV(dateFormatter.string(from: note.modificationDate)),
            escapeCSV(plainText),
            "\(note.attachments.count)"
        ]

        return fields.joined(separator: ",")
    }

    static func escapeCSV(_ string: String) -> String {
        // CSV fields with commas, quotes, or newlines must be quoted
        let escaped = string.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}

// MARK: - OPML Converter

private struct HTMLToOPMLConverter {
    /// A whole document for one note.
    static func convert(_ note: NotesNote) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"

        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<opml version=\"2.0\">")
        lines.append("  <head>")
        lines.append("    <title>\(HTMLToXMLConverter.escapeXML(note.title))</title>")
        lines.append("    <dateCreated>\(dateFormatter.string(from: note.creationDate))</dateCreated>")
        lines.append("    <dateModified>\(dateFormatter.string(from: note.modificationDate))</dateModified>")
        lines.append("  </head>")
        lines.append("  <body>")
        lines.append(noteOutline(note))
        lines.append("  </body>")
        lines.append("</opml>")

        return lines.joined(separator: "\n")
    }

    /// One note as a single `<outline>` holding its lines, so a concatenated
    /// export is one OPML document with one outline per note rather than a
    /// stack of complete documents.
    static func noteOutline(_ note: NotesNote) -> String {
        var lines: [String] = []
        lines.append("    <outline text=\"\(HTMLToXMLConverter.escapeXML(note.title))\">")
        for line in parseHTMLToOutline(note.htmlBody ?? "") {
            lines.append("      \(line)")
        }
        lines.append("    </outline>")
        return lines.joined(separator: "\n")
    }

    private static func parseHTMLToOutline(_ html: String) -> [String] {
        let bodyContent = extractHTMLBody(html)

        var outlines: [String] = []

        // Simple line-based parsing
        let lines = bodyContent
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
            .components(separatedBy: "\n")

        for line in lines {
            // Decode before escaping below, or the escapes get escaped: the
            // note's "&" arrived here as "&amp;" and went out as "&amp;amp;".
            var stripped = line.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            stripped = decodeHTMLEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)

            if stripped.isEmpty { continue }

            // Check if it was a heading
            if line.contains("<h1>") || line.contains("<h2>") || line.contains("<h3>") {
                outlines.append("<outline text=\"\(HTMLToXMLConverter.escapeXML(stripped))\" />")
            } else if line.contains("<li>") {
                outlines.append("<outline text=\"\(HTMLToXMLConverter.escapeXML(stripped))\" />")
            } else {
                outlines.append("<outline text=\"\(HTMLToXMLConverter.escapeXML(stripped))\" />")
            }
        }

        if outlines.isEmpty {
            // Fallback: single outline with all plain text
            let stripped = bodyContent.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let plainText = decodeHTMLEntities(stripped)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            outlines.append("<outline text=\"\(HTMLToXMLConverter.escapeXML(plainText))\" />")
        }

        return outlines
    }

}

// MARK: - Org-mode Converter

private struct HTMLToOrgConverter {
    static func convert(_ html: String, title: String, creationDate: Date, modificationDate: Date) -> String {
        let bodyContent = stripInlineColorSpans(extractHTMLBody(html))

        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd EEE HH:mm"

        var result = ""

        // Org-mode header
        result += "#+TITLE: \(title)\n"
        result += "#+DATE: [\(isoFormatter.string(from: creationDate))]\n"
        result += "#+MODIFIED: [\(isoFormatter.string(from: modificationDate))]\n\n"

        var body = bodyContent

        // Convert headings: <h1> -> *, <h2> -> **, <h3> -> ***
        body = body.replacingOccurrences(of: "<h1>", with: "\n* ")
        body = body.replacingOccurrences(of: "</h1>", with: "\n")
        body = body.replacingOccurrences(of: "<h2>", with: "\n** ")
        body = body.replacingOccurrences(of: "</h2>", with: "\n")
        body = body.replacingOccurrences(of: "<h3>", with: "\n*** ")
        body = body.replacingOccurrences(of: "</h3>", with: "\n")

        // Convert bold
        body = body.replacingOccurrences(of: "<b>", with: "*")
        body = body.replacingOccurrences(of: "</b>", with: "*")
        body = body.replacingOccurrences(of: "<strong>", with: "*")
        body = body.replacingOccurrences(of: "</strong>", with: "*")

        // Convert italic
        body = body.replacingOccurrences(of: "<i>", with: "/")
        body = body.replacingOccurrences(of: "</i>", with: "/")
        body = body.replacingOccurrences(of: "<em>", with: "/")
        body = body.replacingOccurrences(of: "</em>", with: "/")

        // Convert underline
        body = body.replacingOccurrences(of: "<u>", with: "_")
        body = body.replacingOccurrences(of: "</u>", with: "_")

        // Convert strikethrough
        body = body.replacingOccurrences(of: "<s>", with: "+")
        body = body.replacingOccurrences(of: "</s>", with: "+")

        // Convert inline code
        body = body.replacingOccurrences(of: "<code>", with: "~")
        body = body.replacingOccurrences(of: "</code>", with: "~")

        // Convert code blocks
        body = body.replacingOccurrences(of: "<pre[^>]*>", with: "\n#+BEGIN_SRC\n", options: .regularExpression)
        body = body.replacingOccurrences(of: "</pre>", with: "\n#+END_SRC\n")

        // Convert links
        body = body.replacingOccurrences(of: "<a href=[\"']([^\"']*)[\"'][^>]*>([^<]*)</a>",
                                         with: "[[$1][$2]]",
                                         options: .regularExpression)

        // Convert lists
        body = body.replacingOccurrences(of: "<ul>", with: "")
        body = body.replacingOccurrences(of: "</ul>", with: "\n")
        body = body.replacingOccurrences(of: "<ul style='list-style-type: square;'>", with: "")
        body = body.replacingOccurrences(of: "<ul style='list-style-type: none;'>", with: "")
        body = body.replacingOccurrences(of: "<ol>", with: "")
        body = body.replacingOccurrences(of: "</ol>", with: "\n")
        body = body.replacingOccurrences(of: "<li>", with: "- ")
        body = body.replacingOccurrences(of: "</li>", with: "\n")

        // Line breaks
        body = body.replacingOccurrences(of: "<br>", with: "\n")
        body = body.replacingOccurrences(of: "<br/>", with: "\n")
        body = body.replacingOccurrences(of: "<br />", with: "\n")

        // Strip remaining tags
        body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        // Clean up multiple newlines
        body = body.replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)

        result += body.trimmingCharacters(in: .whitespacesAndNewlines)

        return result
    }

}

// MARK: - LaTeX String Extension

private extension String {
    var latexEscaped: String {
        self
            .replacingOccurrences(of: "\\", with: "\\textbackslash{}")
            .replacingOccurrences(of: "&", with: "\\&")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "#", with: "\\#")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
            .replacingOccurrences(of: "~", with: "\\textasciitilde{}")
            .replacingOccurrences(of: "^", with: "\\textasciicircum{}")
    }
}

// MARK: - Plain Text Converter

private struct HTMLToPlainTextConverter {
    static func convert(_ html: String) -> String {
        var listDepth = 0

        // Extract content between <body> tags
        let bodyContent = stripInlineColorSpans(extractHTMLBody(html))

        // Simple HTML parsing - process tag by tag
        var currentText = bodyContent

        // Handle tables first - convert to plain text format
        currentText = processTables(currentText)

        // Handle headings - just extract text, add newline after (no # symbols)
        currentText = processHeadings(currentText)

        // Handle lists - use simple bullets (no - or * prefixes)
        currentText = processLists(currentText, listDepth: &listDepth)

        // Handle line breaks
        currentText = currentText.replacingOccurrences(of: "<br>", with: "\n")
        currentText = currentText.replacingOccurrences(of: "<br/>", with: "\n")
        currentText = currentText.replacingOccurrences(of: "<br />", with: "\n")

        // Handle pre/code blocks - just preserve content without backticks
        currentText = currentText.replacingOccurrences(of: "<pre[^>]*>", with: "", options: .regularExpression)
        currentText = currentText.replacingOccurrences(of: "</pre>", with: "\n")
        currentText = currentText.replacingOccurrences(of: "<code>", with: "")
        currentText = currentText.replacingOccurrences(of: "</code>", with: "")

        // Drop elements that carry no text of their own. An <img> left in place
        // survives the strip below as its entire src attribute, which for an
        // inline image is a multi-megabyte base64 data URI.
        currentText = removeNonTextElements(currentText)

        // Strip remaining HTML tags but keep content
        currentText = stripHTMLTags(currentText)

        // Entities only escaped the markup that has now been removed.
        currentText = decodeHTMLEntities(currentText)

        // Clean up multiple consecutive newlines
        currentText = currentText.replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)

        return currentText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Remove elements whose contents are not note text.
    private static func removeNonTextElements(_ html: String) -> String {
        var result = html
        for tag in ["script", "style", "head", "title"] {
            result = result.replacingOccurrences(
                of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>",
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        // <img> has no closing tag, so it has to be dropped as a whole element
        // to take its src with it.
        result = result.replacingOccurrences(
            of: "<img[^>]*>", with: "", options: [.regularExpression, .caseInsensitive]
        )
        return result
    }

    private static func processTables(_ html: String) -> String {
        var result = html

        // Convert table rows to newlines, cells to tab-separated values
        result = result.replacingOccurrences(of: "<table[^>]*>", with: "\n", options: .regularExpression)
        result = result.replacingOccurrences(of: "</table>", with: "\n")
        result = result.replacingOccurrences(of: "<thead>", with: "")
        result = result.replacingOccurrences(of: "</thead>", with: "")
        result = result.replacingOccurrences(of: "<tbody>", with: "")
        result = result.replacingOccurrences(of: "</tbody>", with: "")
        result = result.replacingOccurrences(of: "<tr>", with: "")
        result = result.replacingOccurrences(of: "</tr>", with: "\n")
        result = result.replacingOccurrences(of: "<th[^>]*>", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "</th>", with: "\t")
        result = result.replacingOccurrences(of: "<td[^>]*>", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "</td>", with: "\t")

        return result
    }

    private static func processHeadings(_ html: String) -> String {
        var result = html

        // Replace heading tags with just their content and newlines (no # symbols)
        for i in 1...6 {
            let openTag = "<h\(i)>"
            let closeTag = "</h\(i)>"
            result = result.replacingOccurrences(of: openTag, with: "")
            result = result.replacingOccurrences(of: closeTag, with: "\n")
        }

        return result
    }

    private static func processLists(_ html: String, listDepth: inout Int) -> String {
        var result = html

        // Process unordered lists
        result = result.replacingOccurrences(of: "<ul>", with: "")
        result = result.replacingOccurrences(of: "</ul>", with: "\n")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: square;'>", with: "")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: none;'>", with: "")

        // Process ordered lists
        result = result.replacingOccurrences(of: "<ol>", with: "")
        result = result.replacingOccurrences(of: "</ol>", with: "\n")

        // Process list items - use bullet • for plain text (no *, -, or numbers)
        result = result.replacingOccurrences(of: "<li>", with: "• ")
        result = result.replacingOccurrences(of: "</li>", with: "\n")

        return result
    }

    private static func stripHTMLTags(_ html: String) -> String {
        // Anchors first, so the URL survives the generic strip that follows.
        var result = html.replacingOccurrences(of: "<a href=[\"']([^\"']*)[\"'][^>]*>([^<]*)</a>",
                                               with: "$2 ($1)",
                                               options: .regularExpression)

        // Then remove every tag that is left. Naming the tags to strip one by
        // one let every unnamed tag (html, body, p, img) through into what is
        // supposed to be plain text.
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        return result
    }
}

// MARK: - Markdown Converter

private struct HTMLToMarkdownConverter {
    static func convert(_ html: String) -> String {
        let bodyContent = stripInlineColorSpans(extractHTMLBody(html))

        var result = bodyContent

        // Convert code blocks FIRST (before other transformations strip inner tags)
        // Handles <pre> with optional style attributes (e.g. from Apple Notes monospaced blocks)
        result = processCodeBlocks(result)

        // Convert inline code
        result = result.replacingOccurrences(of: "<code>([^<]*)</code>",
                                            with: "`$1`",
                                            options: .regularExpression)

        // Convert headings
        result = result.replacingOccurrences(of: "<h1>", with: "# ")
        result = result.replacingOccurrences(of: "</h1>", with: "\n")
        result = result.replacingOccurrences(of: "<h2>", with: "## ")
        result = result.replacingOccurrences(of: "</h2>", with: "\n")
        result = result.replacingOccurrences(of: "<h3>", with: "### ")
        result = result.replacingOccurrences(of: "</h3>", with: "\n")

        // Convert bold
        result = result.replacingOccurrences(of: "<b>", with: "**")
        result = result.replacingOccurrences(of: "</b>", with: "**")
        result = result.replacingOccurrences(of: "<strong>", with: "**")
        result = result.replacingOccurrences(of: "</strong>", with: "**")

        // Convert italic
        result = result.replacingOccurrences(of: "<i>", with: "*")
        result = result.replacingOccurrences(of: "</i>", with: "*")
        result = result.replacingOccurrences(of: "<em>", with: "*")
        result = result.replacingOccurrences(of: "</em>", with: "*")

        // Convert underline (approximate with italic)
        result = result.replacingOccurrences(of: "<u>", with: "_")
        result = result.replacingOccurrences(of: "</u>", with: "_")

        // Convert strikethrough
        result = result.replacingOccurrences(of: "<s>", with: "~~")
        result = result.replacingOccurrences(of: "</s>", with: "~~")

        // Convert links
        result = result.replacingOccurrences(of: "<a href=[\"']([^\"']*)[\"'][^>]*>([^<]*)</a>",
                                            with: "[$2]($1)",
                                            options: .regularExpression)

        // Convert lists
        result = result.replacingOccurrences(of: "<ul>", with: "")
        result = result.replacingOccurrences(of: "</ul>", with: "\n")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: square;'>", with: "")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: none;'>", with: "")
        result = result.replacingOccurrences(of: "<ol>", with: "")
        result = result.replacingOccurrences(of: "</ol>", with: "\n")

        // List items
        result = result.replacingOccurrences(of: "<li>", with: "- ")
        result = result.replacingOccurrences(of: "</li>", with: "\n")

        // Line breaks
        result = result.replacingOccurrences(of: "<br>", with: "\n")
        result = result.replacingOccurrences(of: "<br/>", with: "\n")
        result = result.replacingOccurrences(of: "<br />", with: "\n")

        // Convert images
        result = convertImages(result)

        // Clean up remaining tags
        result = stripRemainingTags(result)

        // Decode HTML entities after stripping actual tags so encoded angle brackets remain visible
        result = result.htmlDecoded

        // Clean up multiple newlines
        result = result.replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertImages(_ html: String) -> String {

        let pattern = #"<img\b[^>]*\bsrc=["']([^"']+)["'][^>]*>"#

        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else {
            return html
        }

        let nsString = html as NSString
        let matches = regex.matches(
            in: html,
            options: [],
            range: NSRange(location: 0, length: nsString.length)
        )

        var result = html

        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                let fullRange = Range(match.range(at: 0), in: result),
                let srcRange = Range(match.range(at: 1), in: result) else {
                continue
            }

            let src = String(result[srcRange])
            
            let markdownSrc = src
                .replacingOccurrences(of: " ", with: "%20")
                .replacingOccurrences(of: "(", with: "%28")
                .replacingOccurrences(of: ")", with: "%29")

            result.replaceSubrange(fullRange, with: "![image](\(markdownSrc))")
        }

        return result
    }

    /// Convert <pre> blocks (with optional style attributes) to Markdown fenced code blocks.
    /// Apple Notes generates: <pre style='white-space: pre-wrap; font-family: monospace; ...'>content</pre>
    private static func processCodeBlocks(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<pre[^>]*>(.*?)</pre>",
            options: [.dotMatchesLineSeparators]
        ) else {
            return html
        }

        let nsString = html as NSString
        let matches = regex.matches(in: html, options: [], range: NSRange(location: 0, length: nsString.length))

        // Process matches in reverse order to preserve string indices
        var result = html
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let contentRange = Range(match.range(at: 1), in: result) else {
                continue
            }

            // Extract the code content, strip any inner HTML tags (like <br>, <b>, etc.)
            var codeContent = String(result[contentRange])
            // Convert <br> variants to newlines within code blocks
            codeContent = codeContent.replacingOccurrences(of: "<br>", with: "\n")
            codeContent = codeContent.replacingOccurrences(of: "<br/>", with: "\n")
            codeContent = codeContent.replacingOccurrences(of: "<br />", with: "\n")
            // Strip any remaining HTML tags inside the code block
            codeContent = codeContent.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

            // Build the fenced code block
            let fencedBlock = "\n```\n\(codeContent)\n```\n"

            result.replaceSubrange(fullRange, with: fencedBlock)
        }

        return result
    }


    private static func stripRemainingTags(_ html: String) -> String {
        var result = html
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return result
    }
}

// MARK: - Anytype Markdown Converter

/// Markdown shaped for Anytype's Markdown importer (anytype-heart).
///
/// The importer is heuristic, so the output is kept to what it maps reliably:
/// - Only `created`, `modified` and `tags` map to built-in properties.
///   `folder` and `account` become custom text properties.
/// - The object name comes from a leading `# ` heading, not from a `title:`
///   key, so no `title`, `type` or `id` key is ever written.
/// - A leading emoji in that heading becomes the object's icon and is removed
///   from its name.
/// - A string or list item with a document-like extension can be turned into
///   an object relation, so such tag segments are left out.
/// - Base64 images are dropped on import, which is why Anytype output links
///   image files the way Markdown does.
///
/// Tag and folder values are export folder names, which `sanitizeExportFilename`
/// has already rewritten (`\ / : * ? " < > |` become `_`), the same as the
/// JSON, XML and CSV metadata. Notes in Recently Deleted carry that folder.
enum AnytypeMarkdown {

    static func convert(_ note: NotesNote, folderPath: String?, accountName: String?) -> String {
        let html = encodeLinkDestinations(inHTML: note.htmlBody ?? "")
        let body = ensureTitleHeading(HTMLToMarkdownConverter.convert(html), title: note.title)
        let header = frontMatter(
            created: note.creationDate,
            modified: note.modificationDate,
            folderPath: folderPath,
            accountName: accountName
        )
        return body.isEmpty ? header : header + "\n" + body + "\n"
    }

    // MARK: Front matter

    /// The YAML block, fences included. Keys always appear in the same order,
    /// and a key with no value is left out rather than written empty.
    static func frontMatter(created: Date, modified: Date, folderPath: String?, accountName: String?) -> String {
        var lines = ["---"]
        // Unquoted, so YAML reads a timestamp and Anytype a date property.
        lines.append("created: \(isoTimestamp(created))")
        lines.append("modified: \(isoTimestamp(modified))")

        let tags = folderTags(folderPath)
        if !tags.isEmpty {
            lines.append("tags: [" + tags.map(yamlQuoted).joined(separator: ", ") + "]")
        }
        let segments = folderSegments(folderPath)
        if !segments.isEmpty {
            // Not "/": a value with a path separator and a file extension is
            // read as a link to a file.
            lines.append("folder: " + yamlQuoted(segments.joined(separator: " \u{203A} ")))
        }
        if let account = accountName?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty {
            lines.append("account: " + yamlQuoted(account))
        }
        lines.append("---")
        return lines.joined(separator: "\n") + "\n"
    }

    /// ISO 8601 in UTC with no fractional seconds, e.g. 2023-11-14T22:13:20Z.
    static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// The non-empty components of a folder path, in order.
    static func folderSegments(_ folderPath: String?) -> [String] {
        guard let folderPath else { return [] }
        return folderPath
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// One tag per folder level, without duplicates. A segment that looks
    /// like a file name is left out, since the importer would try to resolve
    /// it as a link to a file; the `folder` property still carries it.
    static func folderTags(_ folderPath: String?) -> [String] {
        var seen = Set<String>()
        return folderSegments(folderPath).filter { segment in
            !looksLikeFileName(segment) && seen.insert(segment).inserted
        }
    }

    /// Extensions treated as "this is a file". An approximation of the
    /// importer's own list, erring toward documents and media.
    private static let fileLikeExtensions: Set<String> = [
        "md", "markdown", "txt", "pdf", "json", "csv", "tsv", "html", "htm", "xml",
        "doc", "docx", "odt", "rtf", "xls", "xlsx", "ppt", "pptx", "epub",
        "png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "tiff",
        "mp3", "m4a", "wav", "mp4", "mov", "zip"
    ]

    static func looksLikeFileName(_ value: String) -> Bool {
        let ext = (value as NSString).pathExtension.lowercased()
        return !ext.isEmpty && fileLikeExtensions.contains(ext)
    }

    /// A YAML double-quoted scalar. Escapes the backslash, the double quote
    /// and every control or line-breaking character, so no value can end the
    /// scalar or the front matter early.
    static func yamlQuoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{0}"..."\u{1F}", "\u{7F}", "\u{85}", "\u{2028}", "\u{2029}":
                out += String(format: "\\u%04X", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    // MARK: Body

    /// Make sure the body opens with `# Title`, which Anytype takes the object
    /// name from. An existing leading H1 is kept; a first line that is exactly
    /// the title is promoted to one; otherwise one is added. A blank title
    /// adds nothing, rather than a bare "# ".
    static func ensureTitleHeading(_ markdown: String, title: String) -> String {
        let heading = title
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !heading.isEmpty else { return markdown }

        var lines = markdown.components(separatedBy: "\n")
        let first = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
        if first.hasPrefix("# ") {
            return markdown
        }
        if first == heading {
            lines[0] = "# " + heading
            return lines.joined(separator: "\n")
        }
        return markdown.isEmpty ? "# " + heading : "# " + heading + "\n\n" + markdown
    }

    /// Percent-encode the characters that end a Markdown link destination
    /// early (space and parentheses) in relative `href` values, before the
    /// HTML is converted. Attachment links are written unencoded, so
    /// "Note (Attachments)/a b.pdf" would otherwise import as a broken link.
    /// Values with a scheme (https:, mailto:, applenotes:) are left alone, as
    /// is anything already encoded. Same rule the Markdown converter applies
    /// to image sources, plus the apostrophe: the converter's link pattern
    /// ends a destination at the first quote of either kind, so a note titled
    /// "Bob's list" would otherwise lose the rest of its attachment link.
    static func encodeLinkDestinations(inHTML html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\bhref=(["'])(.*?)\1"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return html
        }

        var result = html
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        for match in matches.reversed() {
            guard let valueRange = Range(match.range(at: 2), in: result) else { continue }
            let value = String(result[valueRange])
            guard !hasURLScheme(value) else { continue }
            let encoded = value
                .replacingOccurrences(of: " ", with: "%20")
                .replacingOccurrences(of: "(", with: "%28")
                .replacingOccurrences(of: ")", with: "%29")
                .replacingOccurrences(of: "'", with: "%27")
            if encoded != value {
                result.replaceSubrange(valueRange, with: encoded)
            }
        }
        return result
    }

    private static func hasURLScheme(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil
    }
}

// MARK: - RTF Converter

private struct HTMLToRTFConverter {
    static func convert(_ html: String, fontFamily: String = "Helvetica", fontSize: Double = 12) -> String {
        // Colored spans become <rtfcf N> markers, and the color table lists
        // each distinct color once. A note without color gets no \colortbl,
        // so plain notes render exactly as before.
        let (bodyContent, colors) = markColorSpans(extractHTMLBody(html))
        let colorTable = colors.isEmpty ? "" : "{\\colortbl;" + colors.map { hex -> String in
            let c = InlineTextColor.channels(ofHex: hex)
            return "\\red\(c.r)\\green\(c.g)\\blue\(c.b);"
        }.joined() + "}\n"

        // Build RTF header with font, color table and Unicode support
        let rtfHeader = """
        {\\rtf1\\ansi\\ansicpg1252\\deff0
        {\\fonttbl{\\f0\\fnil \(fontFamily);}}
        \(colorTable)
        """
        let rtfFooter = "\n}"

        // IMPORTANT: We must escape text content BEFORE converting HTML tags to RTF codes.
        // Otherwise escapeRTF would destroy the RTF control characters we insert.
        // Strategy: first extract and protect HTML tags, escape the text between them,
        // then convert HTML tags to RTF codes.

        // Step 1: Escape text content between HTML tags (preserving the tags themselves)
        var escaped = escapeTextBetweenTags(bodyContent)

        // Color markers become \cfN ... \cf0 now, before entity decoding,
        // so note text that decodes to "<rtfcf ...>" cannot pose as one.
        if !colors.isEmpty {
            escaped = escaped.replacingOccurrences(of: "<rtfcf ([0-9]+)>", with: "\\\\cf$1 ", options: .regularExpression)
            escaped = escaped.replacingOccurrences(of: "</rtfcf>", with: "\\cf0 ")
        }

        // Step 2: Decode HTML entities (after escaping RTF special chars but before RTF conversion)
        escaped = escaped.htmlDecoded

        // RTF uses half-points for font size (fs = fontSize * 2)
        let baseFontSize = Int(fontSize * 2)
        let h1FontSize = Int(fontSize * 2.67)  // ~32pt for 12pt base
        let h2FontSize = Int(fontSize * 2.33)  // ~28pt for 12pt base
        let h3FontSize = Int(fontSize * 2.0)   // ~24pt for 12pt base

        var result = escaped

        // Step 3: Convert HTML tags to RTF control codes (text is already escaped)

        // Convert headings (larger font size)
        result = result.replacingOccurrences(of: "<h1>", with: "{\\b\\fs\(h1FontSize) ")
        result = result.replacingOccurrences(of: "</h1>", with: "}\\par\n")
        result = result.replacingOccurrences(of: "<h2>", with: "{\\b\\fs\(h2FontSize) ")
        result = result.replacingOccurrences(of: "</h2>", with: "}\\par\n")
        result = result.replacingOccurrences(of: "<h3>", with: "{\\b\\fs\(h3FontSize) ")
        result = result.replacingOccurrences(of: "</h3>", with: "}\\par\n")

        // Convert formatting
        result = result.replacingOccurrences(of: "<b>", with: "{\\b ")
        result = result.replacingOccurrences(of: "</b>", with: "}")
        result = result.replacingOccurrences(of: "<strong>", with: "{\\b ")
        result = result.replacingOccurrences(of: "</strong>", with: "}")
        result = result.replacingOccurrences(of: "<i>", with: "{\\i ")
        result = result.replacingOccurrences(of: "</i>", with: "}")
        result = result.replacingOccurrences(of: "<em>", with: "{\\i ")
        result = result.replacingOccurrences(of: "</em>", with: "}")
        result = result.replacingOccurrences(of: "<u>", with: "{\\ul ")
        result = result.replacingOccurrences(of: "</u>", with: "}")
        result = result.replacingOccurrences(of: "<s>", with: "{\\strike ")
        result = result.replacingOccurrences(of: "</s>", with: "}")

        // Convert lists
        result = result.replacingOccurrences(of: "<ul>", with: "")
        result = result.replacingOccurrences(of: "</ul>", with: "\\par\n")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: square;'>", with: "")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: none;'>", with: "")
        result = result.replacingOccurrences(of: "<ol>", with: "")
        result = result.replacingOccurrences(of: "</ol>", with: "\\par\n")
        result = result.replacingOccurrences(of: "<li>", with: "{\\pard\\li720 \\'95 ")
        result = result.replacingOccurrences(of: "</li>", with: "\\par}\n")

        // Line breaks
        result = result.replacingOccurrences(of: "<br>", with: "\\par\n")
        result = result.replacingOccurrences(of: "<br/>", with: "\\par\n")
        result = result.replacingOccurrences(of: "<br />", with: "\\par\n")

        // Strip remaining HTML tags
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        // Step 4: Convert non-ASCII Unicode characters to RTF unicode escapes
        result = encodeUnicode(result)

        // Apply default font and font size (RTF uses half-points)
        return rtfHeader + "\\f0\\fs\(baseFontSize) " + result + rtfFooter
    }


    /// Replace NoteHTMLGenerator's inline color spans with `<rtfcf N>text</rtfcf>`
    /// markers, N being the 1-based color table index (0 is the automatic
    /// color). Spans without a non-default color are unwrapped, as in
    /// `stripInlineColorSpans`. The generator emits these spans innermost
    /// with no nested tags, which the pattern relies on.
    static func markColorSpans(_ html: String) -> (html: String, colors: [String]) {
        guard html.contains("<span style=\"") else { return (html, []) }
        guard let regex = try? NSRegularExpression(pattern: "<span (style=\"[^\"]*\")>([^<]*)</span>") else {
            return (stripInlineColorSpans(html), [])
        }
        var colors: [String] = []
        var output = ""
        let ns = html as NSString
        var last = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let text = ns.substring(with: match.range(at: 2))
            if let hex = InlineTextColor.hex(fromSpanTag: ns.substring(with: match.range(at: 1))) {
                let index: Int
                if let existing = colors.firstIndex(of: hex) {
                    index = existing + 1
                } else {
                    colors.append(hex)
                    index = colors.count
                }
                output += "<rtfcf \(index)>\(text)</rtfcf>"
            } else {
                output += text
            }
            last = match.range.location + match.range.length
        }
        output += ns.substring(from: last)
        return (output, colors)
    }

    /// Escape RTF special characters in plain text (not containing RTF codes)
    private static func escapeRTFText(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "\\", with: "\\\\")
        result = result.replacingOccurrences(of: "{", with: "\\{")
        result = result.replacingOccurrences(of: "}", with: "\\}")
        return encodeUnicode(result)
    }

    /// Escape RTF special characters only in text segments between HTML tags.
    /// HTML tags themselves are preserved intact for later conversion to RTF codes.
    private static func escapeTextBetweenTags(_ html: String) -> String {
        var result = ""
        var index = html.startIndex

        while index < html.endIndex {
            if html[index] == "<" {
                // Find end of tag
                if let tagEnd = html[index...].firstIndex(of: ">") {
                    // Append the tag as-is (don't escape it)
                    result.append(contentsOf: html[index...tagEnd])
                    index = html.index(after: tagEnd)
                } else {
                    // Malformed tag, escape the < and continue
                    result.append("\\<")
                    index = html.index(after: index)
                }
            } else {
                // Text content: escape RTF special characters
                let ch = html[index]
                switch ch {
                case "\\":
                    result.append("\\\\")
                case "{":
                    result.append("\\{")
                case "}":
                    result.append("\\}")
                default:
                    result.append(ch)
                }
                index = html.index(after: index)
            }
        }

        return result
    }

    /// Convert non-ASCII Unicode characters to RTF unicode escape sequences (\uN?)
    /// RTF format: \uN? where N is the signed 16-bit Unicode code point and ? is a
    /// single-byte fallback character (we use '?' as the fallback).
    /// Characters in the supplementary planes (above U+FFFF) are encoded as surrogate pairs.
    private static func encodeUnicode(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)

        for scalar in text.unicodeScalars {
            if scalar.value < 128 {
                // ASCII - pass through directly
                result.append(Character(scalar))
            } else if scalar.value <= 0x7FFF {
                // BMP character that fits in signed 16-bit positive
                result.append("\\u\(scalar.value)?")
            } else if scalar.value <= 0xFFFF {
                // BMP character that needs signed 16-bit representation
                // RTF uses signed Int16, so values > 32767 must be negative
                let signedValue = Int16(bitPattern: UInt16(scalar.value))
                result.append("\\u\(signedValue)?")
            } else {
                // Supplementary plane character - encode as UTF-16 surrogate pair
                let high = 0xD800 + ((scalar.value - 0x10000) >> 10)
                let low = 0xDC00 + ((scalar.value - 0x10000) & 0x3FF)
                let highSigned = Int16(bitPattern: UInt16(high))
                let lowSigned = Int16(bitPattern: UInt16(low))
                result.append("\\u\(highSigned)?\\u\(lowSigned)?")
            }
        }

        return result
    }
}

// MARK: - LaTeX Converter

private struct HTMLToLatexConverter {
    static func convert(_ html: String) -> String {
        let latexHeader = """
        \\documentclass{article}
        \\usepackage[utf8]{inputenc}
        \\usepackage{ulem}
        \\usepackage{hyperref}

        \\begin{document}

        """
        let latexFooter = "\n\\end{document}\n"

        let bodyContent = stripInlineColorSpans(extractHTMLBody(html))

        var result = bodyContent

        // Convert headings
        result = result.replacingOccurrences(of: "<h1>", with: "\\section{")
        result = result.replacingOccurrences(of: "</h1>", with: "}\n")
        result = result.replacingOccurrences(of: "<h2>", with: "\\subsection{")
        result = result.replacingOccurrences(of: "</h2>", with: "}\n")
        result = result.replacingOccurrences(of: "<h3>", with: "\\subsubsection{")
        result = result.replacingOccurrences(of: "</h3>", with: "}\n")

        // Convert formatting
        result = result.replacingOccurrences(of: "<b>", with: "\\textbf{")
        result = result.replacingOccurrences(of: "</b>", with: "}")
        result = result.replacingOccurrences(of: "<i>", with: "\\textit{")
        result = result.replacingOccurrences(of: "</i>", with: "}")
        result = result.replacingOccurrences(of: "<u>", with: "\\underline{")
        result = result.replacingOccurrences(of: "</u>", with: "}")
        result = result.replacingOccurrences(of: "<s>", with: "\\sout{")
        result = result.replacingOccurrences(of: "</s>", with: "}")

        // Convert links
        result = result.replacingOccurrences(of: "<a href=[\"']([^\"']*)[\"'][^>]*>([^<]*)</a>",
                                            with: "\\href{$1}{$2}",
                                            options: .regularExpression)

        // Convert lists
        result = result.replacingOccurrences(of: "<ul>", with: "\\begin{itemize}\n")
        result = result.replacingOccurrences(of: "</ul>", with: "\\end{itemize}\n")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: square;'>", with: "\\begin{itemize}\n")
        result = result.replacingOccurrences(of: "<ul style='list-style-type: none;'>", with: "\\begin{itemize}\n")
        result = result.replacingOccurrences(of: "<ol>", with: "\\begin{enumerate}\n")
        result = result.replacingOccurrences(of: "</ol>", with: "\\end{enumerate}\n")
        result = result.replacingOccurrences(of: "<li>", with: "\\item ")
        result = result.replacingOccurrences(of: "</li>", with: "\n")

        // Line breaks
        result = result.replacingOccurrences(of: "<br>", with: "\\\\\n")
        result = result.replacingOccurrences(of: "<br/>", with: "\\\\\n")
        result = result.replacingOccurrences(of: "<br />", with: "\\\\\n")

        // Strip remaining HTML tags
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        // Escape LaTeX special characters
        result = escapeLatex(result)

        return latexHeader + result + latexFooter
    }


    private static func escapeLatex(_ text: String) -> String {
        var result = text
        // Must escape backslash first
        result = result.replacingOccurrences(of: "\\", with: "\\textbackslash{}")
        result = result.replacingOccurrences(of: "&", with: "\\&")
        result = result.replacingOccurrences(of: "%", with: "\\%")
        result = result.replacingOccurrences(of: "$", with: "\\$")
        result = result.replacingOccurrences(of: "#", with: "\\#")
        result = result.replacingOccurrences(of: "_", with: "\\_")
        result = result.replacingOccurrences(of: "{", with: "\\{")
        result = result.replacingOccurrences(of: "}", with: "\\}")
        result = result.replacingOccurrences(of: "~", with: "\\textasciitilde{}")
        result = result.replacingOccurrences(of: "^", with: "\\textasciicircum{}")
        return result
    }
}

// MARK: - XML-family document wrappers

/// The `<notes>` document that wraps one or more `<note>` elements.
///
/// Same reasoning as `ENEXDocument`: an XML file is one document with one root.
/// Concatenating whole documents produced a file with an XML declaration per
/// note, which no parser accepts.
enum XMLNotesDocument {
    static func wrap(_ noteElements: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <notes>
        \(noteElements)
        </notes>
        """
    }

    /// A single-note document keeps `<note>` as the root, which is what
    /// per-note XML exports have always written.
    static func wrapSingle(_ noteElement: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + noteElement
    }
}

/// The `<opml>` document that wraps one outline per note.
enum OPMLDocument {
    static func wrap(_ outlines: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>\(concatenatedFileBaseName)</title>
          </head>
          <body>
        \(outlines)
          </body>
        </opml>
        """
    }
}

// MARK: - Shared HTML helpers

/// Turn HTML entities back into the characters they stand for.
///
/// Any converter that strips tags and then escapes for its own syntax needs
/// this in between, or it escapes the escapes: OPML was emitting `&amp;amp;`
/// where the note said `&`.
func decodeHTMLEntities(_ text: String) -> String {
    var result = text
    for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                                ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " ")] {
        result = result.replacingOccurrences(of: entity, with: character)
    }
    // &amp; last, so "&amp;lt;" becomes "&lt;" rather than "<".
    return result.replacingOccurrences(of: "&amp;", with: "&")
}

/// The content between `<body>` and `</body>`, or the whole string when there
/// is no body element.
///
/// Every converter needs this and each had its own copy matching the literal
/// `"<body>"` and returning the input unchanged on failure. Adding a single
/// attribute to `<body>` in either document template would therefore have
/// pushed the entire HTML wrapper through seven escapers as if it were note
/// text, silently. This tolerates attributes, any case, and a missing closing
/// tag.
///
/// The closing tag is matched from the end: a note's own `<html><body>` is
/// nested inside the export wrapper's, and the outermost span is the one that
/// holds all of the content.
func extractHTMLBody(_ html: String) -> String {
    guard let bodyStart = html.range(of: "<body[^>]*>",
                                     options: [.regularExpression, .caseInsensitive]) else {
        return html
    }
    let afterOpen = html[bodyStart.upperBound...]
    guard let bodyEnd = afterOpen.range(of: "</body>",
                                        options: [.caseInsensitive, .backwards]) else {
        return String(afterOpen).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // Trimmed: the surrounding template's indentation is not note content, and
    // whether it survives used to depend on which engine built the document.
    return String(afterOpen[..<bodyEnd.lowerBound])
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Unwraps the inline color and highlight spans NoteHTMLGenerator emits
/// (`<span style="...">text</span>`), keeping their text.
///
/// The text formats cannot show color, and several of their converters match
/// links and headings with `([^<]*)`, so a span inside `<a>` or `<h1>` would
/// make the link or heading fall through to the generic tag stripper and lose
/// its URL or heading markup. The generator always emits these spans
/// innermost, with already-escaped text and no nested tags, which is what
/// the pattern relies on. Attachment marker spans carry `data-attachment-id`
/// rather than `style`, so they are left alone.
func stripInlineColorSpans(_ html: String) -> String {
    guard html.contains("<span style=\"") else { return html }
    return html.replacingOccurrences(of: "<span style=\"[^\"]*\">([^<]*)</span>",
                                     with: "$1",
                                     options: .regularExpression)
}

/// Text colors for the rich document writers (DOCX, ODT, RTF), read from the
/// inline `<span style="...">` markup NoteHTMLGenerator emits (#47).
///
/// The generator writes `color: #RRGGBB` or `color: rgba(r, g, b, a)`, and
/// for Sequoia highlights `color: ...; background-color: ...`. Only the
/// `color` property is read; highlight backgrounds are not carried over.
/// `#rgb`, `rgb()` and the CSS basic color names are accepted too so
/// hand-written HTML degrades sensibly.
///
/// Colors the HTML export treats as default stay default here: near-black
/// and near-white use the generator's thresholds, so plain text keeps the
/// document's automatic color and follows a dark-mode reader. A translucent
/// color is blended over white, which is how the HTML export renders it on
/// its white page.
enum InlineTextColor {
    /// Uppercase `RRGGBB` for the `color` property of an inline style, or
    /// nil when it is absent, unparseable or a default color.
    static func hex(fromStyle style: String) -> String? {
        for declaration in style.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "color" else { continue }
            return hex(fromCSSValue: String(parts[1]))
        }
        return nil
    }

    /// Uppercase `RRGGBB` for one CSS color value, or nil for a default or
    /// unrecognized color.
    static func hex(fromCSSValue rawValue: String) -> String? {
        let value = rawValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard let (r, g, b, alpha) = components(value) else { return nil }
        if alpha <= 0.01 { return nil }
        if max(r, g, b) <= NoteHTMLGenerator.nearBlackThreshold
            || min(r, g, b) >= NoteHTMLGenerator.nearWhiteThreshold {
            return nil
        }
        func blend(_ c: Int) -> Int { Int((Double(c) * alpha + 255 * (1 - alpha)).rounded()) }
        return String(format: "%02X%02X%02X", blend(r), blend(g), blend(b))
    }

    /// The (r, g, b) channels of an uppercase `RRGGBB` string.
    static func channels(ofHex hex: String) -> (r: Int, g: Int, b: Int) {
        let v = Int(hex, radix: 16) ?? 0
        return ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
    }

    /// The value of a `style="..."` or `style='...'` attribute in a raw tag.
    static func styleAttribute(inTag tag: String) -> String? {
        guard let range = tag.range(of: "style\\s*=\\s*[\"']", options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let quote = tag[tag.index(before: range.upperBound)]
        guard let end = tag[range.upperBound...].firstIndex(of: quote) else { return nil }
        return String(tag[range.upperBound..<end])
    }

    /// The color an opening `<span ...>` tag (without the angle brackets)
    /// sets, or nil when it sets none.
    static func hex(fromSpanTag tag: String) -> String? {
        styleAttribute(inTag: tag).flatMap { hex(fromStyle: $0) }
    }

    private static let namedColors: [String: (Int, Int, Int)] = [
        "black": (0, 0, 0), "silver": (192, 192, 192), "gray": (128, 128, 128),
        "grey": (128, 128, 128), "white": (255, 255, 255), "maroon": (128, 0, 0),
        "red": (255, 0, 0), "purple": (128, 0, 128), "fuchsia": (255, 0, 255),
        "magenta": (255, 0, 255), "green": (0, 128, 0), "lime": (0, 255, 0),
        "olive": (128, 128, 0), "yellow": (255, 255, 0), "navy": (0, 0, 128),
        "blue": (0, 0, 255), "teal": (0, 128, 128), "aqua": (0, 255, 255),
        "cyan": (0, 255, 255), "orange": (255, 165, 0),
    ]

    private static func components(_ value: String) -> (Int, Int, Int, Double)? {
        if value.hasPrefix("#") {
            let digits = String(value.dropFirst())
            guard digits.allSatisfy({ $0.isHexDigit }) else { return nil }
            let full: String
            switch digits.count {
            case 3: full = digits.map { "\($0)\($0)" }.joined()
            case 6: full = digits
            default: return nil
            }
            guard let v = Int(full, radix: 16) else { return nil }
            return ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF, 1)
        }
        if value.hasPrefix("rgb"), let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")"),
           open < close {
            let args = value[value.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { String($0) }
            guard args.count == 3 || args.count == 4 else { return nil }
            func channel(_ s: String) -> Int? {
                if s.hasSuffix("%"), let p = Double(s.dropLast()), p.isFinite {
                    return Int((min(max(p, 0), 100) * 255 / 100).rounded())
                }
                guard let d = Double(s), d.isFinite else { return nil }
                return Int(min(max(d, 0), 255).rounded())
            }
            guard let r = channel(args[0]), let g = channel(args[1]), let b = channel(args[2]) else { return nil }
            var alpha = 1.0
            if args.count == 4 {
                let a = args[3]
                if a.hasSuffix("%"), let p = Double(a.dropLast()), p.isFinite {
                    alpha = min(max(p / 100, 0), 1)
                } else if let d = Double(a), d.isFinite {
                    alpha = min(max(d, 0), 1)
                } else {
                    return nil
                }
            }
            return (r, g, b, alpha)
        }
        if let named = namedColors[value] { return (named.0, named.1, named.2, 1) }
        return nil
    }
}

// MARK: - ENEX (Evernote Export) Converter

/// A file attachment carried inside a .enex as a `<resource>` rather than
/// written beside the note and linked by path.
struct ENEXResource {
    let data: Data
    let mime: String
    let filename: String
    /// The href the exported HTML used for this attachment, so the anchor can
    /// be swapped for the `<en-media>` element that references the resource.
    let relativePath: String
}

/// The `<en-export>` document that wraps one or more `<note>` elements.
///
/// A .enex is a single XML document. Producing one complete document per note
/// and joining them gives a file with several XML declarations and several
/// root elements, which no importer accepts, so the wrapper is applied once
/// around however many notes the export contains.
enum ENEXDocument {
    static func wrap(_ noteElements: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")

        return [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            // export3 is the widely supported declaration. export4 only adds
            // task and reminder elements, which we do not emit.
            "<!DOCTYPE en-export SYSTEM \"http://xml.evernote.com/pub/evernote-export3.dtd\">",
            "<en-export export-date=\"\(formatter.string(from: Date()))\" application=\"Apple Notes Exporter\" version=\"2.1\">",
            noteElements,
            "</en-export>"
        ].joined(separator: "\n")
    }
}

private struct HTMLToENEXConverter {
    static let contentLengthMax = ENEXLimits.noteContentMax

    /// Elements ENML 2.0 permits. Anything else is unwrapped: the tag goes,
    /// its text stays. Taken from the element list in enml2.dtd.
    static let allowedElements: Set<String> = [
        "en-note", "en-crypt", "en-todo", "en-media",
        "a", "abbr", "acronym", "address", "area", "b", "bdo", "big", "blockquote",
        "br", "caption", "center", "cite", "code", "col", "colgroup", "dd", "del",
        "dfn", "div", "dl", "dt", "em", "font", "h1", "h2", "h3", "h4", "h5", "h6",
        "hr", "i", "img", "ins", "kbd", "li", "map", "ol", "p", "pre", "q", "s",
        "samp", "small", "span", "strike", "strong", "sub", "sup", "table",
        "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var"
    ]

    /// ENML's %coreattrs; and %i18n; are only these. Notably absent: class and
    /// id, which Apple's HTML does emit.
    static let globalAttributes: Set<String> = ["style", "title", "lang", "xml:lang", "dir"]

    /// Per-element attributes beyond the global set, for the elements we emit.
    static let elementAttributes: [String: Set<String>] = [
        "a": ["href", "name", "target", "rel"],
        "img": ["src", "alt", "height", "width", "align", "border"],
        "en-media": ["type", "hash", "height", "width", "align"],
        "font": ["size", "color", "face"],
        "table": ["border", "cellpadding", "cellspacing", "width", "align", "bgcolor"],
        "td": ["colspan", "rowspan", "align", "valign", "width", "height", "bgcolor"],
        "th": ["colspan", "rowspan", "align", "valign", "width", "height", "bgcolor"],
        "tr": ["align", "valign", "bgcolor"],
        "ol": ["start", "type"], "ul": ["type"], "li": ["value", "type"],
        "col": ["span", "width", "align"], "colgroup": ["span", "width", "align"]
    ]

    static func noteElement(_ note: NotesNote, attachmentResources: [ENEXResource] = []) -> String {
        let enexFormatter = DateFormatter()
        enexFormatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        enexFormatter.timeZone = TimeZone(identifier: "UTC")

        var bodyContent: String
        if let html = note.htmlBody {
            // The note's own <html><body> is nested inside the export wrapper's,
            // so the first </body> closes the inner one and would cut the
            // enclosing markup in half. Take the outermost span; the sanitiser
            // drops the nested html/body tags since ENML defines neither.
            if let bodyStart = html.range(of: "<body>"),
               let bodyEnd = html.range(of: "</body>", options: .backwards) {
                bodyContent = String(html[bodyStart.upperBound..<bodyEnd.lowerBound])
            } else {
                bodyContent = html
            }
        } else {
            bodyContent = HTMLToXMLConverter.escapeXML(note.plaintext)
        }

        // Images move out of the content and into <resource> elements. Left
        // inline as base64 data: URIs they push a single note far past
        // EDAM_NOTE_CONTENT_LEN_MAX, which is what makes Evernote hang on
        // import; as resources they count against the much larger per-resource
        // limit instead, and the content stays a few KB of markup.
        let (withMarkers, images) = EmbeddedImageExtractor.extract(html: bodyContent, startingRId: 1)
        var resources: [String] = []
        var enmlBody = withMarkers

        for image in images {
            let mime = mimeType(forExtension: image.ext)
            let hash = md5Hex(image.data)
            var media = "<en-media type=\"\(mime)\" hash=\"\(hash)\""
            if let w = image.widthPx { media += " width=\"\(w)\"" }
            if let h = image.heightPx { media += " height=\"\(h)\"" }
            media += "/>"
            enmlBody = enmlBody.replacingOccurrences(of: "<imgref id=\"\(image.rId)\"/>", with: media)
            resources.append(resourceElement(for: image, mime: mime))
        }

        // Non-image attachments (PDFs, audio, arbitrary files) reach the HTML as
        // links to a file beside the note. A .enex is a single document, so a
        // link to a sibling file does not survive the import: the bytes have to
        // travel inside it as a resource, exactly as images now do.
        for resource in attachmentResources {
            let hash = md5Hex(resource.data)
            let media = "<en-media type=\"\(resource.mime)\" hash=\"\(hash)\"/>"
            enmlBody = replaceLink(to: resource.relativePath, with: media, in: enmlBody)
            resources.append(resourceElement(for: resource, hash: hash))
        }

        enmlBody = sanitizeENML(enmlBody)

        let enContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
        <en-note>\(enmlBody)</en-note>
        """

        if enContent.utf8.count > contentLengthMax {
            // Still over after moving images out: a genuinely enormous note.
            // Say so rather than writing a file Evernote will choke on.
            Logger.noteExport.warning(
                "ENEX content for '\(note.title, privacy: .public)' is \(enContent.utf8.count) bytes, over Evernote's \(contentLengthMax) byte limit; the note may fail to import."
            )
        }

        var lines: [String] = []
        lines.append("  <note>")
        lines.append("    <title>\(HTMLToXMLConverter.escapeXML(note.title))</title>")
        lines.append("    <content><![CDATA[\(escapeForCDATA(enContent))]]></content>")
        lines.append("    <created>\(enexFormatter.string(from: note.creationDate))</created>")
        lines.append("    <updated>\(enexFormatter.string(from: note.modificationDate))</updated>")
        lines.append("    <note-attributes>")
        lines.append("      <source>apple-notes-exporter</source>")
        lines.append("    </note-attributes>")
        // The DTD orders <note> as (title, content, created?, updated?, tag*,
        // note-attributes?, resource*), so resources come last.
        lines.append(contentsOf: resources)
        lines.append("  </note>")

        // The whole-note ceiling is checked by the caller, which can put the
        // warning in front of the user rather than only in Console.
        return lines.joined(separator: "\n")
    }

    /// Swap the anchor pointing at an exported attachment for an `<en-media>`
    /// reference. The link text is dropped: Evernote renders the resource
    /// itself, and its file name travels in `<resource-attributes>`.
    private static func replaceLink(to relativePath: String, with media: String, in html: String) -> String {
        guard !relativePath.isEmpty else { return html }
        let escaped = NSRegularExpression.escapedPattern(for: relativePath.htmlEscaped)
        let rawEscaped = NSRegularExpression.escapedPattern(for: relativePath)
        var result = html
        for target in Set([escaped, rawEscaped]) {
            result = result.replacingOccurrences(
                of: "<a[^>]*href=[\"']\(target)[\"'][^>]*>[\\s\\S]*?</a>",
                with: media,
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    // MARK: - Resources

    fileprivate static func resourceElement(for resource: ENEXResource, hash: String) -> String {
        var out: [String] = []
        out.append("    <resource>")
        out.append("      <data encoding=\"base64\">")
        out.append(wrapBase64(resource.data.base64EncodedString()))
        out.append("      </data>")
        out.append("      <mime>\(resource.mime)</mime>")
        out.append("      <resource-attributes>")
        out.append("        <file-name>\(HTMLToXMLConverter.escapeXML(resource.filename))</file-name>")
        out.append("      </resource-attributes>")
        out.append("    </resource>")
        return out.joined(separator: "\n")
    }

    private static func resourceElement(for image: EmbeddedImageRef, mime: String) -> String {
        var out: [String] = []
        out.append("    <resource>")
        // Wrapped at 76 columns: an unwrapped payload puts the whole image on
        // one line, which is hostile to every XML reader downstream.
        out.append("      <data encoding=\"base64\">")
        out.append(wrapBase64(image.data.base64EncodedString()))
        out.append("      </data>")
        out.append("      <mime>\(mime)</mime>")
        if let w = image.widthPx { out.append("      <width>\(w)</width>") }
        if let h = image.heightPx { out.append("      <height>\(h)</height>") }
        out.append("      <resource-attributes>")
        out.append("        <file-name>\(image.rId).\(image.ext)</file-name>")
        out.append("      </resource-attributes>")
        out.append("    </resource>")
        return out.joined(separator: "\n")
    }

    private static func wrapBase64(_ encoded: String, width: Int = 76) -> String {
        var lines: [String] = []
        var index = encoded.startIndex
        while index < encoded.endIndex {
            let end = encoded.index(index, offsetBy: width, limitedBy: encoded.endIndex) ?? encoded.endIndex
            lines.append(String(encoded[index..<end]))
            index = end
        }
        return lines.joined(separator: "\n")
    }

    private static func md5Hex(_ data: Data) -> String {
        // en-media's hash is the MD5 of the raw bytes, not of the base64.
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png":          return "image/png"
        case "jpg", "jpeg":  return "image/jpeg"
        case "gif":          return "image/gif"
        case "tif", "tiff":  return "image/tiff"
        case "bmp":          return "image/bmp"
        case "heic":         return "image/heic"
        case "webp":         return "image/webp"
        case "pdf":          return "application/pdf"
        default:             return "application/octet-stream"
        }
    }

    // MARK: - ENML sanitising

    /// A CDATA section ends at the first "]]>", so a literal one in the content
    /// would truncate the note. Split it across two sections.
    private static func escapeForCDATA(_ text: String) -> String {
        text.replacingOccurrences(of: "]]>", with: "]]]]><![CDATA[>")
    }

    /// Drop elements ENML does not define and attributes it does not permit.
    /// Unknown elements are unwrapped rather than deleted so their text
    /// survives; <style> and <script> are removed outright, contents included.
    static func sanitizeENML(_ html: String) -> String {
        var working = html
        // head carries <title> and <style>, neither of which ENML defines;
        // unwrapping them would leak their text into the note body.
        for tag in ["head", "style", "script"] {
            while let open = working.range(of: "<\(tag)", options: .caseInsensitive),
                  let close = working.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<working.endIndex) {
                working.removeSubrange(open.lowerBound..<close.upperBound)
            }
        }

        // ENML has to be well-formed XML, but the HTML feeding it is not
        // guaranteed to be: elements arrive unclosed, and closing tags arrive
        // for elements that were never opened. Track the open elements so the
        // result balances whatever the input did.
        var out = ""
        var openStack: [String] = []
        var index = working.startIndex

        while index < working.endIndex {
            guard working[index] == "<", let close = working[index...].firstIndex(of: ">") else {
                out.append(working[index])
                index = working.index(after: index)
                continue
            }
            let tagText = String(working[index...close])
            index = working.index(after: close)

            let rendered = rewriteTag(tagText)
            guard !rendered.isEmpty else { continue }

            if rendered.hasPrefix("</") {
                let name = String(rendered.dropFirst(2).dropLast())
                // A close with no matching open is noise; drop it rather than
                // emitting a tag that would make the document invalid.
                guard let depth = openStack.lastIndex(of: name) else { continue }
                // Anything opened inside it has to close first.
                while openStack.count > depth {
                    out += "</\(openStack.removeLast())>"
                }
            } else {
                out += rendered
                if !rendered.hasSuffix("/>") {
                    openStack.append(String(rendered.dropFirst().prefix(while: { $0 != " " && $0 != ">" })))
                }
            }
        }

        while let name = openStack.popLast() { out += "</\(name)>" }
        return out
    }

    private static func rewriteTag(_ tagText: String) -> String {
        // Comments and declarations have no place in ENML content.
        if tagText.hasPrefix("<!") || tagText.hasPrefix("<?") { return "" }

        let isClosing = tagText.hasPrefix("</")
        let inner = tagText.dropFirst(isClosing ? 2 : 1).dropLast()
        let selfClosing = inner.hasSuffix("/")
        let body = selfClosing ? String(inner.dropLast()) : String(inner)

        guard let name = body.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first
                .map({ String($0).lowercased() }) else { return "" }
        guard allowedElements.contains(name) else { return "" }
        if isClosing { return "</\(name)>" }

        let permitted = globalAttributes.union(elementAttributes[name] ?? [])
        var kept: [String] = []
        for (attr, value) in parseAttributes(String(body.dropFirst(name.count))) where permitted.contains(attr.lowercased()) {
            kept.append("\(attr)=\"\(value)\"")
        }

        let attrs = kept.isEmpty ? "" : " " + kept.joined(separator: " ")
        return selfClosing || name == "br" || name == "hr" || name == "img" || name == "en-media"
            ? "<\(name)\(attrs)/>"
            : "<\(name)\(attrs)>"
    }

    private static func parseAttributes(_ text: String) -> [(String, String)] {
        var result: [(String, String)] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index] == " " || text[index] == "\t" || text[index] == "\n" {
                index = text.index(after: index)
            }
            guard index < text.endIndex, let eq = text[index...].firstIndex(of: "=") else { break }
            let name = String(text[index..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            var valueStart = text.index(after: eq)
            guard valueStart < text.endIndex else { break }
            let quote = text[valueStart]
            guard quote == "\"" || quote == "'" else { break }
            valueStart = text.index(after: valueStart)
            guard let valueEnd = text[valueStart...].firstIndex(of: quote) else { break }
            let raw = String(text[valueStart..<valueEnd])
            if !name.isEmpty {
                // Re-escape so a quote or ampersand in the value cannot break
                // the attribute or the surrounding XML.
                result.append((name, HTMLToXMLConverter.escapeXML(raw).replacingOccurrences(of: "\"", with: "&quot;")))
            }
            index = text.index(after: valueEnd)
        }
        return result
    }
}

// MARK: - DOCX Converter

/// word/styles.xml for DOCX output. Internal rather than private so tests can
/// check the typography without unzipping a package.
enum DOCXStyles {
    /// Base heading sizes in half-points at the default 11pt body. Headings
    /// scale with the body so a smaller body does not leave giant headings.
    private static let headingBaseHalfPoints = (h1: 48, h2: 36, h3: 28)
    private static let referenceBodyPoints = 11.0

    /// Body size in half-points (w:sz units), so 10.5pt survives as 21.
    static func bodyHalfPoints(for configuration: DOCXConfiguration) -> Int {
        Int((configuration.clampedSize * 2).rounded())
    }

    /// A heading size scaled from its 11pt base, never smaller than the body
    /// plus one point. At 11pt this yields exactly 48/36/28.
    static func headingHalfPoints(base: Int, for configuration: DOCXConfiguration) -> Int {
        let body = bodyHalfPoints(for: configuration)
        let scaled = Int((Double(base) * configuration.clampedSize / referenceBodyPoints).rounded())
        return max(body + 2, scaled)
    }

    /// H1-H3 sizes in half-points; ODT uses the same scale.
    static func headingHalfPointSizes(for configuration: DOCXConfiguration) -> (h1: Int, h2: Int, h3: Int) {
        (headingHalfPoints(base: headingBaseHalfPoints.h1, for: configuration),
         headingHalfPoints(base: headingBaseHalfPoints.h2, for: configuration),
         headingHalfPoints(base: headingBaseHalfPoints.h3, for: configuration))
    }

    static func stylesXML(for configuration: DOCXConfiguration) -> String {
        // rFonts sets ascii, hAnsi and cs only. eastAsia is left out on
        // purpose: forcing a Latin font there would override the CJK
        // fallback Word picks for Chinese, Japanese and Korean runs.
        let font = HTMLToXMLConverter.escapeXML(configuration.fontFamily.wordFontName)
        let body = bodyHalfPoints(for: configuration)
        let h1 = headingHalfPoints(base: headingBaseHalfPoints.h1, for: configuration)
        let h2 = headingHalfPoints(base: headingBaseHalfPoints.h2, for: configuration)
        let h3 = headingHalfPoints(base: headingBaseHalfPoints.h3, for: configuration)

        // Note: Word and LibreOffice require a Normal style and docDefaults to
        // render the document without "file is corrupt, recover?" warnings.
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:docDefaults>
        <w:rPrDefault><w:rPr><w:rFonts w:ascii="\(font)" w:hAnsi="\(font)" w:cs="\(font)"/><w:sz w:val="\(body)"/><w:szCs w:val="\(body)"/></w:rPr></w:rPrDefault>
        <w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="\(configuration.lineSpacing.wordLine)" w:lineRule="auto"/></w:pPr></w:pPrDefault>
        </w:docDefaults>
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="240" w:after="60"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(h1)"/><w:szCs w:val="\(h1)"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="200" w:after="60"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(h2)"/><w:szCs w:val="\(h2)"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:spacing w:before="160" w:after="40"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(h3)"/><w:szCs w:val="\(h3)"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="720"/></w:pPr></w:style>
        </w:styles>
        """
    }

    /// The w:sectPr that closes w:body: paper size, orientation and margins
    /// in twips. At the defaults this is exactly what was written before page
    /// setup existed (Letter, portrait, 1 inch, no w:orient attribute).
    static func sectionPropertiesXML(for configuration: DOCXConfiguration) -> String {
        let paper = configuration.pageSize.docxTwips
        let landscape = configuration.orientation == .landscape
        let width = landscape ? paper.height : paper.width
        let height = landscape ? paper.width : paper.height
        let orient = landscape ? " w:orient=\"landscape\"" : ""
        let margin = Int((configuration.clampedMarginPoints * 20).rounded())
        // Header and footer sit inside the margin; 720 (half an inch) as
        // before, pulled in when the margin itself is narrower.
        let headerFooter = min(720, margin)
        return """
        <w:sectPr>
        <w:pgSz w:w="\(width)" w:h="\(height)"\(orient)/>
        <w:pgMar w:top="\(margin)" w:right="\(margin)" w:bottom="\(margin)" w:left="\(margin)" w:header="\(headerFooter)" w:footer="\(headerFooter)" w:gutter="0"/>
        </w:sectPr>
        """
    }
}

private struct HTMLToDOCXConverter {
    static func convert(_ note: NotesNote, configuration: DOCXConfiguration = .defaultConfiguration) -> Data {
        // Parse HTML body and convert to WordprocessingML with formatting
        let html = note.htmlBody ?? "<p>\(HTMLToXMLConverter.escapeXML(note.plaintext))</p>"

        // Pull <a href> hyperlinks first so the image extractor can run on
        // the already-marker-ified text without confusion. Hyperlinks
        // become <hrefopen id="rId500+"/>…<hrefclose/> marker pairs; the
        // parser emits <w:hyperlink r:id="…"> referencing the rels.
        let (afterLinks, links) = HyperlinkExtractor.extract(html: html, startingRId: 500)

        // Extract base64-embedded <img> tags into rId-tagged markers so the
        // image bytes can be packaged at word/media/imageN.ext and the
        // parser can emit a <w:drawing> referencing the relationship.
        let (cleanedHTML, images) = EmbeddedImageExtractor.extract(html: afterLinks, startingRId: 100)
        var imagesById: [String: EmbeddedImageRef] = [:]
        for img in images { imagesById[img.rId] = img }
        let wordMLBody = HTMLToWordMLParser.parse(html: cleanedHTML, embeddedImages: imagesById)

        // Build the required XML files for a minimal valid DOCX. Namespace
        // declarations for DrawingML are inline on each <w:drawing> so we
        // don't need to mutate the root element when images are absent.
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body>
        \(wordMLBody)\(DOCXStyles.sectionPropertiesXML(for: configuration))
        </w:body>
        </w:document>
        """

        let stylesXML = DOCXStyles.stylesXML(for: configuration)

        // Default Extension entries for any image types we embedded.
        let usedExts = Set(images.map { $0.ext })
        let imageDefaults = usedExts.map { ext -> String in
            let mime = mimeTypeForImageExtension(ext)
            return "<Default Extension=\"\(ext)\" ContentType=\"\(mime)\"/>"
        }.joined(separator: "\n")

        let contentTypesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        \(imageDefaults)
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
        <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        </Types>
        """

        let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        </Relationships>
        """

        // One Relationship per embedded image, plus the existing styles ref.
        let imageRels = images.enumerated().map { (idx, img) -> String in
            let target = "media/image\(idx + 1).\(img.ext)"
            return "<Relationship Id=\"\(img.rId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"\(target)\"/>"
        }.joined(separator: "\n")

        // External hyperlink relationships.
        let linkRels = links.map { link -> String in
            let escaped = HTMLToXMLConverter.escapeXML(link.href)
            return "<Relationship Id=\"\(link.rId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(escaped)\" TargetMode=\"External\"/>"
        }.joined(separator: "\n")

        let wordRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        \(imageRels)
        \(linkRels)
        </Relationships>
        """

        // docProps: Word 2010+ in strict mode rejects files without them.
        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        isoFormatter.timeZone = TimeZone(identifier: "UTC")
        let created = isoFormatter.string(from: note.creationDate)
        let modified = isoFormatter.string(from: note.modificationDate)
        let escTitle = HTMLToXMLConverter.escapeXML(note.title)

        let coreXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <dc:title>\(escTitle)</dc:title>
        <dc:creator>Apple Notes Exporter</dc:creator>
        <cp:lastModifiedBy>Apple Notes Exporter</cp:lastModifiedBy>
        <dcterms:created xsi:type="dcterms:W3CDTF">\(created)</dcterms:created>
        <dcterms:modified xsi:type="dcterms:W3CDTF">\(modified)</dcterms:modified>
        </cp:coreProperties>
        """

        let appXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">
        <Application>Apple Notes Exporter</Application>
        </Properties>
        """

        var entries: [ZIPArchive.Entry] = [
            .init(path: "[Content_Types].xml", data: Data(contentTypesXML.utf8), compress: true),
            .init(path: "_rels/.rels", data: Data(relsXML.utf8), compress: true),
            .init(path: "word/_rels/document.xml.rels", data: Data(wordRelsXML.utf8), compress: true),
            .init(path: "word/document.xml", data: Data(documentXML.utf8), compress: true),
            .init(path: "word/styles.xml", data: Data(stylesXML.utf8), compress: true),
            .init(path: "docProps/core.xml", data: Data(coreXML.utf8), compress: true),
            .init(path: "docProps/app.xml", data: Data(appXML.utf8), compress: true),
        ]

        // Image payloads: STORE rather than DEFLATE (JPEG/PNG are already
        // compressed; re-deflating wastes CPU and yields no shrinkage).
        for (idx, img) in images.enumerated() {
            entries.append(.init(
                path: "word/media/image\(idx + 1).\(img.ext)",
                data: img.data,
                compress: false
            ))
        }

        return ZIPArchive.build(entries: entries)
    }

    /// Map an image extension to the Content-Type used in `[Content_Types].xml`.
    static func mimeTypeForImageExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png":  return "image/png"
        case "gif":  return "image/gif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "tiff", "tif": return "image/tiff"
        case "webp": return "image/webp"
        case "bmp":  return "image/bmp"
        default:     return "application/octet-stream"
        }
    }
}

// MARK: - HTML to WordprocessingML Parser

/// Converts HTML to WordprocessingML paragraphs with formatting.
/// Handles: h1-h3, b/strong, i/em, u, s/strike, a, ul/ol/li, br, p, table/tr/td, div, pre.
/// Used by both DOCX and ODT converters (ODT has its own wrapper that calls this for structure).
private struct HTMLToWordMLParser {
    /// Active inline formatting state
    struct RunStyle {
        var bold = false
        var italic = false
        var underline = false
        var strikethrough = false
        var hyperlinkActive = false
        /// One entry per open `<span>`: the `RRGGBB` color it sets, or nil
        /// (attachment markers and uncolored spans) so `</span>` pops the
        /// right one. The innermost color wins.
        var spanColors: [String?] = []

        var color: String? { spanColors.last(where: { $0 != nil }) ?? nil }
    }

    /// Parse HTML and return WordprocessingML paragraph elements.
    /// If `embeddedImages` is non-empty, `<imgref id="rIdN"/>` markers
    /// in the HTML (produced by EmbeddedImageExtractor) are emitted as
    /// inline `<w:drawing>` runs referencing the corresponding rId.
    static func parse(html: String, embeddedImages: [String: EmbeddedImageRef] = [:]) -> String {
        // Extract body content if wrapped in full HTML document
        var content = html
        if let bodyStart = content.range(of: "<body>", options: .caseInsensitive),
           let bodyEnd = content.range(of: "</body>", options: .caseInsensitive) {
            content = String(content[bodyStart.upperBound..<bodyEnd.lowerBound])
        }
        // Strip <div class="content"> wrapper
        content = content.replacingOccurrences(of: "<div class=\"content\">", with: "")
        if content.hasSuffix("</div>") {
            content = String(content.dropLast(6))
        }
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)

        var result = ""
        var pos = content.startIndex
        var currentText = ""
        var style = RunStyle()
        var inParagraph = false // Track whether we're inside a <w:p>
        var inListItem = false
        var inTable = false
        var listDepth = 0
        var isOrderedList = false
        var listItemNumber = 0
        var headingLevel = 0

        // Flush accumulated text as a WordML run
        func flushRun() {
            guard !currentText.isEmpty else { return }
            let escaped = escapeXML(currentText)
            var rpr = ""
            // Children follow the CT_RPr order (b, i, strike, color, u).
            if style.bold { rpr += "<w:b/>" }
            if style.italic { rpr += "<w:i/>" }
            if style.strikethrough { rpr += "<w:strike/>" }
            // A note color wins; otherwise a hyperlink gets Word's link blue
            // so it is visually distinct in Word/LibreOffice.
            if let color = style.color {
                rpr += "<w:color w:val=\"\(color)\"/>"
            } else if style.hyperlinkActive {
                rpr += "<w:color w:val=\"0563C1\"/>"
            }
            if style.hyperlinkActive || style.underline {
                rpr += "<w:u w:val=\"single\"/>"
            }
            let rprXML = rpr.isEmpty ? "" : "<w:rPr>\(rpr)</w:rPr>"
            result += "<w:r>\(rprXML)<w:t xml:space=\"preserve\">\(escaped)</w:t></w:r>"
            currentText = ""
        }

        // Ensure we're inside a paragraph before emitting content
        func ensureParagraph() {
            if !inParagraph && !inTable {
                result += "<w:p>"
                inParagraph = true
            }
        }

        // Close current paragraph if open
        func closeParagraph() {
            flushRun()
            if inParagraph {
                result += "</w:p>\n"
                inParagraph = false
            }
        }

        while pos < content.endIndex {
            let ch = content[pos]

            if ch == "<" {
                guard let tagEnd = content[pos...].firstIndex(of: ">") else {
                    currentText.append(ch)
                    pos = content.index(after: pos)
                    continue
                }

                let tagStr = String(content[content.index(after: pos)..<tagEnd]).trimmingCharacters(in: .whitespaces)
                let tagLower = tagStr.lowercased()
                let nextPos = content.index(after: tagEnd)

                // <br>
                if tagLower == "br" || tagLower == "br/" || tagLower == "br /" {
                    flushRun()
                    ensureParagraph()
                    result += "<w:r><w:br/></w:r>"
                    pos = nextPos; continue
                }

                // Inline formatting
                if tagLower == "b" || tagLower == "strong" { flushRun(); style.bold = true }
                else if tagLower == "/b" || tagLower == "/strong" { flushRun(); style.bold = false }
                else if tagLower == "i" || tagLower == "em" { flushRun(); style.italic = true }
                else if tagLower == "/i" || tagLower == "/em" { flushRun(); style.italic = false }
                else if tagLower == "u" { flushRun(); style.underline = true }
                else if tagLower == "/u" { flushRun(); style.underline = false }
                else if tagLower == "s" || tagLower == "strike" || tagLower == "del" { flushRun(); style.strikethrough = true }
                else if tagLower == "/s" || tagLower == "/strike" || tagLower == "/del" { flushRun(); style.strikethrough = false }
                else if tagLower == "span" || tagLower.hasPrefix("span ") {
                    flushRun(); style.spanColors.append(InlineTextColor.hex(fromSpanTag: tagStr))
                }
                else if tagLower == "/span" { flushRun(); _ = style.spanColors.popLast() }
                else if tagLower.hasPrefix("hrefopen") {
                    // Hyperlink marker emitted by HyperlinkExtractor.
                    var refId: String? = nil
                    if let r = tagStr.range(of: "id=\""),
                       let e = tagStr[r.upperBound...].firstIndex(of: "\"") {
                        refId = String(tagStr[r.upperBound..<e])
                    }
                    if let id = refId {
                        flushRun()
                        ensureParagraph()
                        result += "<w:hyperlink r:id=\"\(id)\" w:history=\"1\">"
                        style.hyperlinkActive = true
                    }
                }
                else if tagLower.hasPrefix("hrefclose") {
                    if style.hyperlinkActive {
                        flushRun()
                        result += "</w:hyperlink>"
                        style.hyperlinkActive = false
                    }
                }
                // Bare <a> without href (extractor leaves these alone). Fall back to underline.
                else if tagLower.hasPrefix("a ") || tagLower == "a" { flushRun(); style.underline = true }
                else if tagLower == "/a" { flushRun(); style.underline = false }

                // Headings
                else if tagLower == "h1" || tagLower == "h2" || tagLower == "h3" {
                    closeParagraph()
                    headingLevel = tagLower == "h1" ? 1 : tagLower == "h2" ? 2 : 3
                    let styleName = "Heading\(headingLevel)"
                    result += "<w:p><w:pPr><w:pStyle w:val=\"\(styleName)\"/></w:pPr>"
                    inParagraph = true
                }
                else if tagLower == "/h1" || tagLower == "/h2" || tagLower == "/h3" {
                    flushRun(); headingLevel = 0
                    if inParagraph { result += "</w:p>\n"; inParagraph = false }
                }

                // Paragraphs
                else if tagLower == "p" || tagLower.hasPrefix("p ") {
                    if !inListItem && !inTable {
                        closeParagraph()
                        result += "<w:p>"; inParagraph = true
                    }
                }
                else if tagLower == "/p" {
                    if !inListItem && !inTable {
                        flushRun()
                        result += "</w:p>\n"; inParagraph = false
                    }
                }

                // Lists
                else if tagLower == "ul" { closeParagraph(); listDepth += 1; isOrderedList = false; listItemNumber = 0 }
                else if tagLower == "/ul" { listDepth = max(0, listDepth - 1) }
                else if tagLower == "ol" { closeParagraph(); listDepth += 1; isOrderedList = true; listItemNumber = 0 }
                else if tagLower == "/ol" { listDepth = max(0, listDepth - 1); isOrderedList = false }
                else if tagLower == "li" {
                    closeParagraph(); inListItem = true; listItemNumber += 1
                    let indent = listDepth * 720
                    let bullet = isOrderedList ? "\(listItemNumber). " : "\u{2022} "
                    result += "<w:p><w:pPr><w:ind w:left=\"\(indent)\"/></w:pPr>"
                    result += "<w:r><w:t xml:space=\"preserve\">\(bullet)</w:t></w:r>"
                    inParagraph = true
                }
                else if tagLower == "/li" {
                    flushRun(); inListItem = false
                    result += "</w:p>\n"; inParagraph = false
                }

                // Tables
                else if tagLower == "table" || tagLower.hasPrefix("table ") {
                    closeParagraph(); inTable = true
                    result += "<w:tbl><w:tblPr><w:tblBorders>"
                    result += "<w:top w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "<w:left w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "<w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "<w:right w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "<w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "<w:insideV w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>"
                    result += "</w:tblBorders></w:tblPr>"
                }
                else if tagLower == "/table" { flushRun(); result += "</w:tbl>\n"; inTable = false }
                else if tagLower == "tr" || tagLower.hasPrefix("tr ") { flushRun(); result += "<w:tr>" }
                else if tagLower == "/tr" { flushRun(); result += "</w:tr>" }
                else if tagLower == "td" || tagLower.hasPrefix("td ") || tagLower == "th" || tagLower.hasPrefix("th ") {
                    flushRun(); result += "<w:tc><w:p>"; inParagraph = true
                    if tagLower.hasPrefix("th") { style.bold = true }
                }
                else if tagLower == "/td" || tagLower == "/th" {
                    flushRun()
                    if tagLower == "/th" { style.bold = false }
                    result += "</w:p></w:tc>"; inParagraph = false
                }

                // Preformatted
                else if tagLower == "pre" || tagLower.hasPrefix("pre ") {
                    closeParagraph()
                    result += "<w:p><w:pPr><w:rPr><w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\"/></w:rPr></w:pPr>"
                    inParagraph = true
                }
                else if tagLower == "/pre" { flushRun(); result += "</w:p>\n"; inParagraph = false }

                // <div>: usually ignored, but Apple Notes wraps attachment
                // cards in a heading element. When we see a <div> inside a
                // heading paragraph, treat it as the end of the heading so
                // the card renders in body style, not 24pt bold.
                else if tagLower.hasPrefix("div") {
                    if inParagraph && headingLevel > 0 {
                        flushRun()
                        result += "</w:p>\n"
                        inParagraph = false
                        headingLevel = 0
                    }
                }
                else if tagLower == "/div" { /* skip */ }

                // Embedded image marker (post-extraction): emit <w:drawing>
                else if tagLower.hasPrefix("imgref") {
                    var refId: String? = nil
                    if let idRange = tagStr.range(of: "id=\""),
                       let idEnd = tagStr[idRange.upperBound...].firstIndex(of: "\"") {
                        refId = String(tagStr[idRange.upperBound..<idEnd])
                    }
                    if let id = refId, let img = embeddedImages[id] {
                        flushRun()
                        ensureParagraph()
                        result += HTMLToWordMLParser.docxDrawingRun(for: img)
                    } else {
                        // Fallback if marker is orphaned (shouldn't happen)
                        currentText += "[Image]"
                    }
                }

                // Untransformed images (no base64 extracted): fall back to placeholder
                else if tagLower.hasPrefix("img") {
                    var alt: String? = nil
                    if let altRange = tagStr.range(of: "alt=\""),
                       let altEnd = tagStr[altRange.upperBound...].firstIndex(of: "\"") {
                        alt = String(tagStr[altRange.upperBound..<altEnd])
                    }
                    if let a = alt, !a.isEmpty, a.lowercased() != "image" {
                        currentText += "[Image: \(a)]"
                    } else {
                        currentText += "[Image]"
                    }
                }

                // Document structure: skip
                else if tagLower.hasPrefix("style") && !tagLower.hasSuffix("/") {
                    if let styleEnd = content[nextPos...].range(of: "</style>", options: .caseInsensitive) {
                        pos = content.index(after: styleEnd.upperBound); continue
                    }
                }
                else if tagLower == "title" {
                    if let titleEnd = content[nextPos...].range(of: "</title>", options: .caseInsensitive) {
                        pos = content.index(after: titleEnd.upperBound); continue
                    }
                }
                // else: skip unknown tags (head, meta, html, doctype, comments, etc.)

                pos = nextPos
                continue
            }

            // HTML entities
            if ch == "&" {
                if let semiIdx = content[pos...].firstIndex(of: ";") {
                    let entity = String(content[pos...semiIdx])
                    switch entity {
                    case "&amp;":  currentText += "&"
                    case "&lt;":   currentText += "<"
                    case "&gt;":   currentText += ">"
                    case "&quot;": currentText += "\""
                    case "&#39;":  currentText += "'"
                    case "&nbsp;": currentText += " "
                    default:       currentText += entity
                    }
                    pos = content.index(after: semiIdx)
                    continue
                }
            }

            // Skip \r, normalize \n to space
            if ch == "\r" { pos = content.index(after: pos); continue }
            if ch == "\n" {
                if !currentText.isEmpty && !currentText.hasSuffix(" ") { currentText += " " }
                pos = content.index(after: pos); continue
            }

            // Regular character -- ensure we're in a paragraph
            ensureParagraph()
            currentText.append(ch)
            pos = content.index(after: pos)
        }

        // Flush remaining content
        closeParagraph()

        if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = "<w:p/>\n"
        }

        return result
    }

    private static func escapeXML(_ string: String) -> String {
        return HTMLToXMLConverter.escapeXML(string)
    }

    // MARK: - Drawing emission

    /// One DrawingML inline picture, ready to embed as a `<w:r>` inside a
    /// paragraph. References the image's rId from `word/_rels/document.xml.rels`.
    static func docxDrawingRun(for img: EmbeddedImageRef) -> String {
        let (cx, cy) = emuSize(for: img)
        // Use a stable but unique id derived from the rId number.
        let nId = img.rId.dropFirst(3) // strip "rId"
        let name = "Picture \(nId)"
        return """
        <w:r><w:drawing>\
        <wp:inline distT="0" distB="0" distL="0" distR="0" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">\
        <wp:extent cx="\(cx)" cy="\(cy)"/>\
        <wp:effectExtent l="0" t="0" r="0" b="0"/>\
        <wp:docPr id="\(nId)" name="\(name)"/>\
        <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"/></wp:cNvGraphicFramePr>\
        <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\
        <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:nvPicPr><pic:cNvPr id="\(nId)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="\(img.rId)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
        </pic:pic>\
        </a:graphicData>\
        </a:graphic>\
        </wp:inline>\
        </w:drawing></w:r>
        """
    }

    /// Convert image pixel dimensions to EMUs (914,400 EMU = 1 inch).
    /// Assumes 96 DPI source resolution and caps page width at ~6 inches.
    private static func emuSize(for img: EmbeddedImageRef) -> (cx: Int, cy: Int) {
        let emuPerInch = 914_400.0
        let maxWidthInches = 6.0
        let defaultWidthInches = 4.0
        let defaultHeightInches = 3.0
        if let w = img.widthPx, let h = img.heightPx, w > 0, h > 0 {
            let widthInches = min(Double(w) / 96.0, maxWidthInches)
            let aspect = Double(h) / Double(w)
            let heightInches = widthInches * aspect
            return (Int(widthInches * emuPerInch), Int(heightInches * emuPerInch))
        }
        return (Int(defaultWidthInches * emuPerInch), Int(defaultHeightInches * emuPerInch))
    }
}

// MARK: - ODT Converter

/// styles.xml and heading sizes for ODT output, from the same font setting
/// as DOCX: the two are the same kind of document and share one setting.
/// Internal so tests can check the typography without unzipping a package.
enum ODTStyles {
    /// A size in points as ODF writes it: "11pt", "10.5pt".
    static func points(halfPoints: Int) -> String {
        halfPoints % 2 == 0 ? "\(halfPoints / 2)pt" : "\(halfPoints / 2).5pt"
    }

    /// Heading sizes, scaled with the body exactly as DOCX does (24/18/14pt
    /// at the default 11pt body).
    static func headingSizes(for configuration: DOCXConfiguration) -> (h1: String, h2: String, h3: String) {
        let sizes = DOCXStyles.headingHalfPointSizes(for: configuration)
        return (points(halfPoints: sizes.h1), points(halfPoints: sizes.h2), points(halfPoints: sizes.h3))
    }

    /// An ODF length in inches for a value in points: 72 -> "1in", 18 -> "0.25in".
    static func inches(points: Double) -> String {
        var text = String(format: "%.4f", points / 72)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "in"
    }

    /// The page layout and the "Standard" master page that uses it, or nil
    /// at the default page setup. ODT never carried a page layout before, so
    /// at the defaults the opening app keeps choosing the paper and margins.
    static func pageLayoutXML(for configuration: DOCXConfiguration) -> (automatic: String, master: String)? {
        guard !configuration.hasDefaultPageSetup else { return nil }
        let paper = configuration.pageSize.odfLengths
        let landscape = configuration.orientation == .landscape
        let width = landscape ? paper.height : paper.width
        let height = landscape ? paper.width : paper.height
        let margin = inches(points: configuration.clampedMarginPoints)
        let automatic = """
        <office:automatic-styles>
        <style:page-layout style:name="PageLayout1"><style:page-layout-properties fo:page-width="\(width)" fo:page-height="\(height)" style:print-orientation="\(landscape ? "landscape" : "portrait")" fo:margin-top="\(margin)" fo:margin-bottom="\(margin)" fo:margin-left="\(margin)" fo:margin-right="\(margin)"/></style:page-layout>
        </office:automatic-styles>
        """
        let master = """
        <office:master-styles>
        <style:master-page style:name="Standard" style:page-layout-name="PageLayout1"/>
        </office:master-styles>
        """
        return (automatic, master)
    }

    /// The default paragraph style carries the body font, size and line
    /// spacing, so every paragraph and span inherits them.
    static func stylesXML(for configuration: DOCXConfiguration) -> String {
        let font = HTMLToXMLConverter.escapeXML(configuration.fontFamily.wordFontName)
        let size = points(halfPoints: DOCXStyles.bodyHalfPoints(for: configuration))
        let paragraphProperties = configuration.lineSpacing.odfLineHeight
            .map { "<style:paragraph-properties fo:line-height=\"\($0)\"/>" } ?? ""
        // ODF orders these sections: styles, automatic styles, master styles.
        let pageLayout = pageLayoutXML(for: configuration)
        let pageSections = pageLayout.map { "\n\($0.automatic)\n\($0.master)" } ?? ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" office:version="1.2">
        <office:font-face-decls>
        <style:font-face style:name="\(font)" svg:font-family="&apos;\(font)&apos;"/>
        </office:font-face-decls>
        <office:styles>
        <style:default-style style:family="paragraph">\(paragraphProperties)<style:text-properties style:font-name="\(font)" fo:font-family="&apos;\(font)&apos;" fo:font-size="\(size)"/></style:default-style>
        </office:styles>\(pageSections)
        </office:document-styles>
        """
    }
}

private struct HTMLToODTConverter {
    static func convert(_ note: NotesNote, configuration: DOCXConfiguration = .defaultConfiguration) -> Data {
        let headings = ODTStyles.headingSizes(for: configuration)
        // Parse HTML body and convert to ODF content with formatting
        let html = note.htmlBody ?? "<p>\(HTMLToXMLConverter.escapeXML(note.plaintext))</p>"

        // Hyperlinks first, then images (matches DOCX ordering).
        let (afterLinks, links) = HyperlinkExtractor.extract(html: html, startingRId: 600)
        var hrefByRId: [String: String] = [:]
        for link in links { hrefByRId[link.rId] = link.href }

        // Pull base64 <img> tags into rId markers so we can embed the
        // bytes under Pictures/ and reference them with <draw:image>.
        let (cleanedHTML, images) = EmbeddedImageExtractor.extract(html: afterLinks, startingRId: 200)
        var imagesById: [String: EmbeddedImageRef] = [:]
        for img in images { imagesById[img.rId] = img }
        let (odtBody, textColors) = HTMLToODFParser.parse(
            html: cleanedHTML,
            embeddedImages: imagesById,
            hyperlinksByRId: hrefByRId
        )
        // One automatic text style per distinct note color (and formatting
        // style it is combined with), referenced by the colored text:span.
        let colorStyles = HTMLToODFParser.colorStylesXML(textColors)

        let contentXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" xmlns:xlink="http://www.w3.org/1999/xlink" office:version="1.2">
        <office:automatic-styles>
        <style:style style:name="H1" style:family="paragraph"><style:text-properties fo:font-size="\(headings.h1)" fo:font-weight="bold"/></style:style>
        <style:style style:name="H2" style:family="paragraph"><style:text-properties fo:font-size="\(headings.h2)" fo:font-weight="bold"/></style:style>
        <style:style style:name="H3" style:family="paragraph"><style:text-properties fo:font-size="\(headings.h3)" fo:font-weight="bold"/></style:style>
        <style:style style:name="Bold" style:family="text"><style:text-properties fo:font-weight="bold"/></style:style>
        <style:style style:name="Italic" style:family="text"><style:text-properties fo:font-style="italic"/></style:style>
        <style:style style:name="Underline" style:family="text"><style:text-properties style:text-underline-style="solid" style:text-underline-width="auto"/></style:style>
        <style:style style:name="Strikethrough" style:family="text"><style:text-properties style:text-line-through-style="solid"/></style:style>
        <style:style style:name="ListIndent" style:family="paragraph"><style:paragraph-properties fo:margin-left="1.27cm"/></style:style>
        <style:style style:name="Mono" style:family="text"><style:text-properties style:font-name="Courier New"/></style:style>
        \(colorStyles)</office:automatic-styles>
        <office:body>
        <office:text>
        \(odtBody)</office:text>
        </office:body>
        </office:document-content>
        """

        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"

        let metaXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-meta xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:meta="urn:oasis:names:tc:opendocument:xmlns:meta:1.0" office:version="1.2">
        <office:meta>
        <dc:title>\(HTMLToXMLConverter.escapeXML(note.title))</dc:title>
        <meta:creation-date>\(isoFormatter.string(from: note.creationDate))</meta:creation-date>
        <dc:date>\(isoFormatter.string(from: note.modificationDate))</dc:date>
        <meta:generator>Apple Notes Exporter</meta:generator>
        </office:meta>
        </office:document-meta>
        """

        // Manifest must list every file inside the archive, including the
        // embedded images under Pictures/. LibreOffice silently drops any
        // file that isn't declared here.
        let pictureManifest = images.enumerated().map { (idx, img) -> String in
            let path = "Pictures/image\(idx + 1).\(img.ext)"
            let mime = HTMLToDOCXConverter.mimeTypeForImageExtension(img.ext)
            return "<manifest:file-entry manifest:full-path=\"\(path)\" manifest:media-type=\"\(mime)\"/>"
        }.joined(separator: "\n")

        let manifestXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
        <manifest:file-entry manifest:full-path="/" manifest:version="1.2" manifest:media-type="application/vnd.oasis.opendocument.text"/>
        <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
        <manifest:file-entry manifest:full-path="styles.xml" manifest:media-type="text/xml"/>
        <manifest:file-entry manifest:full-path="meta.xml" manifest:media-type="text/xml"/>
        \(pictureManifest)
        </manifest:manifest>
        """

        let mimetypeData = Data("application/vnd.oasis.opendocument.text".utf8)

        var entries: [ZIPArchive.Entry] = [
            .init(path: "mimetype", data: mimetypeData, compress: false),
            .init(path: "META-INF/manifest.xml", data: Data(manifestXML.utf8), compress: true),
            .init(path: "content.xml", data: Data(contentXML.utf8), compress: true),
            .init(path: "styles.xml", data: Data(ODTStyles.stylesXML(for: configuration).utf8), compress: true),
            .init(path: "meta.xml", data: Data(metaXML.utf8), compress: true),
        ]

        for (idx, img) in images.enumerated() {
            entries.append(.init(
                path: "Pictures/image\(idx + 1).\(img.ext)",
                data: img.data,
                compress: false
            ))
        }

        return ZIPArchive.build(entries: entries)
    }
}

// MARK: - HTML to ODF Content Parser

/// Converts HTML to OpenDocument Format text:p/text:span elements with formatting.
private struct HTMLToODFParser {
    struct RunStyle {
        var bold = false
        var italic = false
        var underline = false
        var strikethrough = false

        var isEmpty: Bool { !bold && !italic && !underline && !strikethrough }

        /// Return the text:style-name for a text:span, or nil if plain
        var styleName: String? {
            // Combine styles -- use first match for simplicity
            if bold && italic { return "Bold" } // ODF doesn't easily combine, just pick primary
            if bold { return "Bold" }
            if italic { return "Italic" }
            if underline { return "Underline" }
            if strikethrough { return "Strikethrough" }
            return nil
        }
    }

    /// A colored text style: a note color on top of one of the fixed
    /// formatting styles (or none).
    struct ColorStyle: Equatable {
        var base: String?
        var hex: String
    }

    /// The automatic style name for the color style at `index` in the list
    /// `parse` returns.
    static func colorStyleName(_ index: Int) -> String { "TextColor\(index + 1)" }

    /// The text properties of the fixed formatting styles a color style can
    /// sit on, matching their declarations in content.xml.
    private static let baseTextProperties: [String: String] = [
        "Bold": "fo:font-weight=\"bold\"",
        "Italic": "fo:font-style=\"italic\"",
        "Underline": "style:text-underline-style=\"solid\" style:text-underline-width=\"auto\"",
        "Strikethrough": "style:text-line-through-style=\"solid\"",
    ]

    /// `<style:style>` declarations for office:automatic-styles, one per
    /// color style, in the order `parse` returned them.
    static func colorStylesXML(_ styles: [ColorStyle]) -> String {
        styles.enumerated().map { index, style in
            let base = style.base.flatMap { baseTextProperties[$0] }.map { " " + $0 } ?? ""
            return "<style:style style:name=\"\(colorStyleName(index))\" style:family=\"text\">"
                + "<style:text-properties fo:color=\"#\(style.hex.lowercased())\"\(base)/></style:style>\n"
        }.joined()
    }

    /// The ODF body, plus each distinct color style in order of first use;
    /// the caller declares them with `colorStylesXML`.
    static func parse(html: String, embeddedImages: [String: EmbeddedImageRef] = [:], hyperlinksByRId: [String: String] = [:]) -> (body: String, colors: [ColorStyle]) {
        var content = html
        if let bodyStart = content.range(of: "<body>", options: .caseInsensitive),
           let bodyEnd = content.range(of: "</body>", options: .caseInsensitive) {
            content = String(content[bodyStart.upperBound..<bodyEnd.lowerBound])
        }
        content = content.replacingOccurrences(of: "<div class=\"content\">", with: "")
        if content.hasSuffix("</div>") { content = String(content.dropLast(6)) }
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)

        var result = ""
        var pos = content.startIndex
        var currentText = ""
        var style = RunStyle()
        var inListItem = false
        var listDepth = 0
        var isOrderedList = false
        var listItemNumber = 0
        var headingLevel = 0
        var imageCounter = 0  // 1-based for Pictures/imageN.ext
        var inHyperlink = false
        // One entry per open <span>, as in the DOCX parser.
        var spanColors: [String?] = []
        var colors: [ColorStyle] = []

        // ODF requires text content to live inside a <text:p>. If stray
        // characters appear outside an explicit block element, auto-wrap
        // them so LibreOffice doesn't reject the document as corrupt.
        var inParagraph = false
        var autoOpenedParagraph = false

        func ensureParagraph() {
            if !inParagraph {
                result += "<text:p>"
                inParagraph = true
                autoOpenedParagraph = true
            }
        }

        func closeAutoParagraph() {
            if autoOpenedParagraph {
                result += "</text:p>\n"
                inParagraph = false
                autoOpenedParagraph = false
            }
        }

        func flushSpan() {
            guard !currentText.isEmpty else { return }
            ensureParagraph()
            let escaped = escapeXML(currentText)
            // A colored run gets one automatic style that carries the color
            // and its formatting style's properties, rather than nested
            // spans, which TextEdit's ODT reader flattens and loses the
            // outer formatting of. Inside text:a it overrides the link color.
            if let color = spanColors.last(where: { $0 != nil }) ?? nil {
                let key = ColorStyle(base: style.styleName, hex: color)
                let index: Int
                if let existing = colors.firstIndex(of: key) {
                    index = existing
                } else {
                    colors.append(key)
                    index = colors.count - 1
                }
                result += "<text:span text:style-name=\"\(colorStyleName(index))\">\(escaped)</text:span>"
            } else if let sn = style.styleName {
                result += "<text:span text:style-name=\"\(sn)\">\(escaped)</text:span>"
            } else {
                result += escaped
            }
            currentText = ""
        }

        while pos < content.endIndex {
            let ch = content[pos]

            if ch == "<" {
                guard let tagEnd = content[pos...].firstIndex(of: ">") else {
                    currentText.append(ch)
                    pos = content.index(after: pos)
                    continue
                }

                let tagContent = String(content[content.index(after: pos)..<tagEnd]).trimmingCharacters(in: .whitespaces)
                let tagLower = tagContent.lowercased()
                let nextPos = content.index(after: tagEnd)

                if tagLower == "br" || tagLower == "br/" || tagLower == "br /" {
                    flushSpan()
                    ensureParagraph()
                    result += "<text:line-break/>"
                    pos = nextPos; continue
                }

                if tagLower == "b" || tagLower == "strong" { flushSpan(); style.bold = true }
                else if tagLower == "/b" || tagLower == "/strong" { flushSpan(); style.bold = false }
                else if tagLower == "i" || tagLower == "em" { flushSpan(); style.italic = true }
                else if tagLower == "/i" || tagLower == "/em" { flushSpan(); style.italic = false }
                else if tagLower == "u" { flushSpan(); style.underline = true }
                else if tagLower == "/u" { flushSpan(); style.underline = false }
                else if tagLower.hasPrefix("hrefopen") {
                    var refId: String? = nil
                    if let r = tagContent.range(of: "id=\""),
                       let e = tagContent[r.upperBound...].firstIndex(of: "\"") {
                        refId = String(tagContent[r.upperBound..<e])
                    }
                    if let id = refId, let href = hyperlinksByRId[id] {
                        flushSpan()
                        ensureParagraph()
                        let escapedHref = HTMLToXMLConverter.escapeXML(href)
                        result += "<text:a xlink:type=\"simple\" xlink:href=\"\(escapedHref)\">"
                        inHyperlink = true
                    }
                }
                else if tagLower.hasPrefix("hrefclose") {
                    if inHyperlink {
                        flushSpan()
                        result += "</text:a>"
                        inHyperlink = false
                    }
                }
                // Bare <a> without href: existing underline fallback.
                else if tagLower.hasPrefix("a ") || tagLower == "a" { flushSpan(); style.underline = true }
                else if tagLower == "/a" { flushSpan(); style.underline = false }
                else if tagLower == "s" || tagLower == "strike" || tagLower == "del" { flushSpan(); style.strikethrough = true }
                else if tagLower == "/s" || tagLower == "/strike" || tagLower == "/del" { flushSpan(); style.strikethrough = false }
                else if tagLower == "span" || tagLower.hasPrefix("span ") {
                    flushSpan(); spanColors.append(InlineTextColor.hex(fromSpanTag: tagContent))
                }
                else if tagLower == "/span" { flushSpan(); _ = spanColors.popLast() }
                else if tagLower == "h1" {
                    flushSpan(); closeAutoParagraph(); headingLevel = 1
                    result += "<text:p text:style-name=\"H1\">"
                    inParagraph = true; autoOpenedParagraph = false
                }
                else if tagLower == "h2" {
                    flushSpan(); closeAutoParagraph(); headingLevel = 2
                    result += "<text:p text:style-name=\"H2\">"
                    inParagraph = true; autoOpenedParagraph = false
                }
                else if tagLower == "h3" {
                    flushSpan(); closeAutoParagraph(); headingLevel = 3
                    result += "<text:p text:style-name=\"H3\">"
                    inParagraph = true; autoOpenedParagraph = false
                }
                else if tagLower == "/h1" || tagLower == "/h2" || tagLower == "/h3" {
                    flushSpan(); headingLevel = 0
                    if inParagraph {
                        result += "</text:p>\n"
                        inParagraph = false; autoOpenedParagraph = false
                    }
                }
                else if tagLower.hasPrefix("div") {
                    // Apple Notes wraps attachment cards in a heading; drop to body style.
                    if inParagraph && headingLevel > 0 {
                        flushSpan()
                        result += "</text:p>\n"
                        inParagraph = false; autoOpenedParagraph = false
                        headingLevel = 0
                    }
                }
                else if tagLower == "/div" { /* skip */ }
                else if tagLower == "p" || tagLower.hasPrefix("p ") {
                    flushSpan(); closeAutoParagraph()
                    if !inListItem {
                        result += "<text:p>"
                        inParagraph = true; autoOpenedParagraph = false
                    }
                }
                else if tagLower == "/p" {
                    flushSpan()
                    if !inListItem {
                        result += "</text:p>\n"
                        inParagraph = false; autoOpenedParagraph = false
                    }
                }
                else if tagLower == "ul" { flushSpan(); closeAutoParagraph(); listDepth += 1; isOrderedList = false; listItemNumber = 0 }
                else if tagLower == "/ul" { flushSpan(); listDepth = max(0, listDepth - 1) }
                else if tagLower == "ol" { flushSpan(); closeAutoParagraph(); listDepth += 1; isOrderedList = true; listItemNumber = 0 }
                else if tagLower == "/ol" { flushSpan(); listDepth = max(0, listDepth - 1); isOrderedList = false }
                else if tagLower == "li" {
                    flushSpan(); closeAutoParagraph(); inListItem = true; listItemNumber += 1
                    let bullet = isOrderedList ? "\(listItemNumber). " : "\u{2022} "
                    result += "<text:p text:style-name=\"ListIndent\">\(bullet)"
                    inParagraph = true; autoOpenedParagraph = false
                }
                else if tagLower == "/li" {
                    flushSpan(); inListItem = false
                    result += "</text:p>\n"
                    inParagraph = false; autoOpenedParagraph = false
                }
                else if tagLower == "table" || tagLower.hasPrefix("table ") {
                    flushSpan(); closeAutoParagraph()
                    result += "<table:table>"
                }
                else if tagLower == "/table" { flushSpan(); result += "</table:table>\n" }
                else if tagLower == "tr" || tagLower.hasPrefix("tr ") { flushSpan(); result += "<table:table-row>" }
                else if tagLower == "/tr" { flushSpan(); result += "</table:table-row>" }
                else if tagLower == "td" || tagLower.hasPrefix("td ") || tagLower == "th" || tagLower.hasPrefix("th ") {
                    flushSpan()
                    result += "<table:table-cell><text:p>"
                    inParagraph = true; autoOpenedParagraph = false
                    if tagLower.hasPrefix("th") { style.bold = true }
                }
                else if tagLower == "/td" || tagLower == "/th" {
                    flushSpan()
                    if tagLower == "/th" { style.bold = false }
                    result += "</text:p></table:table-cell>"
                    inParagraph = false; autoOpenedParagraph = false
                }
                else if tagLower == "pre" || tagLower.hasPrefix("pre ") {
                    flushSpan(); closeAutoParagraph()
                    result += "<text:p>"
                    inParagraph = true; autoOpenedParagraph = false
                }
                else if tagLower == "/pre" {
                    flushSpan(); result += "</text:p>\n"
                    inParagraph = false; autoOpenedParagraph = false
                }
                else if tagLower.hasPrefix("imgref") {
                    var refId: String? = nil
                    if let idRange = tagContent.range(of: "id=\""),
                       let idEnd = tagContent[idRange.upperBound...].firstIndex(of: "\"") {
                        refId = String(tagContent[idRange.upperBound..<idEnd])
                    }
                    if let id = refId, let img = embeddedImages[id] {
                        flushSpan()
                        ensureParagraph()
                        imageCounter += 1
                        result += odtDrawFrame(for: img, index: imageCounter)
                    } else {
                        currentText += "[Image]"
                    }
                }
                else if tagLower.hasPrefix("img") {
                    var alt: String? = nil
                    if let altRange = tagContent.range(of: "alt=\""),
                       let altEnd = tagContent[altRange.upperBound...].firstIndex(of: "\"") {
                        alt = String(tagContent[altRange.upperBound..<altEnd])
                    }
                    if let a = alt, !a.isEmpty, a.lowercased() != "image" {
                        currentText += "[Image: \(a)]"
                    } else {
                        currentText += "[Image]"
                    }
                }
                else if tagLower.hasPrefix("style") && !tagLower.hasSuffix("/") {
                    if let styleEnd = content[nextPos...].range(of: "</style>", options: .caseInsensitive) {
                        pos = content.index(after: styleEnd.upperBound); continue
                    }
                }
                else if tagLower == "title" {
                    if let titleEnd = content[nextPos...].range(of: "</title>", options: .caseInsensitive) {
                        pos = content.index(after: titleEnd.upperBound); continue
                    }
                }
                // else: skip unknown tags

                pos = nextPos; continue
            }

            // HTML entities
            if ch == "&" {
                if let semiIdx = content[pos...].firstIndex(of: ";") {
                    let entity = String(content[pos...semiIdx])
                    switch entity {
                    case "&amp;": currentText += "&"
                    case "&lt;": currentText += "<"
                    case "&gt;": currentText += ">"
                    case "&quot;": currentText += "\""
                    case "&#39;": currentText += "'"
                    case "&nbsp;": currentText += " "
                    default: currentText += entity
                    }
                    pos = content.index(after: semiIdx); continue
                }
            }

            if ch == "\r" { pos = content.index(after: pos); continue }
            if ch == "\n" {
                if !currentText.isEmpty && !currentText.hasSuffix(" ") { currentText += " " }
                pos = content.index(after: pos); continue
            }

            currentText.append(ch)
            pos = content.index(after: pos)
        }

        flushSpan()
        closeAutoParagraph()
        if inParagraph {
            result += "</text:p>\n"
            inParagraph = false
        }

        if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = "<text:p/>\n"
        }

        return (result, colors)
    }

    private static func escapeXML(_ string: String) -> String {
        return HTMLToXMLConverter.escapeXML(string)
    }

    // MARK: - Draw frame emission

    /// One ODF `<draw:frame>` containing a single `<draw:image>` reference.
    /// Must be nested inside a `<text:p>`; callers handle that.
    static func odtDrawFrame(for img: EmbeddedImageRef, index: Int) -> String {
        let (w, h) = inchSize(for: img)
        let path = "Pictures/image\(index).\(img.ext)"
        return """
        <draw:frame draw:name="Image\(index)" text:anchor-type="paragraph" svg:width="\(w)in" svg:height="\(h)in" draw:z-index="\(index)">\
        <draw:image xlink:href="\(path)" xlink:type="simple" xlink:show="embed" xlink:actuate="onLoad"/>\
        </draw:frame>
        """
    }

    /// Image size in inches, capped at 6" wide. Mirrors the DOCX sizing rules.
    private static func inchSize(for img: EmbeddedImageRef) -> (w: String, h: String) {
        let maxWidthInches = 6.0
        let defaultWidthInches = 4.0
        let defaultHeightInches = 3.0
        let formatter: (Double) -> String = { v in
            return String(format: "%.2f", v)
        }
        if let w = img.widthPx, let h = img.heightPx, w > 0, h > 0 {
            let widthInches = min(Double(w) / 96.0, maxWidthInches)
            let aspect = Double(h) / Double(w)
            let heightInches = widthInches * aspect
            return (formatter(widthInches), formatter(heightInches))
        }
        return (formatter(defaultWidthInches), formatter(defaultHeightInches))
    }
}

// MARK: - EPUB Converter

private struct HTMLToEPUBConverter {
    static func convert(_ note: NotesNote) -> Data {
        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        isoFormatter.timeZone = TimeZone(identifier: "UTC")

        // Build XHTML chapter content. Note HTML is HTML5-ish (unclosed <br>,
        // named entities); Apple Books parses chapters as XML and rejects that.
        let bodyContent: String
        if let html = note.htmlBody,
           let bodyStart = html.range(of: "<body>"),
           let bodyEnd = html.range(of: "</body>") {
            bodyContent = xhtmlifyHTMLFragment(String(html[bodyStart.upperBound..<bodyEnd.lowerBound]))
        } else {
            bodyContent = "<p>\(HTMLToXMLConverter.escapeXML(note.plaintext))</p>"
        }

        let chapterXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
        <head>
          <meta charset="UTF-8"/>
          <title>\(HTMLToXMLConverter.escapeXML(note.title))</title>
          <style>
            body { font-family: serif; line-height: 1.4; margin: 1em; }
            h1, h2, h3 { margin-top: 1em; }
          </style>
        </head>
        <body>
          \(bodyContent)
        </body>
        </html>
        """

        // OPF package document. urn:uuid: is only valid for actual UUIDs;
        // Core Data PKs use a separate URI so Apple Books does not reject the book.
        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="uid">\(epubIdentifier(for: note))</dc:identifier>
            <dc:title>\(HTMLToXMLConverter.escapeXML(note.title))</dc:title>
            <dc:language>en</dc:language>
            <dc:date>\(isoFormatter.string(from: note.creationDate))</dc:date>
            <meta property="dcterms:modified">\(isoFormatter.string(from: note.modificationDate))</meta>
          </metadata>
          <manifest>
            <item id="chapter1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
          </manifest>
          <spine>
            <itemref idref="chapter1"/>
          </spine>
        </package>
        """

        // Navigation document (required for EPUB 3)
        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="en" lang="en">
        <head>
          <meta charset="UTF-8"/>
          <title>Table of Contents</title>
        </head>
        <body>
          <nav epub:type="toc">
            <h1>Table of Contents</h1>
            <ol>
              <li><a href="chapter1.xhtml">\(HTMLToXMLConverter.escapeXML(note.title))</a></li>
            </ol>
          </nav>
        </body>
        </html>
        """

        // Container XML
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        let mimetypeData = Data("application/epub+zip".utf8)

        let entries: [ZIPArchive.Entry] = [
            // mimetype MUST be first, STORED, extra-field-free, ZIP 1.0, and
            // epoch-zero timestamp so the payload starts at offset 38 (OCF / Apple Books).
            .init(path: "mimetype", data: mimetypeData, compress: false, versionNeeded: 10, dosTime: 0, dosDate: 0),
            .init(path: "META-INF/container.xml", data: Data(containerXML.utf8), compress: true),
            .init(path: "OEBPS/content.opf", data: Data(opfXML.utf8), compress: true),
            .init(path: "OEBPS/nav.xhtml", data: Data(navXHTML.utf8), compress: true),
            .init(path: "OEBPS/chapter1.xhtml", data: Data(chapterXHTML.utf8), compress: true),
        ]

        return ZIPArchive.build(entries: entries)
    }

    /// Unique identifier for the OPF package. Prefer the note's ZIDENTIFIER UUID.
    static func epubIdentifier(for note: NotesNote) -> String {
        let raw = note.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if isUUID(raw) {
            return "urn:uuid:\(raw.lowercased())"
        }
        let safe = note.id.replacingOccurrences(of: "/", with: "-")
        return "urn:ane:note:\(safe)"
    }

    private static func isUUID(_ value: String) -> Bool {
        guard value.count == 36 else { return false }
        let pattern = "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    /// Make an HTML fragment well-formed enough for application/xhtml+xml.
    /// Closes HTML void tags and replaces &nbsp; (not defined in XML without a DTD).
    static func xhtmlifyHTMLFragment(_ html: String) -> String {
        var result = html.replacingOccurrences(of: "&nbsp;", with: "&#160;")
        let voids = "area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr"
        let pattern = "<(\(voids))(\\s[^>]*)?\\s*/?\\s*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return result
        }
        let ns = result as NSString
        let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let tag = ns.substring(with: match.range(at: 1)).lowercased()
            var attrs = ""
            if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
                attrs = ns.substring(with: match.range(at: 2))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if attrs.hasSuffix("/") {
                    attrs = String(attrs.dropLast()).trimmingCharacters(in: .whitespaces)
                }
            }
            let replacement = attrs.isEmpty ? "<\(tag) />" : "<\(tag) \(attrs) />"
            if let range = Range(match.range, in: result) {
                result.replaceSubrange(range, with: replacement)
            }
        }
        return result
    }
}
