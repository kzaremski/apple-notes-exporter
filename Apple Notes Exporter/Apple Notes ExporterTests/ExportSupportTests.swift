//
//  ExportSupportTests.swift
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
import ImageIO
@testable import Apple_Notes_Exporter

final class ExportSupportTests: XCTestCase {

    // MARK: - HTML entity decoding

    func test_htmlDecoded_decodesNamedDecimalAndHexadecimalEntities() {
        XCTAssertEqual(
            "Tom &amp; Jerry: &lt;example&gt; &quot;quoted&quot; &#169; &#x1F600;".htmlDecoded,
            "Tom & Jerry: <example> \"quoted\" © 😀"
        )
    }

    func test_htmlDecoded_decodesOneEscapingLayer() {
        XCTAssertEqual("&amp;amp;".htmlDecoded, "&amp;")
    }

    // MARK: - sanitizeExportFilename
    //
    // Contract: produce a string safe to use as a single filesystem path
    // component. Don't assert specific replacement choices (e.g. that "/"
    // becomes "_") since that's implementation; assert the output is safe
    // and that clean inputs are preserved.

    private static let forbiddenInFilenames: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\n", "\r"]

    private func assertNoForbiddenCharacters(_ s: String, file: StaticString = #file, line: UInt = #line) {
        for ch in s where Self.forbiddenInFilenames.contains(ch) {
            XCTFail("filename '\(s)' contains forbidden character \(ch)", file: file, line: line)
        }
    }

    func test_sanitizeExportFilename_removesPathSeparators() {
        assertNoForbiddenCharacters(sanitizeExportFilename("a/b\\c"))
    }

    func test_sanitizeExportFilename_removesIllegalCharacters() {
        assertNoForbiddenCharacters(sanitizeExportFilename("note: <\"why?\"> *test*|x"))
    }

    func test_sanitizeExportFilename_preservesCleanInput() {
        let input = "My Vacation Notes 2026"
        XCTAssertEqual(sanitizeExportFilename(input), input)
    }

    func test_sanitizeExportFilename_emptyInputReturnsEmpty() {
        XCTAssertTrue(sanitizeExportFilename("").isEmpty)
    }

    func test_sanitizeExportFilename_removesNewlinesAndControlChars() {
        assertNoForbiddenCharacters(sanitizeExportFilename("hello\nworld\rsuffix"))
    }

    func test_sanitizeExportFilename_preservesAlphanumericAndCommonPunctuation() {
        // After sanitization, normal note-title characters (letters, numbers,
        // spaces, hyphens, parens, accented chars) should still be present.
        let result = sanitizeExportFilename("Trip to Paris (2026) - rough notes, résumé")
        XCTAssertTrue(result.contains("Trip"))
        XCTAssertTrue(result.contains("Paris"))
        XCTAssertTrue(result.contains("(2026)"))
        XCTAssertTrue(result.contains("résumé"))
    }

    // MARK: - splitExportFilename

    func test_splitExportFilename_basicCase() {
        let (name, ext) = splitExportFilename("note.md")
        XCTAssertEqual(name, "note")
        XCTAssertEqual(ext, "md")
    }

    func test_splitExportFilename_multipleDotsUsesLast() {
        let (name, ext) = splitExportFilename("my.test.file.pdf")
        XCTAssertEqual(name, "my.test.file")
        XCTAssertEqual(ext, "pdf")
    }

    func test_splitExportFilename_noExtension() {
        let (name, ext) = splitExportFilename("README")
        XCTAssertEqual(name, "README")
        XCTAssertEqual(ext, "")
    }

    func test_splitExportFilename_leadingDotIsNotExtension() {
        // Hidden files: ".gitignore" should be treated as a filename, not as extension "gitignore".
        let (name, ext) = splitExportFilename(".gitignore")
        XCTAssertEqual(name, ".gitignore")
        XCTAssertEqual(ext, "")
    }

    // MARK: - relativePathFromSource

    func test_relativePath_sameDirectory() {
        let result = relativePathFromSource("iCloud/Notes/A.md", toTarget: "iCloud/Notes/B.md")
        XCTAssertEqual(result, "B.md")
    }

    func test_relativePath_siblingFolder() {
        let result = relativePathFromSource("iCloud/Work/A.md", toTarget: "iCloud/Personal/B.md")
        XCTAssertEqual(result, "../Personal/B.md")
    }

    func test_relativePath_acrossAccounts() {
        let result = relativePathFromSource("iCloud/Folder/A.md", toTarget: "OnMyMac/Other/B.md")
        XCTAssertEqual(result, "../../OnMyMac/Other/B.md")
    }

    func test_relativePath_targetInDeeperFolder() {
        let result = relativePathFromSource("iCloud/A.md", toTarget: "iCloud/Subfolder/B.md")
        XCTAssertEqual(result, "Subfolder/B.md")
    }

    func test_relativePath_targetInShallowerFolder() {
        let result = relativePathFromSource("iCloud/Subfolder/A.md", toTarget: "iCloud/B.md")
        XCTAssertEqual(result, "../B.md")
    }

    // MARK: - rewriteInternalLinks

    // Apple Notes IDs are UUID-like; the rewrite regex requires at least 8
    // hex/dash characters after `applenotes:note/`. Use realistic test IDs.

    func test_rewriteInternalLinks_basicSingleLink() {
        let id = "1d1d6543-df39-9275-9a7a-827db983efc0"
        let map = [id: "iCloud/Notes/Target.md"]
        let html = #"<a href="applenotes:note/\#(id)?ownerIdentifier=foo">Target</a>"#
        let result = rewriteInternalLinks(
            html: html,
            currentNoteRelativePath: "iCloud/Notes/Source.md",
            noteIdToRelativePath: map
        )
        XCTAssertTrue(result.contains("Target.md"), "Expected rewritten URL, got: \(result)")
        XCTAssertFalse(result.contains("applenotes:note"), "Expected applenotes: URL to be replaced")
    }

    func test_rewriteInternalLinks_unknownUUIDLeftAlone() {
        let knownID = "1d1d6543-df39-9275-9a7a-827db983efc0"
        let unknownID = "deadbeef-0000-0000-0000-000000000000"
        let map = [knownID: "Notes/Target.md"]
        let html = #"<a href="applenotes:note/\#(unknownID)?x=y">Other</a>"#
        let result = rewriteInternalLinks(
            html: html,
            currentNoteRelativePath: "Notes/Source.md",
            noteIdToRelativePath: map
        )
        // Unknown ID stays as-is (browsers will fail to follow it but at least we don't lose info).
        XCTAssertTrue(result.contains("applenotes:note/\(unknownID)"))
    }

    func test_rewriteInternalLinks_emptyMapNoOp() {
        let id = "1d1d6543-df39-9275-9a7a-827db983efc0"
        let html = #"<a href="applenotes:note/\#(id)?x=y">x</a>"#
        let result = rewriteInternalLinks(html: html, currentNoteRelativePath: "x.md", noteIdToRelativePath: [:])
        XCTAssertEqual(result, html)
    }

    func test_rewriteInternalLinks_noApplenotesURIsNoOp() {
        let html = #"<a href="https://example.com">External</a>"#
        let map = ["1d1d6543-df39-9275-9a7a-827db983efc0": "Other.md"]
        let result = rewriteInternalLinks(html: html, currentNoteRelativePath: "x.md", noteIdToRelativePath: map)
        XCTAssertEqual(result, html)
    }

    func test_rewriteInternalLinks_looksUpUUIDNotCoreDataPK() {
        let pk = "42"
        let uuid = "1d1d6543-df39-9275-9a7a-827db983efc0"
        let map = [
            pk: "iCloud/Notes/Target.md",
            uuid: "iCloud/Notes/Target.md"
        ]
        let html = "<a href='applenotes:note/\(uuid)?ownerIdentifier=foo'>Target</a>"
        let result = rewriteInternalLinks(
            html: html,
            currentNoteRelativePath: "iCloud/Notes/Source.md",
            noteIdToRelativePath: map
        )
        XCTAssertTrue(result.contains("Target.md"), "Expected UUID lookup, got: \(result)")
        XCTAssertFalse(result.contains("applenotes:note"))
    }

    func test_buildExportFolderPath_missingFolderUsesAccountNotesFolder() {
        let notesFolder = NotesFolder(id: "10", name: "Notes", parentId: "1", accountId: "1")
        let lookup = ["10": notesFolder]
        let path = buildExportFolderPath(folderId: "", folderLookup: lookup, accountId: "1")
        XCTAssertEqual(path, "Notes")
    }

    func test_buildExportFolderPath_missingFolderWithoutAccountStillNotes() {
        let path = buildExportFolderPath(folderId: "missing", folderLookup: [:], accountId: nil)
        XCTAssertEqual(path, "Notes")
        XCTAssertNotEqual(path, "Unknown Folder")
    }

    func test_rewriteInternalLinks_uuidCaseDiffersBetweenLinkAndDatabase() {
        // Real data: ZIDENTIFIER is stored uppercase, but Apple writes the
        // UUID lowercase into the applenotes: link. A case-sensitive lookup
        // silently leaves the link unrewritten.
        let stored = "634112D0-8C76-435A-9EC5-1436D955EF53"
        let map = [stored: "iCloud/Notes/Viviana.md"]
        let html = "Viviana [applenotes:note/\(stored.lowercased())?ownerIdentifier=_9e42932ef6]"

        let result = rewriteInternalLinks(
            html: html,
            currentNoteRelativePath: "iCloud/Work/Source.md",
            noteIdToRelativePath: map
        )
        XCTAssertFalse(result.contains("applenotes:note"), "link should be rewritten, got: \(result)")
        XCTAssertTrue(result.contains("Viviana.md"))
    }

    func test_rewriteInternalLinks_multipleLinks() {
        let id1 = "1d1d6543-df39-9275-9a7a-827db983efc0"
        let id2 = "2e2e7654-ef40-a386-ab8b-938ec094f0d1"
        let map = [
            id1: "Folder/A.md",
            id2: "Folder/B.md"
        ]
        let html = #"<a href="applenotes:note/\#(id1)?x=1">A</a> and <a href="applenotes:note/\#(id2)?x=2">B</a>"#
        let result = rewriteInternalLinks(
            html: html,
            currentNoteRelativePath: "Folder/Source.md",
            noteIdToRelativePath: map
        )
        XCTAssertTrue(result.contains("A.md"))
        XCTAssertTrue(result.contains("B.md"))
        XCTAssertFalse(result.contains("applenotes:note"))
    }

    // MARK: - detectFileExtension (magic bytes)

    func test_detectFileExtension_jpeg() {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        XCTAssertEqual(detectFileExtension(from: data), "jpg")
    }

    func test_detectFileExtension_png() {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(detectFileExtension(from: data), "png")
    }

    func test_detectFileExtension_pdf() {
        let data = Data([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x37])  // %PDF-1.7
        XCTAssertEqual(detectFileExtension(from: data), "pdf")
    }

