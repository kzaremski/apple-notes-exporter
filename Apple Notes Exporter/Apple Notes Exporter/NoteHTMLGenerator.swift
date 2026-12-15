//
//  NoteHTMLGenerator.swift
//  Apple Notes Exporter
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  The approach for walking AttributeRun / ParagraphStyle protobuf fields
//  to produce HTML mirrors the generate_html logic in AppleNote.rb from
//  threeplanetssoftware's apple_cloud_notes_parser
//  (https://github.com/threeplanetssoftware/apple_cloud_notes_parser),
//  licensed under the MIT License. See Licenses/threeplanetssoftware-LICENSE.txt.
//  Independently reimplemented in Swift. Modifications (C) 2026 Konstantin
//  Zaremski, licensed under GPLv3.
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
import OSLog

// MARK: - Note Attachment Model

/// Lightweight attachment descriptor extracted from protobuf data
struct NoteAttachment {
    let id: String
    let typeUTI: String
    let filepath: String?
}

// MARK: - Note HTML Generator

/// Generates HTML from protobuf Note objects and handles inline attachment queries.
/// Extracted from AppleNotesDatabaseParser to work with the C parser backend.
class NoteHTMLGenerator {
    private let db: OpaquePointer?  // ane_db handle for C API calls

    init(database: OpaquePointer?) {
        self.db = database
    }

    // MARK: - Public API

    /// Generate HTML for a note from its raw gzipped protobuf data.
    /// Returns nil if decompression or protobuf parsing fails.
    func generateHTML(fromProtobufData data: Data) -> String? {
        guard let decompressed = data.gunzipped() else {
            Logger.noteQuery.error("Failed to decompress gzip data")
            return nil
        }

        do {
            let proto = try NoteStoreProto(serializedBytes: decompressed)
            guard proto.hasDocument, proto.document.hasNote else {
                Logger.noteQuery.error("Protobuf has no document/note")
                return nil
            }
            return generateHTML(from: proto.document.note)
        } catch {
            Logger.noteQuery.error("Failed to parse protobuf: \(error)")
            return nil
        }
    }

    /// Extract plaintext from gzipped protobuf data.
    func extractPlaintext(fromProtobufData data: Data) -> String? {
        guard let decompressed = data.gunzipped() else { return nil }

        do {
            let proto = try NoteStoreProto(serializedBytes: decompressed)
            guard proto.hasDocument, proto.document.hasNote else { return nil }
            return proto.document.note.noteText
        } catch {
            return nil
        }
    }

    /// Extract attachment info from gzipped protobuf data.
    func extractAttachments(fromProtobufData data: Data) -> [NoteAttachment] {
        guard let decompressed = data.gunzipped() else { return [] }

        do {
            let proto = try NoteStoreProto(serializedBytes: decompressed)
            guard proto.hasDocument, proto.document.hasNote else { return [] }
            return extractAttachments(from: proto.document.note)
        } catch {
            return []
        }
    }

    // MARK: - HTML Generation (from protobuf Note)

