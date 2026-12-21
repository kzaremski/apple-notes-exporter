//
//  NotesRepository.swift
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
import OSLog
import SQLite3

// MARK: - Repository Protocol

/// Protocol defining all Notes data access operations
protocol NotesRepository {
    /// Fetch all accounts from the Notes database
    func fetchAccounts() async throws -> [NotesAccount]

    /// Fetch the folders Apple Notes shows. Deleted folders, folders under a
    /// deleted folder, folders of a deleted account and the Recently Deleted
    /// folder itself are left out.
    func fetchFolders() async throws -> [NotesFolder]

    /// Every folder, hidden ones included, with the reasons each is hidden.
    /// For diagnostics (`list-folders --diagnose` and `--include-hidden`).
    func fetchFolderVisibility() async throws -> FolderVisibilityReport

    /// Fetch notes. Recently Deleted notes (see `NotesNote.isDeleted`) are
    /// omitted unless `includeDeleted` is true.
    func fetchNotes(includeDeleted: Bool) async throws -> [NotesNote]

    /// Fetch binary data for a specific attachment
    func fetchAttachment(id: String) async throws -> Data

    /// Fetch filename for a specific attachment
    func fetchAttachmentFilename(id: String) async -> String?

    /// Fetch child attachments for a gallery container
    func fetchGalleryChildren(galleryId: String, accountId: String?) async throws -> [GalleryChild]

    /// Generate HTML for a specific note (called during export)
    func generateHTML(forNoteId noteId: String) async throws -> String

    /// Replace attachment placeholders in a note's HTML (called during export)
    func processAttachmentHTML(
        _ html: String,
        attachments: [NotesAttachment],
        attachmentPaths: [String: String],
        exportDirectory: String?,
        embedImages: Bool,
        linkEmbeddedImages: Bool
    ) async -> String

    /// Build complete hierarchy of accounts, folders, and notes
    func fetchHierarchy(sortBy: NoteSortOption, foldersOnTop: Bool) async throws -> NotesHierarchy

    /// Drop any cached NoteStore snapshot so the next fetch reopens the live file.
    func invalidateCache()
}

extension NotesRepository {
    func fetchNotes() async throws -> [NotesNote] {
        try await fetchNotes(includeDeleted: false)
    }

    /// Default for repositories without folder state: every folder they
    /// return is shown, none is hidden.
    func fetchFolderVisibility() async throws -> FolderVisibilityReport {
        let folders = try await fetchFolders()
        return FolderVisibilityReport(
            records: folders.map { FolderVisibilityRecord(folder: $0) },
            schemaVersion: nil,
            visibilityAvailable: false,
            columns: [:]
        )
    }
}

// MARK: - Gallery Child

struct GalleryChild {
    let id: String
    let data: Data
    let filename: String?
    let uti: String?
}

// MARK: - Repository Errors

enum RepositoryError: Error, LocalizedError {
    case databaseUnavailable
    case itemNotFound(String)
    case attachmentNotFound(String)
    case decodingError(String)

    var errorDescription: String? {
        switch self {
        case .databaseUnavailable:
            return "Unable to access the Notes database. Please ensure Full Disk Access is granted."
        case .itemNotFound(let id):
            return "Item with ID '\(id)' was not found in the database."
        case .attachmentNotFound(let id):
            return "Attachment '\(id)' was not found or could not be retrieved."
        case .decodingError(let details):
            return "Failed to decode data from database: \(details)"
        }
    }
}

// MARK: - Database Implementation (C Parser Backend)

/// Concrete implementation using the C AppleNotesKit parser
class DatabaseNotesRepository: NotesRepository, @unchecked Sendable {
    let databasePath: String
    private let dbLock = NSLock()
    /// Apple's libsqlite3 is compiled SQLITE_CONFIG_MULTITHREAD and asserts if
    /// a connection is used off the thread that opened it. All C parser calls
    /// stay on this queue so loadNotes' parallel fetches cannot share the
    /// snapshot handle across threads.
    private let dbQueue = DispatchQueue(label: "com.zaremski.AppleNotesExporter.notestore", qos: .userInitiated)
    private var cachedDB: OpaquePointer?
    private var skippedStubNoteCount = 0

    /// Contentless stub rows (no title, body or dates) the parser skipped in
    /// the most recent fetchNotes call. Diagnostic only; 0 before any fetch.
    var lastSkippedStubNoteCount: Int {
        dbLock.lock()
        defer { dbLock.unlock() }
        return skippedStubNoteCount
    }

