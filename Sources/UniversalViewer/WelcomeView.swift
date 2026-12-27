import AppKit

/// The empty window: what the app does, a way in, and recent files.
@MainActor
final class WelcomeView: NSView {
    private let recents: [URL]
    private let onOpen: (URL) -> Void

    init(onOpen: @escaping (URL) -> Void) {
        self.onOpen = onOpen
        recents = Array(NSDocumentController.shared.recentDocumentURLs.prefix(5))
        super.init(frame: .zero)
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "Open anything")
        title.font = .systemFont(ofSize: 28, weight: .semibold)
        let hint = NSTextField(labelWithString: "Drop any file or folder here.")
        hint.font = .systemFont(ofSize: 14)
        hint.textColor = .secondaryLabelColor
        let button = NSButton(title: "Choose File or Folder…", target: nil, action: #selector(AppDelegate.openDocument(_:)))
        button.controlSize = .large
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        let stack = NSStackView(views: [icon, title, hint, button])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(20, after: hint)
        if !recents.isEmpty {
            stack.setCustomSpacing(28, after: button)
            let label = NSTextField(labelWithString: "Recent")
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            stack.addArrangedSubview(label)
            for (i, url) in recents.enumerated() {
                let link = NSButton(title: url.lastPathComponent, target: self, action: #selector(openRecent(_:)))
                link.tag = i
                link.isBordered = false
                link.contentTintColor = .controlAccentColor
                link.toolTip = url.path
                link.lineBreakMode = .byTruncatingMiddle
                stack.addArrangedSubview(link)
            }
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 112), icon.heightAnchor.constraint(equalToConstant: 112),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func openRecent(_ sender: NSButton) { onOpen(recents[sender.tag]) }
}
