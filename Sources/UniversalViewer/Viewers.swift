import AppKit
import AVKit
import ImageIO
import PDFKit
import Quartz
import ViewerCore

/// What was read from disk, ready to be drawn.
enum Content: @unchecked Sendable {
    case folder([FolderItem]), text(DecodedText, [SyntaxToken]), table(DelimitedTable), image(CGImage, width: Int, height: Int)
    case archive(ZipArchive), hex(HexDump), pdf, media, font, vector, quickLook

    static func load(_ url: URL, mode: ViewMode) async throws -> (FileIdentity, Content) {
        try await Task.detached(priority: .userInitiated) {
            let id = try FileIdentifier.identify(url)
            if id.kind == .folder { return (id, .folder(try FolderListing.items(in: url))) }
            switch mode {
            case .text: return (id, styled(try TextDecoder.read(url), url))
            case .hex: return (id, .hex(try HexDump(url: url)))
            case .quickLook: return (id, .quickLook)
            case .automatic: break
            }
            switch id.kind {
            case .folder, .document: return (id, .quickLook)
            case .text: return (id, styled(try TextDecoder.read(url), url))
            case .table:
                let text = try TextDecoder.read(url)
                let tab: Character? = id.mediaType == "text/tab-separated-values" ? "\t" : nil
                let table = DelimitedTable(text: text.string, delimiter: tab, isCut: text.isTruncated)
                // A file with thousands of columns is not a usable grid.
                return (id, table.columnCount <= 500 ? .table(table) : .text(text, []))
            case .image: return (id, id.mediaType == "image/svg+xml" ? .vector : try image(url))
            case .archive:
                if let zip = try? ZipArchive(url: url) { return (id, .archive(zip)) }
                return (id, .hex(try HexDump(url: url)))
            case .pdf: return (id, .pdf)
            case .media: return (id, .media)
            case .font: return (id, .font)
            case .hex: return (id, .hex(try HexDump(url: url)))
            }
        }.value
    }

    private static func styled(_ text: DecodedText, _ url: URL) -> Content {
        .text(text, SyntaxScanner(fileName: url.lastPathComponent)?.scan(text.string) ?? [])
    }

    /// Decodes at no more than 4,096 pixels a side, so a huge photo cannot exhaust memory.
    private static func image(_ url: URL) throws -> Content {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary)
        else { return .hex(try HexDump(url: url)) }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return .image(picture, width: info?[kCGImagePropertyPixelWidth] as? Int ?? picture.width,
                      height: info?[kCGImagePropertyPixelHeight] as? Int ?? picture.height)
    }
}

@MainActor
func makeView(for content: Content, url: URL, onOpen: @escaping (URL) -> Void) -> (view: NSView, note: String?) {
    switch content {
    case .folder(let items):
        let note = items.count == 1 ? "1 item" : "\(items.count.formatted()) items"
        return (items.isEmpty ? messageView("This folder is empty", detail: url.lastPathComponent) : GalleryView(items: items, onOpen: onOpen), note)
    case .text(let text, let tokens):
        return (textView(text.string, tokens: tokens), text.encodingName + (text.isTruncated ? "  ·  Showing the first 4 MB" : ""))
    case .table(let table):
        let header = table.rows.first ?? []
        let columns = (0..<table.columnCount).map { $0 < header.count ? header[$0] : "" }
        let body = Array(table.rows.dropFirst())
        let view = GridView(columns: columns, widths: nil, rowCount: body.count) { r, c in
            // Cells are one line high, so show line breaks instead of hiding what follows them.
            c < body[r].count ? body[r][c].split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ↵ ") : ""
        }
        return (view, "\(body.count.formatted()) rows" + (table.isTruncated ? " shown, more in the file" : ""))
    case .archive(let zip):
        let size = { (n: UInt64) in ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }
        let view = GridView(columns: ["Name", "Size", "Compressed"], widths: [480, 100, 100], rowCount: zip.entries.count) { r, c in
            let e = zip.entries[r]
            return c == 0 ? e.name + (e.isEncrypted ? "  (encrypted)" : "") : e.isFolder ? "" : size(c == 1 ? e.size : e.compressedSize)
        }
        return (view, "\(zip.entries.count.formatted()) items" + (zip.isTruncated ? " shown, more in the file" : ""))
    case .hex(let dump):
        let view = GridView(columns: ["Offset", "Hex", "Text"], widths: [130, 400, 150], rowCount: dump.rowCount, monospaced: true) { r, c in
            let row = dump.row(r)
            return c == 0 ? row.offset : c == 1 ? row.hex : row.ascii
        }
        return (view, nil)
    case .image(let picture, let width, let height):
        return (imageView(NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))), "\(width) × \(height)")
    case .vector:
        guard let image = NSImage(contentsOf: url), image.isValid else { return (quickLook(url), nil) }
        return (imageView(image), nil)
    case .pdf:
        guard let document = PDFDocument(url: url) else { return (messageView("This PDF is damaged", detail: "Try the Hex or Text view."), nil) }
        let view = PDFView()
        view.document = document
        view.autoScales = true
        return (view, document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
    case .media:
        let view = AVPlayerView()
        view.player = AVPlayer(url: url)
        view.controlsStyle = .inline
        return (view, nil)
    case .font: return (fontView(url), nil)
    case .quickLook: return (quickLook(url), nil)
    }
}

@MainActor func stopViewer(_ view: NSView) {
    (view as? AVPlayerView)?.player?.pause()
    (view as? QLPreviewView)?.close()
}

@MainActor private func quickLook(_ url: URL) -> NSView {
    guard let view = QLPreviewView(frame: .zero, style: .normal) else { return messageView("No preview", detail: "Try the Hex view.") }
    view.shouldCloseWithWindow = false
    view.autostarts = false
    view.previewItem = url as NSURL
    return view
}

