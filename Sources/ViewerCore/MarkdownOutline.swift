import Foundation

/// The structure of a Markdown file: its sections, and the tables inside them. Drawing the page is left to a real Markdown parser.
enum MarkdownOutline {
    static func read(_ text: String) -> (sections: Value, tables: [DataTable]) {
        final class Section {
            let title: String, level: Int
            var parts: [Value.Field] = [], words: [String] = [], children: [Section] = []
            init(_ title: String, _ level: Int) { self.title = title; self.level = level }
            func flush() {
                let text = words.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { parts.append(.init("text", .text(text))) }
                words = []
            }
            var value: Value { .record(parts + children.map { .init($0.title, $0.value) }) }
        }
        let root = Section("", 0)
        var open = [root], tables: [DataTable] = [], fence: Character?
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        func start(_ title: String, _ level: Int) {
            open.last!.flush()
            while open.count > 1, open.last!.level >= level { open.removeLast() }
            let new = Section(title.isEmpty ? "(untitled)" : title, level)
            open.last!.children.append(new)
            open.append(new)
        }
        var i = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().prefix(199).firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            root.parts.append(.init("front matter", .text(lines[1..<end].joined(separator: "\n"))))
            i = end + 1
        }
        while i < lines.count {
            let line = lines[i], bare = line.trimmingCharacters(in: .whitespaces)
            let isIndented = line.hasPrefix("    ") || line.hasPrefix("\t")
            if let mark = fence {
                if bare.hasPrefix(String(repeating: mark, count: 3)), bare.allSatisfy({ $0 == mark }) { fence = nil }
                open.last!.words.append(String(line))
            } else if !isIndented, bare.hasPrefix("```") || bare.hasPrefix("~~~") {
                fence = bare.first
                open.last!.words.append(String(line))
            } else if !isIndented, let level = heading(bare) {
                start(title(bare), level)
            } else if !isIndented, !bare.isEmpty, i + 1 < lines.count, let level = underline(lines[i + 1]), heading(bare) == nil, !bare.hasPrefix("|"), !bare.hasPrefix(">"), !bare.hasPrefix("-") {
                start(bare, level)
                i += 1
            } else if !isIndented, bare.contains("|"), i + 1 < lines.count, let width = divider(lines[i + 1]), cells(bare).count == width {
                let columns = cells(bare)
                var rows: [DataTable.Row] = [], at = i + 2
                while at < lines.count, lines[at].contains("|"), !lines[at].allSatisfy(\.isWhitespace) {
                    rows.append(.init(number: at + 1, cells: cells(lines[at].trimmingCharacters(in: .whitespaces)).prefix(width).map { Cell($0.isEmpty ? .null : TextTable.value($0)) }))
                    at += 1
                }
                open.last!.flush()
                let title = open.last!.title.isEmpty ? "Table \(tables.count + 1)" : open.last!.title
                let table = DataTable(name: title, columns: columns, rows: rows)
                tables.append(table)
                open.last!.parts.append(.init("table", .table(table)))
                i = at
                continue
            } else { open.last!.words.append(String(line)) }
            i += 1
        }
        open.last!.flush()
        return (root.value, tables)
    }

    /// A heading's words, without the marks before it or the optional ones after it.
    private static func title(_ line: String) -> String {
        let words = line.drop { $0 == "#" }
        var end = words.endIndex
        while end > words.startIndex, words[words.index(before: end)] == "#" { end = words.index(before: end) }
        let closes = end == words.startIndex || words[words.index(before: end)].isWhitespace
        return (closes ? words[..<end] : words).trimmingCharacters(in: .whitespaces)
    }
    private static func heading(_ line: String) -> Int? {
        let marks = line.prefix { $0 == "#" }.count
        return (1...6).contains(marks) && (line.count == marks || line.dropFirst(marks).first!.isWhitespace) ? marks : nil
    }
    private static func underline(_ line: Substring) -> Int? {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.count >= 2, !line.hasPrefix("    ") else { return nil }
        return s.allSatisfy { $0 == "=" } ? 1 : s.allSatisfy { $0 == "-" } ? 2 : nil
    }
    private static func divider(_ line: Substring) -> Int? {
        guard line.contains("-"), line.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        let parts = cells(line.trimmingCharacters(in: .whitespaces))
        return parts.allSatisfy { $0.contains("-") } ? parts.count : nil
    }
    private static func cells(_ line: String) -> [String] {
        var out: [String] = [], cell = "", escaped = false
        for c in line.hasPrefix("|") ? line.dropFirst() : line[...] {
            if escaped { cell += c == "|" ? "|" : "\\\(c)"; escaped = false } else if c == "\\" { escaped = true }
            else if c == "|" { out.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" } else { cell.append(c) }
        }
        if escaped { cell += "\\" }
        let last = cell.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty || !line.hasSuffix("|") { out.append(last) }
        return out
    }
}

/// CSV and TSV as a table. A value counts as a number only when nothing would be lost, so 007 stays 007.
enum TextTable {
    static func value(_ s: String) -> Value {
        guard let first = s.utf8.first, first == 45 || (48...57).contains(first), s.utf8.count <= 40, JSONText.isNumber(s) else { return .text(s) }
        return .number(s)
    }
    static func read(_ table: DelimitedTable, name: String) -> DataTable {
        DataTable(name: name, grid: table.rows.enumerated().compactMap { n, row in
            row.count == 1 && row[0].isEmpty ? nil : .init(number: n + 1, cells: row.map { Cell($0.isEmpty ? .null : value($0)) })
        }, isTruncated: table.isTruncated)
    }
}
