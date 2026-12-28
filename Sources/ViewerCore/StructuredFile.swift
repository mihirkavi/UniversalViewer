import Foundation

/// The four ways to see the same content.
public enum FileView: String, Sendable, CaseIterable, Codable {
    case document, table, tree, json
    public var title: String { self == .json ? "JSON" : rawValue.capitalized }
}

/// A file whose content has a shape: Excel, CSV, TSV, JSON, JSON Lines or Markdown. Nothing is converted on disk.
public final class StructuredFile: @unchecked Sendable {
    private enum Source { case workbook(Workbook), tables([DataTable]), tree(Value), markdown(String, Value, [DataTable]) }
    private let source: Source, name: String, isCut: Bool
    /// The tables a tree holds, found once.
    private let found: (tables: [DataTable], left: [String])
    /// Cells made for all the tables found in one JSON file, empty ones included.
    static let tableBudget = 4_000_000
    /// More text than this is not taken apart; the plain text view still opens it.
    public static let textLimit = 64 << 20

    public static func supports(_ id: FileIdentity, _ url: URL) -> Bool { !kind(id, url).isEmpty }

    private static func kind(_ id: FileIdentity, _ url: URL) -> String {
        if id.mediaType.hasSuffix("spreadsheetml.sheet") { return "excel" }
        if id.kind == .table { return "table" }
        guard id.kind == .text, id.size > 0 else { return "" }
        switch url.pathExtension.lowercased() {
        case "json", "geojson", "webmanifest", "ipynb": return "json"
        case "jsonl", "ndjson": return "lines"
        default: return id.mediaType == "text/markdown" ? "markdown" : ""
        }
    }

    /// Nil when the content is not what it should be, such as broken JSON. `limit` is in bytes of text.
    public init?(url: URL, identity: FileIdentity, limit: Int = StructuredFile.textLimit) {
        name = url.deletingPathExtension().lastPathComponent
        let kind = Self.kind(identity, url)
        if kind == "excel" {
            guard let book = Workbook(url: url) else { return nil }
            (source, isCut, found) = (.workbook(book), false, ([], []))
            return
        }
        guard !kind.isEmpty, let text = try? TextDecoder.read(url, limit: limit) else { return nil }
        switch kind {
        case "table":
            let tab: Character? = identity.mediaType == "text/tab-separated-values" ? "\t" : nil
            let table = TextTable.read(DelimitedTable(text: text.string, delimiter: tab, isCut: text.isTruncated, maxRows: 500_000), name: name)
            (source, isCut, found) = (.tables([table]), table.isTruncated, ([], []))
        case "markdown":
            guard !text.isTruncated else { return nil }
            let (sections, tables) = MarkdownOutline.read(text.string)
            (source, isCut, found) = (.markdown(text.string, sections, tables), false, ([], []))
        default:
            guard !text.isTruncated, let value = JSONText.parse(text.string, lines: kind == "lines") else { return nil }
            (source, isCut, found) = (.tree(value), false, Self.tables(in: value, name: name))
        }
    }

    private var isWorkbook: Bool { if case .workbook = source { true } else { false } }

    /// The views that would show something. The others are switched off.
    public var views: [FileView] { FileView.allCases.filter { $0 != .table || !tableNames.isEmpty } }

    public var tableNames: [String] {
        switch source {
        case .workbook(let b): b.sheets.map(\.name)
        case .tables(let t), .markdown(_, _, let t): t.map(\.name)
        case .tree: found.tables.map(\.name)
        }
    }

    public func table(_ index: Int) -> DataTable? { table(index, amongAll: false) }

    /// `amongAll`: one step in going through every sheet, which together may only take so much memory.
    private func table(_ index: Int, amongAll: Bool) -> DataTable? {
        guard tableNames.indices.contains(index) else { return nil }
        return switch source {
        case .workbook(let b): b.table(index, amongAll: amongAll).table
        case .tables(let t), .markdown(_, _, let t): t[index]
        case .tree: found.tables[index]
        }
    }

