//
//  AnytypeExportTests.swift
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

final class AnytypeExportTests: XCTestCase {

    // 2023-11-14T22:13:20Z
    private let created = Date(timeIntervalSince1970: 1_700_000_000)
    // One minute later.
    private let modified = Date(timeIntervalSince1970: 1_700_000_060)

    private func note(title: String = "Test", html: String?) -> NotesNote {
        NotesNote(
            id: "test-note",
            title: title,
            plaintext: "",
            htmlBody: html,
            creationDate: created,
            modificationDate: modified,
            folderId: "folder",
            accountId: "account",
            attachments: []
        )
    }

    /// The lines between the two `---` fences, fences excluded.
    private func frontMatterLines(_ output: String) -> [String] {
        let lines = output.components(separatedBy: "\n")
        guard lines.first == "---",
              let close = lines.dropFirst().firstIndex(of: "---") else {
            XCTFail("no front matter in:\n\(output)")
            return []
        }
        return Array(lines[1..<close])
    }

    /// Everything after the closing fence.
    private func body(_ output: String) -> String {
        let lines = output.components(separatedBy: "\n")
        guard let close = lines.dropFirst().firstIndex(of: "---") else { return output }
        return lines[(close + 1)...].joined(separator: "\n")
    }

    // MARK: - Front matter

    func test_frontMatter_fullMetadata_inFixedOrder() {
        let header = AnytypeMarkdown.frontMatter(
            created: created, modified: modified,
            folderPath: "Work/Projects/2024", accountName: "iCloud"
        )
        XCTAssertEqual(header, """
            ---
            created: 2023-11-14T22:13:20Z
            modified: 2023-11-14T22:14:20Z
            tags: ["Work", "Projects", "2024"]
            folder: "Work \u{203A} Projects \u{203A} 2024"
            account: "iCloud"
            ---

            """)
    }

    func test_output_startsWithFrontMatter_closedBeforeTheTitle() {
        let output = note(html: "<html><body><p>Keep</p></body></html>")
            .toAnytypeMarkdown(folderPath: "Notes", accountName: "Fixture")

        XCTAssertTrue(output.hasPrefix("---\n"))
        let lines = output.components(separatedBy: "\n")
        let close = lines.dropFirst().firstIndex(of: "---")
        let heading = lines.firstIndex { $0.hasPrefix("# ") }
        XCTAssertNotNil(close)
        XCTAssertNotNil(heading)
        if let close, let heading {
            XCTAssertLessThan(close, heading)
        }
        XCTAssertEqual(body(output), "\n# Test\n\nKeep\n")
    }

    func test_nilFolderAndAccount_omitTheirKeys() {
        // MCP get_note renders without a folder or account. Empty keys
        // (`tags: []`, `folder:`) must not appear.
        for (folder, account) in [(nil, nil), ("", ""), ("  ", " \n")] as [(String?, String?)] {
            let lines = frontMatterLines(
                note(html: "<p>x</p>").toAnytypeMarkdown(folderPath: folder, accountName: account)
            )
            XCTAssertEqual(lines, [
                "created: 2023-11-14T22:13:20Z",
                "modified: 2023-11-14T22:14:20Z",
            ])
        }
    }

    func test_neverWritesTitleTypeOrIdKeys() {
        let lines = frontMatterLines(
            note(title: "Title", html: "<p>x</p>").toAnytypeMarkdown(folderPath: "A/B", accountName: "Acc")
        )
        for line in lines {
            for key in ["title:", "type:", "Object type:", "id:"] {
                XCTAssertFalse(line.hasPrefix(key), "unexpected key in \(line)")
            }
        }
    }

    // MARK: - Dates

    func test_dates_areUTCRegardlessOfTheDefaultTimeZone() {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }

