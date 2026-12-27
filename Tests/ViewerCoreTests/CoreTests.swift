import Foundation
import Testing
@testable import ViewerCore

private func file(_ name: String, _ bytes: Data) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "uview-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: name)
    try bytes.write(to: url)
    return url
}

private func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8((v >> (8 * $0)) & 255) }) }

/// A ZIP with stored, empty entries.
private func zip(_ names: [String]) -> Data {
    var body = Data(), directory = Data()
    for name in names {
        let n = Data(name.utf8), offset = body.count
        body += [0x50, 0x4B, 3, 4] + le(20, 2) + Data(count: 20) + le(n.count, 2) + le(0, 2) + n
        directory += [0x50, 0x4B, 1, 2] + le(20, 2) + le(20, 2) + Data(count: 20) + le(n.count, 2) + Data(count: 12) + le(offset, 4) + n
    }
    let start = body.count
    return body + directory + [0x50, 0x4B, 5, 6] + le(0, 4) + le(names.count, 2) + le(names.count, 2)
        + le(directory.count, 4) + le(start, 4) + le(0, 2)
}

@Test func contentBeatsName() throws {
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0])
    let id = try FileIdentifier.identify(file("report.pdf", png))
    #expect(id.kind == .image && id.mediaType == "image/png" && id.nameMismatch)
    let honest = try FileIdentifier.identify(file("a.png", png))
    #expect(!honest.nameMismatch)
}

@Test(arguments: [("a.csv", "x,y\n1,2", ViewerKind.table), ("a.json", "{}", .text), ("Makefile", "all:\n", .text),
                  ("a.ts", "let a = 1", .text), ("a.svg", "<svg/>", .image), ("a.html", "<p>hi", .text),
                  ("empty.bin", "", .text)])
func textFiles(name: String, body: String, kind: ViewerKind) throws {
    #expect(try FileIdentifier.identify(file(name, Data(body.utf8))).kind == kind)
}

@Test func unknownBinaryFallsBackToHex() throws {
    let id = try FileIdentifier.identify(file("a.zzunknown", Data([0, 1, 2, 3, 200])))
    #expect(id.kind == .hex && id.evidence == .none)
    let bin = try FileIdentifier.identify(file("a.bin", Data([0, 1, 2, 3, 200])))
    #expect(bin.mediaType == "application/octet-stream")
}

@Test func officeFilesAreToldApartFromArchives() throws {
    #expect(try FileIdentifier.identify(file("noext", zip(["[Content_Types].xml", "word/document.xml"]))).mediaType.hasSuffix("wordprocessingml.document"))
    let plain = try FileIdentifier.identify(file("a.zip", zip(["one.txt", "dir/"])))
    #expect(plain.kind == .archive)
}

@Test func zipListsEntries() throws {
    let archive = try ZipArchive(data: zip(["one.txt", "dir/", "é.txt"]))
    #expect(archive.entries.map(\.name) == ["one.txt", "dir/", "é.txt"])
    #expect(archive.entries[1].isFolder && !archive.isTruncated)
}

@Test func damagedZipsNeverCrash() {
    let good = zip(["one.txt", "[Content_Types].xml", "word/a"])
    for cut in 0..<good.count { _ = try? ZipArchive(data: good.prefix(cut)) }
    for i in good.indices { var bad = good; bad[i] = 0xFF; _ = try? ZipArchive(data: bad) }
}

@Test func csvFollowsRFC4180() {
    let t = DelimitedTable(text: "a,b\r\n\"x, \"\"y\"\"\nz\",2\r\n,\r\n")
    #expect(t.rows == [["a", "b"], ["x, \"y\"\nz", "2"], ["", ""]])
    #expect(DelimitedTable(text: "a;b;c\n1;2;3").columnCount == 3)
    let cut = DelimitedTable(text: "1\n2\n3", maxRows: 2)
    #expect(cut.rows.count == 2 && cut.isTruncated)
}

@Test func textEncodings() {
    #expect(TextDecoder.decode(Data([0xEF, 0xBB, 0xBF, 0x41])).string == "A")
    #expect(TextDecoder.decode("héllo".data(using: .utf16)!).string == "héllo")
    #expect(TextDecoder.decode(Data([0x63, 0xE9])).string == "cé")
    let split = TextDecoder.decode(Data("aé".utf8.dropLast()), truncated: true)
    #expect(split.string == "a" && split.encodingName == "UTF-8")
}

@Test func hexRows() {
    let dump = HexDump(data: Data(0..<20))
    #expect(dump.rowCount == 2)
    #expect(dump.row(1).offset == "00000010" && dump.row(1).hex == "10 11 12 13")
    #expect(dump.row(5).hex == "")
}
