//
//  Data+Compression.swift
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
import Compression
import zlib

// MARK: - Minimal ZIP Archive Writer

/// Builds a ZIP archive in memory from a list of named entries.
/// Supports STORE (no compression) and DEFLATE methods.
/// Compatible with PKZIP 2.0 / Info-ZIP format used by DOCX, ODT, and EPUB.
struct ZIPArchive {
    struct Entry {
        let path: String       // Relative path inside the archive (e.g. "word/document.xml")
        let data: Data         // Uncompressed content
        let compress: Bool     // true = DEFLATE, false = STORE
        /// ZIP "version needed to extract". STORE can use 10 (1.0); DEFLATE needs 20 (2.0).
        /// EPUB OCF requires 10 on the uncompressed mimetype entry or Apple Books rejects the file.
        let versionNeeded: UInt16
        /// Override MS-DOS time. EPUB OCF / Apple Books want 0 on the mimetype entry.
        let dosTime: UInt16?
        /// Override MS-DOS date. EPUB OCF / Apple Books want 0 on the mimetype entry.
        let dosDate: UInt16?

        init(
            path: String,
            data: Data,
            compress: Bool,
            versionNeeded: UInt16 = 20,
            dosTime: UInt16? = nil,
            dosDate: UInt16? = nil
        ) {
            self.path = path
            self.data = data
            self.compress = compress
            self.versionNeeded = versionNeeded
            self.dosTime = dosTime
            self.dosDate = dosDate
        }
    }

    /// Build a complete ZIP file from the given entries and return the raw bytes.
    /// Microsoft Word rejects entries with epoch-zero timestamps; we always emit a
    /// real MS-DOS date/time computed from `now` so Word accepts the archive.
    static func build(entries: [Entry]) -> Data {
        var centralDirectory = Data()
        var fileData = Data()

        let (dosTime, dosDate) = currentDOSDateTime()

        for entry in entries {
            let localHeaderOffset = UInt32(fileData.count)
            let pathBytes = Array(entry.path.utf8)

            // Compress if requested
            let compressedData: Data
            let method: UInt16
            if entry.compress && !entry.data.isEmpty {
                if let deflated = deflate(entry.data) {
                    compressedData = deflated
                    method = 8  // DEFLATE
                } else {
                    compressedData = entry.data
                    method = 0  // STORE fallback
                }
            } else {
                compressedData = entry.data
                method = 0 // STORE
            }

            let crc = crc32Checksum(entry.data)
            let uncompressedSize = UInt32(entry.data.count)
            let compressedSize = UInt32(compressedData.count)
            let entryTime = entry.dosTime ?? dosTime
            let entryDate = entry.dosDate ?? dosDate

            // -- Local file header --
            fileData.appendUInt32(0x04034b50)           // Local file header signature
            fileData.appendUInt16(entry.versionNeeded)   // Version needed
            fileData.appendUInt16(0)                     // General purpose bit flag
            fileData.appendUInt16(method)                // Compression method
            fileData.appendUInt16(entryTime)             // Last mod file time
            fileData.appendUInt16(entryDate)             // Last mod file date
            fileData.appendUInt32(crc)                   // CRC-32
            fileData.appendUInt32(compressedSize)        // Compressed size
            fileData.appendUInt32(uncompressedSize)      // Uncompressed size
            fileData.appendUInt16(UInt16(pathBytes.count)) // File name length
            fileData.appendUInt16(0)                     // Extra field length
            fileData.append(contentsOf: pathBytes)       // File name
            fileData.append(compressedData)              // File data

            // -- Central directory header --
            centralDirectory.appendUInt32(0x02014b50)           // Central directory file header signature
            centralDirectory.appendUInt16(20)                    // Version made by
            centralDirectory.appendUInt16(entry.versionNeeded)   // Version needed
            centralDirectory.appendUInt16(0)                     // General purpose bit flag
            centralDirectory.appendUInt16(method)                // Compression method
            centralDirectory.appendUInt16(entryTime)             // Last mod file time
            centralDirectory.appendUInt16(entryDate)             // Last mod file date
            centralDirectory.appendUInt32(crc)                   // CRC-32
            centralDirectory.appendUInt32(compressedSize)        // Compressed size
            centralDirectory.appendUInt32(uncompressedSize)      // Uncompressed size
            centralDirectory.appendUInt16(UInt16(pathBytes.count)) // File name length
            centralDirectory.appendUInt16(0)                     // Extra field length
            centralDirectory.appendUInt16(0)                     // File comment length
            centralDirectory.appendUInt16(0)                     // Disk number start
            centralDirectory.appendUInt16(0)                     // Internal file attributes
            centralDirectory.appendUInt32(0)                     // External file attributes
            centralDirectory.appendUInt32(localHeaderOffset)     // Relative offset of local header
            centralDirectory.append(contentsOf: pathBytes)       // File name
        }

        let centralDirOffset = UInt32(fileData.count)
        let centralDirSize = UInt32(centralDirectory.count)
        fileData.append(centralDirectory)

        // -- End of central directory record --
        fileData.appendUInt32(0x06054b50)                // End of central directory signature
        fileData.appendUInt16(0)                          // Number of this disk
        fileData.appendUInt16(0)                          // Disk where central directory starts
        fileData.appendUInt16(UInt16(entries.count))      // Number of central directory records on this disk
        fileData.appendUInt16(UInt16(entries.count))      // Total number of central directory records
        fileData.appendUInt32(centralDirSize)             // Size of central directory
        fileData.appendUInt32(centralDirOffset)           // Offset of start of central directory
        fileData.appendUInt16(0)                          // ZIP file comment length

        return fileData
    }

