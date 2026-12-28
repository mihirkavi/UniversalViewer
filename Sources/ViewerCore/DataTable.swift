import Foundation

/// Any content, whatever file it came from. Every view is drawn from this.
public indirect enum Value: Sendable, Equatable {
    case null, bool(Bool)
    /// Kept as written, so no digits are lost.
    case number(String)
    case text(String)
    case list([Value]), record([Field]), table(DataTable)

    public struct Field: Sendable, Equatable {
        public let key: String, value: Value
        public init(_ key: String, _ value: Value) { self.key = key; self.value = value }
    }

    /// The words for a single value; nil for one that holds others.
    public var plain: String? {
        switch self {
        case .null: ""
        case .bool(let b): b ? "TRUE" : "FALSE"
        case .number(let s), .text(let s): s
        case .list, .record, .table: nil
        }
    }
    public var isEmpty: Bool { switch self { case .null: true; case .text(let s): s.isEmpty; default: false } }
}

public struct Cell: Sendable, Equatable {
    public let value: Value
    /// How the spreadsheet shows the number, such as 12% for 0.12.
    let format: NumberFormat?
    public init(_ value: Value, format: NumberFormat? = nil) { self.value = value; self.format = format }

    /// What a person sees.
    public var shown: String {
        if let format, case .number(let s) = value { return format.show(s) }
        if format != nil, case .text(let s) = value, s.contains("T") { // a date with a time
            return (s.hasSuffix(":00") ? String(s.dropLast(3)) : s).replacingOccurrences(of: "T", with: " ")
        }
        // 0.1 + 0.2 is stored as 0.30000000000000004. Excel shows 15 digits, and so do we; `exact` keeps them all.
        if case .number(let s) = value, s.utf8.count > 16, s.utf8.contains(46), let n = Double(s) { return String(format: "%.15g", n) }
        return exact
    }
    /// The full value on one line.
    public var exact: String { value.plain ?? JSONText.write(value, indent: false).text }
}

/// Named columns and rows. A row keeps its number in the source file, so anything can be traced back.
public struct DataTable: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public let number: Int, cells: [Cell]
        public init(number: Int, cells: [Cell]) { self.number = number; self.cells = cells }
        public func cell(_ c: Int) -> Cell { c < cells.count ? cells[c] : Cell(.null) }
    }
    public let name: String
    public let columns: [String]
    public let rows: [Row]
    /// The columns are named by the file, not by letter.
    public let hasHeader: Bool
    public let isTruncated: Bool
    /// The row the names came from, exactly as written.
    let header: Row?
    /// Columns whose name was missing or repeated, and so was made up here.
    public let renamed: Int

    public init(name: String, columns: [String], rows: [Row], isTruncated: Bool = false) {
        self.name = name; self.columns = columns; self.rows = rows; hasHeader = true; self.isTruncated = isTruncated; header = nil; renamed = 0
    }

    /// Takes the first row as column names when it reads like names: all words, no numbers, and as wide as the rows under it.
    public init(name: String, grid: [Row], isTruncated: Bool = false) {
        self.name = name
        self.isTruncated = isTruncated
        let width = grid.reduce(0) { max($0, $1.cells.count) }
        let first = grid.first?.cells ?? [], filled = first.filter { !$0.value.isEmpty }
        let isNames = filled.allSatisfy { if case .text = $0.value { true } else { false } }
        let typical = grid.dropFirst().prefix(20).map { $0.cells.count { !$0.value.isEmpty } }.max() ?? 0
        hasHeader = grid.count > 1 && !filled.isEmpty && isNames && filled.count * 10 >= typical * 6
        header = hasHeader ? grid.first : nil
        var used: Set<String> = [], names: [String] = [], next: [String: Int] = [:], renamed = 0
        for c in 0..<width {
            var title = hasHeader && c < first.count ? Self.oneLine(first[c].exact).trimmingCharacters(in: .whitespaces) : ""
            let isMissing = title.isEmpty
            if isMissing { title = Self.letters(c) }
            var name = title
            while !used.insert(name).inserted { next[title, default: 1] += 1; name = "\(title) (\(next[title]!))" }
            if isMissing || name != title { renamed += 1 }
            names.append(name)
        }
        columns = names
        self.renamed = hasHeader ? renamed : 0
        rows = hasHeader ? Array(grid.dropFirst()) : grid
    }

    /// Whether a column holds only numbers, judged from its first filled rows.
    public func isNumeric(_ c: Int) -> Bool {
        let sample = rows.lazy.prefix(200).map { $0.cell(c).value }.filter { !$0.isEmpty }.prefix(40)
        return !sample.isEmpty && sample.allSatisfy { if case .number = $0 { true } else { false } }
    }

    public func record(_ r: Int) -> Value {
        .record(columns.indices.map { .init(columns[$0], rows[r].cell($0).value) })
    }

    static func letters(_ c: Int) -> String {
        var n = c + 1, out = ""
        while n > 0 { out = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + out; n = (n - 1) / 26 }
        return out
    }
    /// A cell is one line high, so line breaks are shown as a mark.
    public static func oneLine(_ s: String) -> String {
        guard s.utf8.contains(where: { $0 == 10 || $0 == 13 || $0 == 9 }) else { return s }
        return s.replacingOccurrences(of: "\r\n", with: "\n").split(omittingEmptySubsequences: false) { $0.isNewline }.joined(separator: " ↵ ").replacingOccurrences(of: "\t", with: " ")
    }
}