    /// Generates HTML from a protobuf Note. Internal rather than private so
    /// unit tests can feed it hand-built protobuf notes.
    func generateHTML(from note: Note) -> String {
        var html = "<html><body>"

        let text = note.noteText
        var currentPos = 0

        // Condense consecutive attribute runs with the same style. Color is
        // deliberately not part of isSameStyle: splitting runs on color would
        // repeat every b/i/u/s/a/h1/pre wrapper at each color boundary. Instead
        // each condensed run carries its color segments, rendered as innermost
        // spans inside the run's single set of wrappers.
        var condensedRuns: [(run: AttributeRun, colors: [ColorSegment])] = []
        var i = 0
        while i < note.attributeRun.count {
            let currentRun = note.attributeRun[i]
            var combinedLength = currentRun.length
            var colors: [ColorSegment] = []
            Self.appendColorSegment(&colors, utf16Length: Int(currentRun.length), css: Self.inlineStyle(for: currentRun))

            while i + 1 < note.attributeRun.count && isSameStyle(currentRun, note.attributeRun[i + 1]) {
                i += 1
                let nextRun = note.attributeRun[i]
                combinedLength += nextRun.length
                Self.appendColorSegment(&colors, utf16Length: Int(nextRun.length), css: Self.inlineStyle(for: nextRun))
            }

            if combinedLength != currentRun.length {
                var mergedRun = currentRun
                mergedRun.clearLength()
                mergedRun.length = combinedLength
                condensedRuns.append((run: mergedRun, colors: colors))
            } else {
                condensedRuns.append((run: currentRun, colors: colors))
            }

            i += 1
        }

        // Track list state with nesting support
        var listStack: [(type: Int32, indentLevel: Int32)] = []
        var currentListItemHTML = ""
        var inListItem = false

        for (run, colors) in condensedRuns {
            let length = Int(run.length)
            let utf16View = text.utf16
            let endPos = min(currentPos + length, utf16View.count)

            guard let startIndex = utf16View.index(utf16View.startIndex, offsetBy: currentPos, limitedBy: utf16View.endIndex),
                  let endIndex = utf16View.index(utf16View.startIndex, offsetBy: endPos, limitedBy: utf16View.endIndex) else {
                currentPos = endPos
                continue
            }

            let utf16Slice = utf16View[startIndex..<endIndex]
            var segment = String(utf16Slice) ?? ""

            // Determine list item properties
            var isListItem = false
            var listStyleType = ""
            var listTagName = ""
            var checkboxPrefix = ""
            var indentLevel: Int32 = 0
            var listType: Int32 = 0

            if run.hasParagraphStyle {
                let style = run.paragraphStyle
                indentLevel = style.indentAmount

                switch style.styleType {
                case 100: // Dotted list
                    isListItem = true
                    listStyleType = "disc"
                    listTagName = "ul"
                    listType = 100
                case 101: // Dashed list
                    isListItem = true
                    listStyleType = "square"
                    listTagName = "ul"
                    listType = 101
                case 102: // Numbered list
                    isListItem = true
                    listStyleType = "decimal"
                    listTagName = "ol"
                    listType = 102
                case 103: // Checkbox
                    isListItem = true
                    listStyleType = "none"
                    listTagName = "ul"
                    listType = 103
                    let checked = style.hasChecklist && style.checklist.done != 0
                    checkboxPrefix = checked ? "☑ " : "☐ "
                default:
                    break
                }
            }

            // Handle list nesting
            if isListItem {
                while !listStack.isEmpty && listStack.last!.indentLevel >= indentLevel &&
                      (listStack.last!.indentLevel > indentLevel || listStack.last!.type != listType) {
                    let closed = listStack.removeLast()
                    html += (closed.type == 102) ? "</ol>" : "</ul>"
                }

                while listStack.isEmpty || listStack.last!.indentLevel < indentLevel {
                    let newIndent = listStack.isEmpty ? 0 : listStack.last!.indentLevel + 1
                    if newIndent > indentLevel { break }

                    if listTagName == "ol" {
                        html += "<ol>"
                    } else {
                        if listStyleType == "square" {
                            html += "<ul style='list-style-type: square;'>"
                        } else if listStyleType == "none" {
                            html += "<ul style='list-style-type: none;'>"
                        } else {
                            html += "<ul>"
                        }
                    }
                    listStack.append((type: listType, indentLevel: newIndent))
                }
            } else {
                while !listStack.isEmpty {
                    let closed = listStack.removeLast()
                    html += (closed.type == 102) ? "</ol>" : "</ul>"
                }
            }

            // Handle list items
            if isListItem {
                // segment is raw plaintext from the note; escape it unless we're
                // about to replace it with attachment HTML below.
                var styledText = run.hasAttachmentInfo ? segment : Self.renderColoredText(segment, colors: colors)
                var openTags: [String] = []
                var closeTags: [String] = []

                if run.fontWeight == 1 || run.fontWeight == 3 { openTags.append("<b>"); closeTags.insert("</b>", at: 0) }
                if run.fontWeight == 2 || run.fontWeight == 3 { openTags.append("<i>"); closeTags.insert("</i>", at: 0) }
                if run.underlined != 0 { openTags.append("<u>"); closeTags.insert("</u>", at: 0) }
                if run.strikethrough != 0 { openTags.append("<s>"); closeTags.insert("</s>", at: 0) }
                if !run.link.isEmpty { openTags.append("<a href='\(sanitizeLinkHref(run.link))'>"); closeTags.insert("</a>", at: 0) }

                if run.hasAttachmentInfo {
                    styledText = processAttachmentRun(run: run)
                }

                let parts = styledText.components(separatedBy: "\n")
                for (partIndex, part) in parts.enumerated() {
                    let isLastPart = (partIndex == parts.count - 1)
                    if isLastPart && part.isEmpty { continue }

                    if !inListItem {
                        inListItem = true
                        currentListItemHTML = checkboxPrefix
                    }

                    if !part.isEmpty {
                        currentListItemHTML += openTags.joined() + part + closeTags.joined()
                    }

                    if !isLastPart {
                        html += "<li>" + currentListItemHTML + "</li>"
                        currentListItemHTML = ""
                        inListItem = false
                    }
                }
            } else {
                // Close pending list item
                if inListItem {
                    let hasContent = currentListItemHTML.trimmingCharacters(in: .whitespacesAndNewlines).count > 2
                    if hasContent { html += "<li>" + currentListItemHTML + "</li>" }
                    currentListItemHTML = ""
                    inListItem = false
                }

                // Non-list content
                var openTags: [String] = []
                var closeTags: [String] = []

                if run.hasParagraphStyle {
                    let style = run.paragraphStyle
                    switch style.styleType {
                    case 0: openTags.append("<h1>"); closeTags.insert("</h1>", at: 0)
                    case 1: openTags.append("<h2>"); closeTags.insert("</h2>", at: 0)
                    case 2: openTags.append("<h3>"); closeTags.insert("</h3>", at: 0)
                    case 4: openTags.append("<pre style='white-space: pre-wrap; font-family: monospace; background: #f5f5f5; padding: 8px; border-radius: 4px; margin: 4px 0;'>"); closeTags.insert("</pre>", at: 0)
                    default: break
                    }
                }

                if run.fontWeight == 1 || run.fontWeight == 3 { openTags.append("<b>"); closeTags.insert("</b>", at: 0) }
                if run.fontWeight == 2 || run.fontWeight == 3 { openTags.append("<i>"); closeTags.insert("</i>", at: 0) }
                if run.underlined != 0 { openTags.append("<u>"); closeTags.insert("</u>", at: 0) }
                if run.strikethrough != 0 { openTags.append("<s>"); closeTags.insert("</s>", at: 0) }
                if !run.link.isEmpty { openTags.append("<a href='\(sanitizeLinkHref(run.link))'>"); closeTags.insert("</a>", at: 0) }

                let renderedSegment: String
                if run.hasAttachmentInfo {
                    renderedSegment = processAttachmentRun(run: run)
                } else {
                    renderedSegment = Self.renderColoredText(segment, colors: colors)
                }

                html += openTags.joined() + renderedSegment.replacingOccurrences(of: "\n", with: "<br>") + closeTags.joined()
            }

            currentPos = endPos
        }

        // Close pending list items and lists
        if inListItem {
            let hasContent = currentListItemHTML.trimmingCharacters(in: .whitespacesAndNewlines).count > 2
            if hasContent { html += "<li>" + currentListItemHTML + "</li>" }
        }
        while !listStack.isEmpty {
            let closed = listStack.removeLast()
            html += (closed.type == 102) ? "</ol>" : "</ul>"
        }

        html += "</body></html>"
        return html
    }

