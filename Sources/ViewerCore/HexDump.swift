import Foundation

/// Reads a file a row at a time through a memory map, so size does not affect opening time.
public struct HexDump: Sendable {
    public static let bytesPerRow = 16
    private let data: Data
    public var rowCount: Int { (data.count + Self.bytesPerRow - 1) / Self.bytesPerRow }

    public init(url: URL) throws { data = try Data(contentsOf: url, options: .alwaysMapped) }
    init(data: Data) { self.data = data }

    public func row(_ index: Int) -> (offset: String, hex: String, ascii: String) {
        let start = index * Self.bytesPerRow
        guard index >= 0, start < data.count,
              let bytes = data.slice(at: start, length: min(Self.bytesPerRow, data.count - start)) else { return ("", "", "") }
        let digits = Array("0123456789abcdef")
        var hex = "", ascii = ""
        for (i, b) in bytes.enumerated() {
            if i > 0 { hex += i == 8 ? "  " : " " }
            hex.append(digits[Int(b >> 4)]); hex.append(digits[Int(b & 15)])
            ascii.append((0x20...0x7E).contains(b) ? Character(UnicodeScalar(b)) : ".")
        }
        let raw = String(start, radix: 16)
        return (String(repeating: "0", count: max(0, 8 - raw.count)) + raw, hex, ascii)
    }
}
