import Foundation
import ViewerCore

/// Reads the words out of PowerPoint files (ISO/IEC 29500), which macOS has no text reader for.
enum OfficeXML {
    /// A small file can unpack to far more, so all of its slides together get this much.
    private static let limit = 128 << 20

    /// Slides in the order of the presentation, with their notes.
    static func slides(_ url: URL) -> String? {
        guard let zip = try? ZipArchive(url: url) else { return nil }
        let entries = Dictionary(zip.entries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var budget = limit
        func part(_ name: String) -> Data? {
            guard budget > 0, let data = entries[name].flatMap({ zip.contents(of: $0, limit: min(budget, 64 << 20)) }) else { return nil }
            budget -= data.count
            return data
        }
        /// What a part points to: id, kind and path.
        func links(_ name: String) -> [(id: String, kind: String, path: String)] {
            let folder = name.split(separator: "/").dropLast()
            guard let data = part((folder + ["_rels", (name.split(separator: "/").last ?? "") + ".rels"]).joined(separator: "/")) else { return [] }
            return XMLTokens.read(data) { x in
                var all: [(String, String, String)] = []
                while let kind = x.next() {
                    guard kind == .start, x.isNamed("Relationship"), let id = x.attribute("Id"), let target = x.attribute("Target") else { continue }
                    var path = target.hasPrefix("/") ? [] : Array(folder)
                    for step in target.split(separator: "/") { if step == ".." { _ = path.popLast() } else if step != "." { path.append(step) } }
                    all.append((id, x.attribute("Type") ?? "", path.joined(separator: "/")))
                }
                return all
            } ?? []
        }
        let main = "ppt/presentation.xml", targets = Dictionary(links(main).map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        var order: [String] = part(main).flatMap { XMLTokens.read($0) { x in
            var all: [String] = []
            while let kind = x.next() { if kind == .start, x.isNamed("sldId"), let path = x.attribute("r:id").flatMap({ targets[$0] }) { all.append(path) } }
            return all
        } } ?? []
        if order.isEmpty { // damaged: fall back to the numbers in the names
            order = zip.entries.compactMap { e in
                e.name.hasPrefix("ppt/slides/slide") && e.name.hasSuffix(".xml") ? Int(e.name.dropFirst(16).dropLast(4)).map { ($0, e.name) } : nil
            }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !order.isEmpty else { return nil }
        let total = order.count, most = 10_000
        if total > most { order = Array(order.prefix(most)) }
        var out: [String] = []
        for (n, name) in order.enumerated() {
            guard let data = part(name) else {
                out.append(budget > 0 ? "--- slide \(n + 1), damaged ---" : "--- the other \(order.count - n) slides are left out: this file unpacks to more than \(limit >> 20) MB ---")
                if budget > 0 { continue } else { break }
            }
            let isHidden = XMLTokens.read(data) { x in
                while let kind = x.next() { if kind == .start, x.isNamed("sld") { return ["0", "false"].contains(x.attribute("show") ?? "") } }
                return false
            } ?? false
            var lines = ["--- slide \(n + 1)\(isHidden ? ", hidden" : "") ---"] + paragraphs(data)
            if let notes = links(name).first(where: { $0.kind.hasSuffix("/notesSlide") }) {
                let data = part(notes.path), words = data == nil ? ["(damaged)"] : paragraphs(data, skipsPageNumber: true)
                if !words.isEmpty { lines.append("Notes: " + words.joined(separator: "\n")) }
            }
            out.append(lines.joined(separator: "\n"))
        }
        if total > most { out.append("--- the other \(total - most) slides are left out ---") }
        return out.joined(separator: "\n")
    }

    /// The parts of a Word document that macOS's reader leaves out: headers, footers, notes and comments.
    static func aroundBody(_ zip: ZipArchive) -> String {
        var out = "", budget = 64 << 20
        for (prefix, title) in [("header", "headers"), ("footer", "footers"), ("footnotes", "footnotes"), ("endnotes", "endnotes"), ("comments.xml", "comments")] {
            var seen: Set<String> = []
            for entry in zip.entries where entry.name.hasPrefix("word/" + prefix) && entry.name.hasSuffix(".xml") {
                guard budget > 0 else { break }
                let data = zip.contents(of: entry, limit: budget)
                budget -= data?.count ?? 0
                let words = data == nil ? "(damaged)" : paragraphs(data).joined(separator: "\n")
                if !words.allSatisfy(\.isWhitespace) { seen.insert(words) }
            }
            if !seen.isEmpty { out += "\n--- \(title) ---\n" + seen.sorted().joined(separator: "\n") + "\n" }
        }
        return out
    }

    private static func paragraphs(_ data: Data?, skipsPageNumber: Bool = false) -> [String] {
        guard let data else { return [] }
        return XMLTokens.read(data) { x in
            var all: [String] = [], paragraph = "", isText = false
            while let kind = x.next() {
                switch kind {
                case .start: if skipsPageNumber, x.isNamed("fld"), x.attribute("type") == "slidenum" { x.skipElement() } else if x.isNamed("t") { isText = true } else if x.isNamed("p") { paragraph = "" }
                case .text: if isText { paragraph += x.text() }
                case .end: if x.isNamed("t") { isText = false } else if x.isNamed("p"), !paragraph.isEmpty { all.append(paragraph); paragraph = "" }
                }
            }
            return all
        } ?? []
    }
}
