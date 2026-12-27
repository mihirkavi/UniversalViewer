import AppKit
import ViewerCore

/// The look of every file view: the same ink, greys, rules and type as the Markdown preview theme
/// (`~/.local/share/markdown-theme/markdown.css`), in light and dark. Change a value here and every view follows.
enum Look {
    static let page = pair(0xFFFFFF, 0x161617), surface = pair(0xF5F5F7, 0x1D1D1F), chip = pair(0xE8E8ED, 0x2C2C2E)
    static let ink = pair(0x1D1D1F, 0xF5F5F7), quiet = pair(0x6E6E73, 0xA1A1A6), faint = pair(0x86868B, 0x86868B)
    static let rule = pair(0xD2D2D7, 0x3A3A3C), link = pair(0x0066CC, 0x2997FF)

    static let columnWidth: CGFloat = 656 // about 70 characters
    static let margin: CGFloat = 32

    static func sans(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
    static func digits(_ size: CGFloat) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: .regular) }
    /// Geist Mono if it is installed, otherwise the system's own.
    static func mono(_ size: CGFloat) -> NSFont { NSFont(name: "GeistMono-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular) }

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