        var stamps: [String] = []
        for zone in ["America/Los_Angeles", "Asia/Tokyo"] {
            NSTimeZone.default = TimeZone(identifier: zone)!
            stamps.append(AnytypeMarkdown.isoTimestamp(created))
        }
        XCTAssertEqual(stamps, ["2023-11-14T22:13:20Z", "2023-11-14T22:13:20Z"])
    }

    // MARK: - Tags and folder

    func test_tags_splitFolderLevels() {
        let tags = AnytypeMarkdown.folderTags("Work/Projects/2024")
        XCTAssertEqual(tags, ["Work", "Projects", "2024"])
        XCTAssertFalse(tags.contains { $0.contains("/") })
    }

    func test_tags_dropEmptySegmentsAndDuplicates() {
        XCTAssertEqual(AnytypeMarkdown.folderTags("/A//B/A/"), ["A", "B"])
        XCTAssertEqual(AnytypeMarkdown.folderTags(nil), [])
    }

    func test_tags_dropFileLikeSegments_butFolderKeepsThem() {
        XCTAssertEqual(AnytypeMarkdown.folderTags("Archive/notes.txt"), ["Archive"])
        // A dot that is not a known extension is just part of a name.
        XCTAssertEqual(AnytypeMarkdown.folderTags("v1.2"), ["v1.2"])

        let lines = frontMatterLines(
            note(html: "<p>x</p>").toAnytypeMarkdown(folderPath: "Archive/notes.txt", accountName: nil)
        )
        XCTAssertTrue(lines.contains("tags: [\"Archive\"]"), "\(lines)")
        XCTAssertTrue(lines.contains("folder: \"Archive \u{203A} notes.txt\""), "\(lines)")
    }

    // MARK: - YAML escaping

    func test_yamlQuoted_escapesQuotesBackslashesAndControls() {
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted("Bob's \"Mac\"\nX"), #""Bob's \"Mac\"\nX""#)
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted(#"a\b"#), #""a\\b""#)
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted("Q1: Plans"), #""Q1: Plans""#)
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted("tab\there"), #""tab\there""#)
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted("bell\u{7}"), #""bell\u0007""#)
        XCTAssertEqual(AnytypeMarkdown.yamlQuoted("line\u{2028}sep"), #""line\u2028sep""#)
    }

    func test_escapedAccount_cannotEndTheFrontMatterEarly() {
        let output = note(html: "<p>x</p>")
            .toAnytypeMarkdown(folderPath: "F", accountName: "evil\n---\ntitle: x")
        let lines = frontMatterLines(output)
        XCTAssertEqual(lines.count, 5, "\(lines)")
        XCTAssertTrue(lines.contains(#"account: "evil\n---\ntitle: x""#), "\(lines)")
    }

    // MARK: - Title heading

    func test_title_isPrependedWhenTheBodyHasNoHeading() {
        let output = note(title: "Groceries", html: "<p>Milk</p>").toAnytypeMarkdown()
        XCTAssertEqual(body(output), "\n# Groceries\n\nMilk\n")
    }

    func test_title_existingH1IsKeptNotDuplicated() {
        let output = note(title: "Groceries", html: "<h1>Groceries</h1><p>Milk</p>").toAnytypeMarkdown()
        XCTAssertEqual(output.components(separatedBy: "# Groceries").count - 1, 1, output)
        XCTAssertTrue(body(output).hasPrefix("\n# Groceries\n"), output)
    }

    func test_title_firstLineMatchingTheTitleIsPromoted() {
        let output = note(title: "Groceries", html: "<div>Groceries<br>Milk</div>").toAnytypeMarkdown()
        XCTAssertEqual(body(output), "\n# Groceries\nMilk\n")
    }

    func test_title_blankTitleAddsNoBareHeading() {
        for title in ["", "   "] {
            let output = note(title: title, html: "<p>Milk</p>").toAnytypeMarkdown()
            XCTAssertFalse(output.contains("# "), output)
            XCTAssertEqual(body(output), "\nMilk\n")
        }
    }

    func test_emptyNote_isFrontMatterAndTitleOnly() {
        let output = note(title: "Empty", html: nil).toAnytypeMarkdown()
        XCTAssertEqual(body(output), "\n# Empty\n")
    }

    // MARK: - Link destinations

    func test_relativeLinks_arePercentEncoded() {
        let html = #"<p><a href="Note (Attachments)/a b.pdf">a b.pdf</a></p>"#
        let output = note(html: html).toAnytypeMarkdown()
        XCTAssertTrue(output.contains("[a b.pdf](Note%20%28Attachments%29/a%20b.pdf)"), output)
    }

    func test_relativeLinks_apostropheIsEncoded() {
        let html = #"<p><a href="Bob's list (Attachments)/x.pdf">x.pdf</a></p>"#
        let output = note(html: html).toAnytypeMarkdown()
        XCTAssertTrue(output.contains("[x.pdf](Bob%27s%20list%20%28Attachments%29/x.pdf)"), output)
    }

    func test_schemeAndAlreadyEncodedLinks_areUnchanged() {
        XCTAssertEqual(
            AnytypeMarkdown.encodeLinkDestinations(inHTML: #"<a href="https://example.com/a b">x</a>"#),
            #"<a href="https://example.com/a b">x</a>"#
        )
        XCTAssertEqual(
            AnytypeMarkdown.encodeLinkDestinations(inHTML: #"<a href="mailto:me@example.com">x</a>"#),
            #"<a href="mailto:me@example.com">x</a>"#
        )
        XCTAssertEqual(
            AnytypeMarkdown.encodeLinkDestinations(inHTML: #"<a href="Note%20%28Attachments%29/a.pdf">x</a>"#),
            #"<a href="Note%20%28Attachments%29/a.pdf">x</a>"#
        )
    }

    func test_plainMarkdown_isUntouchedByTheLinkFix() {
        // Guards the parity baselines: only Anytype output changes.
        let html = #"<p><a href="Note (Attachments)/a b.pdf">a b.pdf</a></p>"#
        XCTAssertEqual(note(html: html).toMarkdown(), "[a b.pdf](Note (Attachments)/a b.pdf)")
    }

    // MARK: - Plumbing

    func test_enumPlumbing() {
        XCTAssertEqual(ExportFormat.anytype.fileExtension, "md")
        XCTAssertEqual(ExportFormat.anytype.cliToken, "anytype")
        XCTAssertEqual(ExportFormat.anytype.displayName, "Anytype")
        XCTAssertEqual(ExportFormat(cliString: "anytype"), .anytype)
        XCTAssertEqual(ExportFormat(cliString: "ANYTYPE"), .anytype)
        XCTAssertEqual(ExportFormat(cliString: ExportFormat.anytype.cliToken), .anytype)
        XCTAssertEqual(ExportFormat(cliString: "md"), .markdown, "md must keep meaning Markdown")
        XCTAssertFalse(ExportFormat.anytype.isBinaryFormat)
        XCTAssertFalse(ExportFormat.anytype.hasOptionsSheet)
        XCTAssertFalse(ExportFormat.anytype.supportsConcatenation)
        let reason = ExportFormat.anytype.concatenationUnavailableReason
        XCTAssertNotNil(reason)
        XCTAssertFalse(reason?.contains("packaged") ?? true)
    }

    func test_tileSitsRightAfterMarkdown() {
        let all = ExportFormat.allCases
        let markdown = all.firstIndex(of: .markdown)
        XCTAssertNotNil(markdown)
        if let markdown {
            XCTAssertEqual(all[markdown + 1], .anytype)
        }
    }

    func test_generateExportTextContent_passesFolderAndAccount() {
        let output = generateExportTextContent(
            for: note(html: "<p>x</p>"), format: .anytype,
            folderName: "Work/Projects", accountName: "iCloud"
        )
        let lines = frontMatterLines(output)
        XCTAssertTrue(lines.contains(#"tags: ["Work", "Projects"]"#), "\(lines)")
        XCTAssertTrue(lines.contains(#"account: "iCloud""#), "\(lines)")
    }
}