    /// Encode "now" as an (MS-DOS time, MS-DOS date) pair.
    /// DOS time: hours<<11 | minutes<<5 | (seconds/2)
    /// DOS date: (year-1980)<<9 | month<<5 | day
    /// Used so DOCX/ODT/EPUB archives don't carry epoch-zero timestamps,
    /// which some consumers (notably Microsoft Word) treat as corruption.
    private static func currentDOSDateTime() -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = max(1980, comps.year ?? 1980)
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        let date = UInt16(((year - 1980) & 0x7F) << 9 | (month & 0x0F) << 5 | (day & 0x1F))
        let time = UInt16((hour & 0x1F) << 11 | (minute & 0x3F) << 5 | ((second / 2) & 0x1F))
        return (time, date)
    }

    /// Compute CRC-32 checksum using zlib
    private static func crc32Checksum(_ data: Data) -> UInt32 {
        return data.withUnsafeBytes { buffer -> UInt32 in
            guard let baseAddress = buffer.baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, baseAddress.assumingMemoryBound(to: Bytef.self), uInt(data.count)))
        }
    }

    /// Deflate (raw) compress data using zlib
    private static func deflate(_ data: Data) -> Data? {
        var stream = z_stream()
        // windowBits = -15 for raw deflate (no zlib/gzip header)
        let initResult = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initResult == Z_OK else { return nil }

        let bufferSize = data.count + 512
        var outputBuffer = Data(count: bufferSize)

        let result: Int32 = data.withUnsafeBytes { srcPtr in
            outputBuffer.withUnsafeMutableBytes { destPtr in
                stream.next_in = UnsafeMutablePointer(mutating: srcPtr.baseAddress!.assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(data.count)
                stream.next_out = destPtr.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(bufferSize)
                return zlib.deflate(&stream, Z_FINISH)
            }
        }

        deflateEnd(&stream)

        guard result == Z_STREAM_END else { return nil }
        return outputBuffer.prefix(Int(stream.total_out))
    }
}

// MARK: - Streaming ZIP Writer for Folder Archives

/// Writes a folder to a ZIP file on disk, one file at a time.
///
/// Used for ZIP exports, which can hold many gigabytes of attachments, so
/// nothing is built in memory: each file is read and deflated in chunks, and
/// its local header is patched with the CRC and sizes afterwards. Entries and
/// archives past 4 GB, or past 65,535 entries, get ZIP64 records.
///
/// Every entry carries its modification time three ways, because extractors
/// disagree about which one they read:
/// - the MS-DOS date and time, in local time with daylight saving applied;
/// - an Info-ZIP extended timestamp (0x5455) in UTC, which unzip reads;
/// - an old Info-ZIP Unix field (0x5855) in UTC, which `ditto -x -k` reads.
///   ditto ignores 0x5455 and reads the DOS time as standard time, so without
///   0x5855 a date in daylight saving time comes back an hour late.
struct StreamingZIPWriter {
    /// Write ZIP64 records even where the classic fields would do. Lets tests
    /// exercise the ZIP64 path without multi-gigabyte fixtures.
    var forceZIP64 = false

