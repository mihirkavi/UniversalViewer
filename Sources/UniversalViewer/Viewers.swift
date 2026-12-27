import AppKit
import AVKit
import ImageIO
import PDFKit
import Quartz
import ViewerCore

/// What was read from disk, ready to be drawn.
enum Content: @unchecked Sendable {
    case folder([FolderItem]), text(DecodedText, [SyntaxToken]), document(NSAttributedString, note: String, whole: String?), image(CGImage, width: Int, height: Int)
    case sheet(StructuredFile), tree(StructuredFile), written(StructuredFile, FileView, NSAttributedString?, String, isCut: Bool)
    case archive(ZipArchive), hex(HexDump), pdf, media, font, vector, quickLook

    static func load(_ url: URL, mode: ViewMode) async throws -> (FileIdentity, Content) {
        try await Task.detached(priority: .userInitiated) {
            let id = try FileIdentifier.identify(url)
            if id.kind == .folder { return (id, .folder(try FolderListing.items(in: url))) }
            if let view = mode.view ?? (mode == .automatic && opensAsTable(id) ? .table : nil) {
                // A table opens as fast as before by reading the first 4 MB of a huge CSV; Excel sheets are read one at a time.
                let limit = id.kind == .table ? TextDecoder.displayLimit : StructuredFile.textLimit
                if let file = shapes.value(for: url, make: { StructuredFile(url: url, identity: id, limit: limit) }), file.views.contains(view) {
                    switch view {
                    case .table:
                        _ = file.table(0) // read here, not on the main thread
                        return (id, .sheet(file))
                    case .tree:
                        _ = file.value()
                        return (id, .tree(file))
                    case .document where id.mediaType == "text/markdown": break // drawn from the source below
                    case .document, .json:
                        let (text, isCut) = file.text(view, rows: 200, limit: view == .json ? TextDecoder.displayLimit : MarkdownText.limit - 4096)
                        return (id, .written(file, view, view == .document ? MarkdownText.build(text)?.text : nil, text, isCut: isCut))
                    }
                } else if mode != .automatic { throw ViewProblem(errorDescription: "The content is damaged or too large for this view. Try Text or Hex.") }
            }
            switch mode {
            case .text: return (id, styled(try TextDecoder.read(url), url))
            case .hex: return (id, .hex(try HexDump(url: url)))
            case .quickLook: return (id, .quickLook)
            case .automatic, .document, .table, .tree, .json: break
            }
            switch id.kind {
            case .folder, .document: return (id, .quickLook)
            case .text:
                let text = try TextDecoder.read(url)
                if id.mediaType == "text/markdown", !text.isTruncated {
                    let opening = MarkdownText.opening(text.string)
                    guard let drawn = MarkdownText.build(opening ?? text.string) else { return (id, styled(text, url)) }
                    return (id, .document(drawn.text, note: [text.encodingName, drawn.note].compactMap { $0 }.joined(separator: "  ·  "), whole: opening == nil ? nil : text.string))
                }
                return (id, styled(text, url))
            case .table: return (id, .text(try TextDecoder.read(url), []))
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

    static let shapes = ReadCache<StructuredFile>(capacity: 1)
    struct ViewProblem: LocalizedError { let errorDescription: String? }

    static func opensAsTable(_ id: FileIdentity) -> Bool { id.kind == .table || id.mediaType.hasSuffix("spreadsheetml.sheet") }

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
func makeView(for content: Content, url: URL, onOpen: @escaping (URL) -> Void, onNote: @escaping (String?) -> Void) -> (view: NSView, note: String?) {
    switch content {
    case .folder(let items):
        let note = items.count == 1 ? "1 item" : "\(items.count.formatted()) items"
        return (items.isEmpty ? messageView("This folder is empty", detail: url.lastPathComponent) : GalleryView(items: items, onOpen: onOpen), note)
    case .text(let text, let tokens):
        return (textView(text.string, tokens: tokens), text.encodingName + (text.isTruncated ? "  ·  Showing the first 4 MB" : ""))
    case .document(let text, let note, let whole):
        let view = textView("", attributed: text, isReading: true)
        if let whole { addRest(of: whole, to: view) }
        return (view, note)
    case .sheet(let file):
        let view = SheetView(file: file, onNote: onNote)
        return (view, view.note)
    case .tree(let file): return (TreeView(file.value()), join(file.notes(.tree)))
    case .written(let file, let view, let drawn, let text, let isCut):
        let notes = file.notes(view) + (isCut ? ["Showing the first part"] : [])
        guard let drawn else { return (textView(text, tokens: SyntaxScanner(fileName: view == .json ? "x.json" : "x.md")?.scan(text) ?? []), join(notes)) }
        let widest = file.tableNames.indices.prefix(20).map { file.table($0)?.columns.count ?? 0 }.max() ?? 0
        return (textView("", attributed: drawn, isReading: true, columnWidth: min(1400, max(Look.columnWidth, CGFloat(widest) * 120))), join(notes))
    case .archive(let zip):
        let size = { (n: UInt64) in ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }
        let view = GridView(columns: ["Name", "Size", "Compressed"], kind: .list(widths: [480, 110, 110]), rowCount: zip.entries.count) { r, c in
            let e = zip.entries[r]
            return c == 0 ? e.name + (e.isEncrypted ? "  (encrypted)" : "") : e.isFolder ? "" : size(c == 1 ? e.size : e.compressedSize)
        }
        return (view, "\(zip.entries.count.formatted()) items" + (zip.isTruncated ? " shown, more in the file" : ""))
    case .hex(let dump):
        let view = GridView(columns: ["Offset", "Hex", "Text"], kind: .bytes(widths: [110, 440, 170]), rowCount: dump.rowCount) { r, c in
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

func join(_ notes: [String]) -> String? { notes.isEmpty ? nil : notes.joined(separator: "  ·  ") }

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

/// Adds the rest of a long document below what is already on screen, so the reader's place and selection stay put.
@MainActor private func addRest(of source: String, to scroll: NSView) {
    struct Built: @unchecked Sendable { let text: NSAttributedString? }
    let storage = ((scroll as? NSScrollView)?.documentView as? NSTextView)?.textStorage
    Task { [weak storage] in
        let whole = await Task.detached(priority: .userInitiated) { Built(text: MarkdownText.build(source)?.text) }.value.text
        guard let storage, let whole else { return }
        let shown = storage.length
        if whole.length >= shown, whole.string.hasPrefix(storage.string) {
            storage.append(whole.attributedSubstring(from: NSRange(location: shown, length: whole.length - shown)))
        } else { storage.setAttributedString(whole) }
    }
}

@MainActor private func textView(_ string: String, tokens: [SyntaxToken] = [], attributed: NSAttributedString? = nil, isReading: Bool = false,
                                 columnWidth: CGFloat = Look.columnWidth) -> NSView {
    let scroll = NSTextView.scrollableTextView()
    let storage = NSTextStorage(), layout = PageLayoutManager(), container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let text = PageTextView(frame: scroll.bounds, textContainer: container)
    text.isReading = isReading
    text.columnWidth = columnWidth
    text.minSize = .zero
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    scroll.documentView = text
    scroll.backgroundColor = Look.page
    text.backgroundColor = Look.page
    text.isEditable = false
    text.isRichText = attributed != nil
    text.usesFindBar = true
    text.isIncrementalSearchingEnabled = true
    text.layoutManager?.allowsNonContiguousLayout = true // lay out only what is on screen
    text.linkTextAttributes = [.foregroundColor: Look.link, .cursor: NSCursor.pointingHand]
    let lines = NSMutableParagraphStyle()
    lines.lineHeightMultiple = 1.3
    text.defaultParagraphStyle = lines
    if let attributed { text.textStorage?.setAttributedString(attributed) }
    else {
        text.textStorage?.setAttributedString(NSAttributedString(string: string, attributes: [
            .font: Look.mono(13.5), .foregroundColor: Look.ink, .paragraphStyle: lines]))
    }
    if !tokens.isEmpty {
        storage.beginEditing()
        for token in tokens where token.range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: Look.color(token.kind), range: NSRange(token.range))
        }
        storage.endEditing()
    }
    return scroll
}

/// Draws the grey behind inline code as a small rounded chip around the letters, not the full height of the line.
private final class PageLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard color == Look.surface, let font = textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else {
            return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
        }
        let height = font.pointSize * 1.5
        for r in UnsafeBufferPointer(start: rects, count: count) {
            let chip = NSRect(x: r.minX - 3, y: r.maxY - height + font.pointSize * 0.16, width: r.width + 6, height: height)
            NSBezierPath(roundedRect: chip, xRadius: 5, yRadius: 5).fill()
        }
    }
}

/// Text with page margins. Documents keep a readable column in the middle; code uses the full width.
private final class PageTextView: NSTextView {
    var isReading = false, columnWidth = Look.columnWidth
    override func setFrameSize(_ size: NSSize) {
        let side = isReading ? max(Look.margin, (size.width - columnWidth) / 2) : Look.margin - 8
        let inset = NSSize(width: side.rounded(), height: isReading ? 56 : 28)
        if textContainerInset != inset { textContainerInset = inset }
        super.setFrameSize(size)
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
    scroll.backgroundColor = Look.surface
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
        out.append(NSAttributedString(string: name + "\n", attributes: [.font: Look.sans(12, .bold), .foregroundColor: Look.quiet]))
        for (size, sample) in [(48.0, "Aa Bb Cc 123"), (24, "The quick brown fox jumps over the lazy dog"),
                               (16, "ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz 0123456789 &@?!%")] {
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
            out.append(NSAttributedString(string: sample + "\n\n", attributes: [.font: font, .foregroundColor: Look.ink]))
        }
    }
    return textView("", attributed: out, isReading: true)
}

/// A table that asks for only the cells on screen, used for CSV, archives and hex.
@MainActor
final class GridView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    /// `sheet` starts with a column of row numbers from the file.
    enum Kind { case sheet(numeric: [Bool]), list(widths: [CGFloat]), bytes(widths: [CGFloat]) }
    private let table = CopyTable()
    private let rows: Int
    private let value: (Int, Int) -> String
    private let cellFont: NSFont, isBytes: Bool, isSheet: Bool
    private var alignments: [NSTextAlignment]

    init(columns: [String], kind: Kind, rowCount: Int, value: @escaping (Int, Int) -> String) {
        rows = rowCount
        self.value = value
        var widths: [CGFloat] = []
        alignments = columns.map { _ in .left }
        switch kind {
        case .bytes(let fixed): (widths, isBytes, isSheet, cellFont) = (fixed, true, false, Look.mono(13))
        case .list(let fixed):
            (widths, isBytes, isSheet, cellFont) = (fixed, false, false, Look.digits(14))
            for c in columns.indices.dropFirst() { alignments[c] = .right }
        case .sheet(let numeric):
            (isBytes, isSheet, cellFont) = (false, true, Look.digits(14))
            alignments = numeric.map { $0 ? .right : .left }
            // The first rows are enough to choose a width.
            for c in columns.indices {
                let widest = (0..<min(rowCount, 40)).reduce(columns[c].count) { max($0, value($1, c).count) }
                widths.append(c == 0 ? CGFloat(max(3, value(max(0, rowCount - 1), 0).count)) * 8 + 12 : min(360, max(84, CGFloat(widest) * 8.2 + 28)))
            }
        }
        super.init(frame: .zero)
        for (i, title) in columns.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.headerCell = HeaderCell(textCell: title)
            column.headerCell.alignment = alignments[i]
            column.width = widths[i]
            column.minWidth = 40
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsMultipleSelection = true
        table.backgroundColor = Look.page
        table.gridColor = Look.rule
        table.gridStyleMask = isBytes ? [] : .solidHorizontalGridLineMask
        table.intercellSpacing = NSSize(width: 26, height: isBytes ? 0 : 1)
        table.rowHeight = isBytes ? 24 : 37
        table.usesAutomaticRowHeights = false
        table.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: 38))
        let firstCopied = isSheet ? 1 : 0
        table.rowText = { r in (firstCopied..<max(firstCopied, columns.count)).map { value(r, $0) }.joined(separator: "\t") }
        table.dataSource = self
        table.delegate = self
        documentView = table
        backgroundColor = Look.page
        hasVerticalScroller = true
        hasHorizontalScroller = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func numberOfRows(in tableView: NSTableView) -> Int { rows }
    func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let index = Int(column.identifier.rawValue) else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = t.makeView(withIdentifier: id, owner: nil) as? CenteredCell ?? {
            let c = CenteredCell(font: cellFont)
            c.identifier = id
            return c
        }()
        guard let field = cell.textField else { return cell }
        field.stringValue = value(row, index)
        field.alignment = alignments[index]
        field.textColor = (isBytes || isSheet) && index == 0 ? Look.quiet : Look.ink
        return cell
    }
}