    // MARK: - Attachment Processing

    /// Process an attachment run into HTML (marker spans or inline text)
    private func processAttachmentRun(run: AttributeRun) -> String {
        let typeUti = run.attachmentInfo.typeUti
        let attachmentId = run.attachmentInfo.attachmentIdentifier
        let safeId = attachmentId.htmlEscaped
        let safeUti = typeUti.htmlEscaped

        // Table marker
        if typeUti == "com.apple.notes.table" {
            return "<span data-attachment-id=\"\(safeId)\" data-attachment-type=\"\(safeUti)\">&#xFFFC;</span>"
        }
        // Image marker
        if typeUti.hasPrefix("public.image") || typeUti.hasPrefix("public.jpeg") ||
           typeUti.hasPrefix("public.png") || typeUti.hasPrefix("public.heic") {
            return "<span data-attachment-id=\"\(safeId)\" data-attachment-type=\"\(safeUti)\">&#xFFFC;</span>"
        }
        // Inline text attachments (hashtags, mentions, links, etc.)
        if typeUti.hasPrefix("com.apple.notes.inlinetextattachment") {
            if let inlineText = getInlineAttachmentText(uuid: attachmentId, typeUti: typeUti) {
                return inlineText
            }
            return ""
        }
        // All other file attachments
        return "<span data-attachment-id=\"\(safeId)\" data-attachment-type=\"\(safeUti)\">[File: \(safeUti)]</span>"
    }

