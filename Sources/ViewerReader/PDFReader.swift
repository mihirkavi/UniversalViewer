import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Text and pictures of PDF pages. Pages without a text layer are read with macOS text recognition, on this Mac.
/// Page text is kept in memory, so carrying on through a long scan does not start again.
final class PDFReader: @unchecked Sendable {
    let pageCount: Int
    let isLocked: Bool
    private let document: PDFDocument, url: URL
    private let lock = NSLock()
    private var texts: [Int: (text: String, scanned: Bool)] = [:]

    init?(url: URL) {
        guard let document = PDFDocument(url: url) else { return nil }
        self.document = document
        self.url = url
        pageCount = document.pageCount
        isLocked = document.isLocked
    }

    var sizes: [[Double]] {
        lock.withLock { (0..<pageCount).map { i in document.page(at: i).map { let s = Self.size($0); return [s.width, s.height] } ?? [612, 792] } }
    }

    func text(page: Int) -> String {
        lock.withLock { read([page]); return label(page) }
    }

    /// Pages from the start until there are `enough` bytes or `seconds` have passed. `isComplete` means the last page was reached.
    func text(enough: Int, seconds: Double = 8) -> (text: String, isComplete: Bool) {
        lock.withLock {
            let clock = ContinuousClock(), stop = clock.now + .seconds(seconds)
            var text = "", page = 0, typed: [Int: String] = [:], batch = Self.workers * 3
            var helpers: [PDFDocument] = [] // only for this call, so they don't stay in memory
            while page < pageCount {
                if texts[page] == nil {
                    if page > 0, clock.now > stop { return (text, false) }
                    if typed[page] == nil {
                        if helpers.isEmpty { helpers = (0..<min(Self.workers, pageCount - page)).compactMap { _ in PDFDocument(url: url) } }
                        typed = Self.typedText(Array(page..<min(page + batch, pageCount)), helpers)
                        batch = min(batch * 2, 48) // a short answer should not cost a long read
                    }
                    read(Array(page..<min(page + 3, pageCount)), typed) // three at a time keeps memory low
                }
                text += label(page)
                page += 1
                if text.utf8.count > enough { return (text, page == pageCount) }
            }
            return (text, true)
        }
    }

    func png(page: Int, width: Int) -> Data? {
        guard let image = lock.withLock({ document.page(at: page).flatMap { Self.draw($0, width: width, gray: false) } }) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }

    private func label(_ page: Int) -> String {
        let (text, scanned) = texts[page] ?? ("", false)
        return "--- page \(page + 1) of \(pageCount)\(scanned ? ", read from a scan" : "") ---\n\(text)\n"
    }

    private static let workers = 4

    /// The text layer of several pages at once. Each thread has its own copy of the document, because PDFKit's can't be shared.
    private static func typedText(_ pages: [Int], _ documents: [PDFDocument]) -> [Int: String] {
        let lock = NSLock()
        nonisolated(unsafe) var found: [Int: String] = [:]
        nonisolated(unsafe) let documents = documents
        DispatchQueue.concurrentPerform(iterations: documents.count) { worker in
            for i in stride(from: worker, to: pages.count, by: documents.count) {
                let text = autoreleasepool { documents[worker].page(at: pages[i])?.string ?? "" }
                lock.withLock { found[pages[i]] = text }
            }
        }
        return found
    }

    private func read(_ pages: [Int], _ typed: [Int: String] = [:]) {
        var scans: [(Int, CGImage)] = []
        for n in pages where texts[n] == nil {
            guard let page = document.page(at: n) else { continue }
            let text = typed[n] ?? page.string ?? ""
            texts[n] = (text, false)
            // A few characters on a page are often just a stamp or number over a scan.
            if text.unicodeScalars.lazy.filter({ !$0.properties.isWhitespace }).prefix(16).count < 16, let image = Self.draw(page, width: 1800, gray: true) { scans.append((n, image)) }
        }
        guard !scans.isEmpty else { return }
        let work = scans
        let results = NSLock()
        nonisolated(unsafe) var found: [Int: String] = [:]
        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let text = Self.recognize(work[i].1)
            results.withLock { found[work[i].0] = text }
        }
        for (n, text) in found where text.count > (texts[n]?.text.count ?? 0) { texts[n] = (text, true) }
    }

    /// macOS builds its recognition model the first time each new program uses it, which can take most of a minute.
    /// Running this once after installing means no reader ever waits for it.
    static func prepare() {
        let context = CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        "Ready to read".draw(at: NSPoint(x: 20, y: 30), withAttributes: [.font: NSFont.systemFont(ofSize: 36)])
        _ = recognize(context.makeImage()!)
    }

    private static func recognize(_ image: CGImage) -> String {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
    }

    private static func size(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private static func draw(_ page: PDFPage, width: Int, gray: Bool) -> CGImage? {
        let size = size(page)
        guard size.width > 0, size.height > 0 else { return nil }
        // Very long pages are drawn smaller, so that no page needs more than 6,000 pixels a side.
        let scale = min(CGFloat(width) / size.width, 6000 / size.height, 6000 / size.width)
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