    func test_detectFileExtension_gif() {
        let data = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])  // GIF89a
        XCTAssertEqual(detectFileExtension(from: data), "gif")
    }

    func test_detectFileExtension_heic() {
        // ftyp header at offset 4
        let data = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])
        XCTAssertEqual(detectFileExtension(from: data), "heic")
    }

    func test_detectFileExtension_unknownReturnsNil() {
        let data = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x00, 0x00, 0x00])
        XCTAssertNil(detectFileExtension(from: data))
    }

    func test_detectFileExtension_tooShortReturnsNil() {
        XCTAssertNil(detectFileExtension(from: Data([0xFF, 0xD8])))
    }

    // MARK: - filterFileAttachments

    func test_filterFileAttachments_keepsImageAttachments() {
        let kept = NotesAttachment(id: "1", typeUTI: "public.jpeg", filename: "photo.jpg")
        XCTAssertEqual(filterFileAttachments([kept]).count, 1)
    }

    func test_filterFileAttachments_dropsTables() {
        let table = NotesAttachment(id: "1", typeUTI: "com.apple.notes.table", filename: nil)
        XCTAssertTrue(filterFileAttachments([table]).isEmpty)
    }

    func test_filterFileAttachments_dropsInlineHashtags() {
        let tag = NotesAttachment(id: "1", typeUTI: "com.apple.notes.inlinehashtagattachment", filename: nil)
        XCTAssertTrue(filterFileAttachments([tag]).isEmpty)
    }

    func test_filterFileAttachments_dropsInlineMentions() {
        let mention = NotesAttachment(id: "1", typeUTI: "com.apple.notes.inlinementionattachment", filename: nil)
        XCTAssertTrue(filterFileAttachments([mention]).isEmpty)
    }

    func test_filterFileAttachments_dropsInlineTextAttachmentSubtypes() {
        // Should match prefix com.apple.notes.inlinetextattachment.
        let calc = NotesAttachment(id: "1", typeUTI: "com.apple.notes.inlinetextattachment.calculate.result", filename: nil)
        XCTAssertTrue(filterFileAttachments([calc]).isEmpty)
    }

    func test_filterFileAttachments_dropsURLs() {
        let link = NotesAttachment(id: "1", typeUTI: "public.url", filename: nil)
        XCTAssertTrue(filterFileAttachments([link]).isEmpty)
    }

    func test_filterFileAttachments_keepsDrawings() {
        // Drawings should NOT be filtered — they have fallback images that should export.
        let drawing = NotesAttachment(id: "1", typeUTI: "com.apple.drawing.2", filename: nil)
        XCTAssertEqual(filterFileAttachments([drawing]).count, 1)
    }

    func test_filterFileAttachments_mixedSet() {
        let attachments = [
            NotesAttachment(id: "1", typeUTI: "public.jpeg", filename: "img.jpg"),
            NotesAttachment(id: "2", typeUTI: "com.apple.notes.table", filename: nil),
            NotesAttachment(id: "3", typeUTI: "public.pdf", filename: "doc.pdf"),
            NotesAttachment(id: "4", typeUTI: "public.url", filename: nil),
        ]
        let result = filterFileAttachments(attachments)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(Set(result.map { $0.id }), ["1", "3"])
    }

    // MARK: - matchingFolderIds

    private func folder(_ id: String, name: String, parent: String? = nil) -> NotesFolder {
        NotesFolder(id: id, name: name, parentId: parent, accountId: "1")
    }

    func test_matchingFolderIds_exactNameIncludesDescendants() {
        let folders = [
            folder("10", name: "Recipes"),
            folder("11", name: "Soups", parent: "10"),
            folder("12", name: "Work"),
            folder("13", name: "Recipe Book"),
        ]
        XCTAssertEqual(matchingFolderIds(filter: "Recipes", folders: folders), ["10", "11"])
        XCTAssertEqual(matchingFolderIds(filter: "Work", folders: folders), ["12"])
        XCTAssertTrue(matchingFolderIds(filter: "Rec", folders: folders).isEmpty)
    }

    func test_matchingFolderIds_containsModeAndNoDescendants() {
        let folders = [
            folder("10", name: "Recipes"),
            folder("11", name: "Soups", parent: "10"),
            folder("13", name: "Recipe Book"),
        ]
        XCTAssertEqual(
            matchingFolderIds(filters: ["Rec"], folders: folders, matchContains: true, includeDescendants: false),
            ["10", "13"]
        )
        XCTAssertEqual(
            matchingFolderIds(filters: ["Recipes"], folders: folders, matchContains: false, includeDescendants: false),
            ["10"]
        )
    }

    func test_matchingFolderIds_multiSelectUnion() {
        let folders = [
            folder("10", name: "Recipes"),
            folder("12", name: "Work"),
        ]
        XCTAssertEqual(
            matchingFolderIds(filters: ["Recipes", "Work"], folders: folders),
            ["10", "12"]
        )
        XCTAssertEqual(
            matchingFolderIds(filters: ["10,12"], folders: folders, includeDescendants: false),
            ["10", "12"]
        )
    }

    func test_selectedNotes_unionAndRecentlyDeleted() {
        let live = NotesNote(
            id: "1", title: "A", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "10", accountId: "1", attachments: [], isDeleted: false
        )
        let trash = NotesNote(
            id: "2", title: "B", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "10", accountId: "1", attachments: [], isDeleted: true
        )
        let other = NotesNote(
            id: "3", title: "C", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "12", accountId: "1", attachments: [], isDeleted: false
        )
        let all = [live, trash, other]

        let onlyLive = selectedNotes(from: all, folderIds: [], noteIds: [], includeDeleted: false, selectAllTrash: false)
        XCTAssertEqual(Set(onlyLive.map(\.id)), ["1", "3"])

        let trashOnly = applyNoteSelection(
            notes: all, folders: [folder("10", name: "Work")],
            folderFilters: ["Recently Deleted"], matchContains: false,
            includeSubfolders: true, includeDeleted: false, noteIds: []
        )
        XCTAssertEqual(trashOnly.map(\.id), ["2"])

        let union = applyNoteSelection(
            notes: all, folders: [folder("12", name: "Work")],
            folderFilters: ["Work"], matchContains: false,
            includeSubfolders: true, includeDeleted: false, noteIds: ["1"]
        )
        XCTAssertEqual(Set(union.map(\.id)), ["1", "3"])
    }

    func test_attachmentExportLocation_sharedDumpIsRelativeToNote() {
        let root = URL(fileURLWithPath: "/tmp/export")
        let noteDir = root.appendingPathComponent("iCloud/Notes")
        let loc = attachmentExportLocation(
            sharedDump: true,
            outputRoot: root,
            noteDirectory: noteDir,
            noteBaseName: "Foo",
            filename: "img.png"
        )
        XCTAssertTrue(loc.directory.path.hasSuffix("Attachments/iCloud/Notes/Foo"))
        XCTAssertTrue(loc.relativePath.contains("Attachments/"))
        XCTAssertTrue(loc.relativePath.hasSuffix("img.png"))
        XCTAssertFalse(loc.relativePath.hasPrefix("/"))
    }

    func test_matchingFolderIds_exactIdIncludesDescendants() {
        let folders = [
            folder("10", name: "Recipes"),
            folder("11", name: "Soups", parent: "10"),
            folder("13", name: "Broth", parent: "11"),
        ]
        XCTAssertEqual(matchingFolderIds(filter: "10", folders: folders), ["10", "11", "13"])
        XCTAssertEqual(matchingFolderIds(filter: "11", folders: folders), ["11", "13"])
    }

    func test_matchingFolderIds_unknownReturnsEmpty() {
        let folders = [folder("10", name: "Recipes")]
        XCTAssertTrue(matchingFolderIds(filter: "nope", folders: folders).isEmpty)
        XCTAssertTrue(matchingFolderIds(filter: "  ", folders: folders).isEmpty)
    }

    // MARK: - Hidden folder filters

    func test_hiddenFolderFilters_acceptIdsOnly() {
        let shown = [folder("10", name: "Work")]
        let hidden = [folder("15", name: "Old"), folder("16", name: "Old Child", parent: "15")]

        XCTAssertEqual(hiddenFolderFilters(filters: ["15"], folders: shown, hiddenFolders: hidden), ["15"])
        // By name a hidden folder is not reachable, and a shown folder wins.
        XCTAssertTrue(hiddenFolderFilters(filters: ["Old"], folders: shown, hiddenFolders: hidden).isEmpty)
        XCTAssertTrue(hiddenFolderFilters(filters: ["10", "Recently Deleted"], folders: shown,
                                          hiddenFolders: hidden).isEmpty)

        // A hidden id is never "unknown"; a hidden name still is.
        XCTAssertTrue(unmatchedFolderFilters(filters: ["15"], folders: shown, hiddenFolders: hidden).isEmpty)
        XCTAssertEqual(unmatchedFolderFilters(filters: ["15"], folders: shown), ["15"])
        XCTAssertEqual(unmatchedFolderFilters(filters: ["Old"], folders: shown, hiddenFolders: hidden), ["Old"])
    }

    func test_applyNoteSelection_hiddenFolderIdSelectsItsDeletedNotes() {
        let shown = [folder("10", name: "Work")]
        let hidden = [folder("15", name: "Old"), folder("16", name: "Old Child", parent: "15")]
        func note(_ id: String, folderId: String, deleted: Bool) -> NotesNote {
            NotesNote(
                id: id, title: id, plaintext: "", htmlBody: nil,
                creationDate: Date(), modificationDate: Date(),
                folderId: folderId, accountId: "1", attachments: [], isDeleted: deleted
            )
        }
        let notes = [
            note("live", folderId: "10", deleted: false),
            note("old", folderId: "15", deleted: true),
            note("old-child", folderId: "16", deleted: true),
            note("other-trash", folderId: "99", deleted: true),
        ]
        func select(includeDeleted: Bool, subfolders: Bool = true) -> Set<String> {
            Set(applyNoteSelection(
                notes: notes, folders: shown, folderFilters: ["15"], matchContains: false,
                includeSubfolders: subfolders, includeDeleted: includeDeleted, noteIds: [],
                hiddenFolders: hidden
            ).map(\.id))
        }
        XCTAssertEqual(select(includeDeleted: true), ["old", "old-child"])
        XCTAssertEqual(select(includeDeleted: true, subfolders: false), ["old"])
        // Callers reject this case up front; the selection alone must still
        // never return deleted notes without includeDeleted.
        XCTAssertTrue(select(includeDeleted: false).allSatisfy { !$0.hasPrefix("old") })
    }

    func test_hiddenFolderFilterMessage_namesTheRemedy() {
        let one = hiddenFolderFilterMessage(["15"], remedy: "Add --include-deleted")
        XCTAssertTrue(one.hasPrefix("Folder '15' is hidden"), one)
        XCTAssertTrue(one.contains("its notes"), one)
        XCTAssertTrue(one.hasSuffix("Add --include-deleted to select them."), one)
        let two = hiddenFolderFilterMessage(["15", "16"], remedy: "Set include_deleted")
        XCTAssertTrue(two.hasPrefix("Folders '15', '16' are hidden"), two)
        XCTAssertTrue(two.contains("their notes"), two)
    }

    // MARK: - listedFolderName

    func test_listedFolderName_deletedNotesShowRecentlyDeleted() {
        let lookup = ["10": folder("10", name: "Work")]
        func note(folderId: String, deleted: Bool) -> NotesNote {
            NotesNote(
                id: "1", title: "A", plaintext: "", htmlBody: nil,
                creationDate: Date(), modificationDate: Date(),
                folderId: folderId, accountId: "1", attachments: [], isDeleted: deleted
            )
        }
        XCTAssertEqual(listedFolderName(for: note(folderId: "10", deleted: false), folderLookup: lookup), "Work")
        XCTAssertNil(listedFolderName(for: note(folderId: "99", deleted: false), folderLookup: lookup))
        // A note in a hidden folder: the folder is not in the lookup at all.
        XCTAssertEqual(listedFolderName(for: note(folderId: "15", deleted: true), folderLookup: lookup),
                       recentlyDeletedFolderName)
        // A note marked deleted in a folder that is still shown.
        XCTAssertEqual(listedFolderName(for: note(folderId: "10", deleted: true), folderLookup: lookup),
                       recentlyDeletedFolderName)
        // Same name MCP get_note and the export directory use.
        XCTAssertEqual(
            buildExportFolderPath(folderId: "15", folderLookup: lookup, accountId: "1", isDeleted: true),
            listedFolderName(for: note(folderId: "15", deleted: true), folderLookup: lookup))
    }

    // MARK: - HTML folder indexes

    func test_writeHTMLFolderIndex_listsNotesAndSubfolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-index-\(UUID().uuidString)")
        let recipes = root.appendingPathComponent("Recipes")
        let soups = recipes.appendingPathComponent("Soups")
        try FileManager.default.createDirectory(at: soups, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try "<p>Chili</p>".write(to: recipes.appendingPathComponent("Chili.html"), atomically: true, encoding: .utf8)
        try "<p>Broth</p>".write(to: soups.appendingPathComponent("Broth.html"), atomically: true, encoding: .utf8)

        try writeHTMLFolderIndexes(underRoot: root)

        let recipesIndex = try String(contentsOf: recipes.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(recipesIndex.contains(htmlFolderIndexMarker))
        XCTAssertTrue(recipesIndex.contains("Chili.html"))
        XCTAssertTrue(recipesIndex.contains("Soups/index.html"))

        let soupsIndex = try String(contentsOf: soups.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(soupsIndex.contains("Broth.html"))
    }

    func test_generateUniqueExportFilename_reservesIndexHtml() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-index-name-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let name = generateUniqueExportFilename(baseName: "index", extension: "html", inDirectory: dir)
        XCTAssertNotEqual(name.lowercased(), "index.html")
        XCTAssertTrue(name.hasSuffix(".html"))
    }

    // MARK: - Sync manifest history

    func test_syncManifest_oldJSONWithoutHistoryStillLoads() throws {
        let json = """
        {
          "version": 1,
          "lastSync": 1700000000,
          "notes": {
            "1": {
              "modificationDate": 1700000000,
              "exportedPath": "iCloud/Notes/A.md",
              "attachmentPaths": []
            }
          }
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let manifest = try decoder.decode(SyncManifest.self, from: Data(json.utf8))
        XCTAssertTrue(manifest.history.isEmpty)
        XCTAssertEqual(manifest.notes["1"]?.exportedPath, "iCloud/Notes/A.md")
    }

    func test_syncManifest_recordsAddedUpdatedDeletedAsFileDiff() {
        var manifest = SyncManifest.empty()
        manifest.recordExport(noteId: "1", modificationDate: Date(), exportedPath: "iCloud/Notes/A.md")
        manifest.recordExport(noteId: "2", modificationDate: Date(), exportedPath: "iCloud/Work/B.md")

        let pruned = manifest.pruneDeleted(presentNoteIds: ["1"])
        XCTAssertEqual(pruned.map(\.noteId), ["2"])

        manifest.appendRun(SyncManifest.SyncRun(
            timestamp: Date(),
            added: [SyncManifest.HistoryItem(noteId: "1", path: "iCloud/Notes/A.md")],
            updated: [],
            deleted: [SyncManifest.HistoryItem(noteId: "2", path: "iCloud/Work/B.md")]
        ))

        XCTAssertEqual(manifest.history.count, 1)
        XCTAssertEqual(manifest.history[0].added.map(\.path), ["iCloud/Notes/A.md"])
        XCTAssertEqual(manifest.history[0].deleted.map(\.path), ["iCloud/Work/B.md"])
        XCTAssertNil(manifest.notes["2"])
    }

    func test_syncManifestTracker_classifiesAddedVsUpdated() async {
        var seed = SyncManifest.empty()
        seed.recordExport(noteId: "1", modificationDate: Date(), exportedPath: "Notes/A.md")
        let tracker = SyncManifestTracker(manifest: seed)

        await tracker.recordExport(noteId: "1", modificationDate: Date(), exportedPath: "Notes/A.md")
        await tracker.recordExport(noteId: "2", modificationDate: Date(), exportedPath: "Notes/B.md")
        await tracker.finishRun(pruned: [])

        let manifest = await tracker.getManifest()
        XCTAssertEqual(manifest.history.last?.updated.map(\.noteId), ["1"])
        XCTAssertEqual(manifest.history.last?.added.map(\.noteId), ["2"])
        XCTAssertEqual(manifest.history.last?.deleted, [])
    }

    func test_syncManifest_saveLoadRoundtripsHistory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var manifest = SyncManifest.empty()
        manifest.recordExport(noteId: "1", modificationDate: Date(timeIntervalSince1970: 1_700_000_000), exportedPath: "iCloud/Notes/A.md")
        manifest.appendRun(SyncManifest.SyncRun(
            timestamp: Date(timeIntervalSince1970: 1_700_000_100),
            added: [SyncManifest.HistoryItem(noteId: "1", path: "iCloud/Notes/A.md")],
            updated: [],
            deleted: [SyncManifest.HistoryItem(noteId: "9", path: "iCloud/Notes/Old.md")]
        ))
        try manifest.save(to: dir)

        let loaded = try XCTUnwrap(SyncManifest.load(from: dir))
        XCTAssertEqual(loaded.notes["1"]?.exportedPath, "iCloud/Notes/A.md")
        XCTAssertEqual(loaded.history.count, 1)
        XCTAssertEqual(loaded.history[0].added.first?.path, "iCloud/Notes/A.md")
        XCTAssertEqual(loaded.history[0].deleted.first?.path, "iCloud/Notes/Old.md")
    }

    func test_syncManifest_historyDropsOldestOverCap() {
        var manifest = SyncManifest.empty()
        for i in 0..<(SyncManifest.maxHistoryRuns + 3) {
            manifest.appendRun(SyncManifest.SyncRun(
                timestamp: Date(timeIntervalSince1970: TimeInterval(i)),
                added: [SyncManifest.HistoryItem(noteId: "\(i)", path: "Notes/\(i).md")],
                updated: [],
                deleted: []
            ))
        }
        XCTAssertEqual(manifest.history.count, SyncManifest.maxHistoryRuns)
        XCTAssertEqual(manifest.history.first?.added.first?.noteId, "3")
        XCTAssertEqual(manifest.history.last?.added.first?.noteId, "\(SyncManifest.maxHistoryRuns + 2)")
    }

    // MARK: - Notes database path resolution

    func test_resolvedFilePath_expandsTildeToAbsolute() {
        let resolved = resolvedFilePath("~/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite")
        XCTAssertFalse(resolved.contains("~"))
        XCTAssertTrue(resolved.hasPrefix("/"))
        XCTAssertTrue(resolved.hasSuffix("/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite"))
        XCTAssertEqual(resolved, defaultNotesDatabasePath())
    }

    func test_userHomeDirectoryPath_isAbsolute() {
        let home = userHomeDirectoryPath()
        XCTAssertTrue(home.hasPrefix("/"))
        XCTAssertFalse(home.contains("~"))
    }

    func test_buildInternalLinkPathMap_reservesIndexHtml() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-linkmap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let note = NotesNote(
            id: "1",
            title: "index",
            plaintext: "body",
            htmlBody: nil,
            creationDate: Date(),
            modificationDate: Date(),
            folderId: "f",
            accountId: "a",
            attachments: []
        )
        let map = buildInternalLinkPathMap(
            allNotes: [note],
            notesWithPaths: [(note: note, folderURL: dir)],
            outputRoot: dir,
            format: .html,
            addDatePrefix: false,
            dateFormat: "yyyy-MM-dd",
            existingManifest: nil
        )
        guard let rel = map["1"] else {
            return XCTFail("expected a path mapping for the note")
        }
        XCTAssertNotEqual((rel as NSString).lastPathComponent.lowercased(), "index.html")
    }

    func test_buildInternalLinkPathMap_titlesDifferingOnlyByCaseDoNotShareAFile() throws {
        // "Art" and "art" are one file on the default (case-insensitive) macOS volume,
        // so the second note would silently overwrite the first.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-linkmap-case-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func makeNote(_ id: String, _ title: String) -> NotesNote {
            NotesNote(
                id: id, title: title, plaintext: "body", htmlBody: nil,
                creationDate: Date(), modificationDate: Date(),
                folderId: "f", accountId: "a", attachments: []
            )
        }
        let notes = [makeNote("1", "Art"), makeNote("2", "art"), makeNote("3", "ART")]
        let map = buildInternalLinkPathMap(
            allNotes: notes,
            notesWithPaths: notes.map { (note: $0, folderURL: dir) },
            outputRoot: dir,
            format: .markdown,
            addDatePrefix: false,
            dateFormat: "yyyy-MM-dd",
            existingManifest: nil
        )
        let keys = notes.compactMap { map[$0.id].map(exportFilenameKey) }
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys).count, 3, "case-only title differences must not share a file: \(map)")
    }

    func test_buildInternalLinkPathMap_reservesNamesOfUnchangedManifestEntries() throws {
        // Regression: names were reserved only among this run's notes, so in
        // sync mode a new note titled like an unchanged, already exported one
        // was handed the same filename and overwrote that note's file.
        let root = try makeTempDirectory()
        let folder = root.appendingPathComponent("Account/Folder")
        let manifest = SyncManifest(lastSync: Date(), notes: [
            "old": SyncManifest.SyncedNoteEntry(
                modificationDate: Date(), exportedPath: "Account/Folder/title.md", attachmentPaths: []
            )
        ])
        let newNote = NotesNote(
            id: "new", title: "Title", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "f", accountId: "a", attachments: []
        )

        let map = buildInternalLinkPathMap(
            allNotes: [newNote],
            notesWithPaths: [(note: newNote, folderURL: folder)],
            outputRoot: root,
            format: .markdown,
            addDatePrefix: false,
            dateFormat: "yyyy-MM-dd",
            existingManifest: manifest
        )

        XCTAssertEqual(map["old"], "Account/Folder/title.md")
        XCTAssertEqual(map["new"], "Account/Folder/Title (2).md")
    }

    func test_buildInternalLinkPathMap_reexportedNoteKeepsItsRecordedPath() throws {
        // A changed note is written back to its manifest path, even after a
        // rename, so links to it must resolve there and not to a new name.
        let root = try makeTempDirectory()
        let folder = root.appendingPathComponent("Account/Folder")
        let manifest = SyncManifest(lastSync: Date(), notes: [
            "x": SyncManifest.SyncedNoteEntry(
                modificationDate: Date(), exportedPath: "Account/Folder/Old Title.md", attachmentPaths: []
            )
        ])
        var renamed = NotesNote(
            id: "x", title: "New Title", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "f", accountId: "a", attachments: []
        )
        renamed.identifier = "AAAAAAAA-0000-0000-0000-000000000001"
        var unchanged = NotesNote(
            id: "y", title: "Other", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "f", accountId: "a", attachments: []
        )
        unchanged.identifier = "AAAAAAAA-0000-0000-0000-000000000002"
        var withUnchanged = manifest
        withUnchanged.notes["y"] = SyncManifest.SyncedNoteEntry(
            modificationDate: Date(), exportedPath: "Account/Folder/Other.md", attachmentPaths: []
        )

        let map = buildInternalLinkPathMap(
            allNotes: [renamed, unchanged],
            notesWithPaths: [(note: renamed, folderURL: folder)],
            outputRoot: root,
            format: .markdown,
            addDatePrefix: false,
            dateFormat: "yyyy-MM-dd",
            existingManifest: withUnchanged
        )

        XCTAssertEqual(map["x"], "Account/Folder/Old Title.md")
        XCTAssertEqual(map[renamed.identifier], "Account/Folder/Old Title.md")
        XCTAssertEqual(map[unchanged.identifier], "Account/Folder/Other.md",
                       "links by UUID to an unchanged note must resolve to its existing file")
    }

    func test_buildInternalLinkPathMap_doesNotTakeTheNameOfAFileOnDisk() throws {
        // Regression: in a sync, names were checked only against the
        // manifest, and the export writes to the pre-allocated name without
        // checking the disk, so a file the manifest did not create (for
        // example a hand-written one) was overwritten.
        let root = try makeTempDirectory()
        let folder = root.appendingPathComponent("Account/Folder")
        try writeFile("Account/Folder/Title.html", under: root)
        let note = NotesNote(
            id: "n", title: "Title", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: "f", accountId: "a", attachments: []
        )

        for manifest in [nil, SyncManifest.empty(format: .html)] {
            let map = buildInternalLinkPathMap(
                allNotes: [note],
                notesWithPaths: [(note: note, folderURL: folder)],
                outputRoot: root,
                format: .html,
                addDatePrefix: false,
                dateFormat: "yyyy-MM-dd",
                existingManifest: manifest,
                avoidFilesOnDisk: true
            )
            XCTAssertEqual(map["n"], "Account/Folder/Title (2).html", "manifest: \(String(describing: manifest))")
        }
    }

    func test_exportFilenameKey_ignoresCaseAndUnicodeNormalization() {
        XCTAssertEqual(exportFilenameKey("Art.md"), exportFilenameKey("art.md"))
        XCTAssertEqual(exportFilenameKey("Caf\u{00E9}.md"), exportFilenameKey("Cafe\u{0301}.md"))
        XCTAssertNotEqual(exportFilenameKey("Art.md"), exportFilenameKey("Art (2).md"))
    }

    // MARK: - defaultNotesFolder / localized default folder

    private func note(_ id: String, folder: String, account: String = "1") -> NotesNote {
        NotesNote(
            id: id, title: "Note \(id)", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(),
            folderId: folder, accountId: account, attachments: []
        )
    }

    func test_buildExportFolderPath_defaultFolderMarkerBeatsLocalizedName() {
        // A German library: the default folder is "Notizen", so a name match on
        // "Notes" would miss it and invent an English folder that isn't there.
        let localized = NotesFolder(
            id: "10", name: "Notizen", parentId: nil, accountId: "1",
            identifier: "DefaultFolder-CloudKit"
        )
        let other = NotesFolder(id: "11", name: "Arbeit", parentId: nil, accountId: "1")
        let lookup = ["10": localized, "11": other]

        let path = buildExportFolderPath(folderId: "", folderLookup: lookup, accountId: "1")
        XCTAssertEqual(path, "Notizen")
    }

    func test_buildExportFolderPath_defaultFolderOfOtherAccountIsNotBorrowed() {
        let theirs = NotesFolder(
            id: "10", name: "Notes", parentId: nil, accountId: "2",
            identifier: "DefaultFolder-CloudKit"
        )
        let path = buildExportFolderPath(folderId: "", folderLookup: ["10": theirs], accountId: "1")
        XCTAssertEqual(path, "Notes", "should fall back, not reuse another account's folder")
    }

    func test_buildExportFolderPath_resolutionIsStableAcrossCalls() {
        // Dictionary iteration order is not stable, so a library with more than
        // one marked folder must still resolve the same way every run or the
        // sync manifest thrashes.
        var lookup: [String: NotesFolder] = [:]
        for id in ["30", "10", "20"] {
            lookup[id] = NotesFolder(
                id: id, name: "Notes \(id)", parentId: nil, accountId: "1",
                identifier: "DefaultFolder-CloudKit"
            )
        }
        let results = (0..<20).map { _ in
            buildExportFolderPath(folderId: "", folderLookup: lookup, accountId: "1")
        }
        XCTAssertEqual(Set(results).count, 1, "expected one stable answer, got \(Set(results))")
    }

    func test_buildExportFolderPath_nestedFolderKeepsFullPath() {
        let parent = NotesFolder(id: "10", name: "Recipes", parentId: nil, accountId: "1")
        let child = NotesFolder(id: "11", name: "Soups", parentId: "10", accountId: "1")
        let path = buildExportFolderPath(
            folderId: "11", folderLookup: ["10": parent, "11": child], accountId: "1"
        )
        XCTAssertEqual(path, "Recipes/Soups")
    }

    func test_buildExportFolderPath_cyclicParentChainTerminates() {
        // A self-parenting ZPARENT would otherwise spin forever.
        let a = NotesFolder(id: "10", name: "A", parentId: "11", accountId: "1")
        let b = NotesFolder(id: "11", name: "B", parentId: "10", accountId: "1")
        let path = buildExportFolderPath(
            folderId: "10", folderLookup: ["10": a, "11": b], accountId: "1"
        )
        XCTAssertFalse(path.isEmpty)
    }

    // MARK: - single file destination

    func test_concatenatedExportURL_usesTheFileTheUserNamed() {
        let named = URL(fileURLWithPath: "/tmp/out/My Notes.md")
        XCTAssertEqual(concatenatedExportURL(destination: named, format: .markdown), named)
    }

    func test_concatenatedExportURL_fallsBackToDefaultNameInADirectory() {
        let dir = URL(fileURLWithPath: "/tmp/out")
        XCTAssertEqual(
            concatenatedExportURL(destination: dir, format: .markdown).lastPathComponent,
            "\(concatenatedFileBaseName).md"
        )
    }

    func test_concatenatedExportURL_containingFolderIsNeverTheFileItself() {
        // Regression: the app used the destination as the directory to write
        // attachments and folder paths into. When the user named a file, that
        // created a folder called "Exported Notes.md" holding the whole tree,
        // and the final write then failed against the folder sitting in its
        // place. Whichever form the destination takes, the directory to work in
        // is the resolved file's parent, never the file path.
        for destination in [URL(fileURLWithPath: "/tmp/out/My Notes.md"),
                            URL(fileURLWithPath: "/tmp/out")] {
            let resolved = concatenatedExportURL(destination: destination, format: .markdown)
            let workingDirectory = resolved.deletingLastPathComponent()
            XCTAssertEqual(workingDirectory.path, "/tmp/out")
            XCTAssertNotEqual(workingDirectory, resolved)
        }
    }

    func test_concatenatedExportURL_ignoresAnExtensionForADifferentFormat() {
        // A name left over from a previous format is not the file to write.
        let stale = URL(fileURLWithPath: "/tmp/out/My Notes.md")
        XCTAssertEqual(
            concatenatedExportURL(destination: stale, format: .txt).lastPathComponent,
            "\(concatenatedFileBaseName).txt"
        )
    }

    func test_supportsConcatenation_excludesPackagedFormatsAndAnytype() {
        let blocked = ExportFormat.allCases.filter { !$0.supportsConcatenation }
        XCTAssertEqual(Set(blocked), Set([.pdf, .pdfVector, .docx, .odt, .epub, .anytype]))
        XCTAssertEqual(ExportFormat.allCases.filter(\.supportsConcatenation).count, 12)
        for format in blocked {
            XCTAssertNotNil(format.concatenationUnavailableReason, format.rawValue)
        }
    }

    // MARK: - ENEX / ENML

    private func enexNote(html: String, title: String = "Note") -> NotesNote {
        NotesNote(
            id: "1", title: title, plaintext: "", htmlBody: html,
            creationDate: Date(timeIntervalSince1970: 1_400_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
            folderId: "10", accountId: "1", attachments: []
        )
    }

    /// A 1x1 PNG, so the converter has real bytes to hash and encode.
    private static let onePixelPNG =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    func test_enex_movesEmbeddedImagesIntoResources() {
        let html = "<html><body><p>Before</p><img src=\"data:image/png;base64,\(Self.onePixelPNG)\" alt=\"x\"><p>After</p></body></html>"
        let enex = enexNote(html: html).toENEX()

        XCTAssertTrue(enex.contains("<resource>"), "image should become a resource")
        XCTAssertTrue(enex.contains("<en-media"), "content should reference the resource")
        XCTAssertFalse(enex.contains("data:image"), "no base64 should remain inline in the content")
        XCTAssertTrue(enex.contains("<mime>image/png</mime>"))
    }

    func test_enex_enMediaHashMatchesResourceBytes() throws {
        let html = "<body><img src=\"data:image/png;base64,\(Self.onePixelPNG)\"></body>"
        let enex = enexNote(html: html).toENEX()

        let hashes = matches(in: enex, pattern: #"<en-media[^>]*hash="([0-9a-f]{32})""#)
        XCTAssertEqual(hashes.count, 1)

        // The hash must be the MD5 of the decoded bytes, not of the base64.
        let payloads = matches(in: enex, pattern: #"<data encoding="base64">\s*([A-Za-z0-9+/=\s]+?)\s*</data>"#)
        XCTAssertEqual(payloads.count, 1)
        let raw = try XCTUnwrap(Data(base64Encoded: payloads[0].replacingOccurrences(of: "\n", with: "")))
        XCTAssertEqual(raw, Data(base64Encoded: Self.onePixelPNG))
    }

    func test_enex_stripsAttributesENMLDoesNotAllow() {
        // %coreattrs; in enml2.dtd is style and title only; class and id are not there.
        let html = "<body><div class=\"x\" id=\"y\" style=\"color:red\">Text</div></body>"
        let enex = enexNote(html: html).toENEX()
        XCTAssertFalse(enex.contains("class="))
        XCTAssertFalse(enex.contains("id="))
        XCTAssertTrue(enex.contains("style="), "style is permitted and should survive")
    }

    func test_enex_balancesUnclosedTags() {
        // The note HTML nests its own <html><body> inside the wrapper's, which
        // leaves elements open once the body span is taken.
        let html = "<body><div><p>Unclosed"
        let enex = enexNote(html: html).toENEX()
        let content = try? XCTUnwrap(enex.range(of: "<![CDATA["))
        XCTAssertNotNil(content)
        XCTAssertEqual(count(of: "<div", in: enex), count(of: "</div>", in: enex))
        XCTAssertEqual(count(of: "<p", in: enex), count(of: "</p>", in: enex))
    }

    func test_enex_escapesCDATATerminator() {
        let html = "<body><p>a ]]> b</p></body>"
        let enex = enexNote(html: html).toENEX()
        // Exactly one CDATA section may close the content element.
        XCTAssertTrue(enex.contains("]]]]><![CDATA[>"), "the terminator must be split")
    }

    func test_enex_declaresExport3AndDropsDisallowedElements() {
        let html = "<html><head><title>T</title><style>p{color:red}</style></head><body><script>evil()</script><p>Keep</p></body></html>"
        let enex = enexNote(html: html).toENEX()
        XCTAssertTrue(enex.contains("evernote-export3.dtd"))
        XCTAssertFalse(enex.contains("<script"))
        XCTAssertFalse(enex.contains("<style"))
        XCTAssertFalse(enex.contains("evil()"), "script contents must go, not just the tag")
        XCTAssertFalse(enex.contains("<title>T</title>"), "head contents must not leak into the body")
        XCTAssertTrue(enex.contains("Keep"))
    }

    // MARK: - Attachment export

    /// A repository that answers exactly what a test asks it to, including by
    /// failing. The shipped `MockNotesRepository` returns fixed data and an
    /// empty gallery, which cannot express these cases.
    private final class FakeNotesRepository: NotesRepository {
        var attachments: [String: Data] = [:]
        var filenames: [String: String] = [:]
        var galleries: [String: [GalleryChild]] = [:]
        var failingIds: Set<String> = []

        struct Missing: Error {}

        func fetchAttachment(id: String) async throws -> Data {
            if failingIds.contains(id) { throw Missing() }
            guard let data = attachments[id] else { throw Missing() }
            return data
        }
        func fetchAttachmentFilename(id: String) async -> String? { filenames[id] }
        func fetchGalleryChildren(galleryId: String, accountId: String?) async throws -> [GalleryChild] {
            if failingIds.contains(galleryId) { throw Missing() }
            return galleries[galleryId] ?? []
        }

        func fetchAccounts() async throws -> [NotesAccount] { [] }
        func fetchFolders() async throws -> [NotesFolder] { [] }
        func fetchNotes(includeDeleted: Bool) async throws -> [NotesNote] { [] }
        func generateHTML(forNoteId noteId: String) async throws -> String { "" }
        func processAttachmentHTML(
            _ html: String, attachments: [NotesAttachment], attachmentPaths: [String: String],
            exportDirectory: String?, embedImages: Bool, linkEmbeddedImages: Bool
        ) async -> String { html }
        func fetchHierarchy(sortBy: NoteSortOption, foldersOnTop: Bool) async throws -> NotesHierarchy {
            NotesHierarchy.build(accounts: [], folders: [], notes: [], sortBy: sortBy, foldersOnTop: foldersOnTop)
        }
        func invalidateCache() {}
    }

    private func exportAttachments(
        _ attachments: [NotesAttachment],
        repository: FakeNotesRepository,
        into root: URL,
        sharedFolder: Bool = false
    ) async throws -> AttachmentExportResult {
        try await exportNoteAttachments(
            attachments,
            toDirectory: root,
            outputRoot: root,
            noteBaseName: "My Note",
            noteTitle: "My Note",
            creationDate: Date(timeIntervalSince1970: 1_400_000_000),
            modificationDate: Date(timeIntervalSince1970: 1_400_000_000),
            sharedAttachmentsFolder: sharedFolder,
            repository: repository
        )
    }

    func test_attachments_galleryIsExpandedIntoItsChildren() async throws {
        // Regression: the CLI copy had no gallery branch, so it asked the parser
        // for the container's bytes -- which by design has none -- and every
        // gallery in a CLI, MCP or Shortcuts export silently lost its images.
        let root = try makeTempDirectory()
        let repo = FakeNotesRepository()
        let png = try XCTUnwrap(Data(base64Encoded: Self.onePixelPNG))
        repo.galleries["gal-1"] = [
            GalleryChild(id: "child-1", data: png, filename: "one.png", uti: "public.png"),
            GalleryChild(id: "child-2", data: png, filename: "two.png", uti: "public.png")
        ]

        let result = try await exportAttachments(
            [NotesAttachment(id: "gal-1", typeUTI: "com.apple.notes.gallery", filename: nil)],
            repository: repo, into: root
        )

        XCTAssertEqual(result.failures, 0)
        // Both children, plus the container aliased to the first so the note's
        // own markup resolves.
        XCTAssertEqual(result.paths.count, 3)
        XCTAssertEqual(result.paths["gal-1"], result.paths["child-1"])
        for id in ["child-1", "child-2"] {
            let path = try XCTUnwrap(result.paths[id])
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
                "\(id) was not written"
            )
        }
    }

    func test_attachments_collidingNamesWithoutExtensionDoNotEndInADot() async throws {
        let root = try makeTempDirectory()
        let repo = FakeNotesRepository()
        repo.attachments = ["a": Data("a".utf8), "b": Data("b".utf8)]
        repo.filenames = ["a": "noext", "b": "noext"]

        let result = try await exportAttachments(
            [NotesAttachment(id: "a", typeUTI: "public.data", filename: nil),
             NotesAttachment(id: "b", typeUTI: "public.data", filename: nil)],
            repository: repo, into: root
        )

        let second = try XCTUnwrap(result.paths["b"])
        XCTAssertFalse(second.hasSuffix("."), "collision suffix left a trailing dot: \(second)")
        XCTAssertTrue(second.hasSuffix("noext (2).bin"), second)
    }

    func test_attachments_extensionIsSniffedWhenUTIAndFilenameAreBothAbsent() async throws {
        // The CLI copy lacked this and wrote .bin for a perfectly good PNG.
        let root = try makeTempDirectory()
        let repo = FakeNotesRepository()
        repo.attachments = ["a": try XCTUnwrap(Data(base64Encoded: Self.onePixelPNG))]

        let result = try await exportAttachments(
            [NotesAttachment(id: "a", typeUTI: "public.item", filename: nil)],
            repository: repo, into: root
        )

        XCTAssertTrue(try XCTUnwrap(result.paths["a"]).hasSuffix(".png"))
    }

    func test_attachments_oneFailureDoesNotCostTheOthers() async throws {
        let root = try makeTempDirectory()
        let repo = FakeNotesRepository()
        repo.attachments = ["good": Data("ok".utf8)]
        repo.filenames = ["good": "good.txt"]
        repo.failingIds = ["bad"]

        let result = try await exportAttachments(
            [NotesAttachment(id: "bad", typeUTI: "public.data", filename: "bad.bin"),
             NotesAttachment(id: "good", typeUTI: "public.data", filename: nil)],
            repository: repo, into: root
        )

        XCTAssertEqual(result.failures, 1)
        XCTAssertNil(result.paths["bad"])
        XCTAssertNotNil(result.paths["good"], "a later attachment must still be exported")
        // The CLI reported nothing at all for a failed attachment, even with -v.
        XCTAssertEqual(result.events.filter { $0.severity == .warning }.count, 1)
    }

    func test_attachments_sharedFolderPathsAreRelativeToTheNote() async throws {
        let root = try makeTempDirectory()
        let repo = FakeNotesRepository()
        repo.attachments = ["a": Data("x".utf8)]
        repo.filenames = ["a": "doc.pdf"]

        let shared = try await exportAttachments(
            [NotesAttachment(id: "a", typeUTI: "com.adobe.pdf", filename: nil)],
            repository: repo, into: root, sharedFolder: true
        )
        let beside = try await exportAttachments(
            [NotesAttachment(id: "a", typeUTI: "com.adobe.pdf", filename: nil)],
            repository: repo, into: root, sharedFolder: false
        )

        XCTAssertTrue(try XCTUnwrap(shared.paths["a"]).contains("Attachments/"), shared.paths["a"] ?? "")
        XCTAssertTrue(try XCTUnwrap(beside.paths["a"]).contains("(Attachments)"), beside.paths["a"] ?? "")
    }

    // MARK: - Prune safety

    func test_prune_isSkippedEntirelyWhenTheLibraryCouldNotBeRead() {
        // Regression: a failed library read was collapsed into an empty set,
        // so pruning judged "deleted from Apple Notes" against this run's
        // selection and removed the exported files of every unselected note.
        XCTAssertNil(prunePresentNoteIds(libraryNoteIds: nil, selectedNoteIds: ["a", "b"]))
    }

    func test_prune_judgesAgainstTheWholeLibraryNotTheSelection() {
        let present = prunePresentNoteIds(
            libraryNoteIds: ["a", "b", "c"],
            selectedNoteIds: ["a"]
        )
        // "b" and "c" were not exported this run but still exist, so they must
        // be counted present or their files would be deleted.
        XCTAssertEqual(present, ["a", "b", "c"])
    }

    func test_prune_includesSelectedNotesMissingFromTheLibrarySnapshot() {
        let present = prunePresentNoteIds(libraryNoteIds: ["a"], selectedNoteIds: ["b"])
        XCTAssertEqual(present, ["a", "b"])
    }

    func test_prune_isSkippedWhenTheLibraryReadComesBackEmpty() {
        // An empty read is far likelier to be a failed or truncated one than a
        // library with every note deleted, and trusting it would delete every
        // exported file. The selection alone must not stand in for the library.
        XCTAssertNil(prunePresentNoteIds(libraryNoteIds: [], selectedNoteIds: ["a"]))
    }

    // MARK: - Selection refresh

    private func refreshNote(
        _ id: String, title: String = "T", modified: TimeInterval = 0,
        folder: String = "f", account: String = "a", deleted: Bool = false
    ) -> NotesNote {
        var note = NotesNote(
            id: id, title: title, plaintext: "", htmlBody: nil,
            creationDate: Date(timeIntervalSince1970: 0),
            modificationDate: Date(timeIntervalSince1970: modified),
            folderId: folder, accountId: account, attachments: []
        )
        note.isDeleted = deleted
        return note
    }

    func test_refreshSelection_dropsMissingAndUsesFreshRows() {
        let stale = [refreshNote("1", title: "Old", modified: 1), refreshNote("2")]
        let library = [refreshNote("1", title: "New", modified: 2), refreshNote("3")]

        let result = refreshSelection(stale, from: library)

        XCTAssertEqual(result.map(\.id), ["1"], "a note gone from Apple Notes must leave the selection")
        XCTAssertEqual(result.first?.title, "New")
        XCTAssertEqual(result.first?.modificationDate, Date(timeIntervalSince1970: 2),
                       "a stale modification date makes sync think nothing changed")
        XCTAssertFalse(result.contains { $0.id == "3" }, "without a scope, unselected notes stay out")
    }

    func test_refreshSelection_dropsNotesTrashedSinceSelectionButKeepsChosenDeletedOnes() {
        let stale = [refreshNote("1"), refreshNote("2", deleted: true)]
        let library = [refreshNote("1", deleted: true), refreshNote("2", deleted: true)]

        let result = refreshSelection(stale, from: library)

        // "1" was live when picked and has since been trashed; "2" was picked
        // from Recently Deleted on purpose.
        XCTAssertEqual(result.map(\.id), ["2"])
    }

    func test_refreshSelection_includeDeletedKeepsTrashedAndAdmitsDeletedNewNotes() {
        let stale = [refreshNote("1")]
        let library = [
            refreshNote("1", deleted: true),
            refreshNote("new-deleted", deleted: true),
            refreshNote("new-live")
        ]
        let scope = NewNoteSelectionScope(knownNoteIds: ["1"], folderIds: [], accountIds: ["a"])

        let off = Set(refreshSelection(stale, from: library, newNoteScope: scope).map(\.id))
        let on = Set(refreshSelection(stale, from: library, newNoteScope: scope, includeDeleted: true).map(\.id))

        XCTAssertEqual(off, ["new-live"], "without the toggle, trashed notes leave the export")
        XCTAssertEqual(on, ["1", "new-deleted", "new-live"],
                       "with the toggle, trashed notes are exported, as the CLI's --include-deleted does")
    }

    func test_refreshSelection_addsNewNotesOnlyUnderWholesaleSelections() {
        let folders = [
            NotesFolder(id: "parent", name: "Parent", parentId: nil, accountId: "a"),
            NotesFolder(id: "child", name: "Child", parentId: "parent", accountId: "a"),
            NotesFolder(id: "other", name: "Other", parentId: nil, accountId: "a")
        ]
        let stale = [refreshNote("1", folder: "child")]
        let library = [
            refreshNote("1", folder: "child"),
            refreshNote("new-in-child", folder: "child"),
            refreshNote("new-in-other", folder: "other"),
            refreshNote("new-in-b", folder: "x", account: "b"),
            refreshNote("new-but-deleted", folder: "child", deleted: true),
            refreshNote("known-unselected", folder: "child")
        ]
        let scope = NewNoteSelectionScope(
            knownNoteIds: ["1", "known-unselected"], folderIds: ["parent"], accountIds: ["b"]
        )

        let result = Set(refreshSelection(stale, from: library, newNoteScope: scope, folders: folders).map(\.id))

        XCTAssertEqual(result, ["1", "new-in-child", "new-in-b"],
                       "new notes join only under a wholly selected folder (or ancestor) or account")
    }

    func test_refreshSelection_survivesACyclicFolderChain() {
        let folders = [
            NotesFolder(id: "x", name: "X", parentId: "y", accountId: "a"),
            NotesFolder(id: "y", name: "Y", parentId: "x", accountId: "a")
        ]
        let scope = NewNoteSelectionScope(knownNoteIds: [], folderIds: ["z"], accountIds: [])
        let result = refreshSelection([], from: [refreshNote("n", folder: "x")], newNoteScope: scope, folders: folders)
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - Prune failures

    private func syncEntry(_ path: String, attachments: [String] = []) -> SyncManifest.SyncedNoteEntry {
        SyncManifest.SyncedNoteEntry(
            modificationDate: Date(timeIntervalSince1970: 0), exportedPath: path, attachmentPaths: attachments
        )
    }

    /// Make `dir` refuse deletions of its children, undone at teardown so the
    /// temporary directory can still be cleaned up.
    private func makeUndeletable(_ dir: URL) throws {
        // Root ignores directory permissions, so the setup would prove nothing.
        guard getuid() != 0 else { throw XCTSkip("permissions are not enforced for root") }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }
    }

    func test_deleteExportedNoteFiles_missingFileIsSuccess() throws {
        let root = try makeTempDirectory()
        let failed = deleteExportedNoteFiles(outputRoot: root, entry: syncEntry("Account/Gone.md", attachments: ["Account/gone.png"]))
        XCTAssertEqual(failed, [], "a file that is already gone has nothing left to delete")
    }

    func test_deleteExportedNoteFiles_reportsUndeletableFile() throws {
        let root = try makeTempDirectory()
        let folder = root.appendingPathComponent("Account")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("Stuck.md"))
        try makeUndeletable(folder)

        let failed = deleteExportedNoteFiles(outputRoot: root, entry: syncEntry("Account/Stuck.md"))

        XCTAssertEqual(failed, ["Account/Stuck.md"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Stuck.md").path))
    }

    func test_syncManifestTracker_restoreKeepsEntryAndOmitsFromHistory() async throws {
        let root = try makeTempDirectory()
        let stuckFolder = root.appendingPathComponent("Stuck")
        let freeFolder = root.appendingPathComponent("Free")
        for dir in [stuckFolder, freeFolder] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: stuckFolder.appendingPathComponent("A.md"))
        try Data("x".utf8).write(to: freeFolder.appendingPathComponent("B.md"))
        try makeUndeletable(stuckFolder)

        let tracker = SyncManifestTracker(manifest: SyncManifest(
            lastSync: Date(timeIntervalSince1970: 0),
            notes: ["a": syncEntry("Stuck/A.md"), "b": syncEntry("Free/B.md"), "c": syncEntry("Free/C.md")]
        ))

        let outcome = await pruneDeletedExports(tracker: tracker, presentNoteIds: ["c"], outputRoot: root)
        await tracker.finishRun(pruned: outcome.removed)
        let manifest = await tracker.getManifest()

        XCTAssertEqual(outcome.removed.map(\.noteId), ["b"])
        XCTAssertEqual(outcome.failed.map { $0.note.noteId }, ["a"])
        XCTAssertEqual(outcome.failed.first?.paths, ["Stuck/A.md"])
        XCTAssertNotNil(manifest.notes["a"], "an entry whose file is still on disk must be kept for a retry")
        XCTAssertNil(manifest.notes["b"])
        XCTAssertNotNil(manifest.notes["c"])
        XCTAssertEqual(manifest.history.last?.deleted.map(\.noteId), ["b"],
                       "history must not claim a file was removed when it was not")
    }

    // MARK: - Export destination

    func test_destination_cannotBeBothZipAndTar() {
        // The three booleans could express this; the two-axis model cannot.
        var configs = ExportConfigurations.default
        configs.zipOutput = true
        configs.tarOutput = true

        XCTAssertFalse(configs.zipOutput, "setting tar must clear zip")
        XCTAssertTrue(configs.tarOutput)
        XCTAssertEqual(configs.archiveFormat, .tar)
    }

    func test_destination_clearingOneArchiveDoesNotClearTheOther() {
        // The GUI sets the one it wants then clears the others in sequence.
        var configs = ExportConfigurations.default
        configs.tarOutput = true
        configs.zipOutput = false          // was never zip; must be a no-op

        XCTAssertEqual(configs.archiveFormat, .tar)

        configs.tarOutput = false
        XCTAssertNil(configs.archiveFormat)
    }

    func test_destination_singleFileInsideAnArchiveIsRepresentable() {
        // --zip --concatenate is a supported CLI combination. A single
        // four-case destination enum would have silently deleted it.
        var configs = ExportConfigurations.default
        configs.zipOutput = true
        configs.concatenateOutput = true

        XCTAssertEqual(configs.destination.container, .zip)
        XCTAssertEqual(configs.destination.layout, .singleFile)
        XCTAssertEqual(configs.archiveFormat, .zip)
        XCTAssertTrue(configs.concatenateOutput)
    }

    func test_destination_migratesFromTheLegacyBooleans() throws {
        // Settings saved before the destination became one value must survive.
        let legacy = """
        {"html":\(try encoded(ExportConfigurations.default.html)),
         "pdf":\(try encoded(ExportConfigurations.default.pdf)),
         "latex":\(try encoded(ExportConfigurations.default.latex)),
         "rtf":\(try encoded(ExportConfigurations.default.rtf)),
         "tarOutput":true,"concatenateOutput":true}
        """
        let decoded = try JSONDecoder().decode(
            ExportConfigurations.self, from: Data(legacy.utf8))

        XCTAssertEqual(decoded.destination.container, .tar)
        XCTAssertEqual(decoded.destination.layout, .singleFile)
        XCTAssertTrue(decoded.tarOutput)
        XCTAssertTrue(decoded.concatenateOutput)
    }

    func test_destination_survivesARoundTrip() throws {
        var configs = ExportConfigurations.default
        configs.zipOutput = true
        configs.concatenateOutput = true

        let data = try JSONEncoder().encode(configs)
        let decoded = try JSONDecoder().decode(ExportConfigurations.self, from: data)

        XCTAssertEqual(decoded.destination, configs.destination)
    }

    // MARK: - DOCX typography (#48)

    func test_legacyConfigurationsWithoutDOCX_decodeToTheDefault() throws {
        // Settings saved before #48 have no "docx" key.
        let legacy = """
        {"html":\(try encoded(ExportConfigurations.default.html)),
         "pdf":\(try encoded(ExportConfigurations.default.pdf)),
         "latex":\(try encoded(ExportConfigurations.default.latex)),
         "rtf":\(try encoded(ExportConfigurations.default.rtf))}
        """
        let decoded = try JSONDecoder().decode(
            ExportConfigurations.self, from: Data(legacy.utf8))

        XCTAssertEqual(decoded.docx, .defaultConfiguration)
        XCTAssertEqual(decoded.docx.fontFamily, .calibri)
        XCTAssertEqual(decoded.docx.fontSizePoints, 11)
    }

    func test_docxConfiguration_persistsThroughJSONEncoder() throws {
        // Goes through the hand-written encode(to:), so a missing encode
        // line would silently reset the GUI choice on every launch.
        var configs = ExportConfigurations.default
        configs.docx = DOCXConfiguration(fontFamily: .arial, fontSizePoints: 9)

        let data = try JSONEncoder().encode(configs)
        let decoded = try JSONDecoder().decode(ExportConfigurations.self, from: data)

        XCTAssertEqual(decoded.docx, configs.docx)
    }

    func test_docxFontFamily_roundTripsThroughItsCLIToken() {
        for family in DOCXConfiguration.FontFamily.allCases {
            XCTAssertEqual(DOCXConfiguration.FontFamily(token: family.cliToken), family)
            XCTAssertEqual(DOCXConfiguration.FontFamily(token: family.wordFontName), family)
        }
        XCTAssertNil(DOCXConfiguration.FontFamily(token: "comic-sans"))
        XCTAssertNil(DOCXConfiguration.FontFamily(token: ""))
    }

    func test_docxClampedSize_staysInRange() {
        XCTAssertEqual(DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 4).clampedSize, 8)
        XCTAssertEqual(DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 100).clampedSize, 72)
        XCTAssertEqual(DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 10.5).clampedSize, 10.5)
        XCTAssertEqual(DOCXConfiguration(fontFamily: .calibri, fontSizePoints: .nan).clampedSize, 11)
    }

    // MARK: - DOCX/ODT page setup

    func test_docxConfigurationSavedBeforePageSetup_decodesWithDefaults() throws {
        // The shape a 2.1-era settings blob has: font and size only.
        let legacy = #"{"fontFamily":"georgia","fontSizePoints":9}"#
        let decoded = try JSONDecoder().decode(DOCXConfiguration.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.fontFamily, .georgia)
        XCTAssertEqual(decoded.fontSizePoints, 9)
        XCTAssertEqual(decoded.pageSize, .regionalDefault)
        XCTAssertEqual(decoded.orientation, .portrait)
        XCTAssertEqual(decoded.marginPoints, 72)
        XCTAssertEqual(decoded.lineSpacing, .default)

        // Nested in the container, too.
        var configs = ExportConfigurations.default
        configs.docx = DOCXConfiguration(fontFamily: .arial, fontSizePoints: 10)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(configs)) as? [String: Any] ?? [:]
        json["docx"] = ["fontFamily": "arial", "fontSizePoints": 10]
        let container = try JSONDecoder().decode(
            ExportConfigurations.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(container.docx, DOCXConfiguration(fontFamily: .arial, fontSizePoints: 10))

        // An empty object decodes to the default rather than throwing.
        XCTAssertEqual(try JSONDecoder().decode(DOCXConfiguration.self, from: Data("{}".utf8)), .defaultConfiguration)
    }

    func test_docxPageSetup_persistsThroughJSONEncoder() throws {
        var configs = ExportConfigurations.default
        configs.docx = DOCXConfiguration(fontFamily: .cambria, fontSizePoints: 12, pageSize: .a4,
                                         orientation: .landscape, marginPoints: 54, lineSpacing: .oneFifteen)
        let decoded = try JSONDecoder().decode(
            ExportConfigurations.self, from: JSONEncoder().encode(configs))
        XCTAssertEqual(decoded.docx, configs.docx)
    }

    func test_pageSize_regionalDefaultFollowsCLDR() {
        for region in ["US", "CA", "MX", "PH", "PR", "BZ", "VE", "us"] {
            XCTAssertEqual(PDFConfiguration.PageSize.regionalDefault(region: region), .letter, region)
        }
        for region in ["GB", "DE", "NL", "AU", "JP", "IN", "BR", "PE", "419", ""] {
            XCTAssertEqual(PDFConfiguration.PageSize.regionalDefault(region: region), .a4, region)
        }
        XCTAssertEqual(PDFConfiguration.PageSize.regionalDefault(region: nil), .a4)
        // Every page size default uses it.
        let regional = PDFConfiguration.PageSize.regionalDefault
        XCTAssertEqual(PDFConfiguration.defaultConfiguration.pageSize, regional)
        XCTAssertEqual(PDFVectorConfiguration.defaultConfiguration.pageSize, regional)
        XCTAssertEqual(DOCXConfiguration.defaultConfiguration.pageSize, regional)
    }

    func test_docxDefaultConfiguration_reproducesThePreviousPageSetup() {
        let config = DOCXConfiguration.defaultConfiguration
        XCTAssertEqual(config.pageSize, .regionalDefault)
        XCTAssertEqual(config.orientation, .portrait)
        XCTAssertEqual(config.marginPoints, 72)
        XCTAssertEqual(config.lineSpacing, .default)
        XCTAssertEqual(config.lineSpacing.wordLine, 259)
    }

    func test_docxMarginArgument_acceptsPointsAndUnits() throws {
        XCTAssertEqual(DOCXConfiguration.marginPoints(argument: "72"), 72)
        XCTAssertEqual(DOCXConfiguration.marginPoints(argument: "54pt"), 54)
        XCTAssertEqual(DOCXConfiguration.marginPoints(argument: "1in"), 72)
        XCTAssertEqual(DOCXConfiguration.marginPoints(argument: " 0.5 IN "), 36)
        XCTAssertEqual(try XCTUnwrap(DOCXConfiguration.marginPoints(argument: "2.54cm")), 72, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(DOCXConfiguration.marginPoints(argument: "25.4mm")), 72, accuracy: 0.0001)
        XCTAssertNil(DOCXConfiguration.marginPoints(argument: "wide"))
        XCTAssertNil(DOCXConfiguration.marginPoints(argument: "in"))
        XCTAssertNil(DOCXConfiguration.marginPoints(argument: "nan"))
        XCTAssertNil(DOCXConfiguration.marginPoints(argument: "inf"))
        XCTAssertNil(DOCXConfiguration.marginPoints(argument: ""))
    }

    func test_docxLineSpacingToken_roundTripsAndAcceptsNumbers() {
        for spacing in DOCXConfiguration.LineSpacing.allCases {
            XCTAssertEqual(DOCXConfiguration.LineSpacing(token: spacing.cliToken), spacing)
            XCTAssertTrue(DOCXConfiguration.LineSpacing.advertisedTokens.contains(spacing.cliToken))
        }
        XCTAssertEqual(DOCXConfiguration.LineSpacing(token: "1"), .single)
        XCTAssertEqual(DOCXConfiguration.LineSpacing(token: "1.08"), .default)
        XCTAssertEqual(DOCXConfiguration.LineSpacing(token: "2"), .double)
        XCTAssertEqual(DOCXConfiguration.LineSpacing(token: "DOUBLE"), .double)
        XCTAssertNil(DOCXConfiguration.LineSpacing(token: "3"))
        XCTAssertNil(DOCXConfiguration.LineSpacing(token: ""))
    }

    /// The CLI and MCP both go through this, so it is their shared parser.
    func test_docxApplyPageSetup_acceptsValidArguments() {
        var config = DOCXConfiguration.defaultConfiguration
        XCTAssertNil(config.apply(pageSize: "A4", landscape: true, margin: "0.75in", lineSpacing: "1.5"))
        XCTAssertEqual(config.pageSize, .a4)
        XCTAssertEqual(config.orientation, .landscape)
        XCTAssertEqual(config.marginPoints, 54)
        XCTAssertEqual(config.lineSpacing, .oneAndAHalf)

        // Nil arguments leave settings alone; MCP passes landscape false.
        XCTAssertNil(config.apply(pageSize: nil, landscape: nil, margin: nil, lineSpacing: nil))
        XCTAssertEqual(config.orientation, .landscape)
        XCTAssertNil(config.apply(pageSize: "tabloid", landscape: false, margin: "72.0", lineSpacing: nil))
        XCTAssertEqual(config.pageSize, .tabloid)
        XCTAssertEqual(config.orientation, .portrait)
        XCTAssertEqual(config.marginPoints, 72)

        // Range ends are inclusive.
        XCTAssertNil(config.apply(pageSize: nil, landscape: nil, margin: "18", lineSpacing: nil))
        XCTAssertNil(config.apply(pageSize: nil, landscape: nil, margin: "2in", lineSpacing: nil))
        XCTAssertEqual(config.marginPoints, 144)
    }

    func test_docxApplyPageSetup_rejectsInvalidArgumentsAtomically() {
        let cases: [(String?, String?, String?, String)] = [
            ("b9", nil, nil, "page size"),
            (nil, "10", nil, "margin"),
            (nil, "3in", nil, "margin"),
            (nil, "wide", nil, "margin"),
            (nil, nil, "triple", "line spacing"),
        ]
        for (size, margin, spacing, mentions) in cases {
            var config = DOCXConfiguration.defaultConfiguration
            // landscape is valid here, so a rejection must undo it too.
            let message = config.apply(pageSize: size, landscape: true, margin: margin, lineSpacing: spacing)
            XCTAssertNotNil(message)
            XCTAssertTrue(message?.contains("DOCX/ODT") ?? false, message ?? "")
            XCTAssertTrue(message?.contains(mentions) ?? false, message ?? "")
            XCTAssertEqual(config, .defaultConfiguration, "configuration must be untouched on error")
        }
    }

    func test_docxClampedMargin_staysInRange() {
        func margin(_ points: Double) -> Double {
            DOCXConfiguration(fontFamily: .calibri, fontSizePoints: 11, marginPoints: points).clampedMarginPoints
        }
        XCTAssertEqual(margin(0), 18)
        XCTAssertEqual(margin(500), 144)
        XCTAssertEqual(margin(54), 54)
        XCTAssertEqual(margin(.nan), 72)
        XCTAssertEqual(margin(.infinity), 72)
    }

    // MARK: - PDF page setup (CLI --page-size/--landscape/--split, MCP page_size/landscape/split)

    /// The CLI and MCP both go through this, so it is their shared parser.
    func test_pdfApplyPageSetup_acceptsValidArguments() {
        var configs = ExportConfigurations.default
        XCTAssertNil(configs.applyPDFPageSetup(pageSize: "Legal", landscape: true, split: "ipad-13-landscape"))
        XCTAssertEqual(configs.pdf.pageSize, .legal, "the page size also drives the regular PDF")
        XCTAssertEqual(configs.pdfVector.pageSize, .legal)
        XCTAssertEqual(configs.pdfVector.orientation, .landscape)
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)
        XCTAssertEqual(configs.pdfVector.iPadModel, .thirteenInch)
        XCTAssertEqual(configs.pdfVector.iPadOrientation, .landscape)

        // Nil arguments leave settings alone; MCP may pass landscape false.
        XCTAssertNil(configs.applyPDFPageSetup(pageSize: nil, landscape: nil, split: nil))
        XCTAssertEqual(configs.pdfVector.orientation, .landscape)
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)
        XCTAssertNil(configs.applyPDFPageSetup(pageSize: "a5", landscape: false, split: "fit-page"))
        XCTAssertEqual(configs.pdf.pageSize, .a5)
        XCTAssertEqual(configs.pdfVector.orientation, .portrait)
        XCTAssertEqual(configs.pdfVector.splitMode, .fitPage)

        // The short forms the CLI has always accepted still work.
        XCTAssertNil(configs.applyPDFPageSetup(pageSize: nil, landscape: nil, split: "ipad-11"))
        XCTAssertEqual(configs.pdfVector.iPadModel, .elevenInch)
        XCTAssertEqual(configs.pdfVector.iPadOrientation, .portrait)
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)
    }

    func test_pdfApplyPageSetup_rejectsInvalidArgumentsAtomically() throws {
        let cases: [(String?, String?, String)] = [
            ("b9", nil, "Unknown page size 'b9'. Valid sizes: \(PDFConfiguration.advertisedPageSizes)."),
            (nil, "ipad-12", "Unknown split 'ipad-12'. Valid splits: \(PDFVectorConfiguration.SplitToken.advertisedTokens)."),
            // A valid size with a bad split must not keep the size.
            ("legal", "half", "Unknown split 'half'. Valid splits: \(PDFVectorConfiguration.SplitToken.advertisedTokens)."),
        ]
        let before = try encoded(ExportConfigurations.default)
        for (size, split, expected) in cases {
            var configs = ExportConfigurations.default
            // landscape is valid here, so a rejection must undo it too.
            let message = configs.applyPDFPageSetup(pageSize: size, landscape: true, split: split)
            XCTAssertEqual(message, expected)
            XCTAssertEqual(try encoded(configs), before, "configuration must be untouched on error")
        }
    }

    /// The MCP schema enums are built from these lists, and the CLI help
    /// prints them. Every advertised value has to be accepted by the parser
    /// both front ends share, or the schema would offer a value that fails.
    func test_pdfPageSetup_everyAdvertisedValueIsAccepted() {
        XCTAssertEqual(PDFConfiguration.pageSizeTokens.count, PDFConfiguration.PageSize.allCases.count)
        XCTAssertEqual(PDFConfiguration.advertisedPageSizes, PDFConfiguration.pageSizeTokens.joined(separator: ", "))
        for token in PDFConfiguration.pageSizeTokens {
            var configs = ExportConfigurations.default
            XCTAssertNil(configs.applyPDFPageSetup(pageSize: token, landscape: nil, split: nil), token)
        }
        for token in PDFVectorConfiguration.SplitToken.allCases {
            var configs = ExportConfigurations.default
            XCTAssertNil(configs.applyPDFPageSetup(pageSize: nil, landscape: nil, split: token.rawValue), token.rawValue)
            XCTAssertEqual(PDFVectorConfiguration.SplitToken(argument: token.rawValue), token)
        }
    }

    // MARK: - Shared page setup arguments (CLI flags and MCP export_notes)

    /// The CLI and the MCP export_notes handler both build an
    /// ExportPageSetupArguments and hand it to applyPageSetup. Every field
    /// has to land in the settings the engine reads.
    func test_applyPageSetup_mapsEveryArgument() {
        var configs = ExportConfigurations.default
        XCTAssertNil(configs.applyPageSetup(ExportPageSetupArguments(
            pageSize: "legal", landscape: true, split: "ipad-11-landscape",
            docxFont: "georgia", docxFontSize: 13, docxPageSize: "a4",
            docxLandscape: true, docxMargin: "1in", docxLineSpacing: "1.5")))
        XCTAssertEqual(configs.pdf.pageSize, .legal)
        XCTAssertEqual(configs.pdfVector.pageSize, .legal)
        XCTAssertEqual(configs.pdfVector.orientation, .landscape)
        XCTAssertEqual(configs.pdfVector.splitMode, .iPadScreen)
        XCTAssertEqual(configs.pdfVector.iPadModel, .elevenInch)
        XCTAssertEqual(configs.pdfVector.iPadOrientation, .landscape)
        XCTAssertEqual(configs.docx.fontFamily, .georgia)
        XCTAssertEqual(configs.docx.fontSizePoints, 13)
        XCTAssertEqual(configs.docx.pageSize, .a4)
        XCTAssertEqual(configs.docx.orientation, .landscape)
        XCTAssertEqual(configs.docx.marginPoints, 72)
        XCTAssertEqual(configs.docx.lineSpacing, .oneAndAHalf)

        // The docx page setup stays separate from the PDF one.
        var pdfOnly = ExportConfigurations.default
        XCTAssertNil(pdfOnly.applyPageSetup(ExportPageSetupArguments(pageSize: "tabloid", landscape: true)))
        XCTAssertEqual(pdfOnly.docx, ExportConfigurations.default.docx)

        // No arguments change nothing.
        var untouched = ExportConfigurations.default
        XCTAssertNil(untouched.applyPageSetup(ExportPageSetupArguments()))
        XCTAssertEqual(try encoded(untouched), try encoded(ExportConfigurations.default))
    }

    func test_applyPageSetup_rejectsAnyInvalidArgumentAtomically() throws {
        let before = try encoded(ExportConfigurations.default)
        let valid = ExportPageSetupArguments(
            pageSize: "a5", landscape: true, split: "fit-page",
            docxFont: "arial", docxFontSize: 12, docxPageSize: "legal",
            docxLandscape: true, docxMargin: "36", docxLineSpacing: "double")
        var bad: [(ExportPageSetupArguments, String)] = []
        var a = valid; a.split = "half"
        bad.append((a, "Unknown split 'half'. Valid splits: \(PDFVectorConfiguration.SplitToken.advertisedTokens)."))
        a = valid; a.docxFont = "comic"
        bad.append((a, "Unknown DOCX/ODT font 'comic'. Valid fonts: \(DOCXConfiguration.FontFamily.advertisedTokens)."))
        a = valid; a.docxMargin = "200"
        bad.append((a, "DOCX/ODT margin must be between 18 and 144 points (0.25in to 2in); got '200'."))
        a = valid; a.docxLineSpacing = "3"
        bad.append((a, "Unknown DOCX/ODT line spacing '3'. Valid values: \(DOCXConfiguration.LineSpacing.advertisedTokens)."))
        for (arguments, expected) in bad {
            var configs = ExportConfigurations.default
            XCTAssertEqual(configs.applyPageSetup(arguments), expected)
            XCTAssertEqual(try encoded(configs), before, "configuration must be untouched on error")
        }
    }

    /// The MCP takes docx_margin as a JSON number and passes it on as the
    /// CLI's text, so a rejection quotes 200, not 200.0, as the CLI does.
    func test_marginArgument_formatsWholeNumbersLikeTheCLI() {
        XCTAssertEqual(DOCXConfiguration.marginArgument(points: 200), "200")
        XCTAssertEqual(DOCXConfiguration.marginArgument(points: 72), "72")
        XCTAssertEqual(DOCXConfiguration.marginArgument(points: 54.5), "54.5")
        XCTAssertEqual(DOCXConfiguration.marginArgument(points: -3), "-3")
        XCTAssertEqual(DOCXConfiguration.marginArgument(points: 1e300), String(1e300), "must not trap converting to Int")
        XCTAssertEqual(DOCXConfiguration.marginPoints(argument: DOCXConfiguration.marginArgument(points: 54.5)), 54.5)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        String(data: try JSONEncoder().encode(value), encoding: .utf8) ?? "{}"
    }

    // MARK: - Format bridges that cannot be derived

    func test_everyFormat_roundTripsThroughItsAdvertisedToken() {
        // The CLI parser switches over arbitrary user text, so it cannot be
        // exhaustive. A format added to the enum but not to that switch would
        // be unreachable from the CLI and MCP with nothing failing to compile.
        for format in ExportFormat.allCases {
            XCTAssertEqual(
                ExportFormat(cliString: format.cliToken), format,
                "\(format.rawValue) is not reachable by its advertised token '\(format.cliToken)'"
            )
            XCTAssertEqual(
                ExportFormat(cliString: format.rawValue), format,
                "\(format.rawValue) is not reachable by its raw value"
            )
        }
    }

    func test_advertisedTokensListsEveryFormat() {
        // Regression: the CLI's "Valid formats:" line was hand-written and
        // omitted pdf.
        let advertised = ExportFormat.advertisedTokens
        for format in ExportFormat.allCases {
            XCTAssertTrue(
                advertised.contains(format.cliToken),
                "\(format.rawValue) is missing from the advertised list"
            )
        }
    }

    @available(macOS 13.0, *)
    func test_everyFormat_hasAShortcutsOption() throws {
        // AppIntents bridges two hand-maintained enums with a force unwrap
        // (`ExportFormat(rawValue: self.rawValue)!`), so a mismatch traps inside
        // a Shortcut instead of failing to build. Nothing could check this until
        // AppIntents.swift was added to the app target: it was absent from
        // project.pbxproj, so the whole Shortcuts integration compiled into
        // nothing and the type did not exist.
        for format in ExportFormat.allCases {
            let option = ExportFormatOption(rawValue: format.rawValue)
            XCTAssertNotNil(option, "\(format.rawValue) has no Shortcuts option; the force unwrap would trap")
            XCTAssertEqual(option?.toExportFormat, format)
        }
        for option in ExportFormatOption.allCases {
            XCTAssertNotNil(
                ExportFormat(rawValue: option.rawValue),
                "\(option.rawValue) has no matching ExportFormat"
            )
        }
    }

    func test_archiveFormats_haveDistinctExtensions() {
        let extensions = ExportArchiveFormat.allCases.map(\.fileExtension)
        XCTAssertEqual(Set(extensions).count, extensions.count, "archive extensions collide")
        for archive in ExportArchiveFormat.allCases {
            XCTAssertFalse(archive.displayName.isEmpty)
            XCTAssertFalse(archive.systemImage.isEmpty)
        }
    }

    // MARK: - Per-format HTML configuration

    func test_htmlConfiguration_markdownLinksImagesRatherThanEmbeddingThem() {
        // Regression: the app applied this and the CLI did not, so
        // `--format markdown` wrote multi-megabyte base64 data URIs into the
        // .md where the app wrote a relative link to the exported file.
        var base = ExportConfigurations.default.html
        base.embedImagesInline = true
        base.linkEmbeddedImages = false

        let markdown = htmlConfiguration(for: .markdown, base: base)
        XCTAssertFalse(markdown.embedImagesInline)
        XCTAssertTrue(markdown.linkEmbeddedImages)

        // Anytype drops base64 images on import, so it links them as well.
        let anytype = htmlConfiguration(for: .anytype, base: base)
        XCTAssertFalse(anytype.embedImagesInline)
        XCTAssertTrue(anytype.linkEmbeddedImages)
    }

    func test_htmlConfiguration_plainTextCarriesNoImagesAtAll() {
        var base = ExportConfigurations.default.html
        base.embedImagesInline = true
        base.linkEmbeddedImages = true

        let txt = htmlConfiguration(for: .txt, base: base)
        XCTAssertFalse(txt.embedImagesInline)
        XCTAssertFalse(txt.linkEmbeddedImages)
    }

    func test_htmlConfiguration_leavesEveryOtherFormatAsConfigured() {
        var base = ExportConfigurations.default.html
        base.embedImagesInline = true
        base.linkEmbeddedImages = true

        for format in ExportFormat.allCases where ![.txt, .markdown, .anytype].contains(format) {
            let config = htmlConfiguration(for: format, base: base)
            XCTAssertEqual(config.embedImagesInline, base.embedImagesInline, format.rawValue)
            XCTAssertEqual(config.linkEmbeddedImages, base.linkEmbeddedImages, format.rawValue)
        }
    }

    // MARK: - Format dispatch honours configuration

    func test_textContent_usesTheConfiguredRTFFontAndLaTeXTemplate() {
        // The shared dispatch hardcoded Helvetica 12 and the default template,
        // so CLI, MCP and Shortcuts ignored the user's RTF and LaTeX settings.
        let note = enexNote(html: "<html><body><p>Body</p></body></html>", title: "T")

        let rtf = generateExportTextContent(
            for: note, format: .rtf, folderName: nil, accountName: nil,
            rtfFontFamily: "Courier", rtfFontSize: 18
        )
        XCTAssertTrue(rtf.contains("Courier"), "configured RTF font was ignored")
        XCTAssertTrue(rtf.contains("36"), "configured RTF size was ignored (half-points)")

        let tex = generateExportTextContent(
            for: note, format: .tex, folderName: nil, accountName: nil,
            latexTemplate: "CUSTOM-TEMPLATE APPLE_NOTES_EXPORTER_NOTE_CONTENT"
        )
        XCTAssertTrue(tex.hasPrefix("CUSTOM-TEMPLATE"), "configured LaTeX template was ignored")
    }

    func test_textContent_writesFolderAndAccountNamesWhenGiven() {
        // The CLI passed nil for both, so its JSON/XML/CSV carried raw Core
        // Data folder ids where the app wrote human-readable names.
        let note = enexNote(html: "<html><body><p>Body</p></body></html>", title: "T")

        let json = generateExportTextContent(
            for: note, format: .json, folderName: "Work", accountName: "iCloud"
        )
        XCTAssertTrue(json.contains("Work"), json)
        XCTAssertTrue(json.contains("iCloud"), json)
        XCTAssertFalse(json.contains("\"folder\" : \"10\""), "fell back to the folder id")
    }

    // MARK: - Output extension recognition

    func test_exportProducedExtensions_coversEveryFormatAndArchive() {
        // Regression: the MCP copy of this set was hand-written as ["zip"] and
        // silently missed "tar" when the TAR destination was added.
        for format in ExportFormat.allCases {
            XCTAssertTrue(
                exportProducedExtensions.contains(format.fileExtension),
                "\(format.rawValue) is not recognised as an output extension"
            )
        }
        for archive in ExportArchiveFormat.allCases {
            XCTAssertTrue(
                exportProducedExtensions.contains(archive.fileExtension),
                "\(archive.rawValue) is not recognised as an output extension"
            )
        }
        XCTAssertFalse(exportProducedExtensions.contains("notes"))
    }

    // MARK: - Single file assembly

    func test_concatenatedENEX_isOneDocumentWithOneRoot() {
        // Regression: each note produced a whole <en-export> document and the
        // parts were simply joined, so the file had N XML declarations and N
        // root elements. No importer accepts that.
        // Note that each note's CDATA content is itself an ENML document with
        // its own <?xml?> declaration, which is correct; it is the *export*
        // document that must occur exactly once.
        let parts = (1...3).map { enexNote(html: "<body><p>Note \($0)</p></body>", title: "N\($0)").toENEXNoteElement() }
        let document = ConcatenatedExport.assemble(parts, format: .enex)

        XCTAssertTrue(document.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        XCTAssertEqual(count(of: "<!DOCTYPE en-export", in: document), 1)
        XCTAssertEqual(count(of: "<en-export ", in: document), 1)
        XCTAssertEqual(count(of: "</en-export>", in: document), 1)
        XCTAssertEqual(count(of: "<note>", in: document), 3)
        XCTAssertEqual(count(of: "</note>", in: document), 3)
        XCTAssertTrue(document.contains("evernote-export3.dtd"))
    }

    func test_concatenatedENEX_parsesAsXML() throws {
        // The structural assertions above would still pass on a file that no
        // parser accepts, so actually parse it.
        let parts = (1...3).map {
            enexNote(html: "<body><p>Note \($0) &amp; more</p></body>", title: "N & \($0)").toENEXNoteElement()
        }
        let document = ConcatenatedExport.assemble(parts, format: .enex)

        let parser = XMLParser(data: try XCTUnwrap(document.data(using: .utf8)))
        parser.shouldResolveExternalEntities = false
        XCTAssertTrue(
            parser.parse(),
            "concatenated ENEX must be well formed: \(parser.parserError?.localizedDescription ?? "unknown")"
        )
    }

    func test_concatenatedXMLAndOPML_areOneDocumentEach() throws {
        // Found by the export matrix: ENEX was fixed but XML and OPML had the
        // same defect, N complete documents joined into one file.
        let notes = (1...3).map {
            enexNote(html: "<html><body><p>Note \($0)</p></body></html>", title: "N\($0)")
        }

        let xml = ConcatenatedExport.assemble(notes.map { $0.toXMLNoteElement() }, format: .xml)
        let xmlParser = XMLParser(data: try XCTUnwrap(xml.data(using: .utf8)))
        XCTAssertTrue(xmlParser.parse(),
                      "concatenated XML must parse: \(xmlParser.parserError?.localizedDescription ?? "")")
        XCTAssertEqual(count(of: "<?xml", in: xml), 1)
        XCTAssertEqual(count(of: "<note>", in: xml), 3)

        let opml = ConcatenatedExport.assemble(notes.map { $0.toOPMLOutline() }, format: .opml)
        let opmlParser = XMLParser(data: try XCTUnwrap(opml.data(using: .utf8)))
        XCTAssertTrue(opmlParser.parse(),
                      "concatenated OPML must parse: \(opmlParser.parserError?.localizedDescription ?? "")")
        XCTAssertEqual(count(of: "<?xml", in: opml), 1)
        XCTAssertEqual(count(of: "<opml", in: opml), 1)
    }

    func test_opmlEscapesEntitiesOnceNotTwice() {
        // OPML stripped tags but not entities, then escaped, so a note
        // containing "&" came out as "&amp;amp;".
        let note = enexNote(html: "<html><body><p>Tom &amp; Jerry &lt;x&gt;</p></body></html>")
        let opml = note.toOPML()

        XCTAssertTrue(opml.contains("&amp; Jerry"), opml)
        XCTAssertFalse(opml.contains("&amp;amp;"), "entity was escaped twice")
        XCTAssertFalse(opml.contains("&amp;lt;"), "entity was escaped twice")
    }

    func test_singleNoteXML_stillHasNoteAsItsRoot() throws {
        let xml = enexNote(html: "<html><body><p>Solo</p></body></html>").toXML()
        let parser = XMLParser(data: try XCTUnwrap(xml.data(using: .utf8)))
        XCTAssertTrue(parser.parse())
        XCTAssertEqual(count(of: "<?xml", in: xml), 1)
        XCTAssertFalse(xml.contains("<notes>"), "a single-note document keeps <note> as its root")
    }

    func test_singleNoteENEX_stillEmitsCompleteDocument() {
        let enex = enexNote(html: "<body><p>Solo</p></body>").toENEX()
        XCTAssertTrue(enex.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        XCTAssertEqual(count(of: "<!DOCTYPE en-export", in: enex), 1)
        XCTAssertEqual(count(of: "<en-export ", in: enex), 1)
        XCTAssertEqual(count(of: "</en-export>", in: enex), 1)
        XCTAssertEqual(count(of: "<note>", in: enex), 1)
    }

    func test_concatenatedJSONIsAnArrayAndCSVGetsItsHeader() {
        // The CLI applied neither, so its single-file JSON was bare objects
        // joined by a Markdown rule and its CSV had no header row.
        let json = ConcatenatedExport.assemble(["{\"a\":1}", "{\"a\":2}"], format: .json)
        XCTAssertTrue(json.hasPrefix("["))
        XCTAssertTrue(json.hasSuffix("]"))
        XCTAssertTrue(json.contains("},\n{"))

        let csv = ConcatenatedExport.assemble(["r1", "r2"], format: .csv)
        XCTAssertTrue(csv.hasPrefix(NotesNote.csvHeader()))
        XCTAssertTrue(csv.contains("r1\nr2"))
    }

    func test_everyConcatenatableFormatHasANonEmptySeparator() {
        // A format added later must not fall through to a default meant for
        // prose and end up splicing a Markdown rule into a structured document.
        for format in ExportFormat.allCases where format.supportsConcatenation {
            XCTAssertFalse(
                ConcatenatedExport.separator(for: format).isEmpty,
                "\(format.rawValue) joins notes with an empty separator"
            )
        }
    }

    // MARK: - ENEX attachment resources

    func test_enex_carriesLinkedAttachmentsAsResources() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pdfBytes = Data("%PDF-1.4 fake".utf8)
        let relativePath = "Note (Attachments)/report.pdf"
        let fileURL = directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pdfBytes.write(to: fileURL)

        let html = "<body><p>See <a href=\"\(relativePath)\">report.pdf</a></p></body>"
        let resources = linkedAttachmentResources(
            linkedIn: html, paths: ["att-1": relativePath], outputRoot: directory)

        XCTAssertEqual(resources.count, 1)
        XCTAssertEqual(resources.first?.mime, "application/pdf")
        XCTAssertEqual(resources.first?.filename, "report.pdf")

        let enex = enexNote(html: html).toENEX(attachmentResources: resources)
        XCTAssertTrue(enex.contains("<mime>application/pdf</mime>"))
        XCTAssertTrue(enex.contains("<file-name>report.pdf</file-name>"))
        XCTAssertTrue(enex.contains("<en-media"), "the link must become an en-media reference")
        XCTAssertFalse(enex.contains("href="), "a link to a sibling file cannot survive the import")

        // The en-media hash must be the MD5 of the resource bytes.
        let hashes = matches(in: enex, pattern: #"<en-media[^>]*hash="([0-9a-f]{32})""#)
        XCTAssertEqual(hashes.count, 1)
        let payloads = matches(in: enex, pattern: #"<data encoding="base64">\s*([A-Za-z0-9+/=\s]+?)\s*</data>"#)
        let raw = try XCTUnwrap(Data(base64Encoded: payloads[0].replacingOccurrences(of: "\n", with: "")))
        XCTAssertEqual(raw, pdfBytes)
    }

    func test_enex_doesNotEmbedAttachmentsTheMarkupNeverLinks() throws {
        // An inline image is already a resource; attaching the file copy too
        // would put the same bytes on the note twice.
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let relativePath = "Note (Attachments)/photo.png"
        let fileURL = directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(Data(base64Encoded: Self.onePixelPNG)).write(to: fileURL)

        let html = "<body><img src=\"data:image/png;base64,\(Self.onePixelPNG)\"></body>"
        let resources = linkedAttachmentResources(
            linkedIn: html, paths: ["att-1": relativePath], outputRoot: directory)

        XCTAssertTrue(resources.isEmpty, "nothing links to the file, so it must not be embedded again")

        let enex = enexNote(html: html).toENEX(attachmentResources: resources)
        XCTAssertEqual(count(of: "<resource>", in: enex), 1, "the image should appear exactly once")
    }

    private func matches(in text: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
        }
    }

    private func count(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: - zipDirectory

    func test_zipDirectory_producesAnArchiveThatRoundTrips() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("iCloud/Notes"), withIntermediateDirectories: true
        )
        try Data("hello".utf8).write(to: source.appendingPathComponent("iCloud/Notes/A.md"))
        try Data("world".utf8).write(to: source.appendingPathComponent("iCloud/Notes/B.md"))

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try zipDirectory(at: source, to: archive)

        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path), "archive was not written")
        let size = (try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 0, "archive is empty")

        // Unpack it again and confirm the tree survived.
        let unpacked = root.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, unpacked.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0, "archive could not be expanded")

        let restored = unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/A.md")
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "hello")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/B.md").path
            )
        )
    }

    func test_zipDirectory_preservesFileModificationDates() throws {
        // Exported notes carry their note's creation and modification dates.
        // Those have to survive the trip into the archive, or a zip export
        // loses metadata that a folder export keeps.
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("iCloud/Notes"), withIntermediateDirectories: true
        )
        let note = source.appendingPathComponent("iCloud/Notes/Old Note.md")
        try Data("aged".utf8).write(to: note)

        let created = Date(timeIntervalSince1970: 1_100_000_000)   // 2004-11-09
        let modified = Date(timeIntervalSince1970: 1_400_000_000)  // 2014-05-13
        try setExportFileTimestamps(note, creationDate: created, modificationDate: modified)

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try zipDirectory(at: source, to: archive)

        for tool in ZipExtractor.allCases {
            let unpacked = try extractZip(archive, with: tool, into: root)
            let restored = unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/Old Note.md")
            XCTAssertEqual(
                try modificationTime(of: restored),
                modified.timeIntervalSince1970,
                accuracy: 2,
                "modification date did not survive the archive (\(tool))"
            )
        }
    }

    // A ZIP entry's DOS date and time is local wall-clock time. An archive
    // whose only UTC copy of the date is a field the extractor ignores comes
    // back an hour off for dates in daylight saving time (bug 1.4). Each case
    // zips and extracts with the process time zone set, so the result does not
    // depend on the zone of the machine running the tests.
    private static let zipTestTimeZones = ["UTC", "America/Denver", "Europe/Berlin"]

    func test_zipDirectory_preservesWinterModificationDateInEveryTimeZone() throws {
        // 2014-01-15 17:53:20 UTC: standard time in Denver and Berlin.
        try assertZipRoundTripsModificationDate(Date(timeIntervalSince1970: 1_389_808_400))
    }

    func test_zipDirectory_preservesSummerModificationDateInEveryTimeZone() throws {
        // 2014-07-04 18:00:00 UTC: daylight saving time in Denver and Berlin.
        try assertZipRoundTripsModificationDate(Date(timeIntervalSince1970: 1_404_496_800))
    }

    func test_zipDirectory_datesSurviveExtractionInAnotherTimeZone() throws {
        // Archived in Denver summer, unpacked in Berlin: the restored instant
        // must be the same, which only holds if the archive carries UTC.
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let note = source.appendingPathComponent("Summer.md")
        try Data("sun".utf8).write(to: note)
        let modified = Date(timeIntervalSince1970: 1_404_496_800)
        try setExportFileTimestamps(note, creationDate: modified, modificationDate: modified)

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try withProcessTimeZone("America/Denver") {
            try zipDirectory(at: source, to: archive)
        }
        try withProcessTimeZone("Europe/Berlin") {
            for tool in ZipExtractor.allCases {
                let unpacked = try extractZip(archive, with: tool, into: root)
                XCTAssertEqual(
                    try modificationTime(of: unpacked.appendingPathComponent("Apple Notes Export/Summer.md")),
                    modified.timeIntervalSince1970,
                    accuracy: 2,
                    "Denver archive unpacked in Berlin with \(tool) moved the date"
                )
            }
        }
    }

    func test_zipDirectory_preservesFolderModificationDates() throws {
        // The exporter stamps folders with their notes' dates; the archive
        // needs folder entries for those to come back.
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        let folder = source.appendingPathComponent("iCloud/Trips")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("a.md"))
        let folderDate = Date(timeIntervalSince1970: 1_404_496_800)
        try setExportFileTimestamps(folder, creationDate: folderDate, modificationDate: folderDate)

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try zipDirectory(at: source, to: archive)

        for tool in ZipExtractor.allCases {
            let unpacked = try extractZip(archive, with: tool, into: root)
            XCTAssertEqual(
                try modificationTime(of: unpacked.appendingPathComponent("Apple Notes Export/iCloud/Trips")),
                folderDate.timeIntervalSince1970,
                accuracy: 2,
                "folder date did not survive the archive (\(tool))"
            )
        }
    }

    func test_zipDirectory_archiveHasOneRootFolderAndNoAppleDoubleFiles() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Trip Notes")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let note = source.appendingPathComponent("a.md")
        try Data("x".utf8).write(to: note)
        // An extended attribute would become a "._a.md" entry if the zip
        // carried Mac metadata inline.
        let set = Process()
        set.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        set.arguments = ["-w", "com.example.test", "value", note.path]
        try set.run()
        set.waitUntilExit()
        XCTAssertEqual(set.terminationStatus, 0)

        let archive = root.appendingPathComponent("Trip Notes.zip")
        try zipDirectory(at: source, to: archive)

        let entries = try zipEntryNames(archive)
        XCTAssertTrue(entries.contains("Trip Notes/a.md"), "entries: \(entries)")
        for entry in entries {
            XCTAssertTrue(entry.hasPrefix("Trip Notes/"), "entry outside the root folder: \(entry)")
            XCTAssertFalse(entry.contains("__MACOSX"), "unexpected Mac metadata entry: \(entry)")
            XCTAssertFalse(
                (entry as NSString).lastPathComponent.hasPrefix("._"),
                "unexpected AppleDouble entry: \(entry)"
            )
        }
    }

    func test_streamingZIPWriter_zip64RecordsExtractWithDittoAndUnzip() throws {
        // Real ZIP64 needs files or archives past 4 GB, too slow for a unit
        // test, so force the ZIP64 records onto a small tree and check both
        // extractors still read contents and dates from them.
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("iCloud/Notes"), withIntermediateDirectories: true
        )
        let note = source.appendingPathComponent("iCloud/Notes/Big.md")
        let body = String(repeating: "zip64 ", count: 50_000)
        try Data(body.utf8).write(to: note)
        let modified = Date(timeIntervalSince1970: 1_404_496_800)
        try setExportFileTimestamps(note, creationDate: modified, modificationDate: modified)

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        var writer = StreamingZIPWriter()
        writer.forceZIP64 = true
        try writer.archiveDirectory(at: source, to: archive)

        let bytes = try Data(contentsOf: archive)
        XCTAssertNotNil(
            bytes.range(of: Data([0x50, 0x4B, 0x06, 0x06])),
            "forced archive has no ZIP64 end of central directory record"
        )

        let test = Process()
        test.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        test.arguments = ["-tq", archive.path]
        test.standardOutput = FileHandle.nullDevice
        try test.run()
        test.waitUntilExit()
        XCTAssertEqual(test.terminationStatus, 0, "unzip -t rejected the ZIP64 archive")

        for tool in ZipExtractor.allCases {
            let unpacked = try extractZip(archive, with: tool, into: root)
            let restored = unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/Big.md")
            XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), body, "\(tool) content")
            XCTAssertEqual(
                try modificationTime(of: restored), modified.timeIntervalSince1970, accuracy: 2,
                "\(tool) date"
            )
        }
    }

    func test_zipDirectory_failureLeavesNoPartialArchive() throws {
        let root = try makeTempDirectory()
        let missing = root.appendingPathComponent("Not There")
        let archive = root.appendingPathComponent("Not There.zip")
        XCTAssertThrowsError(try zipDirectory(at: missing, to: archive))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    }

    private func assertZipRoundTripsModificationDate(
        _ modified: Date, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for zone in Self.zipTestTimeZones {
            try withProcessTimeZone(zone) {
                let root = try makeTempDirectory()
                let source = root.appendingPathComponent("Apple Notes Export")
                try FileManager.default.createDirectory(
                    at: source.appendingPathComponent("iCloud/Notes"), withIntermediateDirectories: true
                )
                let note = source.appendingPathComponent("iCloud/Notes/Note.md")
                try Data("dated".utf8).write(to: note)
                try setExportFileTimestamps(note, creationDate: modified, modificationDate: modified)

                let archive = root.appendingPathComponent("Apple Notes Export.zip")
                try zipDirectory(at: source, to: archive)

                for tool in ZipExtractor.allCases {
                    let unpacked = try extractZip(archive, with: tool, into: root)
                    let restored = unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/Note.md")
                    XCTAssertEqual(
                        try modificationTime(of: restored),
                        modified.timeIntervalSince1970,
                        accuracy: 2,
                        "date moved in \(zone) extracting with \(tool)",
                        file: file, line: line
                    )
                }
            }
        }
    }

    private enum ZipExtractor: String, CaseIterable, CustomStringConvertible {
        case ditto, unzip
        var description: String { rawValue }
    }

    /// Unpack `archive` into a fresh folder under `root` and return it.
    private func extractZip(_ archive: URL, with tool: ZipExtractor, into root: URL) throws -> URL {
        let unpacked = root.appendingPathComponent("unpacked-\(tool)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let process = Process()
        switch tool {
        case .ditto:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archive.path, unpacked.path]
        case .unzip:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-q", archive.path, "-d", unpacked.path]
        }
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(tool) could not expand the archive")
        return unpacked
    }

    private func zipEntryNames(_ archive: URL) throws -> [String] {
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        list.arguments = ["-1", archive.path]
        let pipe = Pipe()
        list.standardOutput = pipe
        try list.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        list.waitUntilExit()
        XCTAssertEqual(list.terminationStatus, 0)
        return out.split(separator: "\n").map(String.init)
    }

    private func modificationTime(of url: URL) throws -> TimeInterval {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attrs[.modificationDate] as? Date).timeIntervalSince1970
    }

    /// Run `body` with TZ set for this process and every tool it launches.
    private func withProcessTimeZone(_ identifier: String, _ body: () throws -> Void) throws {
        let previous = getenv("TZ").map { String(cString: $0) }
        setenv("TZ", identifier, 1)
        tzset()
        defer {
            if let previous { setenv("TZ", previous, 1) } else { unsetenv("TZ") }
            tzset()
        }

        // Confirm child processes really see the zone, or the test proves
        // nothing: print the UTC offset of a July date.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/date")
        probe.arguments = ["-r", "1404496800", "+%z"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let offset = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        probe.waitUntilExit()
        let expected = TimeZone(identifier: identifier).map { zone -> String in
            let seconds = zone.secondsFromGMT(for: Date(timeIntervalSince1970: 1_404_496_800))
            let sign = seconds < 0 ? "-" : "+"
            return String(format: "%@%02d%02d", sign, abs(seconds) / 3600, abs(seconds) % 3600 / 60)
        }
        XCTAssertEqual(offset, expected, "child process did not pick up TZ=\(identifier)")

        try body()
    }

    func test_tarDirectory_roundTripsAndPreservesModificationDates() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("iCloud/Notes"), withIntermediateDirectories: true
        )
        let note = source.appendingPathComponent("iCloud/Notes/Old Note.md")
        try Data("aged".utf8).write(to: note)

        let created = Date(timeIntervalSince1970: 1_100_000_000)
        let modified = Date(timeIntervalSince1970: 1_400_000_000)
        try setExportFileTimestamps(note, creationDate: created, modificationDate: modified)

        let archive = root.appendingPathComponent("Apple Notes Export.tar")
        try createArchive(.tar, at: source, to: archive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        let unpacked = root.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let untar = Process()
        untar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        untar.arguments = ["-xf", archive.path, "-C", unpacked.path]
        try untar.run()
        untar.waitUntilExit()
        XCTAssertEqual(untar.terminationStatus, 0)

        let restored = unpacked.appendingPathComponent("Apple Notes Export/iCloud/Notes/Old Note.md")
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "aged")

        let attrs = try FileManager.default.attributesOfItem(atPath: restored.path)
        let restoredModified = try XCTUnwrap(attrs[.modificationDate] as? Date)
        XCTAssertEqual(
            restoredModified.timeIntervalSince1970, modified.timeIntervalSince1970, accuracy: 2,
            "modification date did not survive the tar"
        )
    }

    func test_tarDirectory_archiveRootIsTheFolderNotAnAbsolutePath() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Trip Notes")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("a.md"))

        let archive = root.appendingPathComponent("Trip Notes.tar")
        try createArchive(.tar, at: source, to: archive)

        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        list.arguments = ["-tf", archive.path]
        let pipe = Pipe()
        list.standardOutput = pipe
        try list.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        list.waitUntilExit()

        XCTAssertTrue(out.contains("Trip Notes/"), "archive should be rooted at the folder, got: \(out)")
        XCTAssertFalse(out.contains(root.path), "archive must not embed an absolute path")
    }

    func test_zipDirectory_overwritesAnExistingArchive() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("note.md"))

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try Data("stale".utf8).write(to: archive)
        try zipDirectory(at: source, to: archive)

        let size = (try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 5, "stale file should have been replaced by a real archive")
    }

    func test_zipDirectory_failureKeepsTheExistingArchive() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let unreadable = source.appendingPathComponent("locked.md")
        try Data("secret".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
        }

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        let previous = Data("previous archive".utf8)
        try previous.write(to: archive)

        XCTAssertThrowsError(try zipDirectory(at: source, to: archive))
        XCTAssertEqual(try Data(contentsOf: archive), previous, "a failed export must not touch the existing archive")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
            ["Apple Notes Export", "Apple Notes Export.zip"],
            "a failed export must not leave a partial file behind"
        )
    }

    func test_zipDirectory_successLeavesNoPartialFile() throws {
        let root = try makeTempDirectory()
        let source = root.appendingPathComponent("Apple Notes Export")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("note.md"))

        let archive = root.appendingPathComponent("Apple Notes Export.zip")
        try zipDirectory(at: source, to: archive)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
            ["Apple Notes Export", "Apple Notes Export.zip"]
        )
    }

    // MARK: - healManifestPaths

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-heal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func writeFile(_ relativePath: String, under root: URL) throws {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: url)
    }

    func test_healManifestPaths_dropsEntryStrandedInUnknownFolder() throws {
        let root = try makeTempDirectory()
        let stale = "iCloud/Unknown Folder/2001-01-01.html"
        try writeFile(stale, under: root)

        var manifest = SyncManifest(lastSync: Date(), notes: [
            "1": SyncManifest.SyncedNoteEntry(
                modificationDate: Date(), exportedPath: stale, attachmentPaths: []
            )
        ])
        let notesFolder = NotesFolder(id: "10", name: "Notes", parentId: nil, accountId: "1")

        let healed = healManifestPaths(
            manifest: &manifest,
            notes: [note("1", folder: "")],
            accountLookup: ["1": "iCloud"],
            folderLookup: ["10": notesFolder],
            outputRoot: root
        )

        XCTAssertEqual(healed.map(\.noteId), ["1"])
        XCTAssertNil(manifest.notes["1"], "entry should be dropped so the note re-exports")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(stale).path),
            "stale file should be deleted"
        )
    }

    func test_healManifestPaths_keepsEntryWhenOnlyFilenameDiffers() throws {
        let root = try makeTempDirectory()
        // Collision suffixes are legitimate; only the directory should matter.
        let path = "iCloud/Notes/Note 1 (2).html"
        try writeFile(path, under: root)

        var manifest = SyncManifest(lastSync: Date(), notes: [
            "1": SyncManifest.SyncedNoteEntry(
                modificationDate: Date(), exportedPath: path, attachmentPaths: []
            )
        ])
        let notesFolder = NotesFolder(id: "10", name: "Notes", parentId: nil, accountId: "1")

        let healed = healManifestPaths(
            manifest: &manifest,
            notes: [note("1", folder: "10")],
            accountLookup: ["1": "iCloud"],
            folderLookup: ["10": notesFolder],
            outputRoot: root
        )

        XCTAssertTrue(healed.isEmpty)
        XCTAssertNotNil(manifest.notes["1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
    }

    func test_healManifestPaths_relocatesNoteMovedBetweenFolders() throws {
        let root = try makeTempDirectory()
        let stale = "iCloud/Work/Note 1.html"
        let attachment = "iCloud/Work/Note 1/image.png"
        try writeFile(stale, under: root)
        try writeFile(attachment, under: root)

        var manifest = SyncManifest(lastSync: Date(), notes: [
            "1": SyncManifest.SyncedNoteEntry(
                modificationDate: Date(), exportedPath: stale, attachmentPaths: [attachment]
            )
        ])
        let work = NotesFolder(id: "10", name: "Work", parentId: nil, accountId: "1")
        let personal = NotesFolder(id: "11", name: "Personal", parentId: nil, accountId: "1")

        // The note now lives in Personal.
        let healed = healManifestPaths(
            manifest: &manifest,
            notes: [note("1", folder: "11")],
            accountLookup: ["1": "iCloud"],
            folderLookup: ["10": work, "11": personal],
            outputRoot: root
        )

        XCTAssertEqual(healed.count, 1)
        XCTAssertNil(manifest.notes["1"])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(attachment).path),
            "attachments should be cleaned up alongside the note"
        )
    }

    func test_healManifestPaths_ignoresNotesAbsentFromManifest() throws {
        let root = try makeTempDirectory()
        var manifest = SyncManifest(lastSync: Date(), notes: [:])
        let healed = healManifestPaths(
            manifest: &manifest,
            notes: [note("1", folder: "10")],
            accountLookup: ["1": "iCloud"],
            folderLookup: [:],
            outputRoot: root
        )
        XCTAssertTrue(healed.isEmpty)
    }

    // MARK: - Sync format switch

    private let syncedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func syncedNote(_ id: String) -> NotesNote {
        NotesNote(
            id: id, title: "Note \(id)", plaintext: "", htmlBody: nil,
            creationDate: syncedDate, modificationDate: syncedDate,
            folderId: "10", accountId: "1", attachments: []
        )
    }

    private func formatEntry(_ path: String, attachments: [String] = [], format: String?) -> SyncManifest.SyncedNoteEntry {
        SyncManifest.SyncedNoteEntry(
            modificationDate: syncedDate, exportedPath: path, attachmentPaths: attachments, format: format
        )
    }

    func test_syncManifest_withoutFormatDecodesAndIsTakenAsTheCurrentFormat() throws {
        let json = """
        {"version": 1, "lastSync": 1700000000,
         "notes": {"1": {"modificationDate": 1700000000, "exportedPath": "iCloud/Notes/A.md", "attachmentPaths": []}}}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var manifest = try decoder.decode(SyncManifest.self, from: Data(json.utf8))
        XCTAssertNil(manifest.format)
        XCTAssertNil(manifest.notes["1"]?.format)
        XCTAssertTrue(manifest.notesNeedingExport(from: [syncedNote("1")]).isEmpty)

        let root = try makeTempDirectory()
        try writeFile("iCloud/Notes/A.md", under: root)
        let outcome = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("1")], format: .html, outputRoot: root)

        XCTAssertNil(outcome.previousFormat)
        XCTAssertNil(outcome.logMessage(newFormat: .html))
        XCTAssertEqual(outcome.removedFileCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("iCloud/Notes/A.md").path))
        XCTAssertEqual(manifest.format, "HTML")
        XCTAssertEqual(manifest.notes["1"]?.format, "HTML", "legacy entries are stamped with the assumed format")
        XCTAssertTrue(manifest.notesNeedingExport(from: [syncedNote("1")]).isEmpty, "unchanged note stays up to date")
    }

    func test_syncManifest_formatRoundTripsAndIsStampedOnExports() throws {
        var manifest = SyncManifest.empty(format: .markdown)
        manifest.recordExport(noteId: "1", modificationDate: syncedDate, exportedPath: "iCloud/Notes/A.md")
        XCTAssertEqual(manifest.notes["1"]?.format, "MD")

        let dir = try makeTempDirectory()
        try manifest.save(to: dir)
        let loaded = try XCTUnwrap(SyncManifest.load(from: dir))
        XCTAssertEqual(loaded.format, "MD")
        XCTAssertEqual(loaded.notes["1"]?.format, "MD")

        // A manifest that never recorded a format writes no format key, so
        // older builds read it exactly as before.
        try SyncManifest.empty().save(to: dir)
        let raw = try String(contentsOf: dir.appendingPathComponent(SyncManifest.filename), encoding: .utf8)
        XCTAssertFalse(raw.contains("\"format\""), raw)
    }

    func test_applySyncFormatChange_removesOnlyManifestListedFilesOfSelectedNotes() throws {
        let root = try makeTempDirectory()
        let a = "iCloud/Notes/A.md"
        let aImage = "iCloud/Notes/A (Attachments)/image.png"
        let b = "iCloud/Notes/B.md"
        let mine = "iCloud/Notes/Mine.md"
        let mineInAttachments = "iCloud/Notes/A (Attachments)/kept.txt"
        for path in [a, aImage, b, mine] { try writeFile(path, under: root) }
        // A second note's attachment folder, with only listed files in it.
        let c = "iCloud/Notes/C.md"
        let cImage = "iCloud/Notes/C (Attachments)/photo.jpg"
        try writeFile(c, under: root)
        try writeFile(cImage, under: root)
        try writeFile(mineInAttachments, under: root)

        var manifest = SyncManifest(lastSync: syncedDate, notes: [
            "a": formatEntry(a, attachments: [aImage], format: "MD"),
            "b": formatEntry(b, format: "MD"),
            "c": formatEntry(c, attachments: [cImage], format: "MD"),
        ], format: "MD")

        // "b" is outside this run's selection.
        let selected = [syncedNote("a"), syncedNote("c")]
        let outcome = applySyncFormatChange(manifest: &manifest, selected: selected, format: .html, outputRoot: root)

        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
        XCTAssertEqual(outcome.previousFormat, "MD")
        XCTAssertEqual(outcome.reexportedNoteIds, ["a", "c"])
        XCTAssertEqual(outcome.removedFileCount, 4)
        XCTAssertTrue(outcome.failed.isEmpty)
        XCTAssertEqual(
            outcome.logMessage(newFormat: .html),
            "Format changed from MD to HTML: re-exporting 2 note(s) and removing 4 old file(s)"
        )
        XCTAssertFalse(exists(a))
        XCTAssertFalse(exists(aImage))
        XCTAssertFalse(exists(c))
        XCTAssertFalse(exists("iCloud/Notes/C (Attachments)"), "an attachment folder left empty is removed")
        XCTAssertTrue(exists(mineInAttachments), "a file the manifest did not list is never deleted")
        XCTAssertTrue(exists(mine), "a file the manifest did not list is never deleted")
        XCTAssertTrue(exists(b), "a note outside the selection keeps its files")

        XCTAssertEqual(manifest.format, "HTML")
        XCTAssertNil(manifest.notes["a"])
        XCTAssertNil(manifest.notes["c"])
        XCTAssertEqual(manifest.notes["b"]?.format, "MD", "the unselected note is still known as Markdown")
        XCTAssertEqual(
            manifest.notesNeedingExport(from: [syncedNote("a"), syncedNote("b")]).map(\.id), ["a", "b"],
            "a stale entry needs export even when the note is unchanged"
        )

        // A later sync that covers "b" picks it up without a manifest-level change.
        let later = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("b")], format: .html, outputRoot: root)
        XCTAssertNil(later.previousFormat)
        XCTAssertEqual(later.reexportedNoteIds, ["b"])
        XCTAssertFalse(exists(b))
        XCTAssertTrue(exists(mine))
        XCTAssertEqual(
            later.logMessage(newFormat: .html),
            "Re-exporting 1 note(s) last synced in another format as HTML and removing 1 old file(s)"
        )
    }

    func test_applySyncFormatChange_sameFormatChangesNothing() throws {
        let root = try makeTempDirectory()
        try writeFile("iCloud/Notes/A.md", under: root)
        var manifest = SyncManifest(lastSync: syncedDate, notes: [
            "a": formatEntry("iCloud/Notes/A.md", format: "MD")
        ], format: "MD")

        let outcome = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("a")], format: .markdown, outputRoot: root)

        XCTAssertNil(outcome.previousFormat)
        XCTAssertNil(outcome.logMessage(newFormat: .markdown))
        XCTAssertTrue(outcome.reexportedNoteIds.isEmpty)
        XCTAssertNotNil(manifest.notes["a"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("iCloud/Notes/A.md").path))
        XCTAssertTrue(manifest.notesNeedingExport(from: [syncedNote("a")]).isEmpty)
    }

    func test_applySyncFormatChange_sameExtensionFormatsStillSwitch() throws {
        // Markdown and Anytype both write .md; the switch must still re-export.
        let root = try makeTempDirectory()
        try writeFile("iCloud/Notes/A.md", under: root)
        var manifest = SyncManifest(lastSync: syncedDate, notes: [
            "a": formatEntry("iCloud/Notes/A.md", format: "MD")
        ], format: "MD")

        let outcome = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("a")], format: .anytype, outputRoot: root)

        XCTAssertEqual(outcome.reexportedNoteIds, ["a"])
        XCTAssertNil(manifest.notes["a"])
        XCTAssertEqual(manifest.notesNeedingExport(from: [syncedNote("a")]).map(\.id), ["a"])
    }

    func test_applySyncFormatChange_keepsEntryWhenOldFileCannotBeRemoved() throws {
        let root = try makeTempDirectory()
        let path = "iCloud/Locked/A.md"
        try writeFile(path, under: root)
        try makeUndeletable(root.appendingPathComponent("iCloud/Locked"))
        var manifest = SyncManifest(lastSync: syncedDate, notes: [
            "a": formatEntry(path, format: "MD")
        ], format: "MD")

        let outcome = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("a")], format: .html, outputRoot: root)

        XCTAssertEqual(outcome.failed.map(\.noteId), ["a"])
        XCTAssertEqual(outcome.skippedNoteIds, ["a"])
        XCTAssertEqual(outcome.removedFileCount, 0)
        XCTAssertEqual(manifest.notes["a"]?.exportedPath, path, "entry is kept so the next sync retries")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
    }

    func test_applySyncFormatChange_countsOnlyFilesThatWereOnDisk() throws {
        // A listed file the user already deleted is not removed by this run,
        // so the log must not count it.
        let root = try makeTempDirectory()
        try writeFile("iCloud/Notes/A.md", under: root)
        var manifest = SyncManifest(lastSync: syncedDate, notes: [
            "a": formatEntry("iCloud/Notes/A.md", attachments: ["iCloud/Notes/A (Attachments)/gone.png"], format: "MD"),
            "b": formatEntry("iCloud/Notes/B.md", format: "MD"),
        ], format: "MD")

        let outcome = applySyncFormatChange(
            manifest: &manifest, selected: [syncedNote("a"), syncedNote("b")], format: .html, outputRoot: root
        )

        XCTAssertEqual(outcome.reexportedNoteIds, ["a", "b"], "a note whose files are already gone is still re-exported")
        XCTAssertEqual(outcome.removedFileCount, 1)
        XCTAssertEqual(
            outcome.report(newFormat: .html),
            SyncFormatChangeReport(
                previousFormat: "MD", newFormat: "HTML", reexportedNotes: 2, removedFiles: 1, notRemoved: [],
                message: "Format changed from MD to HTML: re-exporting 2 note(s) and removing 1 old file(s)"
            )
        )
    }

    func test_syncFormatChangeReport_isNilWhenNothingChangedAndListsFailures() throws {
        XCTAssertNil(SyncFormatChangeOutcome().report(newFormat: .html))

        let root = try makeTempDirectory()
        let path = "iCloud/Locked/A.md"
        try writeFile(path, under: root)
        try makeUndeletable(root.appendingPathComponent("iCloud/Locked"))
        var manifest = SyncManifest(lastSync: syncedDate, notes: ["a": formatEntry(path, format: "MD")], format: "MD")
        let outcome = applySyncFormatChange(manifest: &manifest, selected: [syncedNote("a")], format: .html, outputRoot: root)

        let report = try XCTUnwrap(outcome.report(newFormat: .html))
        XCTAssertEqual(report.notRemoved, [path])
        XCTAssertEqual(report.reexportedNotes, 0)
        XCTAssertEqual(report.removedFiles, 0)
    }

    // MARK: - HEIC to JPEG

    func test_heicToJPEG_keepsSizeAndOrientation() throws {
        // A 40x20 image written as HEIC, marked as rotated (EXIF orientation 6).
        let width = 40, height = 20
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())

        let heic = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(heic, "public.heic" as CFString, 1, nil) else {
            throw XCTSkip("HEIC encoding is not available on this machine")
        }
        CGImageDestinationAddImage(encoder, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else {
            throw XCTSkip("HEIC encoding is not available on this machine")
        }

        let jpeg = try XCTUnwrap(HTMLAttachmentProcessor.jpegData(fromHEIC: heic as Data))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, width)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, height)
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 6,
                       "orientation travels as metadata instead of being lost")
    }

    func test_heicToJPEG_rejectsNonImageData() {
        XCTAssertNil(HTMLAttachmentProcessor.jpegData(fromHEIC: Data("not an image".utf8)))
    }

    // MARK: - Export time estimate

    private func estimateNote(attachments: [String]) -> NotesNote {
        NotesNote(
            id: UUID().uuidString, title: "n", plaintext: "", htmlBody: nil,
            creationDate: Date(), modificationDate: Date(), folderId: "1", accountId: "1",
            attachments: attachments.enumerated().map { NotesAttachment(id: "a\($0.offset)", typeUTI: $0.element, filename: nil) },
            isDeleted: false, isInHiddenFolder: false
        )
    }

    func test_estimateCost_weighsAttachmentsByType() {
        XCTAssertEqual(ExportTimeEstimator.cost(of: estimateNote(attachments: []), includeAttachments: true), 1)
        let heic = ExportTimeEstimator.cost(of: estimateNote(attachments: ["public.heic"]), includeAttachments: true)
        let jpeg = ExportTimeEstimator.cost(of: estimateNote(attachments: ["public.jpeg"]), includeAttachments: true)
        let other = ExportTimeEstimator.cost(of: estimateNote(attachments: ["com.apple.notes.table"]), includeAttachments: true)
        XCTAssertGreaterThan(heic, jpeg)
        XCTAssertGreaterThan(jpeg, other)
        XCTAssertGreaterThan(other, 1)
        // Without attachments only placeholders are rendered.
        XCTAssertLessThan(ExportTimeEstimator.cost(of: estimateNote(attachments: ["public.heic"]), includeAttachments: false), 1.5)
    }

    func test_estimate_waitsForEnoughToGoOn() {
        var estimator = ExportTimeEstimator(totalWork: 100)
        estimator.noteFinished(cost: 1, elapsed: 0.5)
        estimator.noteFinished(cost: 1, elapsed: 1)
        XCTAssertNil(estimator.remaining(elapsed: 1), "two notes is not enough")
        estimator.noteFinished(cost: 1, elapsed: 1.5)
        XCTAssertNil(estimator.remaining(elapsed: 1.5), "nor is under two seconds")
        estimator.noteFinished(cost: 1, elapsed: 2)
        XCTAssertNotNil(estimator.remaining(elapsed: 2))
    }

    func test_estimate_countsWorkLeftNotNotesLeft() {
        // Same speed so far; one run has heavy notes left, the other light ones.
        var light = ExportTimeEstimator(totalWork: 10 + 10)    // 10 light notes left
        var heavy = ExportTimeEstimator(totalWork: 10 + 70)    // 10 photo notes left
        for second in 1...10 {
            light.noteFinished(cost: 1, elapsed: Double(second))
            heavy.noteFinished(cost: 1, elapsed: Double(second))
        }
        let lightLeft = try! XCTUnwrap(light.remaining(elapsed: 10))
        let heavyLeft = try! XCTUnwrap(heavy.remaining(elapsed: 10))
        XCTAssertEqual(lightLeft, 10, accuracy: 1)
        XCTAssertEqual(heavyLeft, 70, accuracy: 5)
    }

    func test_estimate_followsASlowdownWithinSeconds() {
        // 60 s at 2 units/s, then the rate drops to 0.5 units/s.
        var estimator = ExportTimeEstimator(totalWork: 1000)
        var t = 0.0
        while t < 60 { t += 0.5; estimator.noteFinished(cost: 1, elapsed: t) }
        _ = estimator.remaining(elapsed: t)
        let slowStart = t
        while t < slowStart + 30 { t += 2; estimator.noteFinished(cost: 1, elapsed: t) }
        // Let the shown value catch up through its once-a-second updates.
        var shown = 0.0
        for step in 1...40 { shown = estimator.remaining(elapsed: t + Double(step)) ?? 0 }
        let left = 1000 - estimator.doneWork
        // The average since the start (about 1.5 units/s) would say left / 1.5.
        XCTAssertGreaterThan(shown, left / 1.5 * 1.5,
                             "should reflect the recent 0.5 units/s, not the overall average")
    }

    func test_estimate_dropsAtOnceButRisesGradually() {
        var estimator = ExportTimeEstimator(totalWork: 1000)
        var t = 0.0
        while t < 20 { t += 1; estimator.noteFinished(cost: 10, elapsed: t) }
        let first = try! XCTUnwrap(estimator.remaining(elapsed: t))
        // Within a second the shown value only counts down.
        let sameSecond = try! XCTUnwrap(estimator.remaining(elapsed: t + 0.4))
        XCTAssertEqual(sameSecond, first - 0.4, accuracy: 0.001)

        // A sudden stall: one note in 5 s. The raw estimate jumps; the shown
        // one rises only part of the way.
        t += 5
        estimator.noteFinished(cost: 1, elapsed: t)
        let afterStall = try! XCTUnwrap(estimator.remaining(elapsed: t))
        let projected = first - 5
        // By hand: the rate falls from 10 to about 6.1 units/s, so the raw
        // estimate is about 130 s; the shown one goes from 75 to about 91.
        XCTAssertGreaterThan(afterStall, projected)
        XCTAssertLessThan(afterStall, 100, "a single stall must not move it all the way")
    }

    func test_estimateDescription_roundsToReadableUnits() {
        XCTAssertEqual(ExportTimeEstimator.describe(4), "a few seconds")
        XCTAssertEqual(ExportTimeEstimator.describe(42), "about 40 sec")
        XCTAssertEqual(ExportTimeEstimator.describe(227), "about 4 min")
        XCTAssertEqual(ExportTimeEstimator.describe(3600), "about 1 hr")
        XCTAssertEqual(ExportTimeEstimator.describe(4800), "about 1 hr 20 min")
    }
}

