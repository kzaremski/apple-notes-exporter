//
//  NoteStoreFixture.swift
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

import Foundation
import XCTest

/// Builds a small modern-schema NoteStore.sqlite for tests, so the C parser's
/// iOS 12+ code path (ZICCLOUDSYNCINGOBJECT plus ZICNOTEDATA) runs without a
/// Notes library or Full Disk Access.
///
/// The default column set is shaped like an iOS 18 / macOS 15 store:
/// `_detect_version` sees ZUNAPPLIEDENCRYPTEDRECORDDATA and picks iOS 18, so
/// notes resolve their account through ZACCOUNT7 and folders through ZOWNER.
/// Note titles go in ZTITLE1 and folder titles in ZTITLE2, the split that
/// `_resolve_title_col` and `_resolve_folder_title_col` probe for. Creation
/// dates go in ZCREATIONDATE3 and modification dates in ZMODIFICATIONDATE1,
/// the columns the parser resolves when they exist.
///
/// Tests that need other columns (folder state flags, for example) call
/// `addColumn` before inserting rows, then pass values through `extra` or
/// `insertObject`. The store is written with /usr/bin/sqlite3; `build` throws
/// XCTSkip when that tool is missing, like the legacy fixture in
/// EngineParityTests, and fails the test when the SQL itself is rejected.
struct NoteStoreFixture {

    // MARK: - Values

    /// A SQL literal for one column value.
    enum Value {
        case null
        case int(Int64)
        case real(Double)
        case text(String)
        case blob([UInt8])

        var sqlLiteral: String {
            switch self {
            case .null:
                return "NULL"
            case .int(let value):
                return String(value)
            case .real(let value):
                // Always a REAL literal ("0.0", never "0").
                let text = String(value)
                return text.contains(".") || text.contains("e") ? text : text + ".0"
            case .text(let value):
                return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
            case .blob(let bytes):
                return "X'" + bytes.map { String(format: "%02X", $0) }.joined() + "'"
            }
        }
    }

    /// Core Data entity names written to Z_PRIMARYKEY, with their Z_ENT.
    enum Entity: String, CaseIterable {
        case account = "ICAccount"
        case folder = "ICFolder"
        case note = "ICNote"
        case attachment = "ICAttachment"
        case media = "ICMedia"
        /// Stands in for a note entity renamed in some schema. The modern
        /// note query still matches such a row when it has a ZICNOTEDATA row.
        case renamedNote = "ICFixtureRenamedNote"

        var zEnt: Int {
            switch self {
            case .account: return 1
            case .folder: return 2
            case .note: return 3
            case .attachment: return 4
            case .media: return 5
            case .renamedNote: return 6
            }
        }
    }

    /// What ZICNOTEDATA holds for a note.
    enum Body {
        /// No ZICNOTEDATA row at all (body not downloaded, or a stub).
        case none
        /// A ZICNOTEDATA row whose ZDATA is NULL.
        case nullData
        /// A ZICNOTEDATA row with this ZDATA blob. An empty array stores a
        /// zero-length blob, which SQLite still types as BLOB.
        case blob([UInt8])
    }

    /// A non-empty BLOB that is not valid gzip. The parser keeps the row as
    /// a note with a body; the Swift side decodes no plaintext from it.
    static let opaqueBody: [UInt8] = [0x1F, 0x8B, 0x08, 0x00, 0x00]

    // MARK: - Schema