    /// A table by its name, or by its number counted from 1.
    public func tableIndex(_ wanted: String) -> Int? {
        let names = tableNames
        return names.firstIndex(of: wanted) ?? names.firstIndex { $0.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? Int(wanted).flatMap { names.indices.contains($0 - 1) ? $0 - 1 : nil }
    }

    /// What this view leaves out, in words. Nothing is dropped in silence.
    public func notes(_ view: FileView, sheet: Int? = nil) -> [String] {
        switch source {
        case .workbook(let b): return b.notes + names(view, sheet) + (sheet.map { [$0] } ?? Array(b.sheets.indices)).flatMap { i in
            let own = b.table(i, amongAll: sheet == nil).notes
            return sheet == nil && b.sheets.count > 1 ? own.map { "\(b.sheets[i].name): \($0)" } : own
        }
        case .tables: return (isCut ? ["Only the first part of this file was read"] : []) + names(view, sheet)
        case .markdown: return view == .table ? ["Text outside the tables is in Document"] : []
        case .tree: return view == .table && !found.left.isEmpty
            ? ["Not in a table: " + found.left.prefix(6).joined(separator: ", ") + (found.left.count > 6 ? " and \(found.left.count - 6) more" : "")] : []
        }
    }

    /// Records need a name for every column, so missing and repeated ones are made up.
    private func names(_ view: FileView, _ sheet: Int?) -> [String] {
        guard view != .table else { return [] }
        let n = (sheet.map { [$0] } ?? Array(tableNames.indices)).reduce(0) { $0 + (table($1, amongAll: sheet == nil)?.renamed ?? 0) }
        return n == 0 ? [] : ["\(n) column\(n == 1 ? " has a name" : "s have names") made up here, because the file has none or repeats it"]
    }

    /// The whole content, or one table of it.
    public func value(sheet: Int? = nil) -> Value {
        if let sheet { return table(sheet).map(Value.table) ?? .null }
        switch source {
        case .workbook(let b):
            return b.sheets.count == 1 ? .table(b.table(0, amongAll: false).table) : .record(b.sheets.indices.map { .init(b.sheets[$0].name, .table(b.table($0, amongAll: true).table)) })
        case .tables(let t): return t.count == 1 ? .table(t[0]) : .record(t.map { .init($0.name, .table($0)) })
        case .tree(let v), .markdown(_, let v, _): return v
        }
    }

    // MARK: Views as text

    /// `rows` limits how many rows of each table a document shows.
    public func text(_ view: FileView, sheet: Int? = nil, rows: Int = .max, limit: Int = .max) -> (text: String, isCut: Bool) {
        switch view {
        case .json: return JSONText.write(value(sheet: sheet), limit: limit)
        case .tree:
            var out = "", cut = false
            Self.outline(TreeItem.children(of: value(sheet: sheet)), 0, limit, &out, &cut)
            return (out, cut)
        case .table:
            var out = ""
            let names = tableNames.count
            let wanted = sheet.map { [$0] } ?? Array(tableNames.indices)
            for i in wanted {
                guard let t = table(i, amongAll: sheet == nil) else { continue }
                if names > 1 || isWorkbook { out += (out.isEmpty ? "" : "\n\n") + "--- \(t.name) ---\n" }
                if !Self.tabbed(t, limit, &out) { return (out, true) }
            }
            return (out, false)
        case .document:
            if case .markdown(let text, _, _) = source, sheet == nil { return (text, false) }
            var page = DocumentText(rowLimit: rows, limit: limit)
            switch source {
            case .tree where sheet == nil: page.add(value(), title: name, level: 1)
            default:
                page.line("# \(DocumentText.escape(name))")
                let wanted = sheet.map { [$0] } ?? Array(tableNames.indices)
                for i in wanted {
                    guard let t = table(i, amongAll: sheet == nil) else { continue }
                    if tableNames.count > 1 { page.line("## \(DocumentText.escape(t.name))") }
                    page.add(t)
                }
            }
            return (page.out, page.isCut)
        }
    }

    /// Tab-separated, with the column names first: the fewest characters that still line up.
    /// False when it stopped at `limit`.
    private static func tabbed(_ t: DataTable, _ limit: Int, _ out: inout String) -> Bool {
        var isFirst = true
        func line(_ cells: [Cell]) -> Bool {
            if !isFirst { out += "\n" }
            isFirst = false
            for (c, cell) in cells.enumerated() {
                if c > 0 { out += "\t" }
                out += DataTable.oneLine(cell.exact)
                if out.utf8.count > limit { return false }
            }
            return true
        }
        if t.hasHeader, !line(t.header?.cells ?? t.columns.map { Cell(.text($0)) }) { return false }
        for row in t.rows where !line(row.cells) { return false }
        return true
    }

    private static func outline(_ items: [TreeItem], _ depth: Int, _ limit: Int, _ out: inout String, _ cut: inout Bool) {
        for item in items {
            if out.utf8.count > limit { cut = true; return }
            out += String(repeating: "  ", count: depth) + DataTable.oneLine(item.key)
            if let plain = item.value.plain { out += ": " + DataTable.oneLine(plain) + "\n" } else {
                out += " (\(item.summary))\n"
                outline(TreeItem.children(of: item.value), depth + 1, limit, &out, &cut)
            }
        }
    }

    // MARK: Tables in a tree

    private static func tables(in value: Value, name: String) -> (tables: [DataTable], left: [String]) {
        var tables: [DataTable] = [], left: [String] = [], budget = tableBudget
        func isRecords(_ items: [Value]) -> Bool { !items.isEmpty && items.allSatisfy { if case .record = $0 { true } else { false } } }
        func walk(_ v: Value, _ path: String, _ depth: Int) {
            switch v {
            case .list(let items) where isRecords(items):
                if let t = table(items, name: path.isEmpty ? name : path, &budget) { tables.append(t) } else { left.append(path.isEmpty ? name : path) }
            case .list(let items) where !items.isEmpty:
                tables.append(DataTable(name: path.isEmpty ? name : path, columns: ["Value"], rows: items.enumerated().map { .init(number: $0 + 1, cells: [Cell($1)]) }))
            case .record(let fields) where depth < 6:
                for f in fields {
                    let at = path.isEmpty ? f.key : path + "." + f.key
                    if f.value.plain != nil { left.append(at) } else { walk(f.value, at, depth + 1) }
                }
            default: left.append(path.isEmpty ? name : path)
            }
        }
        walk(value, "", 0)
        // One plain record is a table of names and values.
        if tables.isEmpty, case .record(let fields) = value, !fields.isEmpty {
            return ([DataTable(name: name, columns: ["Name", "Value"], rows: fields.enumerated().map { .init(number: $0 + 1, cells: [Cell(.text($1.key)), Cell($1.value)]) })], [])
        }
        return (tables, left)
    }

    /// Nil when the records have so little in common that a table would be mostly empty and very large.
    fileprivate static func table(_ records: [Value], name: String, _ budget: inout Int) -> DataTable? {
        var columns: [String] = [], position: [String: Int] = [:]
        var rows: [DataTable.Row] = []
        for (n, record) in records.enumerated() {
            guard case .record(let fields) = record else { continue }
            budget -= max(columns.count, fields.count)
            guard budget > 0, columns.count <= 16_384 else { return nil }
            var cells = [Cell](repeating: Cell(.null), count: columns.count)
            for f in fields {
                if position[f.key] == nil { position[f.key] = columns.count; columns.append(f.key); cells.append(Cell(.null)) }
                cells[position[f.key]!] = Cell(f.value)
            }
            rows.append(.init(number: n + 1, cells: cells))
        }
        return DataTable(name: name, columns: columns, rows: rows)
    }
}

/// One line of a tree. Its children are worked out only when it is opened.
public struct TreeItem: Sendable {
    private enum Source { case value(Value), row(DataTable, Int) }
    public let key: String
    private let source: Source
    init(key: String, value: Value) { self.key = key; source = .value(value) }
    private init(key: String, row: Int, of table: DataTable) { self.key = key; source = .row(table, row) }