// MARK: - CLI progress line

final class CLIProgressReporterTests: XCTestCase {

    /// Collects what a reporter writes instead of sending it to stderr.
    private final class Sink {
        var chunks: [String] = []
        var text: String { chunks.joined() }
    }

    private func event(
        _ current: Int, of total: Int, cost: Double? = 1, totalWork: Double = 100, at elapsed: TimeInterval
    ) -> CLIExportEngine.ProgressEvent {
        CLIExportEngine.ProgressEvent(
            current: current, total: total, finishedCost: cost, totalWork: totalWork, elapsed: elapsed
        )
    }

    func test_liveProgressLine_usesTheAppWording() {
        XCTAssertEqual(CLIOutput.liveProgressLine(current: 12, total: 340, remaining: 227),
                       "[12/340] about 4 min remaining")
        XCTAssertEqual(CLIOutput.liveProgressLine(current: 12, total: 340, remaining: 4),
                       "[12/340] a few seconds remaining")
        XCTAssertEqual(CLIOutput.liveProgressLine(current: 1, total: 340, remaining: nil),
                       "[1/340] estimating time remaining\u{2026}")
        // Done: the count alone, whatever the estimate says.
        XCTAssertEqual(CLIOutput.liveProgressLine(current: 340, total: 340, remaining: 30), "[340/340]")
    }

