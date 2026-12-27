import Foundation

public struct SyntaxToken: Sendable, Equatable {
    public enum Kind: Sendable { case comment, string, number, keyword, name }
    public let range: Range<Int>   // UTF-16 positions
    public let kind: Kind
}

/// Finds comments, strings, numbers and keywords in one pass. It is a colouring aid, not a parser:
/// one small rule set per family of languages, so any text is safe and fast.
public struct SyntaxScanner: Sendable {
    /// Longer files are shown without colour.
    public static let limit = 512 * 1024

    private let line: [[UInt16]], block: (open: [UInt16], close: [UInt16])?
    private let quotes: [UInt16], multiline: [UInt16], triple: Bool
    private let keywords: Set<String>, isMarkup: Bool, ignoresCase: Bool, hasKeys: Bool

    private init(line: [String] = [], block: (String, String)? = nil, quotes: String = "\"'", multiline: String = "", triple: Bool = false,
                 keywords: String = "", markup: Bool = false, ignoresCase: Bool = false, keys: Bool = false) {
        self.line = line.map { Array($0.utf16) }
        self.block = block.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        self.quotes = Array(quotes.utf16)
        self.multiline = Array(multiline.utf16)
        self.triple = triple
        self.keywords = Set(keywords.split(separator: " ").map(String.init))
        isMarkup = markup
        self.ignoresCase = ignoresCase
        hasKeys = keys
    }

    public init?(fileName: String) {
        let name = fileName.lowercased(), ext = (name as NSString).pathExtension
        switch ext {
        case "swift", "c", "h", "m", "mm", "cc", "cpp", "hpp", "cs", "java", "kt", "go", "rs", "scala", "dart", "php", "js", "mjs", "cjs", "jsx", "ts", "mts", "tsx", "proto", "jsonc":
            let ticks = ["js", "mjs", "cjs", "jsx", "ts", "mts", "tsx", "go"].contains(ext)
            self.init(line: ext == "php" ? ["//", "#"] : ["//"], block: ("/*", "*/"), quotes: ticks ? "\"'`" : "\"'", multiline: ticks ? "`" : "", triple: ["swift", "kt", "scala", "dart", "java"].contains(ext), keywords: """
                abstract as async await actor any associatedtype auto bool boolean break byte case catch chan char class const continue default defer delete deinit do double dynamic else enum export extends extension extern false fileprivate final finally float fn for foreach from func function get go goto guard if impl implements import in init inout int interface internal is let long loop match mod module move mut mutating namespace new nil nonisolated null of open operator override package private protocol protected pub public range readonly ref rethrows return self Self sealed select set short signed sizeof some static string struct super switch template this throw throws trait true try type typealias typedef typeof union undefined unowned unsafe unsigned use using val var virtual void volatile weak when where while with yield #include #define #if #ifdef #ifndef #else #endif #import
                """.replacingOccurrences(of: "\n", with: " "))
        case "css", "scss", "less":
            self.init(line: ext == "css" ? [] : ["//"], block: ("/*", "*/"), keywords: "@media @import @font-face @keyframes @supports @mixin @include @use !important")
        case "py", "rb", "sh", "bash", "zsh", "fish", "pl", "r", "yaml", "yml", "toml", "conf", "cfg", "ini", "env", "mk", "tf":
            self.init(line: ["ini", "cfg", "conf"].contains(ext) ? ["#", ";"] : ["#"], multiline: ["sh", "bash", "zsh"].contains(ext) ? "\"'" : "", triple: ext == "py" || ext == "toml", keywords: """
                and as assert async await begin break case class continue def del do done elif else elsif end ensure esac except export False false fi finally for from function global if import in is lambda local module next nil None nonlocal not null or pass raise redo rescue return self set then True true try unless until when while with yield
                """)
        case "sql": self.init(line: ["--"], block: ("/*", "*/"), keywords: """
                add all alter and as asc begin between by cascade case check column commit constraint create cross default delete desc distinct drop else end exists false foreign from full function grant group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then true union unique update using values view when where with
                """, ignoresCase: true)
        case "lua", "hs": self.init(line: ["--"], keywords: "and break do else elseif end false for function if in local nil not or repeat return then true until while where let of data type module import")
        case "json", "ipynb", "webmanifest": self.init(quotes: "\"", keywords: "true false null", keys: true)
        case "html", "htm", "xhtml", "xml", "plist", "svg", "vue", "xsd", "xsl", "entitlements": self.init(block: ("<!--", "-->"), markup: true)
        default:
            guard ["makefile", "dockerfile", "gemfile", "rakefile"].contains(name) else { return nil }
            self.init(line: ["#"], keywords: "FROM RUN COPY ADD CMD ENTRYPOINT ENV ARG WORKDIR EXPOSE USER VOLUME LABEL ifeq ifneq else endif include export def do end class")
        }
    }

