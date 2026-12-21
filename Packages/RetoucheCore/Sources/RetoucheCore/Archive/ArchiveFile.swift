import Foundation

/// The container of a `.retouche` archive: one file, a header line, then entries one after the
/// other, each a name and its bytes. Simple enough to read anywhere, with nothing to install.
///
///     RETOUCHE ARCHIVE\n
///     [UInt32 name length][name, UTF-8][UInt64 data length][data]   (big-endian), repeated
enum ArchiveFile {
    static let header = Data("RETOUCHE ARCHIVE\n".utf8)

    /// Where an entry's bytes are in the file.
    struct Entry: Hashable, Sendable {
        var name: String
        var offset: UInt64
        var length: UInt64
    }

    final class Writer {
        private let handle: FileHandle

        init(url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: ArchiveFile.header)
        }

        func add(_ name: String, _ data: Data) throws {
            let nameData = Data(name.utf8)
            var header = Data()
            withUnsafeBytes(of: UInt32(nameData.count).bigEndian) { header.append(contentsOf: $0) }
            header.append(nameData)
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { header.append(contentsOf: $0) }
            try handle.write(contentsOf: header)
            try handle.write(contentsOf: data)
        }

        func close() throws {
            try handle.close()
        }
    }

    /// The entries of an archive, without their bytes.
    static func entries(of url: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard try handle.read(upToCount: header.count) == header else { throw ArchiveError.notAnArchive }
        var entries: [Entry] = []
        var offset = UInt64(header.count)
        while offset < size {
            guard let nameLength = try readInteger(UInt32.self, from: handle), nameLength <= 4096,
                  let nameData = try handle.read(upToCount: Int(nameLength)), nameData.count == Int(nameLength),
                  let name = String(data: nameData, encoding: .utf8),
                  let length = try readInteger(UInt64.self, from: handle)
            else { throw ArchiveError.damaged }
            let start = offset + 4 + UInt64(nameLength) + 8
            guard start + length <= size else { throw ArchiveError.damaged }
            entries.append(Entry(name: name, offset: start, length: length))
            offset = start + length
            try handle.seek(toOffset: offset)
        }
        return entries
    }

    static func data(of entry: Entry, in url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.offset)
        let data = try handle.read(upToCount: Int(entry.length)) ?? Data()
        guard data.count == Int(entry.length) else { throw ArchiveError.damaged }
        return data
    }

    private static func readInteger<T: FixedWidthInteger>(_ type: T.Type, from handle: FileHandle) throws -> T? {
        guard let data = try handle.read(upToCount: MemoryLayout<T>.size), data.count == MemoryLayout<T>.size else {
            return nil
        }
        return data.reduce(T(0)) { $0 << 8 | T($1) }
    }
}