    public var value: Value { switch source { case .value(let v): v; case .row(let t, let r): t.record(r) } }

    /// How much is inside.
    public var summary: String {
        if case .row(let t, _) = source { return "\(t.columns.count) field\(t.columns.count == 1 ? "" : "s")" }
        return switch value {
        case .list(let items): "\(items.count) item\(items.count == 1 ? "" : "s")"
        case .record(let fields): "\(fields.count) field\(fields.count == 1 ? "" : "s")"
        case .table(let t): "\(t.rows.count) row\(t.rows.count == 1 ? "" : "s")"
        default: ""
        }
    }

    public static func children(of value: Value) -> [TreeItem] {
        switch value {
        case .list(let items): return items.enumerated().map { TreeItem(key: label($0 + 1, $1), value: $1) }
        case .record(let fields): return fields.map { TreeItem(key: $0.key, value: $0.value) }
        case .table(let t):
            return t.rows.indices.map { r in
                let words = t.rows[r].cells.prefix(6).lazy.compactMap { if case .text(let s) = $0.value, !s.isEmpty { s } else { nil } }.first
                return TreeItem(key: label(t.rows[r].number, words), row: r, of: t)
            }
        default: return []
        }
    }
    /// The number of a record and its first words, so a closed row still says what it is.
    private static func label(_ n: Int, _ v: Value) -> String {
        guard case .record(let fields) = v else { return "\(n)" }
        return label(n, fields.prefix(6).lazy.compactMap { if case .text(let s) = $0.value, !s.isEmpty { s } else { nil } }.first)
    }
    private static func label(_ n: Int, _ words: String?) -> String { words.map { "\(n) · " + DataTable.oneLine(String($0.prefix(60))) } ?? "\(n)" }
}

/// Writes content as a Markdown document: headings for sections, tables for tables.
private struct DocumentText {
    let rowLimit: Int, limit: Int
    var out = "", isCut = false, budget = StructuredFile.tableBudget