    /// Initialize with custom database path (useful for testing)
    init(databasePath: String = defaultNotesDatabasePath()) {
        self.databasePath = resolvedFilePath(databasePath)
    }

    deinit {
        dbQueue.sync {
            dbLock.lock()
            if let db = cachedDB {
                ane_close(db)
                cachedDB = nil
            }
            dbLock.unlock()
        }
    }

    // MARK: - Internal C Handle Helpers

    /// Shared snapshot handle. Copied from the live NoteStore (WAL-aware) on
    /// first use so concurrent fetches do not each copy a tens-of-MB file.
    private func openDB() -> OpaquePointer? {
        dbLock.lock()
        defer { dbLock.unlock() }
        if cachedDB == nil {
            cachedDB = ane_open(databasePath)
            if let db = cachedDB {
                let version = Int(ane_get_version(db).rawValue)
                Logger.noteQuery.info("Opened NoteStore snapshot, schema version \(version)")
                ane_prefetch_attachments(db)
                Self.logFolderVisibility(db)
            } else {
                Logger.noteQuery.error("ane_open failed for \(self.databasePath)")
            }
        }
        return cachedDB
    }

    /// One aggregate log line per opened snapshot: how many folders are
    /// hidden, and for which reasons. Counts only, never folder names.
    private static func logFolderVisibility(_ db: OpaquePointer) {
        if ane_get_version(db).rawValue != ANE_VERSION_LEGACY.rawValue
            && ane_folder_visibility_available(db) == 0 {
            Logger.noteQuery.error("Folder visibility query failed; using the minimal folder query (deleted folders are still left out, descendants and trash are not)")
            return
        }
        var count = 0
        guard let raw = ane_fetch_all_folders(db, &count) else { return }
        defer { ane_free_folders(raw, count) }
        var hidden = 0
        var perReason: [String: Int] = [:]
        for i in 0..<count {
            let reason = FolderHiddenReason(rawValue: Int(raw[i].hidden_reason))
            if reason.hidesFolder { hidden += 1 }
            for name in reason.names { perReason[name, default: 0] += 1 }
        }
        guard hidden > 0 || !perReason.isEmpty else { return }
        let summary = perReason.keys.sorted().map { "\($0)=\(perReason[$0]!)" }.joined(separator: " ")
        Logger.noteQuery.info("Folders: \(count, privacy: .public) total, \(hidden, privacy: .public) hidden; reasons: \(summary, privacy: .public)")
    }

    func invalidateCache() {
        dbQueue.sync {
            dbLock.lock()
            if let db = cachedDB {
                ane_close(db)
                cachedDB = nil
            }
            dbLock.unlock()
        }
    }

    // MARK: - Fetch Methods

