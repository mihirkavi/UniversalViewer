import AppKit
import ViewerCore

/// Markdown drawn as a native document. Foundation does the parsing (CommonMark with tables), so there is no web view:
/// nothing is fetched, and no script or HTML in a file can run.
enum MarkdownText {
    /// Longer files open as plain text, at once.
    static let limit = 512 * 1024

    static func build(_ source: String) -> (text: NSAttributedString, note: String?)? {
        guard source.utf8.count <= limit else { return nil }
        let (body, hasFrontMatter) = withoutFrontMatter(source)
        guard let parsed = try? AttributedString(markdown: body, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)) else { return nil }
        var writer = Writer()
        for run in parsed.runs { writer.add(String(parsed[run.range].characters), run) }
        writer.finish()
        return (writer.out, hasFrontMatter ? "Front matter hidden, see Text" : nil)
    }

    /// The first pages of a long file, cut where a new section starts, so they can be shown while the rest is prepared.
    /// Nil for a file short enough to draw whole.
    static func opening(_ source: String) -> String? {
        guard source.utf8.count > 24 * 1024, source.utf8.count <= limit else { return nil }
        var length = 0, cut: Int?, inCode = false, previousIsBlank = false
        for line in source.utf8.split(separator: 10, omittingEmptySubsequences: false) {
            if length > 16 * 1024 { break }
            let start = line.prefix(3)
            if start.elementsEqual("```".utf8) || start.elementsEqual("~~~".utf8) { inCode.toggle() }
            if previousIsBlank, !inCode, line.first == 35, length > 0 { cut = length }
            previousIsBlank = line.allSatisfy { $0 == 32 || $0 == 13 }
            length += line.count + 1
        }
        return cut.flatMap { String(source.utf8.prefix($0)) }
    }

    private static func withoutFrontMatter(_ source: String) -> (String, Bool) {
        let lines = source.split(separator: "\n", maxSplits: 200, omittingEmptySubsequences: false)
        func isFence(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces.union(.newlines)) == "---" }
        guard let first = lines.first, isFence(first), let end = lines.dropFirst().prefix(199).firstIndex(where: isFence) else { return (source, false) }
        return (lines[(end + 1)...].joined(separator: "\n"), true)
    }
}

private struct Writer {
    let out = NSMutableAttributedString()
    private var blockID: Int?, kinds: [PresentationIntent.IntentType] = [], pieces = NSMutableAttributedString()
    private var table: Table?, seenItems: Set<Int> = [], quotes: [Int: NSTextBlock] = [:], previousWasTitle = false, isFirst = true

    private struct Table {
        let id: Int, alignments: [NSTextAlignment], outer: [PresentationIntent.IntentType]
        var rows: [[Int: NSAttributedString]] = [], rowID: Int?
    }

