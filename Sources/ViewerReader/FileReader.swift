import AppKit
import ImageIO
import UniformTypeIdentifiers
import ViewerCore

/// Turns any file into something an agent can use: text, a picture, a list of contents, or hex.
public enum FileReader {
    public struct Reading: Sendable {
        public let identity: FileIdentity
        public let text: String
        /// A JPEG copy, for pictures.
        public let picture: Data?
        /// Byte offset of the next part, or nil at the end.
        public let nextOffset: Int64?
        /// What the view leaves out.
        public var notes: [String] = []
    }

    private static let pdfs = ReadCache<PDFReader>()
    private static let documents = ReadCache<String>()
    private static let structures = ReadCache<Views>(capacity: 2)

    /// A file with a shape, and the views of it already written out, so reading on in parts costs nothing.
    private final class Views: @unchecked Sendable {
        let file: StructuredFile
        private let lock = NSLock()
        private var written: [(key: String, text: String, isCut: Bool)] = []
        init(_ file: StructuredFile) { self.file = file }

        /// At least `enough` bytes of a view, or all of it. Only what is asked for is written out, because a small file can
        /// describe a table far larger than memory.
        func text(_ view: FileView, _ sheet: Int?, enough: Int) -> (text: String, isCut: Bool) {
            lock.withLock {
                let key = "\(view) \(sheet ?? -1)", old = written.firstIndex { $0.key == key }
                if let old, !written[old].isCut || written[old].text.utf8.count > enough { return (written[old].text, written[old].isCut) }
                if let old { written.remove(at: old) }
                // Eight times as much as needed, so that reading on to the end starts over only a few times.
                let new = file.text(view, sheet: sheet, limit: min(FileReader.viewLimit, max(1 << 20, enough * 8)))
                written.append((key, new.text, new.isCut))
                if written.count > 4 { written.removeFirst() }
                return new
            }
        }
    }

    /// The most text one view of a file may come to.
    static let viewLimit = 128 << 20

    public struct ViewError: LocalizedError { public let errorDescription: String? }

    public static let defaultLimit = 64 * 1024
    public static let maxLimit = 1024 * 1024

