import AppKit
import ViewerCore

enum ViewMode: Int, CaseIterable {
    case automatic, document, table, tree, json, text, hex, quickLook
    var title: String { ["Best View", "as Document", "as Table", "as Tree", "as JSON", "as Text", "as Hex", "with Quick Look"][rawValue] }
    var shortTitle: String { ["Auto", "Document", "Table", "Tree", "JSON", "Text", "Hex", "Quick Look"][rawValue] }
    /// The view of the content this stands for, if it is one.
    var view: FileView? { [.document: .document, .table: .table, .tree: .tree, .json: .json][self] }

    /// The buttons for a file, and the one that is on when it opens. Every other way stays in the View menu.
    static func choices(for id: FileIdentity, _ url: URL) -> (modes: [ViewMode], first: ViewMode) {
        guard StructuredFile.supports(id, url) else { return ([.automatic, .text, .hex, .quickLook], .automatic) }
        let isExcel = id.kind == .document
        return ([.document, .table, .tree, .json, isExcel ? .quickLook : .text],
                Content.opensAsTable(id) ? .table : id.mediaType == "text/markdown" ? .document : .text)
    }
}

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    private(set) var root: URL?
    var onClose: ((BrowserWindowController) -> Void)?

    private let sidebar = SidebarController()
    private let detail = DetailController()
    private let split = NSSplitViewController()
    private let modes = NSSegmentedControl()
    private let history = NSSegmentedControl(images: [NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                                                      NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")!],
                                             trackingMode: .momentary, target: nil, action: nil)
    private var visited: [URL] = [], position = -1, offered: [ViewMode] = []
    private var index: FileIndex?
    private var searchPanel: SearchPanel?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 180
        side.maximumThickness = 480
        split.addSplitViewItem(side)
        let main = NSSplitViewItem(viewController: detail)
        main.minimumThickness = 360
        split.addSplitViewItem(main)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1100, height: 720))
        window.title = "Universal Viewer"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingMode = .preferred

        offer([.automatic, .text, .hex, .quickLook], .automatic)
        modes.target = self
        modes.action = #selector(segmentChanged(_:))
        modes.setAccessibilityLabel("View file as")
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.center()

        side.isCollapsed = true
        sidebar.onSelect = { [weak self] in self?.show($0) }
        detail.onOpen = { [weak self] in self?.open($0) }
        detail.onNavigate = { [weak self] in self?.show($0) }
        history.target = self
        history.action = #selector(historyClicked(_:))
        updateHistory()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func open(_ url: URL) {
        root = url
        visited = []
        position = -1
        index = nil
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        let isFolder = (try? FileIdentifier.identify(url))?.kind == .folder
        split.splitViewItems[0].isCollapsed = !isFolder
        if isFolder {
            sidebar.load(url)
            let new = FileIndex(root: url)
            index = new
            Task.detached(priority: .utility) { new.refresh() } // ready before the first search
        }
        show(url)
    }

    /// Whether this window already covers the file, so that it can be shown here.
    func contains(_ url: URL) -> Bool {
        guard let index else { return root?.standardizedFileURL == url.standardizedFileURL }
        let path = url.standardizedFileURL.path
        return path == index.root || path.hasPrefix(index.root + "/")
    }

    func show(_ url: URL) {
        if visited.indices.contains(position), visited[position] == url { return }
        visited = Array(visited.prefix(position + 1)) + [url]
        position = visited.count - 1
        display(url)
    }

    @objc func goBack(_ sender: Any?) { move(-1) }
    @objc func goForward(_ sender: Any?) { move(1) }
    @objc private func historyClicked(_ sender: NSSegmentedControl) { move(sender.selectedSegment == 0 ? -1 : 1) }
    private func move(_ step: Int) {
        guard visited.indices.contains(position + step) else { return }
        position += step
        display(visited[position])
    }
    private func updateHistory() {
        history.setEnabled(position > 0, forSegment: 0)
        history.setEnabled(position + 1 < visited.count, forSegment: 1)
    }

    @objc func findFile(_ sender: Any?) { openSearch(query: nil) }
    func openSearch(query: String?) {
        guard let window else { return }
        guard let index else { NSApp.sendAction(#selector(AppDelegate.openDocument(_:)), to: nil, from: self); return }
        let panel = SearchPanel(index: index) { [weak self] in self?.show($0) }
        panel.setFrameOrigin(NSPoint(x: window.frame.midX - panel.frame.width / 2, y: window.frame.maxY - panel.frame.height - 90))
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        if let query { panel.search(query) }
        searchPanel = panel
    }

    private func display(_ url: URL) {
        updateHistory()
        window?.title = url.lastPathComponent
        window?.representedURL = url
        let choices = (try? FileIdentifier.identify(url)).map { ViewMode.choices(for: $0, url) }
        offer(choices?.modes ?? [.automatic, .text, .hex, .quickLook], choices?.first ?? .automatic)
        detail.show(url, mode: .automatic)
    }

    private func offer(_ modes: [ViewMode], _ chosen: ViewMode) {
        if offered != modes {
            offered = modes
            self.modes.segmentCount = modes.count
            for (i, mode) in modes.enumerated() { self.modes.setLabel(mode.shortTitle, forSegment: i); self.modes.setWidth(0, forSegment: i) }
            self.modes.sizeToFit()
        }
        self.modes.selectedSegment = modes.firstIndex(of: chosen) ?? -1
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(chooseMode(_:)), let mode = ViewMode(rawValue: item.tag) else { return true }
        return detail.url != nil && (mode.view == nil || offered.contains(mode))
    }

    @objc private func segmentChanged(_ sender: NSSegmentedControl) { setMode(offered[sender.selectedSegment]) }
    @objc func chooseMode(_ sender: NSMenuItem) { ViewMode(rawValue: sender.tag).map(setMode) }
    private func setMode(_ mode: ViewMode) {
        guard let url = detail.url else { return }
        modes.selectedSegment = offered.firstIndex(of: mode) ?? -1
        if mode == .automatic, !offered.contains(.automatic) { return display(url) }
        detail.show(url, mode: mode)
    }

    func windowWillClose(_ notification: Notification) { detail.clear(); onClose?(self) }

    // MARK: Toolbar
    private static let modeItem = NSToolbarItem.Identifier("mode")
    private static let historyItem = NSToolbarItem.Identifier("history")
    private static let findItem = NSToolbarItem.Identifier("find")
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.historyItem, .flexibleSpace, Self.modeItem, Self.findItem]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.modeItem: item.label = "View As"; item.view = modes
        case Self.historyItem: item.label = "Back and Forward"; item.view = history; item.isNavigational = true
        case Self.findItem:
            item.label = "Find File"
            item.toolTip = "Find a file (⌘K)"
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Find a file")
            item.isBordered = true
            item.target = self
            item.action = #selector(findFile(_:))
        default: return nil
        }
        return item
    }
}
