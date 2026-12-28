import Foundation
import ViewerCore

/// One view of a file as JSON, for a program that draws it, such as the VS Code extension.
public enum ViewData {
    static let rowLimit = 50_000, columnLimit = 500, treeLimit = 20_000, textLimit = 2 << 20, byteLimit = 16 << 20

    public static func make(_ url: URL, view: FileView?, sheet: Int?) -> Data? {
        guard let id = try? FileIdentifier.identify(url), let file = StructuredFile(url: url, identity: id) else { return nil }
        let names = file.tableNames
        let view = view.flatMap { file.views.contains($0) ? $0 : nil } ?? (id.mediaType == "text/markdown" ? .document : file.views.contains(.table) && id.mediaType != "application/json" ? .table : .tree)
        let sheet = min(max(0, sheet ?? 0), max(0, names.count - 1))
        var out: [String: Any] = ["type": id.typeName, "size": id.size, "view": view.rawValue, "views": file.views.map(\.rawValue), "sheets": names, "sheet": sheet]
        var notes = file.notes(view, sheet: view == .table ? sheet : nil)
        switch view {
        case .table:
            guard let table = file.table(sheet) else { return nil }
            let width = min(columnLimit, table.columns.count)
            out["columns"] = Array(table.columns.prefix(width))
            out["numeric"] = (0..<width).map(table.isNumeric)
            out["total"] = table.rows.count
            var rows: [[String]] = [], left = byteLimit
            fill: for row in table.rows.prefix(rowLimit) {
                var cells = [String(row.number)]
                for cell in row.cells.prefix(width) {
                    let text = DataTable.oneLine(cell.shown)
                    left -= text.utf8.count + 4
                    if left < 0 { break fill }
                    cells.append(text)
                }
                rows.append(cells)
            }
            out["rows"] = rows
            if table.rows.count > rows.count { notes.append("Showing the first \(rows.count) rows") }
            if table.columns.count > width { notes.append("Showing the first \(width) of \(table.columns.count) columns") }
        case .tree:
            var left = treeLimit, bytes = byteLimit
            out["tree"] = nodes(file.value(), &left, &bytes)
            if left <= 0 || bytes <= 0 { notes.append("Showing the first part of the tree") }
        case .document, .json:
            let (text, isCut) = file.text(view, rows: 200, limit: textLimit)
            out["text"] = text
            if isCut { notes.append("Showing the first 2 MB") }
        }
        out["notes"] = notes
        return try? JSONSerialization.data(withJSONObject: out, options: [.withoutEscapingSlashes])
    }

    /// `[key, value]` for a single value, `[key, summary, [children]]` for one that holds others.
    private static func nodes(_ value: Value, _ left: inout Int, _ bytes: inout Int) -> [[Any]] {
        var out: [[Any]] = []
        for item in TreeItem.children(of: value) {
            guard left > 0, bytes > 0 else { break }
            left -= 1
            let value = item.value
            bytes -= item.key.utf8.count + (value.plain?.utf8.count ?? 0)
            if let plain = value.plain { out.append([item.key, plain]) } else { out.append([item.key, item.summary, nodes(value, &left, &bytes)]) }
        }
        return out
    }
}