    /// Sanitize a link href to block XSS via javascript:/data:/vbscript: URIs.
    /// Allows http(s), mailto, tel, ftp, sms, and Apple Notes internal links;
    /// everything else is replaced with "#". Also HTML-escapes the allowed URL.
    private func sanitizeLinkHref(_ link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let allowedSchemes = ["http://", "https://", "mailto:", "applenotes:", "tel:", "sms:", "ftp://"]
        if allowedSchemes.contains(where: { lower.hasPrefix($0) }) {
            return trimmed.htmlEscaped
        }
        return "#"
    }

    /// Query inline attachment text using the C parser API
    private func getInlineAttachmentText(uuid: String, typeUti: String) -> String? {
        guard let db = db else { return nil }

        let result = ane_fetch_inline_attachment(db, uuid)
        guard let att = result else { return nil }
        defer { ane_free_inline_attachment(att) }

        guard let altTextPtr = att.pointee.alt_text else { return nil }
        let altText = String(cString: altTextPtr)

        if let tokenPtr = att.pointee.token_identifier {
            let token = String(cString: tokenPtr)

            // A link to another note becomes a real anchor, so that
            // rewriteInternalLinks can retarget the href at the exported file
            // and the result is actually clickable. Emitted as plain text it
            // was only ever a bare applenotes: URL sitting in the output.
            if typeUti == "com.apple.notes.inlinetextattachment.link" {
                return "<a href=\"\(token.htmlEscaped)\">\(altText.htmlEscaped)</a>"
            }

            // Mentions point at people, not notes, so there is nothing to link
            // to. Keep the token visible rather than dropping information.
            if typeUti == "com.apple.notes.inlinetextattachment.mention" {
                return "\(altText) [\(token)]"
            }
        }

        return altText
    }

    // MARK: - Text Color and Highlights

    /// A stretch of a condensed run's text, measured in UTF-16 code units
    /// (the unit AttributeRun.length uses), and the inline CSS it carries.
    struct ColorSegment: Equatable {
        var utf16Length: Int
        var css: String?
    }

    /// Channels at or below this (out of 255) on all of R, G and B count as
    /// near-black, and at or above `nearWhiteThreshold` as near-white. Notes
    /// stores explicit black or white on pasted text, and emitting it would
    /// fight the export template (or a dark-mode reader), so both are treated
    /// as "default color" and dropped. This is a heuristic.
    static let nearBlackThreshold = 40
    static let nearWhiteThreshold = 235

    /// Light-mode palette for the Sequoia highlight styles (emphasis_style
    /// 1 through 5: purple, pink, orange, mint, blue). These are this
    /// project's own approximations chosen for legibility on a white page.
    /// They are not verified against Apple's rendering. Backgrounds use
    /// rgba() rather than 8-digit hex, which ENML and EPUB readers handle
    /// less reliably.
    static let emphasisPalette: [Int32: String] = [
        1: "color: #7A3EB1; background-color: rgba(175, 82, 222, 0.18)",
        2: "color: #C2185B; background-color: rgba(255, 45, 85, 0.15)",
        3: "color: #B35900; background-color: rgba(255, 149, 0, 0.20)",
        4: "color: #00796B; background-color: rgba(0, 199, 190, 0.18)",
        5: "color: #1565C0; background-color: rgba(0, 122, 255, 0.15)",
    ]

    /// Inline CSS for a run's font color or highlight, or nil when the run
    /// should render in the default color. A known emphasis style wins over
    /// an explicit font color; an unknown one is ignored.
    static func inlineStyle(for run: AttributeRun) -> String? {
        if run.hasAttachmentInfo { return nil }
        if run.hasEmphasisStyle, let emphasis = emphasisPalette[run.emphasisStyle] {
            return emphasis
        }
        guard run.hasColor else { return nil }
        return cssColor(run.color)
    }

