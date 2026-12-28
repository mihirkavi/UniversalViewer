import Foundation

/// CSV (RFC 4180) and TSV, with a row limit so that large exports open at once.
public struct DelimitedTable: Sendable {
    public let rows: [[String]]
    public let columnCount: Int
    public let isTruncated: Bool

    public init(text: String, delimiter: Character? = nil, isCut: Bool = false, maxRows: Int = 50_000, maxCells: Int = 3_000_000) {
        let separator = (delimiter ?? Self.sniff(text)).unicodeScalars.first!
        var rows: [[String]] = [], row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false, truncated = false, afterCR = false, cells = 0
        var scalars = text.unicodeScalars.makeIterator()
        var pending = scalars.next()

        func endField() { row.append(String(field)); field = .init() }
        func endRow() { endField(); rows.append(row); row = [] }

        while let c = pending {
            pending = scalars.next()
            defer { afterCR = c == "\r" }
            if quoted {
                if c != "\"" { field.append(c) }
                else if pending == "\"" { field.append(c); pending = scalars.next() }
                else { quoted = false }
            } else if c == "\"" && field.isEmpty { quoted = true }
            else if c == separator {
                endField()
                cells += 1
                if cells >= maxCells { rows.append(row); truncated = true; break }
            }
            else if c == "\n" && afterCR { continue }
            else if c == "\n" || c == "\r" {
                endRow()
                if rows.count >= maxRows { truncated = pending != nil; break }
            } else { field.append(c) }
        }
        if !truncated, !field.isEmpty || !row.isEmpty { endRow() }
        self.rows = rows
        columnCount = rows.reduce(0) { max($0, $1.count) }
        isTruncated = truncated || isCut
    }

    static func sniff(_ text: String) -> Character {
        let line = text.prefix(4096).prefix { !$0.isNewline }
        return [",", ";", "\t", "|"].max { a, b in
            line.count { $0 == a } < line.count { $0 == b }
        } ?? ","
    }
}