    mutating func add(_ string: String, _ run: AttributedString.Runs.Run) {
        let path = run.presentationIntent?.components ?? [] // innermost first
        if path.first?.identity != blockID || path.isEmpty { endBlock(); blockID = path.first?.identity; kinds = path }
        let isCode = path.contains { if case .codeBlock = $0.kind { true } else { false } }
        let base = Self.font(path), inline = run.inlinePresentationIntent ?? []
        var a: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: Self.ink(path)]
        if !isCode {
            var traits: NSFontDescriptor.SymbolicTraits = []
            if inline.contains(.emphasized) { traits.insert(.italic) }
            if inline.contains(.stronglyEmphasized) { a[.font] = Look.sans(base.pointSize, .semibold) }
            if inline.contains(.code) { a[.font] = Look.mono(base.pointSize * 0.86); a[.backgroundColor] = Look.surface }
            if !traits.isEmpty, let f = a[.font] as? NSFont {
                a[.font] = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)), size: f.pointSize) ?? f
            }
            if inline.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; a[.foregroundColor] = Look.faint }
            // Only web and mail links can be clicked, so a file cannot start anything on this Mac.
            if let link = run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                a[.link] = link
                a[.toolTip] = link.absoluteString
            }
        }
        let isPicture = run.imageURL != nil
        if isPicture { a[.foregroundColor] = Look.quiet }
        pieces.append(NSAttributedString(string: isPicture ? "[Picture: \(string)]" : string, attributes: a))
    }

    mutating func finish() { endBlock(); endTable() }

    private mutating func endBlock() {
        defer { pieces = NSMutableAttributedString(); kinds = [] }
        if case .tableCell(let column)? = kinds.first?.kind { return addCell(column) }
        guard pieces.length > 0 else { return }
        endTable()
        var size: CGFloat = 17, space: (CGFloat, CGFloat) = (0, 18), height: CGFloat = 1.28
        var blocks = quoteBlocks(kinds), title = false, item: (ordinal: Int, id: Int)?, ordered = false, depth = 0
        for (i, part) in kinds.enumerated() {
            switch part.kind {
            case .header(let level):
                size = Self.headingSize(level)
                space = level == 1 ? (0, 20) : level == 2 ? (0, 14) : (22, 10)
                height = level < 3 ? 1.05 : 1.15
                title = level == 1
                if level == 2, !isFirst { blocks.append(RuledBlock(weight: 2, color: Look.ink, above: 40, below: 16)) }
            case .codeBlock(let hint): return addCode(language: hint, blocks: blocks)
            case .thematicBreak:
                pieces = NSMutableAttributedString(string: " ", attributes: [.font: Look.sans(2)])
                blocks.append(RuledBlock(weight: 1, color: Look.rule, above: 28, below: 0))
                space = (0, 20)
            case .listItem(let ordinal):
                if item == nil {
                    item = (ordinal, part.identity)
                    if i + 1 < kinds.count, case .orderedList = kinds[i + 1].kind { ordered = true }
                }
                depth += 1
                space.1 = 8
            default: break
            }
        }
        if previousWasTitle, case .paragraph? = kinds.first?.kind, kinds.count == 1 { // the paragraph after the title is a lede
            pieces.enumerateAttribute(.font, in: NSRange(location: 0, length: pieces.length)) { value, range, _ in
                if let f = value as? NSFont { pieces.addAttribute(.font, value: NSFont(descriptor: f.fontDescriptor, size: f.pointSize * 21 / 17) ?? f, range: range) }
            }
            pieces.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: pieces.length)) { value, range, _ in
                if value as? NSColor == Look.ink { pieces.addAttribute(.foregroundColor, value: Look.quiet, range: range) }
            }
            space.1 = 26
        }
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = height
        style.paragraphSpacingBefore = isFirst ? 0 : space.0
        style.paragraphSpacing = space.1
        style.textBlocks = blocks
        if let item {
            let indent = CGFloat(depth) * 26
            style.headIndent = indent
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            style.firstLineHeadIndent = indent
            if seenItems.insert(item.id).inserted {
                style.firstLineHeadIndent = indent - 22
                var mark = ordered ? "\(item.ordinal)." : "•", box = false
                for (written, shown) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where pieces.string.hasPrefix(written) {
                    pieces.deleteCharacters(in: NSRange(location: 0, length: 4))
                    (mark, box) = (shown, true)
                }
                pieces.insert(NSAttributedString(string: mark + "\t", attributes: [
                    .font: ordered ? NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold) : Look.sans(17),
                    .foregroundColor: box ? Look.ink : ordered ? Look.quiet : Look.faint]), at: 0)
            }
        }
        if size > 20 { pieces.addAttribute(.kern, value: -size * 0.028, range: NSRange(location: 0, length: pieces.length)) }
        write(pieces, style)
        previousWasTitle = title
    }

    private mutating func addCode(language: String?, blocks: [NSTextBlock]) {
        while pieces.string.hasSuffix("\n") { pieces.deleteCharacters(in: NSRange(location: pieces.length - 1, length: 1)) }
        if let language, let scanner = SyntaxScanner(fileName: "x." + MarkdownText.ending(language)) {
            for token in scanner.scan(pieces.string) { pieces.addAttribute(.foregroundColor, value: Look.color(token.kind), range: NSRange(token.range)) }
        }
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.32
        style.textBlocks = blocks + [PanelBlock()]
        write(pieces, style)
        previousWasTitle = false
    }

    private mutating func write(_ text: NSAttributedString, _ style: NSParagraphStyle) {
        let start = out.length
        out.append(text)
        out.append(NSAttributedString(string: "\n", attributes: [.font: text.length > 0 ? text.attribute(.font, at: text.length - 1, effectiveRange: nil) ?? Look.sans(17) : Look.sans(17)]))
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
        isFirst = false
    }

    private mutating func quoteBlocks(_ path: [PresentationIntent.IntentType]) -> [NSTextBlock] {
        path.reversed().compactMap { part in
            guard case .blockQuote = part.kind else { return nil }
            if let known = quotes[part.identity] { return known }
            let block = NSTextBlock()
            block.setContentWidth(100, type: .percentageValueType)
            block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            block.setBorderColor(Look.ink, for: .minX)
            block.setWidth(20, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(20, type: .absoluteValueType, for: .margin, edge: .maxY)
            quotes[part.identity] = block
            return block
        }
    }

    // MARK: Tables

    private mutating func addCell(_ column: Int) {
        guard let row = kinds.dropFirst().first, let whole = kinds.first(where: { if case .table = $0.kind { true } else { false } }),
              case .table(let columns) = whole.kind else { return }
        if table?.id != whole.identity {
            endTable()
            table = Table(id: whole.identity, alignments: columns.map { $0.alignment == .right ? .right : $0.alignment == .center ? .center : .left }, outer: kinds)
        }
        if table?.rowID != row.identity { table?.rowID = row.identity; table?.rows.append([:]) }
        if let last = table?.rows.indices.last { table?.rows[last][column] = pieces }
    }

    private mutating func endTable() {
        guard let table else { return }
        self.table = nil
        let grid = NSTextTable()
        grid.numberOfColumns = table.alignments.count
        grid.setContentWidth(100, type: .percentageValueType)
        grid.collapsesBorders = true
        let outer = quoteBlocks(table.outer)
        for (r, row) in table.rows.enumerated() {
            for (c, alignment) in table.alignments.enumerated() {
                let cell = NSTextTableBlock(table: grid, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                cell.setWidth(r == 0 ? 2 : 1, type: .absoluteValueType, for: .border, edge: .maxY)
                cell.setBorderColor(r == 0 ? Look.ink : Look.rule, for: .maxY)
                for edge in [NSRectEdge.minY, .maxY] { cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: edge) }
                cell.setWidth(c == table.alignments.count - 1 ? 0 : 16, type: .absoluteValueType, for: .padding, edge: .maxX)
                let style = NSMutableParagraphStyle()
                style.alignment = alignment
                style.lineHeightMultiple = 1.15
                style.textBlocks = outer + [cell]
                let text = NSMutableAttributedString(attributedString: row[c] ?? NSAttributedString())
                if r == 0 {
                    text.mutableString.setString(text.string.uppercased())
                    text.addAttributes([.font: Look.sans(11.5, .bold), .foregroundColor: Look.quiet, .kern: 0.9], range: NSRange(location: 0, length: text.length))
                }
                write(text, style)
            }
        }
        let after = NSMutableParagraphStyle()
        after.maximumLineHeight = 22
        write(NSAttributedString(string: "", attributes: [:]), after)
        previousWasTitle = false
    }

    // MARK: Type

    private static func headingSize(_ level: Int) -> CGFloat { [44, 30, 22, 18, 15, 14][min(max(level, 1), 6) - 1] }

    private static func font(_ path: [PresentationIntent.IntentType]) -> NSFont {
        for part in path {
            switch part.kind {
            case .header(let level): return Look.sans(headingSize(level), level < 3 ? .bold : .semibold)
            case .codeBlock: return Look.mono(13.5)
            case .tableCell: return Look.digits(15)
            case .blockQuote: return Look.sans(19)
            default: break
            }
        }
        return Look.sans(17)
    }
    private static func ink(_ path: [PresentationIntent.IntentType]) -> NSColor {
        if case .header(let level)? = path.first?.kind, level > 4 { return Look.quiet }
        return Look.ink
    }
}

