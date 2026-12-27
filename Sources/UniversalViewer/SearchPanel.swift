import AppKit
import ViewerCore

/// ⌘K: find a file in the open folder by typing. The same index agents use.
@MainActor
final class SearchPanel: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let field = NSSearchField(), table = NSTableView(), message = NSTextField(labelWithString: "")
    private let index: FileIndex
    private let onOpen: (URL) -> Void
    private var hits: [FileIndex.Hit] = []
    private var searching: Task<Void, Never>?

    init(index: FileIndex, onOpen: @escaping (URL) -> Void) {
        self.index = index
        self.onOpen = onOpen
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        field.placeholderString = "Find in \(URL(fileURLWithPath: index.root).lastPathComponent)"
        field.font = .systemFont(ofSize: 20)
        field.focusRingType = .none
        field.controlSize = .large
        field.delegate = self
        table.addTableColumn(NSTableColumn(identifier: .init("hit")))
        table.headerView = nil
        table.rowHeight = 44
        table.style = .inset
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openSelected)
        table.setAccessibilityLabel("Results")
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 11)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        for v in [field, scroll, message] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        contentView = back
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: back.topAnchor, constant: 16),
            field.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -16),
            field.heightAnchor.constraint(equalToConstant: 36),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: message.topAnchor, constant: -6),
            message.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 18),
            message.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -10)])
        message.stringValue = "↑ ↓ to choose, Return to open, Esc to close"
        initialFirstResponder = field
    }

    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); dismiss() }
    private func dismiss() { searching?.cancel(); parent?.removeChildWindow(self); orderOut(nil) }

    func search(_ query: String) {
        field.stringValue = query
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    func controlTextDidChange(_ notification: Notification) {
        searching?.cancel()
        let query = field.stringValue, index = index
        searching = Task {
            let (found, time) = await Task.detached(priority: .userInitiated) {
                index.refresh()
                let clock = ContinuousClock(), start = clock.now
                let found = index.search(query, limit: 60)
                return (found, clock.now - start)
            }.value
            guard !Task.isCancelled else { return }
            hits = found
            table.reloadData()
            if !hits.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
            let ms = Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1000
            message.stringValue = query.isEmpty ? "↑ ↓ to choose, Return to open, Esc to close"
                : hits.isEmpty ? "No matches" : (hits.count == 60 ? "Top 60" : "\(hits.count) found") + (ms < 1 ? " in under 1 ms" : " in \(Int(ms.rounded())) ms")
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(moveDown(_:)): move(1)
        case #selector(moveUp(_:)): move(-1)
        case #selector(insertNewline(_:)): openSelected()
        case #selector(cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        guard !hits.isEmpty else { return }
        let row = min(hits.count - 1, max(0, table.selectedRow + step))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func openSelected() {
        guard hits.indices.contains(table.selectedRow) else { return }
        let url = URL(fileURLWithPath: hits[table.selectedRow].path)
        dismiss()
        onOpen(url)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { hits.count }
    func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let hit = hits[row], url = URL(fileURLWithPath: hit.path)
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: hit.path))
        let name = NSTextField(labelWithString: url.lastPathComponent)
        name.font = .systemFont(ofSize: 14, weight: .medium)
        let folder = url.deletingLastPathComponent().path.dropFirst(index.root.count).drop { $0 == "/" }
        let place = NSTextField(labelWithString: folder.isEmpty ? "In this folder" : folder.replacingOccurrences(of: "/", with: " › "))
        place.font = .systemFont(ofSize: 11)
        place.textColor = .secondaryLabelColor
        for f in [name, place] {
            f.lineBreakMode = .byTruncatingMiddle
            f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let words = NSStackView(views: [name, place])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 1
        let line = NSStackView(views: [icon, words])
        line.spacing = 10
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return line
    }
}
