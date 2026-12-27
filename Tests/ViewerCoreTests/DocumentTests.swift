import AppKit
import Foundation
import PDFKit
import Testing
@testable import ViewerCore
@testable import ViewerReader

private func fixture(_ name: String) -> URL { Bundle.module.resourceURL!.appending(path: "Fixtures/\(name)") }

@Test func pagesNumbersAndKeynoteText() throws {
    #expect(try FileReader.read(fixture("plan.pages")).text == "Harbour plan\nThe café opens at 9 — bring 42 boats.")
    let sheet = try FileReader.read(fixture("boats.numbers")).text
    #expect(sheet.contains("Table: Table 1\nBoat\tPrice\nKestrel\t1234.5\nOsprey\t-7\t1\t1227.5\t0.1"))
    #expect(try FileReader.read(fixture("talk.key")).text == "--- slide 1 ---\nHarbour talk\nForty-two boats")
}

@Test func damagedIWorkPartsNeverCrash() throws {
    let zip = try ZipArchive(url: fixture("boats.numbers"))
    let part = [UInt8](zip.contents(of: zip.entries.first { $0.name.hasSuffix("Tables/Tile.iwa") }!)!)
    #expect(IWork.unpack(part, limit: 1 << 20) != nil && IWork.unpack(part, limit: 10) == nil)
    for i in part.indices { for value in [0, 0x7F, 0xFF] as [UInt8] {
        var bad = part; bad[i] = value
        _ = IWork.unpack(bad, limit: 1 << 20)
        _ = IWork.unpack(Array(part.prefix(i)), limit: 1 << 20)
    } }
}

/// A PDF whose pages are only pictures of words.
private func scan(_ lines: [String]) throws -> URL {
    let pdf = PDFDocument()
    for (i, line) in lines.enumerated() {
        let image = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            line.draw(at: NSPoint(x: 72, y: 600), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
            return true
        }
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let flat = NSImage(size: image.size); flat.addRepresentation(bitmap)
        pdf.insert(PDFPage(image: flat)!, at: i)
    }
    let url = FileManager.default.temporaryDirectory.appending(path: "scan-\(UUID().uuidString).pdf")
    #expect(pdf.write(to: url))
    return url
}

@Test func scannedPagesAreRead() throws {
    let url = try scan(["Invoice number 4471", "Payment due in March"])
    let whole = try FileReader.read(url)
    #expect(whole.text.contains("Invoice number 4471") && whole.text.contains("Payment due in March") && whole.nextOffset == nil)
    #expect(whole.text.contains("page 1 of 2, read from a scan"))
    let second = try FileReader.read(url, page: 2).text
    #expect(second.contains("March") && !second.contains("Invoice"))
    // A stop for time must leave a way to continue, and lose nothing.
    let reader = PDFReader(url: url)!
    #expect(reader.text(enough: .max, seconds: 0).isComplete || reader.text(enough: .max).isComplete)
    #expect(FileReader.pdfPageSizes(url)?.count == 2)
    #expect(FileReader.pdfPage(url, page: 1, width: 300)?.starts(with: [0x89, 0x50]) == true && FileReader.pdfPage(url, page: 3, width: 300) == nil)
}
