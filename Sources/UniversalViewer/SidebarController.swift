import AppKit
import ViewerCore

/// A lazy folder tree: each folder is read only when it is opened.
@MainActor
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Node {
        let item: FolderItem
        var children: [Node]?
        init(_ item: FolderItem) { self.item = item }
    }
    var onSelect: ((URL) -> Void)?
    private let outline = NSOutlineView()
    private var top: [Node] = []
    private var loading: Task<Void, Never>?

    override func loadView() {
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel("Files")
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
    }

    func load(_ folder: URL) {
        loading?.cancel()
        top = []
        outline.reloadData()
        loading = Task {
            let items = await Self.read(folder)
            guard !Task.isCancelled else { return }
            top = items.map(Node.init)
            outline.reloadData()
        }
    }

    private nonisolated static func read(_ folder: URL) async -> [FolderItem] {
        await Task.detached(priority: .userInitiated) { (try? FolderListing.items(in: folder)) ?? [] }.value
    }

    private func nodes(_ item: Any?) -> [Node] { item == nil ? top : (item as? Node)?.children ?? [] }
    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { nodes(item).count }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { nodes(item)[index] }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.item.isFolder == true }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.children == nil else { return }
        node.children = []
        Task {
            node.children = await Self.read(node.item.url).map(Node.init)
            outline.reloadItem(node, reloadChildren: true)
        }
    }

    func outlineView(_ o: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = o.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let image = NSImageView(), text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(image); cell.addSubview(text)
            cell.imageView = image; cell.textField = text
            image.translatesAutoresizingMaskIntoConstraints = false
            text.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }()
        cell.textField?.stringValue = node.item.name
        cell.imageView?.image = NSWorkspace.shared.icon(forFile: node.item.url.path)
        cell.toolTip = node.item.name
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if let node = outline.item(atRow: outline.selectedRow) as? Node { onSelect?(node.item.url) }
    }
}
