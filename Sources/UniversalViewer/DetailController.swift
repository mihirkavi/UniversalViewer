import AppKit
import ViewerCore

/// Shows one file with a status line under it. Loading runs off the main thread and is dropped if the selection moves on.
@MainActor
final class DetailController: NSViewController {
    private(set) var url: URL?
    var onOpen: ((URL) -> Void)?
    private let container = NSView()
    private let status = NSTextField(labelWithString: "")
    private var loading: Task<Void, Never>?

    override func loadView() {
        let drop = DropView()
        drop.onDrop = { [weak self] in self?.onOpen?($0) }
        view = drop
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = NSBox()
        line.boxType = .separator
        for v in [container, line, status] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor), line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -5),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5)])
        place(messageView("Open any file or folder", detail: "Drop it here, or press ⌘O."))
    }

    func clear() { loading?.cancel(); place(NSView()) }

    func show(_ url: URL, mode: ViewMode) {
        self.url = url
        loading?.cancel()
        loading = Task {
            do {
                let (identity, content) = try await Content.load(url, mode: mode)
                guard !Task.isCancelled else { return }
                let built = makeView(for: content, url: url)
                place(built.view)
                status.stringValue = Self.describe(identity, note: built.note)
            } catch {
                guard !Task.isCancelled else { return }
                place(messageView("This file can't be opened", detail: error.localizedDescription))
                status.stringValue = ""
            }
        }
    }

    func finishLoading() async { await loading?.value }

    private func place(_ new: NSView) {
        container.subviews.forEach { stopViewer($0); $0.removeFromSuperview() }
        new.frame = container.bounds
        new.autoresizingMask = [.width, .height]
        container.addSubview(new)
    }

    private static func describe(_ id: FileIdentity, note: String?) -> String {
        var parts = [id.typeName]
        if id.kind != .folder {
            parts += [id.mediaType, ByteCountFormatter.string(fromByteCount: id.size, countStyle: .file)]
        }
        if let note { parts.append(note) }
        if id.nameMismatch { parts.append("⚠︎ The file name says a different type") }
        return parts.joined(separator: "  ·  ")
    }
}

private final class DropView: NSView {
    var onDrop: ((URL) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .generic }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = NSURL(from: sender.draggingPasteboard) as URL? else { return false }
        onDrop?(url)
        return true
    }
}