    func fetchAccounts() async throws -> [NotesAccount] {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                var count: Int = 0
                guard let raw = ane_fetch_accounts(db, &count), count > 0 else {
                    continuation.resume(returning: [])
                    return
                }
                defer { ane_free_accounts(raw, count) }

                var accounts: [NotesAccount] = []
                accounts.reserveCapacity(count)

                for i in 0..<count {
                    let a = raw[i]
                    let identifier = a.identifier != nil ? String(cString: a.identifier) : ""
                    let name = a.name != nil ? String(cString: a.name) : "Unknown"

                    // Map account_type from C (ZACCOUNTTYPE): -1=unknown, 0=local, 1=exchange, 2=imap, 3=iCloud, 4=google
                    let accountType: NotesAccount.AccountType
                    switch a.account_type {
                    case 0: accountType = .local
                    case 1: accountType = .exchange
                    case 2: accountType = .imap
                    case 3: accountType = .iCloud
                    case 4: accountType = .google
                    default: accountType = .iCloud  // Default for unknown
                    }

                    accounts.append(NotesAccount(
                        id: "\(a.pk)",
                        name: name,
                        identifier: identifier,
                        accountType: accountType
                    ))
                }

                continuation.resume(returning: accounts)
            }
        }
    }

    func fetchFolders() async throws -> [NotesFolder] {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                var count: Int = 0
                guard let raw = ane_fetch_folders(db, &count), count > 0 else {
                    continuation.resume(returning: [])
                    return
                }
                defer { ane_free_folders(raw, count) }

                var folders: [NotesFolder] = []
                folders.reserveCapacity(count)

                for i in 0..<count {
                    let f = raw[i]
                    let title = f.title != nil ? String(cString: f.title) : "Untitled"

                    folders.append(NotesFolder(
                        id: "\(f.pk)",
                        name: title,
                        parentId: f.parent_pk >= 0 ? "\(f.parent_pk)" : nil,
                        accountId: f.account_pk >= 0 ? "\(f.account_pk)" : "",
                        identifier: f.identifier != nil ? String(cString: f.identifier) : ""
                    ))
                }

                continuation.resume(returning: folders)
            }
        }
    }

    /// Diagnostic columns reported by `fetchFolderVisibility`, in output order.
    static let folderStateColumns = [
        "ZIDENTIFIER", "ZPARENT", "ZOWNER", "ZMARKEDFORDELETION", "ZFOLDERTYPE",
        "ZNEEDSINITIALFETCHFROMCLOUD", "ZUNAPPLIEDENCRYPTEDRECORDDATA",
        "ZSMARTFOLDERQUERYJSON", "ZMINIMUMSUPPORTEDNOTESVERSION",
    ]

    func fetchFolderVisibility() async throws -> FolderVisibilityReport {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                var columns: [String: Bool] = [:]
                for name in Self.folderStateColumns {
                    columns[name] = ane_schema_has_column(db, name) != 0
                }

                var count: Int = 0
                let raw = ane_fetch_all_folders(db, &count)
                defer { ane_free_folders(raw, count) }

                var records: [FolderVisibilityRecord] = []
                records.reserveCapacity(count)
                if let raw = raw {
                    for i in 0..<count {
                        let f = raw[i]
                        records.append(FolderVisibilityRecord(
                            folder: NotesFolder(
                                id: "\(f.pk)",
                                name: f.title != nil ? String(cString: f.title) : "Untitled",
                                parentId: f.parent_pk >= 0 ? "\(f.parent_pk)" : nil,
                                accountId: f.account_pk >= 0 ? "\(f.account_pk)" : "",
                                identifier: f.identifier != nil ? String(cString: f.identifier) : ""
                            ),
                            hiddenReason: FolderHiddenReason(rawValue: Int(f.hidden_reason)),
                            folderType: f.folder_type >= 0 ? Int(f.folder_type) : nil,
                            ownerState: FolderOwnerState(rawValue: Int(f.owner_state)) ?? .unknown
                        ))
                    }
                }

                continuation.resume(returning: FolderVisibilityReport(
                    records: records,
                    schemaVersion: Int(ane_get_version(db).rawValue),
                    visibilityAvailable: ane_folder_visibility_available(db) != 0,
                    columns: columns
                ))
            }
        }
    }

    // MARK: - Title Fallback

    /// Display title for a note row. A non-blank stored title wins. Otherwise
    /// the creation date (yyyy-MM-dd, in `timeZone`), then the modification
    /// date, then "Untitled". Dates are compared as raw seconds since
    /// 2001-01-01, because a missing date reads as 0 and would otherwise
    /// format as 2001-01-01, or 2000-12-31 west of UTC.
    static func noteTitle(
        rawTitle: String?,
        creationDate: Double,
        modificationDate: Double,
        timeZone: TimeZone = .current
    ) -> String {
        if let raw = rawTitle {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let fallbackDate: Double
        if creationDate != 0 {
            fallbackDate = creationDate
        } else if modificationDate != 0 {
            fallbackDate = modificationDate
        } else {
            return "Untitled"
        }
        // Locale and calendar stay the user's, as before, so fallback titles
        // (and the filenames derived from them) do not change for existing notes.
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSinceReferenceDate: fallbackDate))
    }

    func fetchNotes(includeDeleted: Bool = false) async throws -> [NotesNote] {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                var count: Int = 0
                let fetched = ane_fetch_notes(db, &count)
                let skippedStubs = ane_last_skipped_stub_count(db)
                self.dbLock.lock()
                self.skippedStubNoteCount = Int(skippedStubs)
                self.dbLock.unlock()
                if skippedStubs > 0 {
                    Logger.noteQuery.info("Skipped \(skippedStubs, privacy: .public) contentless stub note rows (no title, body or dates)")
                }
                guard let raw = fetched, count > 0 else {
                    ane_free_notes(fetched, count)
                    continuation.resume(returning: [])
                    return
                }
                defer { ane_free_notes(raw, count) }

                // Create HTML generator with the C parser's sqlite handle for inline queries
                let htmlGen = NoteHTMLGenerator(database: db)

                var notes: [NotesNote] = []
                notes.reserveCapacity(count)

                for i in 0..<count {
                    let n = raw[i]

                    // Title: one resolved column (ZTITLE2 when any ICNote row uses it,
                    // otherwise ZTITLE1; see _resolve_title_col in AppleNotesKit.c).
                    // Pure ink drawings and other untitled notes fall back to a date.
                    let title = Self.noteTitle(
                        rawTitle: n.title.map { String(cString: $0) },
                        creationDate: n.creation_date,
                        modificationDate: n.modification_date
                    )

                    // Convert CoreTime dates to Swift Date
                    // CoreTime is seconds since 2001-01-01, Date(timeIntervalSinceReferenceDate:) uses the same epoch
                    let creationDate = Date(timeIntervalSinceReferenceDate: n.creation_date)
                    let modificationDate = Date(timeIntervalSinceReferenceDate: n.modification_date)

                    // Extract protobuf data
                    var plaintext = ""
                    var attachments: [NotesAttachment] = []

                    if n.protobuf_data != nil && n.protobuf_len > 0 {
                        let data = Data(bytes: n.protobuf_data, count: n.protobuf_len)

                        // Legacy notes have raw text, not gzipped protobuf
                        if n.is_legacy != 0 {
                            plaintext = String(data: data, encoding: .utf8) ?? ""
                        } else {
                            // Extract plaintext and attachments from protobuf
                            plaintext = htmlGen.extractPlaintext(fromProtobufData: data) ?? ""
                            let rawAttachments = htmlGen.extractAttachments(fromProtobufData: data)

                            // Validate attachment ownership: filter out stale/orphaned
                            // attachment references that may linger in protobuf data
                            // after notes are deleted or content is synced (#26)
                            attachments = rawAttachments.compactMap { att in
                                let owns = ane_validate_attachment_owner(db, att.id, n.pk)
                                guard owns != 0 else { return nil }
                                return NotesAttachment(
                                    id: att.id,
                                    typeUTI: att.typeUTI,
                                    filename: att.filepath
                                )
                            }
                        }
                    }

                    notes.append(NotesNote(
                        id: "\(n.pk)",
                        title: title,
                        plaintext: plaintext,
                        htmlBody: nil,  // Generated on-demand during export
                        creationDate: creationDate,
                        modificationDate: modificationDate,
                        folderId: n.folder_pk >= 0 ? "\(n.folder_pk)" : "",
                        accountId: n.account_pk >= 0 ? "\(n.account_pk)" : "",
                        attachments: attachments,
                        identifier: n.identifier != nil ? String(cString: n.identifier) : "",
                        // A note in a folder Notes does not show (the trash
                        // folder, a deleted folder, ...) is Recently Deleted
                        // for every consumer, so it is set once, here.
                        isDeleted: n.marked_for_deletion != 0 || n.in_hidden_folder != 0,
                        isInHiddenFolder: n.in_hidden_folder != 0
                    ))
                }

                continuation.resume(returning: includeDeleted ? notes : notes.filter { !$0.isDeleted })
            }
        }
    }

    func fetchAttachment(id: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                // Use the C parser's full attachment resolution chain
                guard let result = ane_fetch_attachment(db, id, nil) else {
                    continuation.resume(throwing: RepositoryError.attachmentNotFound(id))
                    return
                }
                defer { ane_free_attachment_data(result) }

                if result.pointee.data != nil && result.pointee.len > 0 {
                    let data = Data(bytes: result.pointee.data, count: result.pointee.len)
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: RepositoryError.attachmentNotFound(id))
                }
            }
        }
    }

    func fetchGalleryChildren(galleryId: String, accountId: String?) async throws -> [GalleryChild] {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                ane_prefetch_attachments(db)

                var count: Int = 0
                guard let children = ane_fetch_gallery_children(db, galleryId, accountId, &count),
                      count > 0 else {
                    continuation.resume(returning: [])
                    return
                }
                defer { ane_free_gallery_children(children, count) }

                var results: [GalleryChild] = []
                for i in 0..<count {
                    let child = children[i]
                    guard let idPtr = child.identifier else { continue }
                    guard child.data != nil && child.data_len > 0 else { continue }

                    results.append(GalleryChild(
                        id: String(cString: idPtr),
                        data: Data(bytes: child.data, count: child.data_len),
                        filename: child.filename.map { String(cString: $0) },
                        uti: child.type_uti.map { String(cString: $0) }
                    ))
                }
                continuation.resume(returning: results)
            }
        }
    }

    func fetchAttachmentFilename(id: String) async -> String? {
        await withCheckedContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(returning: nil)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                // Try the prefetch cache first for O(1) lookup
                let cached = ane_lookup_attachment(db, id)
                if let meta = cached {
                    // Prefer media_filename, fall back to attachment filename
                    if let mediaFn = meta.pointee.media_filename {
                        continuation.resume(returning: String(cString: mediaFn))
                        return
                    }
                    if let attFn = meta.pointee.filename {
                        continuation.resume(returning: String(cString: attFn))
                        return
                    }
                }

                // Prefetch cache wasn't populated, try direct lookup
                // Two-step: ZIDENTIFIER -> ZMEDIA -> ZFILENAME
                let mediaPk = ane_get_media_pk_for_identifier(db, id)
                if mediaPk >= 0 {
                    let identifierPtr = ane_get_identifier_for_pk(db, mediaPk)
                    if identifierPtr != nil {
                        // Get the media filename
                        let mediaResult = ane_fetch_media(db, mediaPk)
                        if let media = mediaResult {
                            if let fn = media.pointee.filename {
                                let filename = String(cString: fn)
                                ane_free_attachment_data(media)
                                free(identifierPtr)
                                continuation.resume(returning: filename)
                                return
                            }
                            ane_free_attachment_data(media)
                        }
                        free(identifierPtr)
                    }
                }

                continuation.resume(returning: nil)
            }
        }
    }

    func generateHTML(forNoteId noteId: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                // Shared snapshot handle; closed in deinit.

                guard let noteIdInt = Int64(noteId) else {
                    continuation.resume(throwing: RepositoryError.itemNotFound(noteId))
                    return
                }

                // Query the ZDATA blob for this specific note
                guard let sqliteHandle = ane_get_sqlite_handle(db) else {
                    continuation.resume(throwing: RepositoryError.databaseUnavailable)
                    return
                }
                let sqlite = OpaquePointer(sqliteHandle)

                let query = "SELECT data.ZDATA FROM ZICNOTEDATA data WHERE data.ZNOTE = ?"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(sqlite, query, -1, &stmt, nil) == SQLITE_OK else {
                    continuation.resume(throwing: RepositoryError.itemNotFound(noteId))
                    return
                }
                defer { sqlite3_finalize(stmt) }

                sqlite3_bind_int64(stmt, 1, noteIdInt)

                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    continuation.resume(throwing: RepositoryError.itemNotFound(noteId))
                    return
                }

                guard sqlite3_column_type(stmt, 0) == SQLITE_BLOB else {
                    continuation.resume(throwing: RepositoryError.itemNotFound(noteId))
                    return
                }

                let dataSize = sqlite3_column_bytes(stmt, 0)
                guard let dataPointer = sqlite3_column_blob(stmt, 0), dataSize > 0 else {
                    continuation.resume(throwing: RepositoryError.itemNotFound(noteId))
                    return
                }

                let data = Data(bytes: dataPointer, count: Int(dataSize))

                // Generate HTML using the protobuf -> HTML generator
                let htmlGen = NoteHTMLGenerator(database: db)
                if let html = htmlGen.generateHTML(fromProtobufData: data) {
                    continuation.resume(returning: html)
                } else {
                    continuation.resume(throwing: RepositoryError.decodingError("Failed to generate HTML for note \(noteId)"))
                }
            }
        }
    }

    func processAttachmentHTML(
        _ html: String,
        attachments: [NotesAttachment],
        attachmentPaths: [String: String],
        exportDirectory: String?,
        embedImages: Bool,
        linkEmbeddedImages: Bool
    ) async -> String {
        await withCheckedContinuation { continuation in
            self.dbQueue.async {
                guard let db = self.openDB() else {
                    continuation.resume(returning: html)
                    return
                }
                // Shared snapshot handle; closed in deinit. ane_open copies the
                // whole NoteStore, so callers must not open one per note.

                guard let sqliteHandle = ane_get_sqlite_handle(db) else {
                    continuation.resume(returning: html)
                    return
                }

                // dbQueue drains no autorelease pool between blocks, and image
                // conversion autoreleases large AppKit buffers.
                let processed = autoreleasepool {
                    HTMLAttachmentProcessor(database: OpaquePointer(sqliteHandle)).processHTML(
                        html: html,
                        attachments: attachments,
                        attachmentPaths: attachmentPaths,
                        exportDirectory: exportDirectory,
                        embedImages: embedImages,
                        linkEmbeddedImages: linkEmbeddedImages
                    )
                }
                continuation.resume(returning: processed)
            }
        }
    }

    func fetchHierarchy(sortBy: NoteSortOption = .dateModified, foldersOnTop: Bool = true) async throws -> NotesHierarchy {
        // Fetch all data in parallel
        async let accounts = fetchAccounts()
        async let folders = fetchFolders()
        async let notes = fetchNotes()

        // Wait for all to complete
        let (accountsList, foldersList, notesList) = try await (accounts, folders, notes)

        // Build hierarchy with sort options
        return NotesHierarchy.build(
            accounts: accountsList,
            folders: foldersList,
            notes: notesList,
            sortBy: sortBy,
            foldersOnTop: foldersOnTop
        )
    }

}