final class CenteredCell: NSTableCellView {
    init(font: NSFont) {
        super.init(frame: .zero)
        let f = NSTextField(labelWithString: "")
        f.font = font
        f.lineBreakMode = .byTruncatingTail
        f.maximumNumberOfLines = 1
        addSubview(f)
        textField = f
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    // Plain frames, not constraints, so fast scrolling stays cheap.
    override func layout() {
        super.layout()
        guard let f = textField else { return }
        let h = ceil(f.intrinsicContentSize.height)
        f.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }
}

/// Small bold grey titles over one heavy rule.
final class HeaderCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) {
        Look.page.setFill()
        frame.fill()
        Look.ink.setFill()
        NSRect(x: frame.minX, y: frame.maxY - 2, width: frame.width, height: 2).fill()
        drawInterior(withFrame: frame, in: view)
    }
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: stringValue, attributes: [.font: Look.sans(12, .bold), .foregroundColor: Look.quiet, .kern: 0.3, .paragraphStyle: style])
        let h = ceil(text.size().height)
        text.draw(in: NSRect(x: frame.minX + 9, y: frame.midY - h / 2 - 1, width: max(0, frame.width - 18), height: h))
    }
}

private final class CopyTable: NSTableView {
    /// Lines only between real rows, not down the empty space under a short table.
    override func drawGrid(inClipRect clip: NSRect) {
        guard numberOfRows > 0 else { return }
        super.drawGrid(inClipRect: clip.intersection(NSRect(x: clip.minX, y: 0, width: clip.width, height: rect(ofRow: numberOfRows - 1).maxY)))
    }
    var rowText: ((Int) -> String)?
    @objc func copy(_ sender: Any?) {
        guard let rowText, !selectedRowIndexes.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedRowIndexes.prefix(100_000).map(rowText).joined(separator: "\n"), forType: .string)
    }
}

@MainActor
func renderToPNG(_ url: URL, output: URL) async {
    if ProcessInfo.processInfo.environment["RENDER_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
    let controller = DetailController()
    let height = Double(ProcessInfo.processInfo.environment["RENDER_HEIGHT"] ?? "") ?? 600
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 900, height: height))
    controller.show(url, mode: ViewMode.allCases.first { $0.shortTitle.lowercased() == ProcessInfo.processInfo.environment["RENDER_MODE"] } ?? .automatic)
    await controller.finishLoading()
    try? await Task.sleep(for: .milliseconds(Int(ProcessInfo.processInfo.environment["RENDER_WAIT_MS"] ?? "") ?? 700))
    let view = controller.view
    view.layoutSubtreeIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: output)
}
