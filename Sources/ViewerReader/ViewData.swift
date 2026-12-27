import Foundation
import ViewerCore

/// One view of a file as JSON, for a program that draws it, such as the VS Code extension.
public enum ViewData {
    static let rowLimit = 50_000, columnLimit = 500, treeLimit = 20_000, textLimit = 2 << 20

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
            out["rows"] = table.rows.prefix(rowLimit).map { row in [String(row.number)] + row.cells.prefix(width).map { DataTable.oneLine($0.shown) } }
            if table.rows.count > rowLimit { notes.append("Showing the first \(rowLimit) rows") }
            if table.columns.count > width { notes.append("Showing the first \(width) of \(table.columns.count) columns") }
        case .tree:
            var left = treeLimit
            out["tree"] = nodes(file.value(), &left)
            if left <= 0 { notes.append("Showing the first \(treeLimit) lines of the tree") }
        case .document, .json:
            let (text, isCut) = file.text(view, rows: 200, limit: textLimit)
            out["text"] = text
            if isCut { notes.append("Showing the first 2 MB") }
        }
        out["notes"] = notes
        return try? JSONSerialization.data(withJSONObject: out, options: [.withoutEscapingSlashes])
    }

    /// `[key, value]` for a single value, `[key, summary, [children]]` for one that holds others.
    private static func nodes(_ value: Value, _ left: inout Int) -> [[Any]] {
        var out: [[Any]] = []
        for item in TreeItem.children(of: value) {
            guard left > 0 else { break }
            left -= 1
            if let plain = item.value.plain { out.append([item.key, plain]) } else { out.append([item.key, item.summary, nodes(item.value, &left)]) }
        }
        return out
    }
}