// MARK: - Mock Implementation (for testing/previews)

/// Mock repository for SwiftUI previews and unit tests
class MockNotesRepository: NotesRepository {
    var mockAccounts: [NotesAccount] = []
    var mockFolders: [NotesFolder] = []
    var mockNotes: [NotesNote] = []
    var mockAttachmentData: Data = Data()

    func fetchAccounts() async throws -> [NotesAccount] {
        try await Task.sleep(nanoseconds: 100_000_000)
        return mockAccounts
    }

    func fetchFolders() async throws -> [NotesFolder] {
        try await Task.sleep(nanoseconds: 100_000_000)
        return mockFolders
    }

    func fetchNotes(includeDeleted: Bool = false) async throws -> [NotesNote] {
        try await Task.sleep(nanoseconds: 100_000_000)
        return includeDeleted ? mockNotes : mockNotes.filter { !$0.isDeleted }
    }

    func fetchAttachment(id: String) async throws -> Data {
        try await Task.sleep(nanoseconds: 100_000_000)
        return mockAttachmentData
    }

    func fetchAttachmentFilename(id: String) async -> String? {
        return "mock-attachment.bin"
    }

    func fetchGalleryChildren(galleryId: String, accountId: String?) async throws -> [GalleryChild] {
        return []
    }

