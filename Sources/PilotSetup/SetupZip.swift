import CryptoKit
import Foundation

/// A zip written front to back, its entries stored as they are: any unzip opens it.
final class ZipWriter {
    private let handle: FileHandle
    private var at = 0
    private var directory = Data(), count = 0
    /// A plain zip's own limits: no entry or file at 4 GB, fewer than 65,535 entries.
    static let most = Int(UInt32.max) - 1, mostEntries = 65_000

    init(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SetupError("the file could not be made there")
        }
        handle = try FileHandle(forWritingTo: url)
    }

    /// Adds an entry; the sha256 of the bytes that went in.
    func add(_ name: String, _ content: SetupValue.Content) throws -> String {
        guard count < Self.mostEntries else { throw SetupError("the setup holds too many files for one file") }
        let start = at, name = Data(name.utf8)
        // The sizes are known only after the bytes went by, so the header is written again over this one.
        try put(header(name, crc: 0, size: 0))
        var hash = SHA256(), crc = CRC32(), size = 0
        func take(_ piece: Data) throws {
            hash.update(data: piece)
            crc.add(piece)
            size += piece.count
            guard start + size < Self.most else { throw SetupError("the setup is larger than 4 GB") }
            try put(piece)
        }
        switch content {
        case .bytes(let data): if !data.isEmpty { try take(data) }
        case .file(let url, _):
            let source = try FileHandle(forReadingFrom: url)
            defer { try? source.close() }
            while let piece = try source.read(upToCount: 1 << 20), !piece.isEmpty { try take(piece) }
        }
        try handle.seek(toOffset: UInt64(start))
        try handle.write(contentsOf: header(name, crc: crc.value, size: UInt32(size)))
        try handle.seek(toOffset: UInt64(at))
        directory.add(UInt32(0x0201_4b50)); directory.add(UInt16(20)); directory.add(UInt16(20))
        directory.append(fields(name, crc: crc.value, size: UInt32(size)))
        directory.append(Data(count: 10))
        directory.add(UInt32(start))
        directory.append(name)
        count += 1
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The list of entries, and everything on disk before it returns.
    func finish() throws {
        let start = at
        try put(directory)
        var end = Data()
        end.add(UInt32(0x0605_4b50)); end.append(Data(count: 4))
        end.add(UInt16(count)); end.add(UInt16(count))
        end.add(UInt32(directory.count)); end.add(UInt32(start)); end.add(UInt16(0))
        try put(end)
        guard fcntl(handle.fileDescriptor, F_FULLFSYNC) != -1 || fsync(handle.fileDescriptor) == 0 else { throw SetupError("the file did not reach the disk") }
        try handle.close()
    }

    private func put(_ data: Data) throws { try handle.write(contentsOf: data); at += data.count }

    private func header(_ name: Data, crc: UInt32, size: UInt32) -> Data {
        var data = Data()
        data.add(UInt32(0x0403_4b50)); data.add(UInt16(20))
        data.append(fields(name, crc: crc, size: size))
        data.append(name)
        return data
    }

    /// What both headers share after the version: flags (names in UTF-8), stored, 1 January 1980, the sizes, the name's length.
    private func fields(_ name: Data, crc: UInt32, size: UInt32) -> Data {
        var data = Data()
        for word: UInt16 in [0x0800, 0, 0, 0x21] { data.add(word) }
        data.add(crc); data.add(size); data.add(size)
        data.add(UInt16(name.count)); data.add(UInt16(0))
        return data
    }
}

/// A setup's zip read as something a stranger made: entries stored only, every offset checked, a name once, and nothing is
/// ever unpacked to a path the file chose.
final class ZipReader {
    struct Entry { var offset: Int, size: Int, crc: UInt32 }
    private let data: Data
    private var entries: [String: Entry] = [:]
    static let notOurs = SetupError("This is not a setup saved by Pilot, or it is damaged.")

    init(_ url: URL) throws {
        let facts = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        guard facts?[.type] as? FileAttributeType == .typeRegular, let size = facts?[.size] as? Int, size >= 22, size <= ZipWriter.most else { throw Self.notOurs }
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        // No comment is ever written, so the end is the last 22 bytes.
        let end = data.count - 22
        guard try number(end, 4) == 0x0605_4b50, try number(end + 20, 2) == 0 else { throw Self.notOurs }
        let count = try number(end + 10, 2), length = try number(end + 12, 4)
        var at = try number(end + 16, 4)
        guard at + length == end else { throw Self.notOurs }
        var total = 0
        for _ in 0..<count {
            guard try number(at, 4) == 0x0201_4b50, try number(at + 8, 2) & 1 == 0, try number(at + 10, 2) == 0 else { throw Self.notOurs }
            let crc = UInt32(try number(at + 16, 4)), size = try number(at + 24, 4), named = try number(at + 28, 2)
            let skipped = try number(at + 30, 2) + number(at + 32, 2), header = try number(at + 42, 4)
            guard try number(at + 20, 4) == size, let name = String(data: try slice(at + 46, named), encoding: .utf8) else { throw Self.notOurs }
            guard try number(header, 4) == 0x0403_4b50 else { throw Self.notOurs }
            let offset = try header + 30 + number(header + 26, 2) + number(header + 28, 2)
            _ = try slice(offset, size)
            total += size
            // Entries that overlap would make a small file a huge one.
            guard total <= data.count, entries.updateValue(Entry(offset: offset, size: size, crc: crc), forKey: name) == nil else { throw Self.notOurs }
            at += 46 + named + skipped
        }
        guard at == end else { throw Self.notOurs }
    }

    func entry(_ name: String) -> Entry? { entries[name] }

    /// The entry's bytes, still in the file until they are read. A piece is checked by its name, its sha256.
    func data(_ name: String) throws -> Data? { try entries[name].map { try slice($0.offset, $0.size) } }

    /// The entry's bytes when its checksum fits them: the list itself, which no sha256 names.
    func checked(_ name: String, limit: Int) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        guard entry.size <= limit else { throw Self.notOurs }
        let data = try slice(entry.offset, entry.size)
        var crc = CRC32()
        crc.add(data)
        guard crc.value == entry.crc else { throw Self.notOurs }
        return data
    }

    private func slice(_ at: Int, _ count: Int) throws -> Data {
        guard at >= 0, count >= 0, at <= data.count, count <= data.count - at else { throw Self.notOurs }
        return data[data.startIndex + at..<data.startIndex + at + count]
    }

    private func number(_ at: Int, _ bytes: Int) throws -> Int { try slice(at, bytes).reversed().reduce(0) { $0 << 8 | Int($1) } }
}

/// A zip entry's checksum, which other programs ask for too.
private struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { (i: UInt32) in (0..<8).reduce(i) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
    private var state: UInt32 = .max
    var value: UInt32 { ~state }

    mutating func add(_ data: Data) {
        let table = Self.table
        var state = state
        data.withUnsafeBytes { for byte in $0 { state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8) } }
        self.state = state
    }
}

private extension Data {
    /// Little-endian, as a zip has it.
    mutating func add(_ value: some FixedWidthInteger) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