@MainActor func messageView(_ title: String, detail: String) -> NSView {
    let heading = NSTextField(labelWithString: title), body = NSTextField(wrappingLabelWithString: detail)
    heading.font = .preferredFont(forTextStyle: .title2)
    heading.lineBreakMode = .byTruncatingMiddle
    body.textColor = .secondaryLabelColor
    body.alignment = .center
    let stack = NSStackView(views: [heading, body])
    stack.orientation = .vertical
    stack.translatesAutoresizingMaskIntoConstraints = false
    let view = NSView()
    view.addSubview(stack)
    NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                 stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                                 stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40)])
    return view
}

@MainActor private func textView(_ string: String, tokens: [SyntaxToken] = [], attributed: NSAttributedString? = nil) -> NSView {
    let scroll = NSTextView.scrollableTextView()
    guard let text = scroll.documentView as? NSTextView else { return scroll }
    text.isEditable = false
    text.isRichText = attributed != nil
    text.usesFindBar = true
    text.isIncrementalSearchingEnabled = true
    text.layoutManager?.allowsNonContiguousLayout = true // lay out only what is on screen
    text.textContainerInset = NSSize(width: 12, height: 12)
    text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    text.textColor = .textColor
    if let attributed { text.textStorage?.setAttributedString(attributed) } else { text.string = string }
    if let storage = text.textStorage, !tokens.isEmpty {
        storage.beginEditing()
        for token in tokens where token.range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: SyntaxColors.color(token.kind), range: NSRange(token.range))
        }
        storage.endEditing()
    }
    return scroll
}

/// Every colour has a contrast of at least 4.5:1 on the text background, in light and dark.
@MainActor private enum SyntaxColors {
    static func color(_ kind: SyntaxToken.Kind) -> NSColor {
        switch kind {
        case .comment: comment
        case .string: string
        case .number: number
        case .keyword: keyword
        case .name: name
        }
    }
    private static let comment = pair(0x5D6B79, 0x8E9BA8), string = pair(0xB4231A, 0xFF8A7A), number = pair(0x1C4FD6, 0x8FB4FF)
    private static let keyword = pair(0x9B2393, 0xFF7AB8), name = pair(0x7A4A00, 0xE5B567)

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        func rgb(_ v: Int) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        let day = rgb(light), night = rgb(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day }
    }
}

@MainActor private func imageView(_ image: NSImage) -> NSView {
    let view = NSImageView(image: image)
    view.imageScaling = .scaleProportionallyDown
    view.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    view.setContentCompressionResistancePriority(.init(1), for: .vertical)
    let scroll = NSScrollView()
    scroll.allowsMagnification = true
    scroll.maxMagnification = 20
    scroll.drawsBackground = false
    scroll.documentView = view
    view.frame = scroll.contentView.bounds
    view.autoresizingMask = [.width, .height]
    return scroll
}

@MainActor private func fontView(_ url: URL) -> NSView {
    let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
    guard !descriptors.isEmpty else { return quickLook(url) }
    let out = NSMutableAttributedString()
    for descriptor in descriptors.prefix(20) {
        let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String ?? "Font"
        out.append(NSAttributedString(string: name + "\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        for (size, sample) in [(48.0, "Aa Bb Cc 123"), (24, "The quick brown fox jumps over the lazy dog"),
                               (16, "ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz 0123456789 &@?!%")] {
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
            out.append(NSAttributedString(string: sample + "\n\n", attributes: [.font: font, .foregroundColor: NSColor.textColor]))
        }
    }
    return textView("", attributed: out)
}

/// A table that asks for only the cells on screen, used for CSV, archives and hex.
@MainActor
final class GridView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = CopyTable()
    private let rows: Int
    private let value: (Int, Int) -> String
    private let cellFont: NSFont

    init(columns: [String], widths: [CGFloat]?, rowCount: Int, monospaced: Bool = false, value: @escaping (Int, Int) -> String) {
        rows = rowCount
        self.value = value
        cellFont = monospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        super.init(frame: .zero)
        for (i, title) in columns.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = title.isEmpty ? "Column \(i + 1)" : title
            column.width = widths?[i] ?? 140
            column.minWidth = 40
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAlternatingRowBackgroundColors = !monospaced
        table.allowsMultipleSelection = true
        table.rowHeight = 20
        table.usesAutomaticRowHeights = false
        table.rowText = { r in (0..<columns.count).map { value(r, $0) }.joined(separator: "\t") }
        table.dataSource = self
        table.delegate = self
        documentView = table
        hasVerticalScroller = true
        hasHorizontalScroller = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func numberOfRows(in tableView: NSTableView) -> Int { rows }
    func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let index = Int(column.identifier.rawValue) else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let field = t.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = cellFont
            f.lineBreakMode = .byTruncatingTail
            f.maximumNumberOfLines = 1
            return f
        }()
        field.stringValue = value(row, index)
        return field
    }
}

private final class CopyTable: NSTableView {
    var rowText: ((Int) -> String)?
    @objc func copy(_ sender: Any?) {
        guard let rowText, !selectedRowIndexes.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedRowIndexes.prefix(100_000).map(rowText).joined(separator: "\n"), forType: .string)
    }
}

@MainActor
func renderToPNG(_ url: URL, output: URL) async {
    let controller = DetailController()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 900, height: 600))
    controller.show(url, mode: .automatic)
    await controller.finishLoading()
    try? await Task.sleep(for: .milliseconds(Int(ProcessInfo.processInfo.environment["RENDER_WAIT_MS"] ?? "") ?? 700))
    let view = controller.view
    view.layoutSubtreeIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
