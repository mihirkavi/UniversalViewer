import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [BrowserWindowController] = []

    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.mainMenu = makeMenu() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { show(nil) }
        NSApp.activate()
        // Developer checks: --dark forces dark mode; --find WORDS opens search in the first window.
        if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if let i = CommandLine.arguments.firstIndex(of: "--find"), i + 1 < CommandLine.arguments.count {
            windows.first?.openSearch(query: CommandLine.arguments[i + 1])
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) { 
        for url in urls {
            // Show it where its folder is already open, so agents and Finder don't pile up windows.
            if let open = windows.first(where: { $0.contains(url) }) {
                open.show(url)
                open.window?.makeKeyAndOrderFront(nil)
            } else { show(url) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { show(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func show(_ url: URL?) {
        // Reuse an empty window instead of leaving it behind.
        if let url, let empty = windows.first(where: { $0.root == nil }) { empty.open(url); return }
        let controller = BrowserWindowController()
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        windows.append(controller)
        controller.showWindow(nil)
        if let url { controller.open(url) }
    }

    @objc func newWindow(_ sender: Any?) { show(nil) }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose any file or folder"
        panel.begin { [weak self] response in
            if response == .OK { panel.urls.forEach { self?.show($0) } }
        }
    }

    private func makeMenu() -> NSMenu {
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            return holder
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.tag = tag
            return i
        }
        let main = NSMenu()
        main.addItem(menu("Universal Viewer", [
            item("About Universal Viewer", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Hide Universal Viewer", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit Universal Viewer", #selector(NSApplication.terminate(_:)), "q")]))
        main.addItem(menu("File", [
            item("New Window", #selector(newWindow(_:)), "n"), item("Open…", #selector(openDocument(_:)), "o"),
            item("Find File…", #selector(BrowserWindowController.findFile(_:)), "k"),
            .separator(), item("Close", #selector(NSWindow.performClose(_:)), "w")]))
        let find = item("Find…", #selector(NSTextView.performFindPanelAction(_:)), "f", Int(NSFindPanelAction.showFindPanel.rawValue))
        main.addItem(menu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "c"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(), find]))
        main.addItem(menu("View", ViewMode.allCases.enumerated().map { index, mode in
            item("Show \(mode.title)", #selector(BrowserWindowController.chooseMode(_:)), "\(index + 1)", index)
        } + [.separator(), item("Show or Hide Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s")]))
        main.addItem(menu("Go", [
            item("Back", #selector(BrowserWindowController.goBack(_:)), "["), item("Forward", #selector(BrowserWindowController.goForward(_:)), "]")]))
        main.addItem(menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")]))
        return main
    }
}
