import Compression
import Foundation
import zlib

/// Lists a ZIP file from its central directory (PKWARE APPNOTE, ISO/IEC 21320-1), including ZIP64.
/// Nothing is ever written to disk. `contents` unpacks one entry in memory, up to a fixed limit.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let size: UInt64
        public let compressedSize: UInt64
        public let isEncrypted: Bool
        let method: UInt64
        let offset: UInt64
        let checksum: UInt64
        public var isFolder: Bool { name.hasSuffix("/") }
    }
    public let entries: [Entry]
    public let isTruncated: Bool
    /// How many entries the archive says it has.
    public let total: UInt64
    private let data: Data

    public init(url: URL) throws {
        // A mapped file that another program shortens would crash the reader, so only very large ones are mapped.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        try self.init(data: Data(contentsOf: url, options: size > 64 << 20 ? .alwaysMapped : []))
    }

    init(data: Data, maxEntries: Int = 100_000) throws {
        let corrupt = CocoaError(.fileReadCorruptFile)
        // The end record is 22 bytes plus a comment of at most 65,535.
        guard data.count >= 22 else { throw corrupt }
        var end = data.count - 22
        let floor = max(0, end - 65_535)
        while !data.has([0x50, 0x4B, 0x05, 0x06], at: end) {
            guard end > floor else { throw corrupt }
            end -= 1
        }
        guard var offset = data.integer(at: end + 16, bytes: 4), var total = data.integer(at: end + 10, bytes: 2) else { throw corrupt }
        if offset == 0xFFFF_FFFF || total == 0xFFFF, data.has([0x50, 0x4B, 0x06, 0x07], at: end - 20),
           let raw = data.integer(at: end - 12, bytes: 8), let record = Int(exactly: raw),
           data.has([0x50, 0x4B, 0x06, 0x06], at: record),
           let bigTotal = data.integer(at: record + 32, bytes: 8), let bigOffset = data.integer(at: record + 48, bytes: 8) {
            offset = bigOffset; total = bigTotal
        }
        guard var at = Int(exactly: offset) else { throw corrupt }
        var entries: [Entry] = []
        while entries.count < maxEntries, UInt64(entries.count) < total, data.has([0x50, 0x4B, 0x01, 0x02], at: at) {
            guard let flags = data.integer(at: at + 8, bytes: 2), let method = data.integer(at: at + 10, bytes: 2),
                  let checksum = data.integer(at: at + 16, bytes: 4),
                  var local = data.integer(at: at + 42, bytes: 4),
                  var compressed = data.integer(at: at + 20, bytes: 4), var size = data.integer(at: at + 24, bytes: 4),
                  let nameLength = data.integer(at: at + 28, bytes: 2), let extraLength = data.integer(at: at + 30, bytes: 2),
                  let commentLength = data.integer(at: at + 32, bytes: 2),
                  let rawName = data.slice(at: at + 46, length: Int(nameLength)),
                  let extra = data.slice(at: at + 46 + Int(nameLength), length: Int(extraLength)) else { break }
            var field = 0
            while let id = extra.integer(at: field, bytes: 2), let length = extra.integer(at: field + 2, bytes: 2) {
                if id == 1 {
                    var p = field + 4
                    if size == 0xFFFF_FFFF, let v = extra.integer(at: p, bytes: 8) { size = v; p += 8 }
                    if compressed == 0xFFFF_FFFF, let v = extra.integer(at: p, bytes: 8) { compressed = v; p += 8 }
                    if local == 0xFFFF_FFFF, let v = extra.integer(at: p, bytes: 8) { local = v }
                }
                field += 4 + Int(length)
            }
            let name = String(data: rawName, encoding: .utf8) ?? String(data: rawName, encoding: .windowsCP1252) ?? "?"
            entries.append(Entry(name: name, size: size, compressedSize: compressed, isEncrypted: flags & 1 == 1, method: method, offset: local, checksum: checksum))
            at += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        self.data = data
        self.entries = entries
        self.total = total
        isTruncated = UInt64(entries.count) < total
    }

    /// Unpacks one entry in memory. Nil if it is larger than `limit`, whatever size it claims to be, or fails its checksum.
    public func contents(of entry: Entry, limit: Int = 64 << 20) -> Data? {
        guard !entry.isEncrypted, entry.size <= UInt64(limit), let at = Int(exactly: entry.offset),
              data.has([0x50, 0x4B, 3, 4], at: at), let packedSize = Int(exactly: entry.compressedSize),
              let name = data.integer(at: at + 26, bytes: 2), let extra = data.integer(at: at + 28, bytes: 2),
              let packed = data.slice(at: at + 30 + Int(name) + Int(extra), length: packedSize) else { return nil }
        func checked(_ data: Data) -> Data? {
            let sum = data.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            return UInt64(sum) == entry.checksum ? data : nil
        }
        if entry.method == 0 { return checked(Data(packed)) }
        guard entry.method == 8, entry.size > 0 else { return entry.size == 0 ? Data() : nil }
        var out = Data(count: Int(entry.size))
        let written = out.withUnsafeMutableBytes { to in
            packed.withUnsafeBytes { from in
                from.isEmpty ? 0 : compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, to.count,
                    from.bindMemory(to: UInt8.self).baseAddress!, from.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == out.count ? checked(out) : nil
    }
}
