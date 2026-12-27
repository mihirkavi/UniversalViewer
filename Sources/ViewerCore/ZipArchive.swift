import Foundation

/// Lists a ZIP file from its central directory (PKWARE APPNOTE, ISO/IEC 21320-1), including ZIP64.
/// It never extracts anything, so a hostile archive cannot write files or expand in memory.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let size: UInt64
        public let compressedSize: UInt64
        public let isEncrypted: Bool
        public var isFolder: Bool { name.hasSuffix("/") }
    }
    public let entries: [Entry]
    public let isTruncated: Bool

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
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
            guard let flags = data.integer(at: at + 8, bytes: 2),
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
                    if compressed == 0xFFFF_FFFF, let v = extra.integer(at: p, bytes: 8) { compressed = v }
                }
                field += 4 + Int(length)
            }
            let name = String(data: rawName, encoding: .utf8) ?? String(data: rawName, encoding: .windowsCP1252) ?? "?"
            entries.append(Entry(name: name, size: size, compressedSize: compressed, isEncrypted: flags & 1 == 1))
            at += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        self.entries = entries
        isTruncated = UInt64(entries.count) < total
    }
}
