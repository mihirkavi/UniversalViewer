import Foundation

/// File signatures, following the WHATWG MIME Sniffing standard and each format's own specification.
struct Signature {
    let mediaType: String
    let name: String
    let kind: ViewerKind

    private static func s(_ text: String) -> [UInt8] { Array(text.utf8) }

    private static let table: [(offset: Int, bytes: [UInt8], Signature)] = [
        (0, s("%PDF-"), .init(mediaType: "application/pdf", name: "PDF document", kind: .pdf)),
        (0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], .init(mediaType: "image/png", name: "PNG image", kind: .image)),
        (0, [0xFF, 0xD8, 0xFF], .init(mediaType: "image/jpeg", name: "JPEG image", kind: .image)),
        (0, s("GIF87a"), .init(mediaType: "image/gif", name: "GIF image", kind: .image)),
        (0, s("GIF89a"), .init(mediaType: "image/gif", name: "GIF image", kind: .image)),
        (0, [0x49, 0x49, 0x2A, 0x00], .init(mediaType: "image/tiff", name: "TIFF image", kind: .image)),
        (0, [0x4D, 0x4D, 0x00, 0x2A], .init(mediaType: "image/tiff", name: "TIFF image", kind: .image)),
        (0, s("8BPS"), .init(mediaType: "image/vnd.adobe.photoshop", name: "Photoshop image", kind: .image)),
        (0, [0x00, 0x00, 0x01, 0x00], .init(mediaType: "image/vnd.microsoft.icon", name: "Icon", kind: .image)),
        (0, s("icns"), .init(mediaType: "image/icns", name: "Apple icon", kind: .image)),
        (0, [0xFF, 0x0A], .init(mediaType: "image/jxl", name: "JPEG XL image", kind: .image)),
        (0, [0, 0, 0, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A, 0x87, 0x0A], .init(mediaType: "image/jxl", name: "JPEG XL image", kind: .image)),
        (0, [0x50, 0x4B, 0x03, 0x04], .init(mediaType: "application/zip", name: "ZIP archive", kind: .archive)),
        (0, [0x50, 0x4B, 0x05, 0x06], .init(mediaType: "application/zip", name: "ZIP archive", kind: .archive)),
        (0, s("ID3"), .init(mediaType: "audio/mpeg", name: "MP3 audio", kind: .media)),
        (0, s("fLaC"), .init(mediaType: "audio/flac", name: "FLAC audio", kind: .media)),
        (0, s("caff"), .init(mediaType: "audio/x-caf", name: "Core Audio file", kind: .media)),
        (0, s("OggS"), .init(mediaType: "application/ogg", name: "Ogg media", kind: .media)),
        (0, [0x1A, 0x45, 0xDF, 0xA3], .init(mediaType: "video/matroska", name: "Matroska or WebM video", kind: .media)),
        (0, [0x00, 0x01, 0x00, 0x00, 0x00], .init(mediaType: "font/ttf", name: "TrueType font", kind: .font)),
        (0, s("OTTO"), .init(mediaType: "font/otf", name: "OpenType font", kind: .font)),
        (0, s("ttcf"), .init(mediaType: "font/collection", name: "Font collection", kind: .font)),
        (0, s("wOFF"), .init(mediaType: "font/woff", name: "WOFF font", kind: .font)),
        (0, s("wOF2"), .init(mediaType: "font/woff2", name: "WOFF2 font", kind: .font)),
        (0, s("{\\rtf"), .init(mediaType: "text/rtf", name: "Rich text", kind: .document)),
        (0, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], .init(mediaType: "application/x-ole-storage", name: "Legacy Office document", kind: .document)),
        (0, s("SQLite format 3\0"), .init(mediaType: "application/vnd.sqlite3", name: "SQLite database", kind: .hex)),
        (0, [0x1F, 0x8B], .init(mediaType: "application/gzip", name: "Gzip data", kind: .hex)),
        (0, s("BZh"), .init(mediaType: "application/x-bzip2", name: "Bzip2 data", kind: .hex)),
        (0, [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00], .init(mediaType: "application/x-xz", name: "XZ data", kind: .hex)),
        (0, [0x28, 0xB5, 0x2F, 0xFD], .init(mediaType: "application/zstd", name: "Zstandard data", kind: .hex)),
        (0, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], .init(mediaType: "application/x-7z-compressed", name: "7-Zip archive", kind: .hex)),
        (0, s("Rar!\u{1A}\u{07}"), .init(mediaType: "application/vnd.rar", name: "RAR archive", kind: .hex)),
        (0, [0xCF, 0xFA, 0xED, 0xFE], .init(mediaType: "application/x-mach-binary", name: "Mac program", kind: .hex)),
        (0, [0xCA, 0xFE, 0xBA, 0xBE], .init(mediaType: "application/x-mach-binary", name: "Universal Mac program or Java class", kind: .hex)),
        (0, [0x7F, 0x45, 0x4C, 0x46], .init(mediaType: "application/x-elf", name: "Linux program", kind: .hex)),
        (0, [0x00, 0x61, 0x73, 0x6D], .init(mediaType: "application/wasm", name: "WebAssembly module", kind: .hex)),
        (0, s("bplist"), .init(mediaType: "application/x-bplist", name: "Binary property list", kind: .hex)),
        (257, s("ustar"), .init(mediaType: "application/x-tar", name: "TAR archive", kind: .hex)),
    ]

    static func match(_ head: Data) -> Signature? {
        if let hit = table.first(where: { head.has($0.bytes, at: $0.offset) }) { return hit.2 }
        if head.has(s("RIFF")) {
            if head.has(s("WEBP"), at: 8) { return .init(mediaType: "image/webp", name: "WebP image", kind: .image) }
            if head.has(s("WAVE"), at: 8) { return .init(mediaType: "audio/vnd.wave", name: "WAVE audio", kind: .media) }
            if head.has(s("AVI "), at: 8) { return .init(mediaType: "video/vnd.avi", name: "AVI video", kind: .media) }
        }
        if head.has(s("FORM")), head.has(s("AIF"), at: 8) {
            return .init(mediaType: "audio/aiff", name: "AIFF audio", kind: .media)
        }
        // BMP's two letters also start ordinary words, so check its reserved zero bytes too.
        if head.has(s("BM")), head.has([0, 0, 0, 0], at: 6) {
            return .init(mediaType: "image/bmp", name: "BMP image", kind: .image)
        }
        // ISO base media files (ISO/IEC 14496-12) name their format after "ftyp".
        if head.has(s("ftyp"), at: 4), let raw = head.slice(at: 8, length: 4) {
            switch String(decoding: raw, as: UTF8.self) {
            case "heic", "heix", "heim", "heis", "hevc", "mif1", "msf1":
                return .init(mediaType: "image/heic", name: "HEIC image", kind: .image)
            case "avif", "avis": return .init(mediaType: "image/avif", name: "AVIF image", kind: .image)
            case "crx ": return .init(mediaType: "image/x-canon-cr3", name: "Canon RAW image", kind: .image)
            case "qt  ": return .init(mediaType: "video/quicktime", name: "QuickTime movie", kind: .media)
            case "M4A ", "M4B ": return .init(mediaType: "audio/mp4", name: "MPEG-4 audio", kind: .media)
            default: return .init(mediaType: "video/mp4", name: "MPEG-4 video", kind: .media)
            }
        }
        return nil
    }
}
