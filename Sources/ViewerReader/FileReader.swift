import AppKit
import ImageIO
import PDFKit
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
    }

    public static let defaultLimit = 64 * 1024
    public static let maxLimit = 1024 * 1024

    /// `offset` and `limit` are bytes: of the file for plain text and binary data, of the extracted text for documents.
    public static func read(_ url: URL, offset: Int64 = 0, limit: Int = defaultLimit) throws -> Reading {
        let id = try FileIdentifier.identify(url)
        let offset = max(0, offset), limit = min(max(16, limit), maxLimit)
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
            if let pdf = PDFDocument(url: url) {
                if pdf.isLocked { return extracted("This PDF needs a password.") }
                let text = pdfText(pdf, enough: Int(clamping: offset) + limit)
                return extracted(text.isEmpty ? "This PDF has no text layer (\(pdf.pageCount) pages). It is probably a scan." : text)
            }
        case .archive:
            if let zip = try? ZipArchive(url: url) {
                return extracted(zip.entries.map { "\($0.size)\t\($0.name)" }.joined(separator: "\n"))
            }
        case .document:
            if let text = officeText(url, id) { return extracted(text) }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                return extracted("No text could be read from this document.")
            }
            if id.evidence == .content { return try plainText(url, id, offset, limit) }
        case .media, .font, .hex: break
        }
        return try hex(url, id, offset, limit)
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
        return Reading(identity: id, text: TextDecoder.decode(Data(data)).string, picture: nil,
                       nextOffset: more ? offset + Int64(data.count) : nil)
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

    private static func pdfText(_ pdf: PDFDocument, enough: Int) -> String {
        var text = "", hasText = false
        for i in 0..<pdf.pageCount {
            let page = pdf.page(at: i)?.string ?? ""
            hasText = hasText || !page.allSatisfy(\.isWhitespace)
            text += "--- page \(i + 1) of \(pdf.pageCount) ---\n\(page)\n"
            if text.utf8.count > enough { return text } // later pages are read when they are asked for
        }
        return hasText ? text : ""
    }

    private static func officeText(_ url: URL, _ id: FileIdentity) -> String? {
        if id.mediaType.hasSuffix("spreadsheetml.sheet") { return OfficeXML.workbook(url) }
        if id.mediaType.hasSuffix("presentationml.presentation") { return OfficeXML.slides(url) }
        let types: [String: NSAttributedString.DocumentType] = [
            "docx": .officeOpenXML, "docm": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "rtfd": .rtfd, "odt": .openDocument]
        let named = types[url.pathExtension.lowercased()]
        guard let type = id.mediaType.hasSuffix("wordprocessingml.document") ? .officeOpenXML : id.mediaType == "text/rtf" ? .rtf : named
        else { return nil }
        return try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string
    }
}
