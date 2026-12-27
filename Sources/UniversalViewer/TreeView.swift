import AppKit
import ViewerCore

/// Content as an outline. Lines are made only when their parent is opened, so a large file costs no more than a small one.
@MainActor
final class TreeView: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Line {
        let item: TreeItem
        lazy var children: [Line] = TreeItem.children(of: item.value).map(Line.init)
        init(_ item: TreeItem) { self.item = item }
    }
    private let outline = CopyOutline(), top: [Line]

    init(_ value: Value) {
        top = TreeItem.children(of: value).map(Line.init)
        super.init(frame: .zero)
        for (id, title, width) in [("key", "Name", 340.0), ("value", "Value", 460)] {
            let column = NSTableColumn(identifier: .init(id))
            column.headerCell = HeaderCell(textCell: title)
            column.width = width
            column.minWidth = 80
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: 38))
        outline.backgroundColor = Look.page
        outline.gridColor = Look.rule
        outline.gridStyleMask = .solidHorizontalGridLineMask
        outline.rowHeight = 32
        outline.indentationPerLevel = 20
        outline.intercellSpacing = NSSize(width: 18, height: 1)
        outline.allowsMultipleSelection = true
        outline.lineText = { [weak outline] row in
            guard let line = outline?.item(atRow: row) as? Line else { return "" }
            return line.item.key + "\t" + (line.item.value.plain ?? line.item.summary)
        }
        outline.dataSource = self
        outline.delegate = self
        documentView = outline
        backgroundColor = Look.page
        hasVerticalScroller = true
        outline.reloadData()
        // Open what is on the first screen.
        var room = 24 - top.count
        for line in top where room > 0 && line.item.value.plain == nil {
            room -= line.children.count
            if room >= 0 || top.count == 1 { outline.expandItem(line) }
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func outlineView(_ v: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Line)?.children.count ?? top.count }
    func outlineView(_ v: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Line)?.children[index] ?? top[index] }
    func outlineView(_ v: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Line)?.item.value.plain == nil }
    func outlineView(_ v: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let line = item as? Line, let column else { return nil }
        let isKey = column.identifier.rawValue == "key", id = NSUserInterfaceItemIdentifier(isKey ? "keyCell" : "valueCell")
        let cell = v.makeView(withIdentifier: id, owner: nil) as? CenteredCell ?? {
            let c = CenteredCell(font: isKey ? Look.sans(14, .medium) : Look.digits(14))
            c.identifier = id
            return c
        }()
        let plain = line.item.value.plain
        cell.textField?.stringValue = DataTable.oneLine(isKey ? line.item.key : plain ?? line.item.summary)
        cell.textField?.textColor = isKey || plain != nil ? Look.ink : Look.quiet
        cell.toolTip = !isKey && (plain?.count ?? 0) > 60 ? String(plain!.prefix(2000)) : nil
        return cell
    }
}

private final class CopyOutline: NSOutlineView {
    var lineText: ((Int) -> String)?
    @objc func copy(_ sender: Any?) {
        guard let lineText, !selectedRowIndexes.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedRowIndexes.prefix(100_000).map(lineText).joined(separator: "\n"), forType: .string)
    }
}