    /// ZICCLOUDSYNCINGOBJECT columns in declaration order.
    private(set) var objectColumns: [(name: String, type: String)] = [
        ("Z_PK", "INTEGER PRIMARY KEY"),
        ("Z_ENT", "INTEGER"),
        ("Z_OPT", "INTEGER"),
        ("ZIDENTIFIER", "VARCHAR"),
        ("ZMARKEDFORDELETION", "INTEGER"),
        ("ZNEEDSINITIALFETCHFROMCLOUD", "INTEGER"),
        ("ZSERVERRECORDDATA", "BLOB"),
        ("ZUNAPPLIEDENCRYPTEDRECORDDATA", "BLOB"),
        ("ZGENERATION", "VARCHAR"),
        ("ZLASTOPENEDDATE", "TIMESTAMP"),
        // Accounts
        ("ZNAME", "VARCHAR"),
        ("ZACCOUNTTYPE", "INTEGER"),
        // Folders
        ("ZPARENT", "INTEGER"),
        ("ZOWNER", "INTEGER"),
        // Notes
        ("ZTITLE1", "VARCHAR"),
        ("ZTITLE2", "VARCHAR"),
        ("ZCREATIONDATE1", "TIMESTAMP"),
        ("ZCREATIONDATE3", "TIMESTAMP"),
        ("ZMODIFICATIONDATE1", "TIMESTAMP"),
        ("ZFOLDER", "INTEGER"),
        ("ZACCOUNT2", "INTEGER"),
        ("ZACCOUNT3", "INTEGER"),
        ("ZACCOUNT4", "INTEGER"),
        ("ZACCOUNT5", "INTEGER"),
        ("ZACCOUNT6", "INTEGER"),
        ("ZACCOUNT7", "INTEGER"),
        ("ZISPINNED", "INTEGER"),
        ("ZPASSWORDPROTECTED", "INTEGER"),
        // Attachments
        ("ZNOTE", "INTEGER"),
        ("ZMEDIA", "INTEGER"),
        ("ZTYPEUTI", "VARCHAR"),
        ("ZTYPEUTI1", "VARCHAR"),
        ("ZFILENAME", "VARCHAR"),
        ("ZUSERTITLE", "VARCHAR"),
        ("ZSIZEHEIGHT", "FLOAT"),
        ("ZSIZEWIDTH", "FLOAT"),
        ("ZPARENTATTACHMENT", "INTEGER"),
        ("ZMERGEABLEDATA1", "BLOB"),
        ("ZALTTEXT", "VARCHAR"),
        ("ZTOKENCONTENTIDENTIFIER", "VARCHAR"),
        ("ZURLSTRING", "VARCHAR"),
        ("ZFALLBACKIMAGEGENERATION", "VARCHAR"),
        ("ZFALLBACKPDFGENERATION", "VARCHAR"),
    ]

    private var statements: [String] = []
    private var nextNoteDataPK: Int64 = 1

    init() {}

    /// Add a ZICCLOUDSYNCINGOBJECT column. Call it before inserting rows that
    /// use the column. Adding a column that already exists does nothing.
    mutating func addColumn(_ name: String, type: String = "INTEGER") {
        guard !objectColumns.contains(where: { $0.name == name }) else { return }
        objectColumns.append((name, type))
    }

    /// Drop a ZICCLOUDSYNCINGOBJECT column, to model a schema without it.
    /// Call it before inserting rows.
    mutating func removeColumn(_ name: String) {
        objectColumns.removeAll { $0.name == name }
    }

    // MARK: - Rows

    /// Insert one ZICCLOUDSYNCINGOBJECT row. Columns not in `values` are
    /// NULL. Every key must name a column of the fixture.
    mutating func insertObject(pk: Int64, entity: Entity, _ values: [String: Value] = [:]) {
        var all = values
        all["Z_PK"] = .int(pk)
        all["Z_ENT"] = .int(Int64(entity.zEnt))
        if all["Z_OPT"] == nil { all["Z_OPT"] = .int(1) }
        for name in all.keys {
            precondition(objectColumns.contains(where: { $0.name == name }),
                         "NoteStoreFixture has no column \(name); call addColumn first")
        }
        let names = all.keys.sorted()
        let literals = names.map { all[$0]!.sqlLiteral }
        statements.append(
            "INSERT INTO ZICCLOUDSYNCINGOBJECT (\(names.joined(separator: ", "))) "
            + "VALUES (\(literals.joined(separator: ", ")));"
        )
    }

    mutating func addAccount(pk: Int64,
                             name: String = "Fixture Account",
                             identifier: String? = nil,
                             accountType: Int64 = 3) {
        insertObject(pk: pk, entity: .account, [
            "ZNAME": .text(name),
            "ZIDENTIFIER": .text(identifier ?? "fixture-account-\(pk)"),
            "ZACCOUNTTYPE": .int(accountType),
            "ZMARKEDFORDELETION": .int(0),
        ])
    }

    /// A folder. `extra` sets any further columns (state flags, for example)
    /// and wins over the defaults.
    mutating func addFolder(pk: Int64,
                            title: String,
                            account: Int64,
                            parent: Int64? = nil,
                            identifier: String? = nil,
                            extra: [String: Value] = [:]) {
        var values: [String: Value] = [
            "ZTITLE2": .text(title),
            "ZOWNER": .int(account),
            "ZIDENTIFIER": .text(identifier ?? "fixture-folder-\(pk)"),
            "ZMARKEDFORDELETION": .int(0),
        ]
        if let parent = parent { values["ZPARENT"] = .int(parent) }
        values.merge(extra) { _, new in new }
        insertObject(pk: pk, entity: .folder, values)
    }

