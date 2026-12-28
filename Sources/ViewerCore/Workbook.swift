import Foundation

/// An Excel workbook (ISO/IEC 29500). Sheets are read only when asked for, so a large workbook opens on its first sheet at once.
public final class Workbook: @unchecked Sendable {
    public struct Sheet: Sendable { public let name: String; public let isHidden: Bool; let entry: ZipArchive.Entry }
    public let sheets: [Sheet]
    /// Things in the file that a table cannot show.
    public let notes: [String]
    /// More cells than this are left unread, and the table says so.
    static let cellLimit = 2_000_000
    /// Cells of all sheets kept in memory together.
    static let totalLimit = 3_000_000
    /// The most one part of the file may unpack to, so that a small hostile file can't fill the memory.
    static let partLimit = 256 << 20

    private let zip: ZipArchive, from1904: Bool
    private let lock = NSLock()
    private var shared: [String]?, formats: [NumberFormat?] = [], read: [Int: (DataTable, [String])] = [:]
    private var sizes: [Int: Int] = [:], held = 0, damage: [String] = []

    public init?(url: URL) {
        guard let zip = try? ZipArchive(url: url) else { return nil }
        self.zip = zip
        let entries = Dictionary(zip.entries.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        func part(_ name: String) -> Data? { entries[name].flatMap { zip.contents(of: $0) } }

        var targets: [String: (path: String, kind: String)] = [:]
        if let data = part("xl/_rels/workbook.xml.rels") {
            _ = XMLTokens.read(data) { x in
                while let kind = x.next() {
                    if kind == .start, x.isNamed("Relationship"), let id = x.attribute("Id"), let target = x.attribute("Target") {
                        var path: [Substring] = target.hasPrefix("/") ? [] : ["xl"]
                        for step in target.split(separator: "/") { if step == ".." { _ = path.popLast() } else if step != "." { path.append(step) } }
                        targets[id] = (path.joined(separator: "/").lowercased(), (x.attribute("Type") ?? "").lowercased())
                    }
                }
            }
        }
        var found: [Sheet] = [], from1904 = false, charts = 0, unread: [String] = []
        if let data = part("xl/workbook.xml") {
            _ = XMLTokens.read(data) { x in
                while let kind = x.next() {
                    guard kind == .start else { continue }
                    if x.isNamed("workbookPr") { from1904 = ["1", "true"].contains(x.attribute("date1904") ?? "") }
                    if x.isNamed("sheet") {
                        let target = x.attribute("id").flatMap { targets[$0] } ?? ("", "")
                        if target.path.contains("chartsheets/") || target.kind.hasSuffix("/chartsheet") { charts += 1; continue }
                        guard target.path.contains("worksheets/") || target.kind.hasSuffix("/worksheet"), let entry = entries[target.path] else {
                            unread.append(x.attribute("name") ?? "?")
                            continue
                        }
                        found.append(Sheet(name: x.attribute("name") ?? "Sheet \(found.count + 1)", isHidden: (x.attribute("state") ?? "visible") != "visible", entry: entry))
                    }
                }
            }
        }
        guard !found.isEmpty else { return nil }
        sheets = found
        self.from1904 = from1904

        func count(_ prefix: String, _ suffix: String = "") -> Int { zip.entries.count { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(suffix) } }
        charts = max(charts, count("xl/charts/chart", ".xml"))
        var left: [String] = []
        func leave(_ n: Int, _ one: String, _ many: String) { if n > 0 { left.append(n == 1 ? "1 \(one)" : "\(n) \(many)") } }
        leave(charts, "chart", "charts")
        leave(count("xl/media/"), "picture", "pictures")
        if count("xl/comments") + count("xl/threadedComments/") > 0 { left.append("comments") }
        if count("xl/pivotTables/", ".xml") > 0 { left.append("pivot table settings") }
        var notes: [String] = []
        if !left.isEmpty { notes.append("Not shown: " + left.joined(separator: ", ")) }
        let hidden = found.filter(\.isHidden).map(\.name)
        if !hidden.isEmpty { notes.append("Hidden in Excel: " + hidden.joined(separator: ", ")) }
        if !unread.isEmpty { notes.append("Sheets that could not be read: " + unread.joined(separator: ", ")) }
        self.notes = notes
    }

    /// One sheet, and what could not be shown of it.
    /// `amongAll` stops at a total for the whole workbook; asked for alone, a sheet always gets room.
    public func table(_ index: Int, amongAll: Bool = false) -> (table: DataTable, notes: [String]) {
        lock.lock(); defer { lock.unlock() }
        if let done = read[index] { return done }
        guard sheets.indices.contains(index) else { return (DataTable(name: "", grid: []), []) }
        prepare()
        // Decided by the sheets before this one, not by what happens to be in memory, so a full read is the same every time.
        if amongAll, (0..<index).reduce(0, { $0 + (sizes[$1] ?? 0) }) >= Self.totalLimit {
            return (DataTable(name: sheets[index].name, grid: []), ["Not read, because the whole workbook is too large at once. Ask for this sheet by name"])
        }
        if held >= Self.totalLimit { (read, held) = ([:], 0) }
        var new = parse(sheets[index])
        new.1 = damage + new.1
        sizes[index] = new.0.rows.reduce(1000) { $0 + $1.cells.count }
        held += sizes[index]!
        read[index] = new
        return new
    }

    private func entry(_ name: String) -> Data? { zip.entries.first { $0.name.lowercased() == name }.flatMap { zip.contents(of: $0, limit: Self.partLimit) } }

    /// The words and number formats that all sheets share.
    private func prepare() {
        guard shared == nil else { return }
        func isThere(_ name: String) -> Bool { zip.entries.contains { $0.name.lowercased() == name } }
        var items: [String] = []
        if let data = entry("xl/sharedstrings.xml") {
            _ = XMLTokens.read(data) { x in
                var item = "", isText = false
                while let kind = x.next() {
                    switch kind {
                    case .start:
                        if x.isNamed("si") { item = "" } else if x.isNamed("t") { isText = true } else if x.isNamed("rPh") { x.skipElement() } // pronunciation, not content
                    case .text: if isText { item += x.text() }
                    case .end: if x.isNamed("t") { isText = false } else if x.isNamed("si") { items.append(Self.unescape(item)); if items.count > 4_000_000 { return } }
                    }
                }
            }
        }
        shared = items
        guard let data = entry("xl/styles.xml") else {
            if isThere("xl/styles.xml") { damage.append("The number formats are damaged, so dates and percentages show as plain numbers") }
            return
        }
        _ = XMLTokens.read(data) { x in
            var custom: [Int: NumberFormat?] = [:], known: [Int: NumberFormat?] = [:], isCells = false
            while let kind = x.next() {
                if x.isNamed("cellXfs") { isCells = kind == .start }
                guard kind == .start else { continue }
                if x.isNamed("numFmt"), let id = x.attribute("numFmtId").flatMap({ Int($0) }), let code = x.attribute("formatCode") { custom[id] = NumberFormat.custom(code) }
                if isCells, x.isNamed("xf") {
                    let id = x.attribute("numFmtId").flatMap { Int($0) } ?? 0
                    if known[id] == nil { known[id] = custom[id] ?? NumberFormat.builtIn(id) }
                    formats.append(known[id] ?? nil)
                }
            }
        }
    }

    private enum Part { case none, value, text, formula }

    private func parse(_ sheet: Sheet) -> (DataTable, [String]) {
        guard let data = zip.contents(of: sheet.entry, limit: Self.partLimit) else {
            return (DataTable(name: sheet.name, grid: []), ["This sheet could not be read: it is damaged or over 256 MB"])
        }
        let shared = shared ?? [], formats = formats, from1904 = from1904
        var rows: [DataTable.Row] = [], uncalculated = 0, merged = 0, hiddenRows = 0, hiddenColumns = 0, isCut = false, missing = 0, hasStarted = false, hasEnded = false
        _ = XMLTokens.read(data) { x in
            var cells: [Cell] = [], number = 0, budget = Self.cellLimit
            var column = -1, type = "", style: NumberFormat?, content = "", formula: String?, hasValue = false, part = Part.none
            loop: while let kind = x.next() {
                switch kind {
                case .text:
                    switch part {
                    case .none: break
                    case .value, .text: content += x.text()
                    case .formula: formula = (formula ?? "") + x.text()
                    }
                case .start:
                    if x.isNamed("sheetData") { hasStarted = true } else if x.isNamed("c") {
                        column = min(16_383, x.cellReference()?.column ?? column + 1)
                        type = x.attribute("t") ?? ""
                        style = x.attribute("s").flatMap { Int($0) }.flatMap { formats.indices.contains($0) ? formats[$0] : nil }
                        (content, formula, hasValue) = ("", nil, false)
                    } else if x.isNamed("v") { part = .value; hasValue = true
                    } else if x.isNamed("t") { part = .text; hasValue = true
                    } else if x.isNamed("f") { part = .formula; formula = formula ?? ""
                    } else if x.isNamed("row") {
                        number = x.attribute("r").flatMap { Int($0) } ?? number + 1
                        (cells, column) = ([], -1)
                        if ["1", "true"].contains(x.attribute("hidden") ?? "") { hiddenRows += 1 }
                    } else if x.isNamed("rPh") { x.skipElement()
                    } else if x.isNamed("mergeCell") { merged += 1
                    } else if x.isNamed("col"), ["1", "true"].contains(x.attribute("hidden") ?? "") { hiddenColumns += 1 }
                case .end:
                    if x.isNamed("sheetData") { hasEnded = true } else if x.isNamed("c") {
                        part = .none
                        var cell: Cell?
                        if hasValue, !content.isEmpty {
                            cell = Self.cell(type, content, style, shared, from1904)
                            if cell == nil, type == "s", !(Int(content).map(shared.indices.contains) ?? false) { missing += 1 }
                        }
                        else if let formula, !hasValue { // saved by a program that does not calculate
                            uncalculated += 1
                            cell = Cell(.text(formula.isEmpty ? "=…" : "=" + formula))
                        }
                        if let cell {
                            while cells.count < column { cells.append(Cell(.null)) }
                            if cells.count == column { cells.append(cell) } else if cells[column].value == .null { cells[column] = cell } // cells out of order
                        }
                    } else if x.isNamed("v") || x.isNamed("t") || x.isNamed("f") { part = .none
                    } else if x.isNamed("row"), !cells.isEmpty {
                        budget -= cells.count
                        if budget < 0 { isCut = true; break loop }
                        rows.append(.init(number: number, cells: cells))
                    }
                }
            }
        }
        var notes: [String] = []
        if hasStarted, !hasEnded, !isCut { notes.append("This sheet is damaged: only the rows before the damage are here") }
        if missing > 0 { notes.append("\(missing) cell\(missing == 1 ? " points" : "s point") to text that is missing or damaged") }
        if let last = rows.last, last.number > rows.count { notes.append("Blank rows are left out") }
        if uncalculated > 0 { notes.append("\(uncalculated) formula\(uncalculated == 1 ? " has" : "s have") no saved result, so the formula is shown") }
        if merged > 0 { notes.append("\(merged) merged area\(merged == 1 ? "" : "s"): the value is in the first cell") }
        if hiddenRows + hiddenColumns > 0 { notes.append("Includes rows or columns hidden in Excel") }
        if isCut { notes.append("Only the first \(rows.count.formatted(.number.locale(Locale(identifier: "en_US")))) rows were read") }
        return (DataTable(name: sheet.name, grid: rows, isTruncated: isCut), notes)
    }

    private static func cell(_ type: String, _ content: String, _ style: NumberFormat?, _ shared: [String], _ from1904: Bool) -> Cell? {
        switch type {
        case "s": return Int(content).flatMap { shared.indices.contains($0) ? shared[$0] : nil }.flatMap { $0.isEmpty ? nil : Cell(.text($0)) }
        case "b": return Cell(.bool(content == "1" || content == "true"))
        case "str", "inlineStr", "e", "d": return Cell(.text(unescape(content)))
        default:
            guard let number = Double(content), number.isFinite else { return Cell(.text(content)) }
            if let date = style?.date(number, from1904: from1904) { return Cell(.text(date), format: style) }
            // Programs store 0.1 as 0.10000000000000001. The shortest number that means exactly the same is easier to read.
            let digits = content.utf8.drop { $0 == 45 || $0 == 46 || $0 == 48 }.count { (48...57).contains($0) } // significant ones
            let tidy = content.utf8.count > 15 && digits <= 17 && content.utf8.contains(46) ? "\(number)" : content
            return Cell(JSONText.isNumber(tidy) ? .number(tidy) : .number("\(number)"), format: style)
        }
    }

    /// Excel writes characters that XML can't hold as _x000D_.
    private static func unescape(_ s: String) -> String {
        guard s.contains("_x") else { return s }
        return s.replacing(/_x([0-9A-Fa-f]{4})_/) { m in UInt32(m.1, radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(m.0) }
    }
}
