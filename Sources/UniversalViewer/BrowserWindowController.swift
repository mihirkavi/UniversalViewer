import AppKit
import ViewerCore

enum ViewMode: Int, CaseIterable {
    case automatic, text, hex, quickLook
    var title: String { ["Best View", "as Text", "as Hex", "with Quick Look"][rawValue] }
    var shortTitle: String { ["Auto", "Text", "Hex", "Quick Look"][rawValue] }
}

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private(set) var root: URL?
    var onClose: ((BrowserWindowController) -> Void)?

    private let sidebar = SidebarController()
    private let detail = DetailController()
    private let split = NSSplitViewController()
    private let modes = NSSegmentedControl()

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

        modes.segmentCount = ViewMode.allCases.count
        for mode in ViewMode.allCases { modes.setLabel(mode.shortTitle, forSegment: mode.rawValue) }
        modes.selectedSegment = 0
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
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func open(_ url: URL) {
        root = url
        let isFolder = (try? FileIdentifier.identify(url))?.kind == .folder
        split.splitViewItems[0].isCollapsed = !isFolder
        if isFolder { sidebar.load(url) }
        show(url)
    }

    private func show(_ url: URL) {
        window?.title = url.lastPathComponent
        window?.representedURL = url
        modes.selectedSegment = 0
        detail.show(url, mode: .automatic)
    }

    @objc private func segmentChanged(_ sender: NSSegmentedControl) { setMode(sender.selectedSegment) }
    @objc func chooseMode(_ sender: NSMenuItem) { setMode(sender.tag) }
    private func setMode(_ index: Int) {
        guard let mode = ViewMode(rawValue: index), let url = detail.url else { return }
        modes.selectedSegment = index
        detail.show(url, mode: mode)
    }

    func windowWillClose(_ notification: Notification) { detail.clear(); onClose?(self) }

    // MARK: Toolbar
    private static let modeItem = NSToolbarItem.Identifier("mode")
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.modeItem]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard id == Self.modeItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "View As"
        item.view = modes
        return item
    }
}