    public func scan(_ text: String) -> [SyntaxToken] {
        let s = Array(text.utf16), n = s.count
        guard n <= Self.limit else { return [] }
        var tokens: [SyntaxToken] = [], i = 0, inTag = false
        let newline: UInt16 = 10, backslash: UInt16 = 92

        func starts(_ word: [UInt16], _ at: Int) -> Bool {
            guard at + word.count <= n else { return false }
            for k in word.indices where s[at + k] != word[k] { return false }
            return true
        }
        func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        func isWord(_ c: UInt16) -> Bool { isDigit(c) || (65...90).contains(c) || (97...122).contains(c) || c == 95 || c > 127 }
        func add(_ from: Int, _ to: Int, _ kind: SyntaxToken.Kind) { tokens.append(.init(range: from..<to, kind: kind)); i = to }

        while i < n {
            let c = s[i]
            if let block, starts(block.open, i) {
                var j = i + block.open.count
                while j < n, !starts(block.close, j) { j += 1 }
                add(i, min(n, j + block.close.count), .comment)
                continue
            }
            // A comment mark inside a word or address, such as http://, is not a comment.
            if line.contains(where: { starts($0, i) }), i == 0 || !(isWord(s[i - 1]) || [58, 47, 36].contains(s[i - 1])),
               !(c == 35 && i + 1 < n && keywords.contains("#include") && isWord(s[i + 1])) {
                var j = i
                while j < n, s[j] != newline { j += 1 }
                add(i, j, .comment)
                continue
            }
            if quotes.contains(c), !isMarkup || inTag {
                if triple, starts([c, c, c], i) {
                    var j = i + 3
                    while j < n, !starts([c, c, c], j) { j += s[j] == backslash ? 2 : 1 }
                    add(i, min(n, j + 3), .string)
                    continue
                }
                let spans = multiline.contains(c) || isMarkup
                var j = i + 1
                while j < n, s[j] != c, spans || s[j] != newline { j += s[j] == backslash && !isMarkup ? 2 : 1 }
                // An unclosed quote is an apostrophe, or a Rust lifetime.
                if j < n, s[j] == c {
                    var after = j + 1
                    if hasKeys { while after < n, s[after] == 32 || s[after] == 9 { after += 1 } }
                    add(i, j + 1, hasKeys && after < n && s[after] == 58 ? .name : .string)
                } else { i += 1 }
                continue
            }
            if isMarkup {
                if c == 60 {
                    var j = i + 1
                    while j < n, isWord(s[j]) || [47, 33, 63, 58, 45].contains(s[j]) { j += 1 }
                    if j > i + 1 { inTag = true; add(i, j, .keyword) } else { i += 1 }
                } else if c == 62 { inTag = false; i += 1 }
                else if inTag, isWord(c) {
                    var j = i
                    while j < n, isWord(s[j]) || s[j] == 45 || s[j] == 58 { j += 1 }
                    add(i, j, .name)
                } else { i += 1 }
                continue
            }
            if isDigit(c) {
                var j = i + 1
                while j < n, isWord(s[j]) || (s[j] == 46 && j + 1 < n && isDigit(s[j + 1])) { j += 1 }
                add(i, j, .number)
                continue
            }
            if isWord(c) || c == 35 || c == 64 || c == 33 {
                var j = i + 1
                while j < n, isWord(s[j]) || (c == 64 && s[j] == 45) { j += 1 }
                let word = String(decoding: s[i..<j], as: UTF16.self)
                if keywords.contains(ignoresCase ? word.lowercased() : word) { add(i, j, .keyword) } else { i = j }
                continue
            }
            i += 1
        }
        return tokens
    }
}
