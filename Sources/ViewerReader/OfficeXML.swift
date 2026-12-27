import Foundation
import ViewerCore

/// Reads the words out of Excel and PowerPoint files (ISO/IEC 29500), which macOS has no text reader for.
enum OfficeXML {
    static func slides(_ url: URL) -> String? {
        guard let zip = try? ZipArchive(url: url) else { return nil }
        let slides = numbered(zip, "ppt/slides/slide")
        guard !slides.isEmpty else { return nil }
        return slides.enumerated().map { index, entry in
            let parser = Parser()
            parser.run(zip.contents(of: entry))
            return "--- slide \(index + 1) ---\n" + parser.paragraphs.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    static func workbook(_ url: URL) -> String? {
        guard let zip = try? ZipArchive(url: url) else { return nil }
        let shared = Parser()
        if let entry = zip.entries.first(where: { $0.name == "xl/sharedStrings.xml" }) { shared.run(zip.contents(of: entry)) }
        let sheets = numbered(zip, "xl/worksheets/sheet")
        guard !sheets.isEmpty else { return nil }
        return sheets.enumerated().map { index, entry in
            let parser = Parser()
            parser.shared = shared.items
            parser.run(zip.contents(of: entry))
            return "--- sheet \(index + 1) ---\n" + parser.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private static func numbered(_ zip: ZipArchive, _ prefix: String) -> [ZipArchive.Entry] {
        zip.entries.compactMap { e -> (Int, ZipArchive.Entry)? in
            guard e.name.hasPrefix(prefix), e.name.hasSuffix(".xml"), let n = Int(e.name.dropFirst(prefix.count).dropLast(4)) else { return nil }
            return (n, e)
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var shared: [String] = []
        private(set) var items: [String] = [], paragraphs: [String] = [], rows: [[String]] = []
        private var text = "", item = "", paragraph = "", collecting = false, cellType = "", column = 0

        func run(_ data: Data?) {
            guard let data else { return }
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch name {
            case "t", "a:t", "v": text = ""; collecting = true
            case "si": item = ""
            case "a:p": paragraph = ""
            case "row": rows.append([])
            case "c":
                cellType = attributes["t"] ?? ""
                item = ""
                // Empty cells are left out of the file, so the reference (such as C7) gives the column.
                let letters = (attributes["r"] ?? "").utf8.prefix { (0x41...0x5A).contains($0) }
                column = letters.count > 3 ? 0 : letters.reduce(0) { $0 * 26 + Int($1) - 64 }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { if collecting { text += string } }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "t": item += text; collecting = false
            case "a:t": paragraph += text; collecting = false
            case "v":
                collecting = false
                item = cellType == "s" ? Int(text).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "" : text
            case "si": items.append(item)
            case "a:p": if !paragraph.isEmpty { paragraphs.append(paragraph) }
            case "c":
                guard let last = rows.indices.last, !item.isEmpty else { return }
                while rows[last].count < min(column, 16_384) - 1 { rows[last].append("") }
                rows[last].append(item)
            default: break
            }
        }
    }
}