    func generateHTML(forNoteId noteId: String) async throws -> String {
        try await Task.sleep(nanoseconds: 100_000_000)
        return "<html><body><p>Mock HTML for note \(noteId)</p></body></html>"
    }

    func processAttachmentHTML(
        _ html: String,
        attachments: [NotesAttachment],
        attachmentPaths: [String: String],
        exportDirectory: String?,
        embedImages: Bool,
        linkEmbeddedImages: Bool
    ) async -> String {
        html
    }

    func fetchHierarchy(sortBy: NoteSortOption = .dateModified, foldersOnTop: Bool = true) async throws -> NotesHierarchy {
        NotesHierarchy.build(
            accounts: mockAccounts,
            folders: mockFolders,
            notes: mockNotes,
            sortBy: sortBy,
            foldersOnTop: foldersOnTop
        )
    }

    func invalidateCache() {}

    // MARK: - Mock Data Helpers

    static func preview() -> MockNotesRepository {
        let repo = MockNotesRepository()

        let account = NotesAccount(
            id: "1",
            name: "iCloud",
            identifier: "x-apple-account://sample",
            accountType: .iCloud
        )

        let folder1 = NotesFolder(id: "10", name: "Work", parentId: nil, accountId: "1")
        let folder2 = NotesFolder(id: "11", name: "Personal", parentId: nil, accountId: "1")

        let note1 = NotesNote(
            id: "100",
            title: "Meeting Notes",
            plaintext: "Discussed project timeline",
            htmlBody: "<html><body>Discussed project timeline</body></html>",
            creationDate: Date(),
            modificationDate: Date(),
            folderId: "10",
            accountId: "1",
            attachments: []
        )

        repo.mockAccounts = [account]
        repo.mockFolders = [folder1, folder2]
        repo.mockNotes = [note1]

        return repo
    }
}
