import Foundation
import Testing
import zlib
@testable import ViewerCore
@testable import ViewerReader

/// Every case here was a wrong answer or a way to use up memory, found in review.

private func number(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8((v >> (8 * $0)) & 255) }) }
private func zip(_ files: [(String, String)], breaking: String? = nil) -> Data {
    var out = Data(), directory = Data()
    for (name, body) in files {
        let data = Data(body.utf8), at = out.count
        let sum = Int(data.withUnsafeBytes { crc32_z(0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) ^ (name == breaking ? 1 : 0)
        let common = number(0, 2) + number(0, 2) + number(0, 4) + number(sum, 4) + number(data.count, 4) + number(data.count, 4) + number(name.utf8.count, 2)
        out += Data([0x50, 0x4B, 3, 4]) + number(20, 2) + common + number(0, 2) + Data(name.utf8) + data
        directory += Data([0x50, 0x4B, 1, 2]) + number(20, 2) + number(20, 2) + common + number(0, 12) + number(at, 4) + Data(name.utf8)
    }
    return out + directory + Data([0x50, 0x4B, 5, 6]) + number(0, 4) + number(files.count, 2) + number(files.count, 2) + number(directory.count, 4) + number(out.count, 4) + number(0, 2)
}
private func save(_ name: String, _ data: Data) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "uvhostile-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try data.write(to: url)
    return url
}
private func workbook(_ rows: String, shared: String = "", target: String = "worksheets/sheet1.xml", end: String = "</sheetData></worksheet>", breaking: String? = nil) throws -> URL {
    let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
    return try save("w.xlsx", zip([("[Content_Types].xml", "<Types/>"),
        ("xl/workbook.xml", #"<workbook><sheets><sheet name="A" sheetId="1" r:id="r1"/></sheets></workbook>"#),
        ("xl/_rels/workbook.xml.rels", #"<R><Relationship Id="r1" Type="http://x/worksheet" Target="\#(target)"/></R>"#),
        ("xl/sharedStrings.xml", "<sst>\(shared)</sst>"), (path, "<worksheet><sheetData>" + rows + end)], breaking: breaking))
}
private func v(_ s: String) -> String { "<c><v>\(s)</v></c>" }

@Test func longNumbersKeepEveryDigit() throws {
    let all = ["4111111111111111", "12345678901234567", "12345678901234567890", "0.12345678901234568", "12345678901234.56", "-0.1234567890123456789"]
    let text = try FileReader.read(workbook(all.map { "<row>\(v($0))</row>" }.joined())).text
    #expect(text == "--- A ---\n" + all.joined(separator: "\n"))
    #expect(try FileReader.read(workbook("<row>\(v("0.10000000000000001"))</row>")).text.hasSuffix("\n0.1")) // the same number, shorter
}

@Test func headersStayAsWritten() throws {
    func t(_ s: String) -> String { s.isEmpty ? "<c/>" : "<c t=\"str\"><v>\(s)</v></c>" }
    let url = try workbook("<row>\(t("alpha"))\(t(""))\(t("g"))\(t("g"))</row><row r=\"4\">\(v("1"))\(v("2"))\(v("3"))\(t("a_x000D_b"))</row>")
    let table = try FileReader.read(url), json = try FileReader.read(url, view: .json)
    #expect(table.text == "--- A ---\nalpha\t\tg\tg\n1\t2\t3\ta ↵ b" && table.notes == ["Blank rows are left out"])
    #expect(json.text.contains(#""g (2)""#) && json.notes.contains { $0.hasPrefix("2 columns have names made up here") })
}

@Test func damageIsReported() throws {
    #expect(try FileReader.read(workbook("<row>\(v("1"))</row><row><c", end: "")).notes.contains { $0.contains("damaged") })
    #expect(try FileReader.read(workbook("<row>\(v("1"))</row>", breaking: "xl/worksheets/sheet1.xml")).notes.contains { $0.contains("damaged") })
    #expect(try FileReader.read(workbook("<row><c t=\"s\"><v>5</v></c></row>")).notes.contains { $0.contains("missing or damaged") })
    #expect(try FileReader.read(workbook("<row>\(v("1"))</row>", target: "/xl/odd/one.xml")).text == "--- A ---\n1")
}

@Test func smallFilesCannotAskForEndlessWork() throws {
    let clock = ContinuousClock(), start = clock.now
    let wide = try workbook("<row><c r=\"XFD1\"><v>1</v></c></row>" + String(repeating: "<row>\(v("1"))</row>", count: 20_000))
    let long = try workbook(String(repeating: "<row><c t=\"s\"><v>0</v></c></row>", count: 3000), shared: "<si><t>\(String(repeating: "A", count: 1 << 20))</t></si>")
    let same = try workbook("<row>" + String(repeating: "<c t=\"str\"><v>x</v></c>", count: 16_000) + "</row><row>" + String(repeating: v("1"), count: 16_000) + "</row>")
    for url in [wide, long, same] { for view in FileView.allCases { #expect(try FileReader.read(url, view: view).text.utf8.count <= FileReader.defaultLimit) } }
    let keys = try save("k.json", Data(("[" + (0..<20_000).map { "{\"k\($0)\":1}" }.joined(separator: ",") + "]").utf8))
    for view in [FileView.document, .tree, .json] { #expect(try FileReader.read(keys, view: view).nextOffset != nil) }
    let spaces = try save("s.md", Data(("# a" + String(repeating: " ", count: 100_000) + "b\n# c ##\n").utf8))
    #expect(try FileReader.read(spaces, view: .tree, sheet: nil).text.hasPrefix("a "))
    #expect(clock.now - start < .seconds(60))
}

@Test func readingOnThroughABoundedViewLosesNothing() throws {
    let url = try workbook((1...60_000).map { "<row>\(v("\($0)"))\(v("\($0 * 7)"))\(v("\($0 * 13)"))</row>" }.joined())
    var parts: [String] = [], at: Int64? = 0
    while let offset = at { let r = try FileReader.read(url, offset: offset, limit: 200_000, view: .table); parts.append(r.text); at = r.nextOffset }
    #expect(parts.count > 5 && parts.joined() == "--- A ---\n" + (1...60_000).map { "\($0)\t\($0 * 7)\t\($0 * 13)" }.joined(separator: "\n"))
}

private func manySheets(_ n: Int, _ rows: String) throws -> URL {
    try save("many.xlsx", zip([("[Content_Types].xml", "<Types/>"),
        ("xl/workbook.xml", "<workbook><sheets>" + (1...n).map { "<sheet name=\"S\($0)\" r:id=\"r1\"/>" }.joined() + "</sheets></workbook>"),
        ("xl/_rels/workbook.xml.rels", #"<R><Relationship Id="r1" Type="x/worksheet" Target="worksheets/s.xml"/></R>"#),
        ("xl/worksheets/s.xml", "<worksheet><sheetData>\(rows)</sheetData></worksheet>")]))
}

/// However far a view is written, it is the start of the full one: nothing after the cut may look like content.
@Test func everyCutViewIsTheStartOfTheFullOne() throws {
    let row = "<row>" + (1...40).map { "<c t=\"str\"><v>w\($0)</v></c>" }.joined() + "</row>", url = try manySheets(12, row + String(repeating: row, count: 6))
    let json = try save("n.json", Data((#"{"a":[[1,2],[{"b":"é"},{"b":[3,4]}]],"c":{"d":[5,6,{"e":7}]},"f":[{"g":1},{"g":2}]}"#).utf8))
    for (file, step) in [(url, 997), (json, 1)] {
        let shape = try #require(StructuredFile(url: file, identity: FileIdentifier.identify(file)))
        for view in FileView.allCases {
            let full = shape.text(view).text
            for limit in stride(from: 0, to: full.utf8.count, by: step) {
                let part = shape.text(view, limit: limit)
                #expect(full.utf8.starts(with: part.text.utf8) && (part.isCut || part.text == full) && (!part.isCut || part.text.utf8.count > limit), "\(view) at \(limit)")
            }
        }
    }
}

@Test func aWorkbookHasOneLimitForAllItsSheets() throws {
    let url = try manySheets(40, String(repeating: "<row>" + String(repeating: v("1"), count: 1000) + "</row>", count: 400))
    let first = try FileReader.read(url)
    #expect(first.notes.contains { $0.hasPrefix("S40: Not read") } && !first.notes.contains { $0.hasPrefix("S1: Not read") })
    #expect(try FileReader.read(url, sheet: "S40").text.hasPrefix("--- S40 ---\n1\t1")) // asked for alone, it is read
    let book = try #require(Workbook(url: url)), other = try #require(Workbook(url: url))
    _ = other.table(20) // reading one sheet first must not change what a full read holds
    #expect((0..<40).map { book.table($0, amongAll: true).table.rows.count } == (0..<40).map { other.table($0, amongAll: true).table.rows.count })
}

@Test func millionsOfTinyValuesAreRefusedOrCut() throws {
    let json = try save("ones.json", Data(("[" + String(repeating: "1,", count: 3_100_000) + "1]").utf8))
    #expect(throws: FileReader.ViewError.self) { try FileReader.read(json, view: .json) }
    #expect(try FileReader.read(json).text.hasPrefix("[1,1")) // still readable as it is
    #expect(DelimitedTable(text: String(repeating: ",", count: 5000), maxCells: 1000).isTruncated)
}

@Test func moreOddities() throws {
    #expect(try FileReader.read(workbook("<row r=\"5\"><c r=\"B5\"><v>2</v></c><c r=\"A5\"><v>1</v></c></row>")).text == "--- A ---\n1\t2")
    #expect(try FileReader.read(workbook("<row r=\"5\">\(v("1"))</row>")).notes == ["Blank rows are left out"])
    let bad = try save("p.pptx", zip([("[Content_Types].xml", "<Types/>"), ("", "x"), ("ppt/presentation.xml", #"<p><sldId r:id="a"/></p>"#),
        ("ppt/_rels/presentation.xml.rels", #"<R><Relationship Id="a" Target="/"/></R>"#)]))
    #expect(try !FileReader.read(bad).text.isEmpty)
    let link = FileManager.default.temporaryDirectory.appending(path: "moved-\(UUID().uuidString)")
    let one = try save("one.txt", Data()).deletingLastPathComponent(), two = try save("two.txt", Data()).deletingLastPathComponent()
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: one)
    let before = FileIndex.real(link.path)
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: two)
    #expect(before != FileIndex.real(link.path) && FileIndex.real(link.path) == FileIndex.real(two.path))
}

@Test func slidesFollowTheDeck() throws {
    func slide(_ s: String, _ more: String = "") -> String { "<p:sld \(more)><a:p><a:t>\(s)</a:t></a:p></p:sld>" }
    let url = try save("d.pptx", zip([("[Content_Types].xml", "<Types/>"),
        ("ppt/presentation.xml", #"<p><sldIdLst><sldId id="1" r:id="b"/><sldId id="2" r:id="a"/></sldIdLst></p>"#),
        ("ppt/_rels/presentation.xml.rels", #"<R><Relationship Id="a" Target="slides/slide1.xml"/><Relationship Id="b" Target="slides/slide2.xml"/></R>"#),
        ("ppt/slides/slide1.xml", slide("one", "show=\"0\"")), ("ppt/slides/slide2.xml", slide("two")),
        ("ppt/slides/_rels/slide2.xml.rels", #"<R><Relationship Id="n" Type="x/notesSlide" Target="../notesSlides/n.xml"/></R>"#), ("ppt/notesSlides/n.xml", "<p:sld><a:p><a:t>4200</a:t></a:p><a:p><a:fld type=\"slidenum\"><a:t>1</a:t></a:fld></a:p></p:sld>")]))
    #expect(try FileReader.read(url).text == "--- slide 1 ---\ntwo\nNotes: 4200\n--- slide 2, hidden ---\none")
}

@Test func oneBadByteDoesNotGarbleText() throws {
    let body = String(repeating: "línea café\n", count: 50)
    var bad = Data(body.utf8); bad[30] = 0xFF
    let broken = try FileReader.read(save("b.txt", bad)), middle = try FileReader.read(save("m.txt", Data("éé café".utf8)), offset: 1)
    #expect(broken.text.contains("línea café") && broken.notes.count == 1 && middle.text == "é café" && middle.notes.isEmpty)
    let old = try FileReader.read(save("o.txt", Data([0x93, 0x61, 0xE9, 0x94])))
    #expect(old.text == "“aé”" && old.notes.first?.contains("Windows-1252") == true)
}

@Test func searchIsNeverStale() throws {
    let root = try save("aaa.txt", Data()).deletingLastPathComponent().resolvingSymlinksInPath(), files = FileManager.default
    let index = FileIndex(root: root)
    func finds(_ s: String) -> Bool { index.refresh(); return !index.search(s).isEmpty }
    #expect(finds("aaa"))
    var info = stat(); stat(root.path, &info)
    try Data().write(to: root.appending(path: "bbb.txt"))
    var times = [timeval(tv_sec: info.st_atimespec.tv_sec, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
    utimes(root.path, &times)
    #expect(finds("bbb"))
    try files.createDirectory(at: root.appending(path: "shut"), withIntermediateDirectories: false)
    try Data().write(to: root.appending(path: "shut/ccc.txt"))
    chmod(root.appending(path: "shut").path, 0)
    #expect(!finds("ccc"))
    chmod(root.appending(path: "shut").path, 0o755)
    #expect(finds("ccc"))
    let link = root.deletingLastPathComponent().appending(path: "link-\(UUID().uuidString)")
    try files.createSymbolicLink(at: link, withDestinationURL: root)
    let linked = FileIndex(root: link); linked.refresh()
    #expect(linked.search("aaa").count == 1 && !FileIndex(root: root.appending(path: "none")).isFolder)
    for i in 0..<400 { try Data().write(to: root.appending(path: "r\(i) note.txt")); }
    let newest = root.appending(path: "shut/a much longer name for a note.txt"); try Data().write(to: newest)
    utimes(newest.path, [timeval(tv_sec: 4_000_000_000, tv_usec: 0), timeval(tv_sec: 4_000_000_000, tv_usec: 0)])
    index.refresh()
    let found = index.matches("note", limit: 20)
    #expect(found.total == 401 && found.hits.first?.path == FileIndex.real(newest.path))
}
