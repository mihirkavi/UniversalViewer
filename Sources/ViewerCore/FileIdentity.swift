import Foundation
import UniformTypeIdentifiers

/// How a file is shown. Every file maps to one; `hex` is the fallback that can show anything.
public enum ViewerKind: String, Sendable, Codable, CaseIterable {
    case folder, text, table, image, pdf, media, archive, font, document, hex
}

public struct FileIdentity: Sendable, Codable, Equatable {
    public enum Evidence: String, Sendable, Codable { case signature, content, name, none }
    public let kind: ViewerKind
    /// IANA media type where one is known.
    public let mediaType: String
    public let typeName: String
    public let size: Int64
    /// What decided the type: the file's bytes, a text check, or only its name.
    public let evidence: Evidence
    /// The name claims a different type from the one in the bytes.
    public let nameMismatch: Bool
}

public enum FileIdentifier {
    public static let headLength = 4096

    public static func identify(_ url: URL) throws -> FileIdentity {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        let named = UTType(filenameExtension: url.pathExtension.lowercased())
        if values.isDirectory == true {
            // Some documents (iWork, RTFD) are stored as folders.
            let isDocument = ["pages", "numbers", "key", "rtfd"].contains(url.pathExtension.lowercased())
            return FileIdentity(kind: isDocument ? .document : .folder, mediaType: "inode/directory",
                                typeName: isDocument ? named?.localizedDescription ?? "Document" : "Folder",
                                size: 0, evidence: .content, nameMismatch: false)
        }
        // Reading a pipe or device could block forever.
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: headLength) ?? Data()
        return identify(head: head, named: named, ext: url.pathExtension.lowercased(),
                        size: Int64(values.fileSize ?? 0),
                        archive: { try? ZipArchive(url: url) })
    }

    static func identify(head: Data, named: UTType?, ext: String, size: Int64,
                         archive: () -> ZipArchive?) -> FileIdentity {
        func make(_ kind: ViewerKind, _ mime: String, _ name: String?, _ evidence: FileIdentity.Evidence,
                  mismatch: Bool = false) -> FileIdentity {
            FileIdentity(kind: kind, mediaType: mime, typeName: name ?? mime, size: size,
                         evidence: evidence, nameMismatch: mismatch)
        }
        if head.isEmpty { return make(.text, "application/x-empty", "Empty file", .content) }

        if let match = Signature.match(head) {
            if match.mediaType == "application/zip" {
                let (kind, mime, name) = refineZip(head: head, named: named, archive: archive())
                return make(kind, mime, name, .signature)
            }
            let type = UTType(mimeType: match.mediaType)
            let mismatch = isMismatch(named: named, detected: type, kind: match.kind)
            // A more specific name wins when it agrees (a camera RAW file is also a TIFF).
            if !mismatch, let named, let type, named.conforms(to: type) {
                return make(match.kind, named.preferredMIMEType ?? match.mediaType, named.localizedDescription, .signature)
            }
            return make(match.kind, match.mediaType, type?.localizedDescription ?? match.name, .signature, mismatch: mismatch)
        }

        if TextDecoder.looksLikeText(head) {
            let mime = named?.preferredMIMEType
            switch ext {
            case "csv": return make(.table, "text/csv", "CSV table", .content)
            case "tsv", "tab": return make(.table, "text/tab-separated-values", "TSV table", .content)
            // Shown as source: a rendered page could load remote content, and Quick Look draws some pages blank.
            case "html", "htm", "xhtml": return make(.text, mime ?? "text/html", named?.localizedDescription, .content)
            case "svg": return make(.image, "image/svg+xml", "SVG image", .content)
            case "ts", "mts", "cts": return make(.text, "text/plain", "TypeScript source", .content)
            default: break
            }
            // Text formats that Quick Look draws, such as 3D models, contacts and calendars.
            if let named, [UTType.threeDContent, .vCard, .calendarEvent].contains(where: named.conforms(to:)) {
                return make(.document, mime ?? "text/plain", named.localizedDescription, .content)
            }
            let textual = named.map { $0.conforms(to: .text) || $0.conforms(to: .json) || $0.conforms(to: .xml) } ?? false
            return make(.text, textual ? mime ?? "text/plain" : "text/plain",
                        textual ? named?.localizedDescription : "Plain text", .content)
        }

        // ".bin" and ".dat" are used for anything, so those names prove nothing.
        if let named, !named.isDynamic, !["bin", "dat"].contains(ext) {
            let mime = named.preferredMIMEType ?? "application/octet-stream"
            let table: [(UTType, ViewerKind)] = [
                (.image, .image), (.audiovisualContent, .media), (.font, .font),
                (.threeDContent, .document), (.compositeContent, .document),
                (.presentation, .document), (.spreadsheet, .document),
            ]
            if let hit = table.first(where: { named.conforms(to: $0.0) }) {
                return make(hit.1, mime, named.localizedDescription, .name)
            }
            return make(.hex, mime, named.localizedDescription, .name)
        }
        return make(.hex, "application/octet-stream", "Unknown binary data", .none)
    }

    private static func isMismatch(named: UTType?, detected: UTType?, kind: ViewerKind) -> Bool {
        guard let named, !named.isDynamic, let detected, !detected.isDynamic else { return false }
        if named.conforms(to: detected) || detected.conforms(to: named) { return false }
        // Containers such as MP4, QuickTime and Ogg share signatures, so only a different family counts.
        switch kind {
        case .media: return !named.conforms(to: .audiovisualContent)
        case .image: return true
        case .font: return !named.conforms(to: .font)
        case .document: return !named.conforms(to: .content)
        case .hex: return named.conforms(to: .content)
        default: return true
        }
    }

    /// Office, OpenDocument, EPUB and iWork files are all ZIP containers.
    private static func refineZip(head: Data, named: UTType?, archive: ZipArchive?) -> (ViewerKind, String, String?) {
        // OpenDocument and EPUB store their media type as the first, uncompressed entry.
        if head.has(Array("mimetype".utf8), at: 30), let length = head.integer(at: 22, bytes: 4), length < 128,
           let extra = head.integer(at: 28, bytes: 2),
           let raw = head.slice(at: 38 + Int(extra), length: Int(length)), let mime = String(data: raw, encoding: .ascii) {
            return (.document, mime, UTType(mimeType: mime)?.localizedDescription ?? named?.localizedDescription)
        }
        let names = archive?.entries.prefix(200).map(\.name) ?? []
        if names.contains("[Content_Types].xml") {
            let office = "application/vnd.openxmlformats-officedocument."
            for (folder, mime, name) in [("word/", "wordprocessingml.document", "Word document"),
                                         ("xl/", "spreadsheetml.sheet", "Excel workbook"),
                                         ("ppt/", "presentationml.presentation", "PowerPoint presentation")]
            where names.contains(where: { $0.hasPrefix(folder) }) {
                return (.document, office + mime, name)
            }
        }
        if let named, !named.isDynamic, !named.conforms(to: .archive),
           named.conforms(to: .content) || named.conforms(to: .compositeContent) || named.conforms(to: .threeDContent) {
            return (.document, named.preferredMIMEType ?? "application/zip", named.localizedDescription)
        }
        return (.archive, "application/zip", "ZIP archive")
    }
}