    func test_plainProgressLine_isTheCountAlone() {
        XCTAssertEqual(CLIOutput.plainProgressLine(current: 3, total: 10), "[3/10]")
    }

    func test_mode_isLiveOnlyOnACapableTerminal() {
        XCTAssertEqual(CLIProgressReporter.mode(stderrIsTerminal: false, environment: ["TERM": "xterm-256color"]), .lines)
        XCTAssertEqual(CLIProgressReporter.mode(stderrIsTerminal: true, environment: ["TERM": "dumb"]), .lines)
        XCTAssertEqual(CLIProgressReporter.mode(stderrIsTerminal: true, environment: [:]), .lines)
        XCTAssertEqual(CLIProgressReporter.mode(stderrIsTerminal: true, environment: ["TERM": "xterm-256color"]), .live)
    }

    func test_linesMode_printsTheSameLinesAsBefore() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .lines, write: { sink.chunks.append($0) })
        // Plenty of notes and time for an estimate; it must not appear.
        for n in 1...30 { reporter.report(event(n, of: 30, at: Double(n))) }
        reporter.printAbove("Warning: something")
        reporter.finish()
        let expected = (1...30).map { "[\($0)/30]\n" }.joined() + "Warning: something\n"
        XCTAssertEqual(sink.text, expected)
        XCTAssertFalse(sink.text.contains("\u{1B}"), "no terminal escapes outside a terminal")
        XCTAssertFalse(sink.text.contains("remaining"))
    }

    func test_liveMode_rewritesOneLineWithTheTimeLeft() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        for n in 1...10 { reporter.report(event(n, of: 100, at: Double(n))) }
        XCTAssertTrue(sink.chunks.allSatisfy { $0.hasPrefix(CLIProgressReporter.clearLine) && !$0.contains("\n") })
        XCTAssertEqual(sink.chunks.first, CLIProgressReporter.clearLine + "[1/100] estimating time remaining\u{2026}")
        // 1 unit/s with 90 left.
        XCTAssertEqual(sink.chunks.last, CLIProgressReporter.clearLine + "[10/100] about 2 min remaining")
    }

    func test_liveMode_changesTheTimeLeftAtMostOncePerDisplayInterval() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        // About ten notes a second and slowing, so the raw estimate moves on
        // nearly every note.
        var t = 0.0
        var lastShown: String?
        var lastChange: TimeInterval?
        var changes = 0
        for n in 1...400 {
            t += 0.1 + Double(n) * 0.0005
            let before = sink.chunks.count
            reporter.report(event(n, of: 1000, totalWork: 1000, at: t))
            guard sink.chunks.count > before, let chunk = sink.chunks.last,
                  let range = chunk.range(of: "] ") else { continue }
            let estimate = String(chunk[range.upperBound...])
            guard estimate != lastShown else { continue }
            if let lastChange {
                XCTAssertGreaterThanOrEqual(t - lastChange, ExportTimeEstimator.displayInterval - 1e-9,
                                            "estimate changed again after \(t - lastChange) s")
            }
            lastShown = estimate
            lastChange = t
            changes += 1
        }
        XCTAssertGreaterThan(changes, 2, "the estimate should have moved")
        XCTAssertEqual(sink.chunks.count, 400, "the count still updates on every note")
    }

    func test_liveMode_showsTheFirstEstimateAsSoonAsThereIsOne() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        // Warm-up: under two seconds in, so no estimate yet, but the last
        // event lands just before the first one that has an estimate.
        reporter.report(event(1, of: 100, at: 0.5))
        reporter.report(event(2, of: 100, at: 1.0))
        reporter.report(event(3, of: 100, at: 1.9))
        XCTAssertEqual(sink.chunks.last, CLIProgressReporter.clearLine + "[3/100] estimating time remaining\u{2026}")
        reporter.report(event(4, of: 100, at: 2.0))
        XCTAssertEqual(sink.chunks.last, CLIProgressReporter.clearLine + "[4/100] about 50 sec remaining")
    }

    func test_liveMode_eachChangeIsTheEstimatorsFreshValue() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        var estimator = ExportTimeEstimator(totalWork: 1000)
        var lastUpdate: TimeInterval?
        var t = 0.0
        var checked = 0
        for n in 1...400 {
            t += 0.07 + Double(n % 7) * 0.02
            reporter.report(event(n, of: 1000, totalWork: 1000, at: t))
            estimator.noteFinished(cost: 1, elapsed: t)
            let remaining = estimator.remaining(elapsed: t)
            guard let remaining else { continue }
            // The estimator blends a new value on its first estimate and
            // then once per display interval; at those events the line must
            // show exactly that value.
            let fresh = lastUpdate.map { t - $0 >= ExportTimeEstimator.displayInterval } ?? true
            guard fresh else { continue }
            lastUpdate = t
            let expected = CLIOutput.liveProgressLine(current: n, total: 1000, remaining: remaining)
            XCTAssertEqual(sink.chunks.last, CLIProgressReporter.clearLine + expected, "at t=\(t)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 10)
    }

    func test_liveMode_printsMessagesAboveTheLineAndClearsItAtTheEnd() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        reporter.printAbove("before any progress")
        XCTAssertEqual(sink.chunks.last, "before any progress\n")

        reporter.report(event(1, of: 5, at: 0.5))
        let line = "[1/5] estimating time remaining\u{2026}"
        reporter.printAbove("Warning: attachment missing")
        XCTAssertEqual(sink.chunks.last,
                       CLIProgressReporter.clearLine + "Warning: attachment missing\n" + line)

        reporter.finish()
        XCTAssertEqual(sink.chunks.last, CLIProgressReporter.clearLine)
        let count = sink.chunks.count
        reporter.finish()
        XCTAssertEqual(sink.chunks.count, count, "a second finish writes nothing")
    }

    func test_liveMode_doesNotRewriteAnUnchangedLine() {
        let sink = Sink()
        let reporter = CLIProgressReporter(mode: .live, write: { sink.chunks.append($0) })
        reporter.report(event(1, of: 5, at: 0.1))
        reporter.report(event(1, of: 5, cost: nil, at: 0.2))
        XCTAssertEqual(sink.chunks.count, 1)
    }
}