    /// Nothing is added after the cut, so a cut text is always the start of the full one.
    mutating func line(_ s: String) { if !isCut { out += (out.isEmpty ? "" : "\n\n") + s } }

    mutating func add(_ t: DataTable) {
        guard !t.columns.isEmpty else { return line("*Empty*") }
        func row(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        if out.utf8.count > limit { isCut = true }
        guard !isCut else { return }
        line(row(t.columns.map(Self.escape)))
        out += "\n" + row(t.columns.indices.map { t.isNumeric($0) ? "---:" : "---" })
        for r in t.rows.prefix(rowLimit) {
            out += "\n|"
            for c in t.columns.indices {
                if out.utf8.count > limit { isCut = true; return }
                out += " " + Self.escape(DataTable.oneLine(r.cell(c).shown)) + " |"
            }
        }
        if t.rows.count > rowLimit { line("*First \(rowLimit) of \(t.rows.count) rows. Table shows them all.*") }
    }

    mutating func add(_ v: Value, title: String, level: Int) {
        if out.utf8.count > limit { isCut = true; return }
        if level <= 6 { line(String(repeating: "#", count: level) + " " + Self.escape(DataTable.oneLine(title))) } else { line("**\(Self.escape(DataTable.oneLine(title)))**") }
        switch v {
        case .table(let t): add(t)
        case .list(let items):
            let records = items.allSatisfy { if case .record(let f) = $0 { f.allSatisfy { $0.value.plain != nil } } else { false } }
            if records, !items.isEmpty, let table = StructuredFile.table(items, name: "", &budget) { return add(table) }
            if items.allSatisfy({ $0.plain != nil }) {
                line(items.isEmpty ? "*Empty*" : items.prefix(rowLimit).map { "- " + Self.escape(DataTable.oneLine($0.plain!)) }.joined(separator: "\n"))
                if items.count > rowLimit { line("*First \(rowLimit) of \(items.count).*") }
                return
            }
            for (n, item) in items.prefix(rowLimit).enumerated() { if item.plain != nil { line(Self.escape(item.plain!)) } else { add(item, title: "\(n + 1)", level: level + 1) } }
            if items.count > rowLimit { line("*First \(rowLimit) of \(items.count).*") }
        case .record(let fields):
            let plain = fields.filter { $0.value.plain != nil }
            if !plain.isEmpty { line(plain.map { "- **\(Self.escape($0.key)):** " + Self.escape(DataTable.oneLine($0.value.plain!)) }.joined(separator: "\n")) }
            for f in fields where f.value.plain == nil { add(f.value, title: f.key, level: level + 1) }
        default: line(Self.escape(v.plain ?? ""))
        }
    }

    /// Text from a file must not turn into formatting.
    static func escape(_ s: String) -> String {
        guard s.utf8.contains(where: { [42, 60, 91, 92, 95, 96, 124].contains($0) }) else { return s }
        var out = ""
        for c in s { if "*<[\\_`|".contains(c) { out.append("\\") }; out.append(c) }
        return out
    }
}