    /// `color: #RRGGBB`, or `color: rgba(...)` for translucent colors. Nil for
    /// non-finite channels, fully transparent colors and near-black or
    /// near-white. Channels are clamped to 0...1.
    static func cssColor(_ color: Color) -> String? {
        func channel(_ value: Float) -> Int? {
            guard value.isFinite else { return nil }
            return Int((Double(min(max(value, 0), 1)) * 255).rounded())
        }
        guard let r = channel(color.red), let g = channel(color.green), let b = channel(color.blue) else {
            return nil
        }

        // A missing alpha means opaque, not transparent.
        var alpha = 1.0
        if color.hasAlpha {
            guard color.alpha.isFinite else { return nil }
            alpha = Double(min(max(color.alpha, 0), 1))
        }
        if alpha <= 0.01 { return nil }

        if max(r, g, b) <= nearBlackThreshold || min(r, g, b) >= nearWhiteThreshold {
            return nil
        }

        if alpha < 0.99 {
            // String(format:) without a locale always uses "." as the separator.
            return "color: rgba(\(r), \(g), \(b), \(String(format: "%.2f", alpha)))"
        }
        return String(format: "color: #%02X%02X%02X", r, g, b)
    }

    /// Append a color segment, merging it into the previous one when the CSS
    /// is identical. Comparing the quantized CSS strings absorbs float noise.
    static func appendColorSegment(_ segments: inout [ColorSegment], utf16Length: Int, css: String?) {
        let length = max(utf16Length, 0)
        if var last = segments.last, last.css == css {
            last.utf16Length += length
            segments[segments.count - 1] = last
        } else {
            segments.append(ColorSegment(utf16Length: length, css: css))
        }
    }

    /// HTML-escape a condensed run's text, wrapping each colored stretch in
    /// `<span style="...">`. Spans never contain a newline: the "\n" stays
    /// outside them, so the list-item split and the "\n" to `<br>` rewrite
    /// downstream always see balanced markup. Text with no color comes back
    /// exactly as `segment.htmlEscaped`.
    static func renderColoredText(_ segment: String, colors: [ColorSegment]) -> String {
        if colors.allSatisfy({ $0.css == nil }) { return segment.htmlEscaped }

        let utf16 = segment.utf16
        let total = utf16.count
        var result = ""
        var offset = 0
        for (index, color) in colors.enumerated() {
            guard offset < total else { break }
            // The last segment takes whatever remains, so no text is dropped
            // if the run lengths and the text disagree.
            let end = index == colors.count - 1 ? total : min(offset + color.utf16Length, total)
            let start = utf16.index(utf16.startIndex, offsetBy: offset)
            let stop = utf16.index(utf16.startIndex, offsetBy: end)
            // A boundary inside a surrogate pair cannot be decoded. Fall back
            // to uncolored text rather than losing characters.
            guard let piece = String(utf16[start..<stop]) else { return segment.htmlEscaped }
            let escaped = piece.htmlEscaped
            if let css = color.css {
                result += escaped
                    .components(separatedBy: "\n")
                    .map { $0.isEmpty ? $0 : "<span style=\"\(css)\">\($0)</span>" }
                    .joined(separator: "\n")
            } else {
                result += escaped
            }
            offset = end
        }
        return result
    }

    // MARK: - Helpers

    /// Check if two attribute runs have the same style (for merging)
    private func isSameStyle(_ run1: AttributeRun, _ run2: AttributeRun) -> Bool {
        if run1.hasAttachmentInfo || run2.hasAttachmentInfo { return false }
        if run1.fontWeight != run2.fontWeight { return false }
        if run1.underlined != run2.underlined { return false }
        if run1.strikethrough != run2.strikethrough { return false }
        if run1.link != run2.link { return false }
        if run1.hasParagraphStyle != run2.hasParagraphStyle { return false }
        if run1.hasParagraphStyle && run2.hasParagraphStyle {
            if run1.paragraphStyle.styleType != run2.paragraphStyle.styleType { return false }
            if run1.paragraphStyle.indentAmount != run2.paragraphStyle.indentAmount { return false }
        }
        return true
    }

    /// Extract attachment info from protobuf Note
    private func extractAttachments(from note: Note) -> [NoteAttachment] {
        var attachments: [NoteAttachment] = []
        for run in note.attributeRun where run.hasAttachmentInfo {
            let info = run.attachmentInfo
            attachments.append(NoteAttachment(
                id: info.attachmentIdentifier,
                typeUTI: info.typeUti,
                filepath: nil
            ))
        }
        return attachments
    }
}
