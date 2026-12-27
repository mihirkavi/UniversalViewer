import AppKit
import QuickLookThumbnailing
import ViewerCore

/// A folder as large thumbnails. Pictures of files are made only for tiles on screen.
@MainActor
final class GalleryView: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let items: [FolderItem]
    private let onOpen: (URL) -> Void
    private let grid = KeyCollectionView()

    init(items: [FolderItem], onOpen: @escaping (URL) -> Void) {
        self.items = items
        self.onOpen = onOpen
        super.init(frame: .zero)
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 148, height: 164)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 16
        layout.sectionInset = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.backgroundColors = [.clear]
        grid.register(Tile.self, forItemWithIdentifier: Tile.id)
        grid.setAccessibilityLabel("Files in this folder")
        grid.onOpen = { [weak self] in
            guard let self, let index = grid.selectionIndexPaths.first?.item else { return }
            self.onOpen(self.items[index].url)
        }
        documentView = grid
        hasVerticalScroller = true
        drawsBackground = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func collectionView(_ c: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ c: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let tile = c.makeItem(withIdentifier: Tile.id, for: path)
        (tile as? Tile)?.show(items[path.item])
        return tile
    }
}

private final class KeyCollectionView: NSCollectionView {
    var onOpen: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onOpen?() } else { super.keyDown(with: event) } // Return, Enter
    }
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { onOpen?() }
    }
}

private final class Tile: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    private var request: QLThumbnailGenerator.Request?
    private let picture = NSImageView(), name = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        name.alignment = .center
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.truncatesLastVisibleLine = true
        name.isSelectable = false
        name.font = .systemFont(ofSize: 12)
        picture.imageScaling = .scaleProportionallyDown
        picture.wantsLayer = true
        for v in [picture, name] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            picture.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            picture.widthAnchor.constraint(equalToConstant: 128), picture.heightAnchor.constraint(equalToConstant: 108),
            name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 8),
            name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6)])
    }

    func show(_ item: FolderItem) {
        name.stringValue = item.name
        view.toolTip = item.name
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(item.name + (item.isFolder ? ", folder" : ""))
        let icon = NSWorkspace.shared.icon(forFile: item.url.path)
        icon.size = NSSize(width: 72, height: 72)
        picture.image = icon
        guard !item.isFolder else { return }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 128, height: 108),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        self.request = request
        Task { [weak self] in
            guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage,
                  self?.request === request else { return } // the tile was reused for another file
            self?.picture.image = image
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = nil
        isSelected = false
    }

    override var isSelected: Bool {
        didSet {
            view.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
        }
    }
}