    /// A note row, plus a ZICNOTEDATA row unless `body` is `.none`. Dates are
    /// Core Data seconds since 2001-01-01; nil stores NULL. `passwordProtected`
    /// nil stores NULL in ZPASSWORDPROTECTED. `extra` wins over the defaults.
    mutating func addNote(pk: Int64,
                          entity: Entity = .note,
                          title: String?,
                          creationDate: Double?,
                          modificationDate: Double?,
                          folder: Int64? = nil,
                          account: Int64? = nil,
                          body: Body = .none,
                          passwordProtected: Bool? = nil,
                          markedForDeletion: Bool = false,
                          identifier: String? = nil,
                          extra: [String: Value] = [:]) {
        var values: [String: Value] = [
            "ZIDENTIFIER": .text(identifier ?? "fixture-note-\(pk)"),
            "ZMARKEDFORDELETION": .int(markedForDeletion ? 1 : 0),
            "ZISPINNED": .int(0),
        ]
        if let title = title { values["ZTITLE1"] = .text(title) }
        if let date = creationDate { values["ZCREATIONDATE3"] = .real(date) }
        if let date = modificationDate { values["ZMODIFICATIONDATE1"] = .real(date) }
        if let folder = folder { values["ZFOLDER"] = .int(folder) }
        if let account = account { values["ZACCOUNT7"] = .int(account) }
        if let locked = passwordProtected { values["ZPASSWORDPROTECTED"] = .int(locked ? 1 : 0) }
        values.merge(extra) { _, new in new }
        insertObject(pk: pk, entity: entity, values)

        let data: Value
        switch body {
        case .none: return
        case .nullData: data = .null
        case .blob(let bytes): data = .blob(bytes)
        }
        let dataPK = nextNoteDataPK
        nextNoteDataPK += 1
        statements.append(
            "INSERT INTO ZICNOTEDATA (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZDATA) "
            + "VALUES (\(dataPK), 100, 1, \(pk), \(data.sqlLiteral));"
        )
    }

    /// Append raw SQL. It runs after the schema and the rows added before it.
    mutating func execute(_ sql: String) {
        statements.append(sql)
    }

    // MARK: - Output

    /// The full SQL script: schema, entity table, then the rows in order.
    var sql: String {
        var lines: [String] = [
            "CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, "
                + "Z_SUPER INTEGER, Z_MAX INTEGER);",
            "CREATE TABLE ZICCLOUDSYNCINGOBJECT ("
                + objectColumns.map { "\($0.name) \($0.type)" }.joined(separator: ", ")
                + ");",
            "CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, "
                + "Z_OPT INTEGER, ZNOTE INTEGER, ZDATA BLOB);",
        ]
        for entity in Entity.allCases {
            lines.append("INSERT INTO Z_PRIMARYKEY VALUES (\(entity.zEnt), '\(entity.rawValue)', 0, 0);")
        }
        lines.append(contentsOf: statements)
        return lines.joined(separator: "\n") + "\n"
    }

    struct BuildError: Error, CustomStringConvertible {
        let description: String
    }

    /// Write the store into a fresh temporary directory that is removed when
    /// `testCase` tears down, and return the path of its NoteStore.sqlite.
    func build(for testCase: XCTestCase) throws -> String {
        let sqlite = URL(fileURLWithPath: "/usr/bin/sqlite3")
        guard FileManager.default.isExecutableFile(atPath: sqlite.path) else {
            throw XCTSkip("/usr/bin/sqlite3 is not available to build the fixture database")
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ane-modern-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        testCase.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let db = dir.appendingPathComponent("NoteStore.sqlite")
        let process = Process()
        process.executableURL = sqlite
        process.arguments = ["-bail", db.path]
        let stdin = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
        stdin.fileHandleForWriting.write(Data(sql.utf8))
        stdin.fileHandleForWriting.closeFile()
        let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: db.path) else {
            let message = String(data: errorOutput, encoding: .utf8) ?? ""
            throw BuildError(description: "sqlite3 rejected the fixture SQL: \(message)")
        }
        return db.path
    }
}