extension MarkdownText {
    /// The file ending for a code block's language name.
    static func ending(_ language: String) -> String {
        let name = language.lowercased().prefix { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "#" }
        return ["javascript": "js", "typescript": "ts", "python": "py", "ruby": "rb", "shell": "sh", "console": "sh", "rust": "rs", "kotlin": "kt",
                "golang": "go", "c++": "cpp", "c#": "cs", "objc": "m", "perl": "pl"][String(name)] ?? String(name)
    }
}

/// The rounded grey panel behind code.
private final class PanelBlock: NSTextBlock {
    override init() {
        super.init()
        setContentWidth(100, type: .percentageValueType)
        for edge in [NSRectEdge.minX, .maxX] { setWidth(24, type: .absoluteValueType, for: .padding, edge: edge) }
        for edge in [NSRectEdge.minY, .maxY] { setWidth(18, type: .absoluteValueType, for: .padding, edge: edge) }
        setWidth(6, type: .absoluteValueType, for: .margin, edge: .minY)
        setWidth(24, type: .absoluteValueType, for: .margin, edge: .maxY)
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        Look.surface.setFill()
        // The frame includes the margins.
        let panel = NSRect(x: frame.minX, y: frame.minY + 6, width: frame.width, height: frame.height - 30)
        NSBezierPath(roundedRect: panel, xRadius: 14, yRadius: 14).fill()
    }
}

/// A line above a section.
private final class RuledBlock: NSTextBlock {
    init(weight: CGFloat, color: NSColor, above: CGFloat, below: CGFloat) {
        super.init()
        setWidth(weight, type: .absoluteValueType, for: .border, edge: .minY)
        setBorderColor(color, for: .minY)
        setWidth(above, type: .absoluteValueType, for: .margin, edge: .minY)
        setWidth(below, type: .absoluteValueType, for: .padding, edge: .minY)
        setContentWidth(100, type: .percentageValueType)
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }
}