    private static let chunkSize = 1 << 20
    /// Above this many bytes a file's local header gets ZIP64 sizes up front.
    /// Deflate can grow incompressible data slightly, so stay well under 4 GB.
    private static let zip64FileSizeThreshold: UInt64 = 0xF000_0000

    /// Archive `sourceURL` (a directory) as one root folder, named after the
    /// directory, at `destinationURL`, overwriting any file already there.
    func archiveDirectory(at sourceURL: URL, to destinationURL: URL) throws {
        guard FileManager.default.createFile(atPath: destinationURL.path, contents: nil) else {
            throw Self.error("Could not create \(destinationURL.path).")
        }
        let output = try FileHandle(forWritingTo: destinationURL)
        defer { try? output.close() }

        var state = State(output: output, forceZIP64: forceZIP64)
        try addTree(at: sourceURL, archivePath: sourceURL.lastPathComponent, state: &state)
        try state.finish()
    }

    // MARK: Tree walk

    private func addTree(at url: URL, archivePath: String, state: inout State) throws {
        let info = try Self.lstat(url)
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            try state.addDirectory(name: archivePath + "/", info: info)
            let children = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            for child in children {
                try addTree(
                    at: url.appendingPathComponent(child),
                    archivePath: archivePath + "/" + child,
                    state: &state
                )
            }
        case S_IFLNK:
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            try state.addStoredData(name: archivePath, data: Data(target.utf8), info: info)
        case S_IFREG:
            try state.addFile(name: archivePath, url: url, info: info)
        default:
            break  // Sockets, FIFOs and devices have no place in an export.
        }
    }

    private static func lstat(_ url: URL) throws -> stat {
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0 else {
            throw error("Could not read \(url.path): \(String(cString: strerror(errno))).")
        }
        return info
    }

    fileprivate static func error(_ message: String) -> NSError {
        NSError(domain: "AppleNotesExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: Writer state

    private struct State {
        let output: FileHandle
        let forceZIP64: Bool
        var offset: UInt64 = 0
        var centralDirectory = Data()
        var entryCount: UInt64 = 0

        init(output: FileHandle, forceZIP64: Bool) {
            self.output = output
            self.forceZIP64 = forceZIP64
        }

        mutating func addDirectory(name: String, info: stat) throws {
            try writeEntry(name: name, info: info, method: 0, knownSize: 0) { _ in
                (crc: 0, compressed: 0, uncompressed: 0)
            }
        }

        mutating func addStoredData(name: String, data: Data, info: stat) throws {
            try writeEntry(name: name, info: info, method: 0, knownSize: UInt64(data.count)) { output in
                try output.write(contentsOf: data)
                let crc = StreamingZIPWriter.crc32(data, initial: 0)
                return (crc: crc, compressed: UInt64(data.count), uncompressed: UInt64(data.count))
            }
        }

        mutating func addFile(name: String, url: URL, info: stat) throws {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            try writeEntry(name: name, info: info, method: 8, knownSize: UInt64(info.st_size)) { output in
                try StreamingZIPWriter.deflate(from: input, to: output)
            }
        }

        /// Write one entry: local header, data from `body`, then patch the
        /// header with the CRC and sizes `body` reports.
        private mutating func writeEntry(
            name: String,
            info: stat,
            method: UInt16,
            knownSize: UInt64,
            body: (FileHandle) throws -> (crc: UInt32, compressed: UInt64, uncompressed: UInt64)
        ) throws {
            let nameBytes = Data(name.utf8)
            let headerOffset = offset
            let localZIP64 = forceZIP64 || knownSize >= StreamingZIPWriter.zip64FileSizeThreshold
            let modified = Int(info.st_mtimespec.tv_sec)
            let accessed = Int(info.st_atimespec.tv_sec)
            let (dosTime, dosDate) = StreamingZIPWriter.dosDateTime(modified)
            let flags: UInt16 = 1 << 11  // Names are UTF-8.
            let versionNeeded: UInt16 = localZIP64 ? 45 : (method == 8 ? 20 : 10)

            var extra = Data()
            if localZIP64 {
                extra.appendUInt16(0x0001)
                extra.appendUInt16(16)
                extra.appendUInt64(0)  // Uncompressed size, patched below.
                extra.appendUInt64(0)  // Compressed size, patched below.
            }
            extra.appendUInt16(0x5455)
            extra.appendUInt16(5)
            extra.append(0x01)  // Modification time present.
            extra.appendUInt32(StreamingZIPWriter.unixTime32(modified))
            extra.appendUInt16(0x5855)
            extra.appendUInt16(8)
            extra.appendUInt32(StreamingZIPWriter.unixTime32(accessed))
            extra.appendUInt32(StreamingZIPWriter.unixTime32(modified))

            var header = Data()
            header.appendUInt32(0x04034b50)
            header.appendUInt16(versionNeeded)
            header.appendUInt16(flags)
            header.appendUInt16(method)
            header.appendUInt16(dosTime)
            header.appendUInt16(dosDate)
            header.appendUInt32(0)  // CRC-32, patched below.
            header.appendUInt32(localZIP64 ? 0xFFFF_FFFF : 0)
            header.appendUInt32(localZIP64 ? 0xFFFF_FFFF : 0)
            header.appendUInt16(UInt16(nameBytes.count))
            header.appendUInt16(UInt16(extra.count))
            header.append(nameBytes)
            header.append(extra)
            try output.write(contentsOf: header)

            let result = try body(output)
            let entryZIP64 = localZIP64
            if !entryZIP64 && (result.compressed >= 0xFFFF_FFFF || result.uncompressed >= 0xFFFF_FFFF) {
                throw StreamingZIPWriter.error("\(name) grew past 4 GB while being compressed.")
            }

            // Patch the CRC and sizes into the local header.
            var patch = Data()
            patch.appendUInt32(result.crc)
            if !entryZIP64 {
                patch.appendUInt32(UInt32(result.compressed))
                patch.appendUInt32(UInt32(result.uncompressed))
            }
            try output.seek(toOffset: headerOffset + 14)
            try output.write(contentsOf: patch)
            if entryZIP64 {
                var sizes = Data()
                sizes.appendUInt64(result.uncompressed)
                sizes.appendUInt64(result.compressed)
                try output.seek(toOffset: headerOffset + 30 + UInt64(nameBytes.count) + 4)
                try output.write(contentsOf: sizes)
            }
            offset = headerOffset + UInt64(header.count) + result.compressed
            try output.seek(toOffset: offset)

            // Central directory record.
            let offsetZIP64 = forceZIP64 || headerOffset >= 0xFFFF_FFFF
            var centralExtra = Data()
            if entryZIP64 || offsetZIP64 {
                var fields = Data()
                if entryZIP64 {
                    fields.appendUInt64(result.uncompressed)
                    fields.appendUInt64(result.compressed)
                }
                if offsetZIP64 { fields.appendUInt64(headerOffset) }
                centralExtra.appendUInt16(0x0001)
                centralExtra.appendUInt16(UInt16(fields.count))
                centralExtra.append(fields)
            }
            centralExtra.appendUInt16(0x5455)
            centralExtra.appendUInt16(5)
            centralExtra.append(0x01)
            centralExtra.appendUInt32(StreamingZIPWriter.unixTime32(modified))
            centralExtra.appendUInt16(0x5855)
            centralExtra.appendUInt16(8)
            centralExtra.appendUInt32(StreamingZIPWriter.unixTime32(accessed))
            centralExtra.appendUInt32(StreamingZIPWriter.unixTime32(modified))

            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            let externalAttributes = UInt32(info.st_mode) << 16 | (isDirectory ? 0x10 : 0)
            let centralVersionNeeded: UInt16 = (entryZIP64 || offsetZIP64) ? 45 : versionNeeded

            var record = Data()
            record.appendUInt32(0x02014b50)
            record.appendUInt16(0x0300 | 45)  // Made by Unix, spec 4.5.
            record.appendUInt16(centralVersionNeeded)
            record.appendUInt16(flags)
            record.appendUInt16(method)
            record.appendUInt16(dosTime)
            record.appendUInt16(dosDate)
            record.appendUInt32(result.crc)
            record.appendUInt32(entryZIP64 ? 0xFFFF_FFFF : UInt32(result.compressed))
            record.appendUInt32(entryZIP64 ? 0xFFFF_FFFF : UInt32(result.uncompressed))
            record.appendUInt16(UInt16(nameBytes.count))
            record.appendUInt16(UInt16(centralExtra.count))
            record.appendUInt16(0)  // Comment length.
            record.appendUInt16(0)  // Disk number start.
            record.appendUInt16(0)  // Internal attributes.
            record.appendUInt32(externalAttributes)
            record.appendUInt32(offsetZIP64 ? 0xFFFF_FFFF : UInt32(headerOffset))
            record.append(nameBytes)
            record.append(centralExtra)
            centralDirectory.append(record)
            entryCount += 1
        }

        /// Write the central directory and end records.
        mutating func finish() throws {
            let directoryOffset = offset
            let directorySize = UInt64(centralDirectory.count)
            try output.write(contentsOf: centralDirectory)
            offset += directorySize

            let needsZIP64 = forceZIP64
                || entryCount >= 0xFFFF
                || directorySize >= 0xFFFF_FFFF
                || directoryOffset >= 0xFFFF_FFFF
            var tail = Data()
            if needsZIP64 {
                let recordOffset = offset
                tail.appendUInt32(0x06064b50)  // ZIP64 end of central directory record.
                tail.appendUInt64(44)          // Size of the rest of this record.
                tail.appendUInt16(0x0300 | 45)
                tail.appendUInt16(45)
                tail.appendUInt32(0)           // This disk.
                tail.appendUInt32(0)           // Disk with the central directory.
                tail.appendUInt64(entryCount)
                tail.appendUInt64(entryCount)
                tail.appendUInt64(directorySize)
                tail.appendUInt64(directoryOffset)
                tail.appendUInt32(0x07064b50)  // ZIP64 end of central directory locator.
                tail.appendUInt32(0)
                tail.appendUInt64(recordOffset)
                tail.appendUInt32(1)           // Total disks.
            }
            tail.appendUInt32(0x06054b50)
            tail.appendUInt16(0)
            tail.appendUInt16(0)
            let count16: UInt16 = needsZIP64 ? 0xFFFF : UInt16(entryCount)
            tail.appendUInt16(count16)
            tail.appendUInt16(count16)
            tail.appendUInt32(needsZIP64 ? 0xFFFF_FFFF : UInt32(directorySize))
            tail.appendUInt32(needsZIP64 ? 0xFFFF_FFFF : UInt32(directoryOffset))
            tail.appendUInt16(0)  // Comment length.
            try output.write(contentsOf: tail)
            try output.synchronize()
        }
    }

    // MARK: Encoding helpers

    /// Deflate everything `input` holds into `output` in chunks.
    fileprivate static func deflate(
        from input: FileHandle, to output: FileHandle
    ) throws -> (crc: UInt32, compressed: UInt64, uncompressed: UInt64) {
        var stream = z_stream()
        let initResult = deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard initResult == Z_OK else { throw error("Could not start compression (zlib \(initResult)).") }
        defer { deflateEnd(&stream) }

        var crc: UInt32 = 0
        var uncompressed: UInt64 = 0
        var compressed: UInt64 = 0
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        var finished = false
        while !finished {
            try autoreleasepool {
                let chunk = try input.read(upToCount: chunkSize) ?? Data()
                let flush = chunk.isEmpty ? Z_FINISH : Z_NO_FLUSH
                crc = crc32(chunk, initial: crc)
                uncompressed += UInt64(chunk.count)

                try chunk.withUnsafeBytes { (inBytes: UnsafeRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(
                        mutating: inBytes.bindMemory(to: Bytef.self).baseAddress
                    )
                    stream.avail_in = uInt(chunk.count)
                    repeat {
                        let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outBytes in
                            stream.next_out = outBytes.baseAddress
                            stream.avail_out = uInt(outBytes.count)
                            return zlib.deflate(&stream, flush)
                        }
                        guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                            throw error("Compression failed (zlib \(status)).")
                        }
                        let produced = outBuffer.count - Int(stream.avail_out)
                        if produced > 0 {
                            try output.write(contentsOf: Data(outBuffer[0..<produced]))
                            compressed += UInt64(produced)
                        }
                        if status == Z_STREAM_END { finished = true }
                    } while stream.avail_out == 0 || (flush == Z_FINISH && !finished)
                }
            }
        }
        return (crc, compressed, uncompressed)
    }

    fileprivate static func crc32(_ data: Data, initial: UInt32) -> UInt32 {
        guard !data.isEmpty else { return initial }
        return data.withUnsafeBytes { buffer in
            UInt32(zlib.crc32(
                uLong(initial), buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)
            ))
        }
    }

    /// MS-DOS date and time for a Unix time, in this process's local time
    /// zone with daylight saving applied, as Info-ZIP writes it.
    fileprivate static func dosDateTime(_ unixTime: Int) -> (time: UInt16, date: UInt16) {
        var seconds = time_t(unixTime)
        var parts = tm()
        localtime_r(&seconds, &parts)
        let year = Int(parts.tm_year) + 1900
        guard year >= 1980 else { return (0, UInt16(1 << 5 | 1)) }  // 1980-01-01 00:00.
        guard year <= 2107 else { return (0xBF7D, 0xFF9F) }        // 2107-12-31 23:59:58.
        let date = UInt16((year - 1980) << 9 | (Int(parts.tm_mon) + 1) << 5 | Int(parts.tm_mday))
        let time = UInt16(Int(parts.tm_hour) << 11 | Int(parts.tm_min) << 5 | Int(parts.tm_sec) / 2)
        return (time, date)
    }

    /// A Unix time as the 32-bit value the Info-ZIP time fields hold.
    fileprivate static func unixTime32(_ unixTime: Int) -> UInt32 {
        UInt32(bitPattern: Int32(clamping: unixTime))
    }
}

