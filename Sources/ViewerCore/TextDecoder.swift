import Foundation

public struct DecodedText: Sendable {
    public let string: String
    public let encodingName: String
    public let isTruncated: Bool
}

public enum TextDecoder {
    /// Text beyond this is left unread so that huge logs open at once. Hex view still reaches all of it.
    public static let displayLimit = 4 * 1024 * 1024

    public static func read(_ url: URL, limit: Int = displayLimit) throws -> DecodedText {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        return decode(Data(data.prefix(limit)), truncated: data.count > limit)
    }

    public static func decode(_ data: Data, truncated: Bool = false) -> DecodedText {
        func result(_ s: String, _ name: String) -> DecodedText { .init(string: s, encodingName: name, isTruncated: truncated) }
        // A byte order mark decides the encoding (Unicode Standard, section 23.8).
        if data.has([0xEF, 0xBB, 0xBF]) { return result(String(decoding: data.dropFirst(3), as: UTF8.self), "UTF-8 with BOM") }
        if data.has([0xFF, 0xFE, 0, 0]), let s = String(data: data, encoding: .utf32) { return result(s, "UTF-32") }
        if data.has([0xFF, 0xFE]) || data.has([0xFE, 0xFF]), let s = String(data: data.prefix(data.count & ~1), encoding: .utf16) {
            return result(s, "UTF-16")
        }
        // Cutting at a byte limit can split the last character, so allow up to 3 bytes off the end.
        for cut in 0...(truncated ? 3 : 0) where data.count >= cut {
            if let s = String(data: data.dropLast(cut), encoding: .utf8) { return result(s, "UTF-8") }
        }
        // A few bad bytes in UTF-8 text must not turn every accent in it into nonsense.
        let (good, bad) = accents(data)
        if good > bad { return result(String(decoding: data, as: UTF8.self), "UTF-8 with errors") }
        if let s = String(data: data, encoding: .windowsCP1252) { return result(s, "Windows-1252 (assumed)") }
        return result(String(decoding: data, as: UTF8.self), "UTF-8 with errors")
    }

    /// How many non-ASCII characters are valid UTF-8, and how many bytes are not.
    private static func accents(_ data: Data) -> (good: Int, bad: Int) {
        data.withUnsafeBytes { b in
            var good = 0, bad = 0, i = 0
            while i < b.count {
                let c = b[i], width = c < 0x80 ? 1 : (0xC2...0xDF).contains(c) ? 2 : (0xE0...0xEF).contains(c) ? 3 : (0xF0...0xF4).contains(c) ? 4 : 0
                if width == 1 { i += 1 } else if width > 1, i + width <= b.count, (1..<width).allSatisfy({ b[i + $0] & 0xC0 == 0x80 }) { good += 1; i += width } else { bad += 1; i += 1 }
            }
            return (good, bad)
        }
    }

    /// The WHATWG rule: text has a byte order mark, or none of the binary control bytes.
    static func looksLikeText(_ head: Data) -> Bool {
        if head.has([0xFE, 0xFF]) || head.has([0xFF, 0xFE]) || head.has([0xEF, 0xBB, 0xBF]) { return true }
        return !head.contains { $0 <= 0x08 || $0 == 0x0B || (0x0E...0x1A).contains($0) || (0x1C...0x1F).contains($0) }
    }
}
