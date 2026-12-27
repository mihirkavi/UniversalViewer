import AppKit
import ViewerCore

/// One table at a time, with tabs for the sheets of a workbook or the tables of a file.
@MainActor
final class SheetView: NSView {
    private(set) var note: String?
    private let file: StructuredFile, onNote: (String?) -> Void
    private let picker = NSPopUpButton(), tabs = NSSegmentedControl()
    private var grid: NSView?, loading: Task<Void, Never>?
    private static let columnLimit = 500, barHeight: CGFloat = 46

    init(file: StructuredFile, onNote: @escaping (String?) -> Void) {
        self.file = file
        self.onNote = onNote
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let names = file.tableNames
        if names.count > 1 {
            // A few short names fit as tabs; more go in a menu.
            let fits = names.count <= 6 && names.reduce(0, { $0 + $1.count }) <= 60
            let control: NSControl = fits ? tabs : picker
            if fits {
                tabs.segmentCount = names.count
                for (i, name) in names.enumerated() { tabs.setLabel(name, forSegment: i) }
                tabs.selectedSegment = 0
            } else {
                for name in names { picker.menu?.addItem(NSMenuItem(title: name, action: nil, keyEquivalent: "")) } // keeps equal names
            }
            control.target = self
            control.action = #selector(pick(_:))
            control.setAccessibilityLabel("Sheet")
            control.sizeToFit()
            control.frame.origin = NSPoint(x: 14, y: bounds.height - (Self.barHeight + control.frame.height) / 2)
            control.autoresizingMask = [.minYMargin, .maxXMargin]
            addSubview(control)
        }
        place(0)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirty: NSRect) { Look.page.setFill(); dirty.fill() }

    @objc private func pick(_ sender: NSControl) {
        let index = sender === tabs ? tabs.selectedSegment : picker.indexOfSelectedItem, file = file
        loading?.cancel()
        loading = Task { [weak self] in
            await Task.detached(priority: .userInitiated) { _ = file.table(index) }.value
            guard !Task.isCancelled, let self else { return }
            place(index)
            onNote(note)
        }
    }

    private func place(_ index: Int) {
        grid?.removeFromSuperview()
        guard let table = file.table(index) else { return }
        let width = min(Self.columnLimit, table.columns.count)
        let new: NSView = table.rows.isEmpty && !table.hasHeader ? messageView("This sheet is empty", detail: table.name)
            : GridView(columns: ["#"] + table.columns.prefix(width), kind: .sheet(numeric: [true] + (0..<width).map(table.isNumeric)), rowCount: table.rows.count) { r, c in
                c == 0 ? String(table.rows[r].number) : DataTable.oneLine(table.rows[r].cell(c - 1).shown)
            }
        new.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - (file.tableNames.count > 1 ? Self.barHeight : 0))
        new.autoresizingMask = [.width, .height]
        addSubview(new)
        grid = new
        var notes = ["\(table.rows.count.formatted()) row\(table.rows.count == 1 ? "" : "s")"] + file.notes(.table, sheet: index)
        if table.columns.count > width { notes.append("Showing the first \(width) of \(table.columns.count) columns") }
        note = join(notes)
    }
}
