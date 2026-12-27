import Foundation
import ViewerCore

/// Reads the words out of PowerPoint files (ISO/IEC 29500), which macOS has no text reader for.
enum OfficeXML {
    static func slides(_ url: URL) -> String? {
        guard let zip = try? ZipArchive(url: url) else { return nil }
        let prefix = "ppt/slides/slide"
        let slides = zip.entries.compactMap { e -> (Int, ZipArchive.Entry)? in
            guard e.name.hasPrefix(prefix), e.name.hasSuffix(".xml"), let n = Int(e.name.dropFirst(prefix.count).dropLast(4)) else { return nil }
            return (n, e)
        }.sorted { $0.0 < $1.0 }.map(\.1)
        guard !slides.isEmpty else { return nil }
        return slides.enumerated().map { "--- slide \($0 + 1) ---\n" + paragraphs(zip.contents(of: $1)).joined(separator: "\n") }.joined(separator: "\n")
    }

    private static func paragraphs(_ data: Data?) -> [String] {
        guard let data else { return [] }
        return XMLTokens.read(data) { x in
            var all: [String] = [], paragraph = "", isText = false
            while let kind = x.next() {
                switch kind {
                case .start: if x.isNamed("t") { isText = true } else if x.isNamed("p") { paragraph = "" }
                case .text: if isText { paragraph += x.text() }
                case .end: if x.isNamed("t") { isText = false } else if x.isNamed("p"), !paragraph.isEmpty { all.append(paragraph); paragraph = "" }
                }
            }
            return all
        } ?? []
    }
}