// MARK: - Data Helpers for ZIP Binary Writing

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        var le = value.littleEndian
        append(Data(bytes: &le, count: 2))
    }
    mutating func appendUInt32(_ value: UInt32) {
        var le = value.littleEndian
        append(Data(bytes: &le, count: 4))
    }
    mutating func appendUInt64(_ value: UInt64) {
        var le = value.littleEndian
        append(Data(bytes: &le, count: 8))
    }
}

// MARK: - Data Extension for Gzip

extension Data {
    /// Decompress gzip-compressed data by stripping the gzip header and using DEFLATE
    func gunzipped() -> Data? {
        guard self.count > 2 && self[0] == 0x1f && self[1] == 0x8b else {
            return nil  // Not gzip
        }

        // Parse gzip header to find where the compressed data starts
        // Gzip format: 2 bytes magic + 1 byte compression method + 1 byte flags + 6 bytes (time, xfl, os)
        // = 10 bytes minimum header
        guard self.count >= 10 else { return nil }

        var headerSize = 10
        let flags = self[3]

        // FEXTRA flag (bit 2)
        if (flags & 0x04) != 0 {
            guard self.count >= headerSize + 2 else { return nil }
            let xlen = Int(self[headerSize]) + (Int(self[headerSize + 1]) << 8)
            headerSize += 2 + xlen
        }

        // FNAME flag (bit 3) - original filename, null-terminated
        if (flags & 0x08) != 0 {
            while headerSize < self.count && self[headerSize] != 0 {
                headerSize += 1
            }
            headerSize += 1  // Skip null terminator
        }

        // FCOMMENT flag (bit 4) - comment, null-terminated
        if (flags & 0x10) != 0 {
            while headerSize < self.count && self[headerSize] != 0 {
                headerSize += 1
            }
            headerSize += 1  // Skip null terminator
        }

        // FHCRC flag (bit 1) - header CRC
        if (flags & 0x02) != 0 {
            headerSize += 2
        }

        // The last 8 bytes are CRC32 and original size, remove them
        guard headerSize < self.count - 8 else { return nil }

        // Extract the deflate stream (between header and footer)
        let deflateData = self.subdata(in: headerSize..<(self.count - 8))

        // Now decompress using COMPRESSION_ZLIB on the raw deflate stream
        let sourceBuffer = [UInt8](deflateData)
        let destinationBufferSize = sourceBuffer.count * 10  // Assume 10x expansion

        var destinationBuffer = [UInt8](repeating: 0, count: destinationBufferSize)

        let decodedCount = destinationBuffer.withUnsafeMutableBytes { destPtr in
            sourceBuffer.withUnsafeBytes { srcPtr in
                compression_decode_buffer(
                    destPtr.baseAddress!,
                    destinationBufferSize,
                    srcPtr.baseAddress!,
                    sourceBuffer.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }

        guard decodedCount > 0 else {
            return nil
        }

        return Data(destinationBuffer.prefix(decodedCount))
    }
}