    /// `offset` and `limit` are bytes: of the file for plain text and binary data, of the extracted text for documents.
    /// `page` picks one page of a PDF, counted from 1.
    /// `view` shows Excel, CSV, TSV, JSON and Markdown as a document, table, tree or JSON; `sheet` picks one sheet or table by name or number.
    public static func read(_ url: URL, offset: Int64 = 0, limit: Int = defaultLimit, page: Int? = nil,
                            view: FileView? = nil, sheet: String? = nil) throws -> Reading {
        let id = try FileIdentifier.identify(url)
        let isExcel = id.mediaType.hasSuffix("spreadsheetml.sheet")
        if view != nil || sheet != nil || isExcel {
            if let shape = structures.value(for: url, make: { StructuredFile(url: url, identity: id).map(Views.init) }) {
                return try structured(shape, id, max(0, offset), min(max(16, limit), maxLimit), view ?? .table, sheet)
            }
            if !isExcel || view != nil {
                throw ViewError(errorDescription: StructuredFile.supports(id, url)
                    ? "This file is damaged or too large to take apart, so it has no other views. Read it without view or sheet."
                    : "Only Excel, CSV, TSV, JSON and Markdown files have views and sheets. Read this one without them.")
            }
        }
        let offset = min(max(0, offset), 1 << 50), limit = min(max(16, limit), maxLimit)
        func extracted(_ text: String) -> Reading {
            let (part, next) = slice(text, offset: offset, limit: limit)
            return Reading(identity: id, text: part, picture: nil, nextOffset: next)
        }
        switch id.kind {
        case .folder:
            return extracted(try FolderListing.items(in: url).map { $0.name + ($0.isFolder ? "/" : "") }.joined(separator: "\n"))
        case .text, .table:
            return try plainText(url, id, offset, limit)
        case .image:
            if id.mediaType == "image/svg+xml" { return try plainText(url, id, offset, limit) }
            if let (jpeg, size) = picture(url) { return Reading(identity: id, text: size, picture: jpeg, nextOffset: nil) }
        case .pdf:
            if let pdf = pdfs.value(for: url, make: { PDFReader(url: url) }) {
                if pdf.isLocked { return extracted("This PDF needs a password.") }
                if let page {
                    guard (1...max(1, pdf.pageCount)).contains(page) else { return extracted("This PDF has \(pdf.pageCount) pages.") }
                    return extracted(pdf.text(page: page - 1))
                }
                let (text, isComplete) = pdf.text(enough: Int(clamping: offset) + limit)
                let (part, next) = slice(text, offset: offset, limit: limit)
                // Text recognition stops after a few seconds; what follows is read on the next call.
                return Reading(identity: id, text: part, picture: nil,
                               nextOffset: next ?? (isComplete ? nil : max(offset, Int64(text.utf8.count))))
            }
        case .archive:
            if let zip = try? ZipArchive(url: url) {
                var reading = extracted(zip.entries.map { "\($0.size)\t\($0.name)" }.joined(separator: "\n"))
                if zip.isTruncated { reading.notes = ["Only \(zip.entries.count) of \(zip.total) entries are listed"] }
                return reading
            }
        case .document:
            if let text = documents.value(for: url, make: { officeText(url, id) }) { return extracted(text) }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                return extracted("No text could be read from this document.")
            }
            if id.evidence == .content { return try plainText(url, id, offset, limit) }
        case .media, .font, .hex: break
        }
        return try hex(url, id, offset, limit)
    }

    private static func structured(_ shape: Views, _ id: FileIdentity, _ offset: Int64, _ limit: Int, _ view: FileView, _ sheet: String?) throws -> Reading {
        let names = shape.file.tableNames
        guard shape.file.views.contains(view) else { throw ViewError(errorDescription: "There is no table in this file. It has: " + shape.file.views.map(\.rawValue).joined(separator: ", ")) }
        var index: Int?
        if let sheet {
            index = shape.file.tableIndex(sheet)
            if index == nil { throw ViewError(errorDescription: names.isEmpty ? "This file has no tables." : "No sheet or table is called \"\(sheet)\". There are: " + names.prefix(50).joined(separator: ", ")) }
        }
        var notes = offset == 0 ? shape.file.notes(view, sheet: index) : []
        if offset >= viewLimit { return Reading(identity: id, text: "", picture: nil, nextOffset: nil, notes: ["Only the first 128 MB of a view can be read"]) }
        let (text, isCut) = shape.text(view, index, enough: Int(offset) + limit)
        var (part, next) = slice(text, offset: offset, limit: limit)
        if isCut, next == nil { next = Int64(text.utf8.count); if next! >= viewLimit { next = nil; notes.append("Only the first 128 MB of this view can be read") } }
        return Reading(identity: id, text: part, picture: nil, nextOffset: next, notes: notes)
    }

    // MARK: Plain files

    private static func plainText(_ url: URL, _ id: FileIdentity, _ offset: Int64, _ limit: Int) throws -> Reading {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 2) ?? Data()
        if head == Data([0xFF, 0xFE]) || head == Data([0xFE, 0xFF]) { // UTF-16 can't be cut at any byte, so decode it whole
            let (part, next) = slice(try TextDecoder.read(url, limit: 64 << 20).string, offset: offset, limit: limit)
            return Reading(identity: id, text: part, picture: nil, nextOffset: next)
        }
        try handle.seek(toOffset: UInt64(min(offset, id.size)))
        var data = try handle.read(upToCount: limit) ?? Data()
        let more = min(offset, id.size) + Int64(data.count) < id.size
        // Leave a character cut in half at the end for the next part.
        if more, let lead = data.suffix(4).lastIndex(where: { $0 & 0xC0 != 0x80 }) {
            let width = data[lead] >= 0xF0 ? 4 : data[lead] >= 0xE0 ? 3 : data[lead] >= 0xC0 ? 2 : 1
            if data.endIndex - lead < width, lead > data.startIndex { data = data[..<lead] }
        }
        let nextOffset = more ? offset + Int64(data.count) : nil
        // An offset inside a character: start at the next one. The bytes before show whether it is one.
        if offset > 0, offset < id.size, let first = data.first, first & 0xC0 == 0x80 {
            let back = min(3, offset)
            try handle.seek(toOffset: UInt64(offset - back))
            let before = [UInt8](try handle.read(upToCount: Int(back)) ?? Data())
            if let lead = before.lastIndex(where: { $0 & 0xC0 == 0xC0 }), before[(lead + 1)...].allSatisfy({ $0 & 0xC0 == 0x80 }) {
                let width = before[lead] >= 0xF0 ? 4 : before[lead] >= 0xE0 ? 3 : 2, missing = width - (before.count - lead)
                if missing > 0, data.prefix(missing).allSatisfy({ $0 & 0xC0 == 0x80 }) { data = data.dropFirst(missing) }
            }
        }
        let text = TextDecoder.decode(Data(data))
        let notes = text.encodingName.hasSuffix("(assumed)") ? ["This is not UTF-8, so it was read as Windows-1252, which is a guess"]
            : text.encodingName.hasSuffix("with errors") ? ["Some bytes are not valid UTF-8 and show as \u{FFFD}"] : []
        return Reading(identity: id, text: text.string, picture: nil, nextOffset: nextOffset, notes: notes)
    }

    private static func hex(_ url: URL, _ id: FileIdentity, _ offset: Int64, _ limit: Int) throws -> Reading {
        let dump = try HexDump(url: url), first = Int(clamping: offset) / HexDump.bytesPerRow
        // Hex is about five times the size of the data, and rarely wanted in bulk.
        let last = min(dump.rowCount, first + max(1, min(limit, 16 * 1024) / 80))
        let rows: [String] = first < last ? (first..<last).map { let r = dump.row($0); return "\(r.offset)  \(r.hex)  \(r.ascii)" } : []
        return Reading(identity: id, text: rows.joined(separator: "\n"), picture: nil,
                       nextOffset: last < dump.rowCount ? Int64(last * HexDump.bytesPerRow) : nil)
    }

    static func slice(_ text: String, offset: Int64, limit: Int) -> (String, Int64?) {
        let bytes = text.utf8
        guard offset < bytes.count else { return ("", nil) }
        func boundary(_ n: Int) -> String.Index {
            var i = bytes.index(bytes.startIndex, offsetBy: n)
            while i > bytes.startIndex, i < bytes.endIndex, bytes[i] & 0xC0 == 0x80 { i = bytes.index(before: i) }
            return i
        }
        let end = min(bytes.count, Int(offset) + limit), to = boundary(end)
        return (String(text[boundary(Int(offset))..<to]), end < bytes.count ? Int64(bytes.distance(from: bytes.startIndex, to: to)) : nil)
    }

    /// Gets text recognition ready. Run once after installing.
    public static func prepare() { PDFReader.prepare() }

    // MARK: PDF pages for other programs

    /// Width and height of every page, in points. Nil if the file is not a readable PDF.
    public static func pdfPageSizes(_ url: URL) -> [[Double]]? { PDFReader(url: url).flatMap { $0.isLocked ? nil : $0.sizes } }
    /// One page as a PNG. Pages count from 1.
    public static func pdfPage(_ url: URL, page: Int, width: Int) -> Data? {
        PDFReader(url: url).flatMap { (1...max(1, $0.pageCount)).contains(page) ? $0.png(page: page - 1, width: min(4000, max(50, width))) : nil }
    }

    // MARK: Pictures and documents

    private static func picture(_ url: URL) -> (Data, String)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1568] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = info?[kCGImagePropertyPixelWidth] as? Int ?? image.width, height = info?[kCGImagePropertyPixelHeight] as? Int ?? image.height
        return (out as Data, "\(width) × \(height) pixels")
    }

    private static func officeText(_ url: URL, _ id: FileIdentity) -> String? {
        if id.mediaType.hasSuffix("presentationml.presentation") { return OfficeXML.slides(url) }
        if ["pages", "numbers", "key"].contains(url.pathExtension.lowercased()), let text = IWork(url)?.text { return text }
        let types: [String: NSAttributedString.DocumentType] = [
            "docx": .officeOpenXML, "docm": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "rtfd": .rtfd, "odt": .openDocument]
        let named = types[url.pathExtension.lowercased()]
        let isWord = id.mediaType.hasSuffix("wordprocessingml.document")
        guard let type = isWord ? .officeOpenXML : id.mediaType == "text/rtf" ? .rtf : named else { return nil }
        let zip = isWord || type == .openDocument ? try? ZipArchive(url: url) : nil
        // macOS unpacks these itself and without a limit, so look at the size first.
        // Pictures hardly shrink in a ZIP, so anything that unpacks to much more than its size counts as text.
        if let zip, zip.entries.reduce(UInt64(0), { $1.size / 4 > $1.compressedSize || $1.name.lowercased().hasSuffix(".xml") ? $0 &+ min($1.size, 1 << 40) : $0 }) > 256 << 20 { return "This document unpacks to more than 256 MB, so it was not read." }
        guard let body = try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string else { return nil }
        return body + (zip.map { OfficeXML.aroundBody($0) } ?? "")
    }
}
