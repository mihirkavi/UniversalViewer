import AppKit
import Foundation
import Testing
@testable import ViewerCore
@testable import ViewerReader

private func fixture(_ name: String) -> URL { Bundle.module.resourceURL!.appending(path: "Fixtures/\(name)") }
private func temp(_ name: String, _ body: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "uvview-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try Data(body.utf8).write(to: url)
    return url
}
private func shape(_ url: URL) throws -> StructuredFile? { StructuredFile(url: url, identity: try FileIdentifier.identify(url)) }

@Test func excelKeepsWhatExcelMeans() throws {
    let file = try #require(try shape(fixture("fleet.xlsx")))
    #expect(file.tableNames == ["Fleet", "Old & gone"])
    let fleet = try #require(file.table(0))
    #expect(fleet.columns == ["Boat", "Launch day", "Ready & paid", "Price"])       // rich text joined, pronunciation left out
    #expect(fleet.rows.map(\.number) == [2, 5, 6])                                    // rows keep their place in the file
    #expect(fleet.rows[0].cells.map(\.exact) == ["Ospréy", "2026-12-27", "0.125", "1234567.891"])
    #expect(fleet.rows[0].cells.map(\.shown) == ["Ospréy", "2026-12-27", "13%", "$1,234,567.89"])
    #expect(fleet.rows[1].cells.map(\.exact) == ["two\nlines", "2026-12-27T14:30:00", "TRUE", "=SUM(D2:D4)"])
    #expect(fleet.rows[1].cells[1].shown == "2026-12-27 14:30")
    #expect(fleet.rows[2].cells.map(\.exact) == ["007", "", "#DIV/0!", "0.30000000000000004"])
    #expect(fleet.rows[2].cells[3].shown == "0.3")
    let notes = file.notes(.table).joined(separator: "|")
    for part in ["1 chart, 1 picture, comments", "Hidden in Excel: Old & gone", "1 formula has no saved result", "1 merged area"] { #expect(notes.contains(part)) }
    #expect(file.table(1)?.columns == ["A", "B", "C", "D", "E"])
}

@Test func numberFormats() {
    func show(_ code: String, _ n: String) -> String? { NumberFormat.custom(code)?.show(n) }
    #expect(show("0.00", "1.005") == "1.01" && show("#,##0", "-1234567.5") == "-1,234,568" && show("0.0%", "0.12345") == "12.3%")
    #expect(show("[$€-407] #,##0.00", "5") == "€5.00" && show("0\" kg\"", "7") == "7 kg" && show("0.00", "2") == "2.00")
    #expect(show("00000", "2134") == "02134" && show("0.0", "-0.04") == "0.0")
    for code in ["General", "@", "000-00-0000", "0.00E+00", "# ?/?", "#,##0,", "[<1]0;0.0"] { #expect(NumberFormat.custom(code) == nil, "\(code)") }
    func date(_ code: String, _ n: Double, _ mac: Bool = false) -> String? { NumberFormat.custom(code)?.date(n, from1904: mac) }
    #expect(date("yyyy-mm-dd", 1) == "1900-01-01" && date("d/m/yy", 61) == "1900-03-01" && date("mmm yy", 45351) == "2024-02-29")
    #expect(date("dd/mm/yyyy", 0, true) == "1904-01-01" && date("h:mm AM/PM", 0.75) == "18:00:00" && date("[h]:mm", 1.5) == "36:00:00")
    #expect(date("0.00", 5) == nil && date("yyyy", -1) == nil && date("yyyy", 1e12) == nil)
    #expect(date("yyyy-mm-dd", 60) == "1900-02-29" && date("yyyy-mm-dd", 59) == "1900-02-28")
    #expect(date("mm:ss.000", 0.5123 / 86_400) == "00:00:00.512" && date("h:mm", 46_383.604166666664) == "2026-12-27T14:30:00")
}

@Test func jsonKeepsOrderDigitsAndRepeats() throws {
    let source = #"{"z":1.10,"a":12345678901234567890,"z":[true,null,"\u00e9\ud83d\ude00\n"],"e":{}}"#
    let value = try #require(JSONText.parse(source))
    #expect(JSONText.write(value, indent: false).text == #"{"z":1.10,"a":12345678901234567890,"z":[true,null,"é😀\n"],"e":{}}"#)
    #expect(JSONText.parse(JSONText.write(value).text) == value)
    for bad in ["", "{", "[1,]", "{\"a\"}", "01", "+1", "\"\\x\"", "nul", "[1] 2", "\"a\nb\"", String(repeating: "[", count: 100_000)] { #expect(JSONText.parse(bad) == nil) }
    #expect(JSONText.parse("{\"a\":1}\n{\"a\":2}\n", lines: true) == .list([.record([.init("a", .number("1"))]), .record([.init("a", .number("2"))])]))
}

@Test func sameContentInEveryView() throws {
    let json = try temp("fleet.json", #"{"harbour":"Oban","boats":[{"name":"Osprey","berths":6},{"name":"Tern","fees":[1,2]}],"tags":["a","b"]}"#)
    let file = try #require(try shape(json))
    #expect(file.tableNames == ["boats", "tags"] && file.notes(.table) == ["Not in a table: harbour"])
    #expect(file.text(.table, sheet: 0).text == "--- boats ---\nname\tberths\tfees\nOsprey\t6\nTern\t\t[1,2]")
    #expect(file.text(.tree).text.contains("boats (2 items)\n  1 · Osprey (2 fields)\n    name: Osprey"))
    #expect(file.text(.document).text.hasPrefix("# fleet\n\n- **harbour:** Oban\n\n## boats"))

    let csv = try #require(try shape(temp("a.csv", "id,code,note\n1,007,\"a|b\"\n2,+5,\"x\ny\"\n")))
    #expect(csv.text(.json).text == "[\n  {\"id\": 1, \"code\": \"007\", \"note\": \"a|b\"},\n  {\"id\": 2, \"code\": \"+5\", \"note\": \"x\\ny\"}\n]")
    #expect(csv.text(.document).text.contains("a\\|b"))
    #expect(try shape(temp("n.csv", "1,2\n3,4\n"))?.table(0)?.columns == ["A", "B"]) // no names in the file

    let md = try #require(try shape(temp("n.md", "# Plan\nHello\n\n## Boats\n| Boat | Fee |\n|---|--:|\n| a\\|b | 5 |\n\n```\n# not a heading\n```\n")))
    #expect(md.tableNames == ["Boats"] && md.table(0)?.rows[0].number == 7 && md.table(0)?.rows[0].cells.map(\.exact) == ["a|b", "5"])
    #expect(md.text(.tree).text.hasPrefix("Plan (2 fields)\n  text: Hello\n  Boats (2 fields)"))
    #expect(try shape(temp("words.md", "just words"))?.views == [.document, .tree, .json])
}

@Test func agentsCanAskForViews() throws {
    let url = fixture("fleet.xlsx")
    let sheet = try FileReader.read(url, view: .json, sheet: "fleet")
    #expect(sheet.text.contains(#""Price": 1234567.891"#) && !sheet.text.contains("Notes <b>") && !sheet.notes.isEmpty)
    #expect(try FileReader.read(url, sheet: "2").text.contains("Notes <b>"))
    #expect(throws: FileReader.ViewError.self) { try FileReader.read(url, sheet: "Nope") }
    #expect(throws: FileReader.ViewError.self) { try FileReader.read(temp("a.txt", "hi"), view: .tree) }
    #expect(throws: FileReader.ViewError.self) { try FileReader.read(temp("bad.json", "{"), view: .tree) }
    #expect(try FileReader.read(temp("bad.json", "{")).text == "{") // still readable as it is
    var whole = "", at: Int64? = 0
    while let offset = at { let r = try FileReader.read(url, offset: offset, limit: 50, view: .json); whole += r.text; at = r.nextOffset }
    #expect(whole == (try FileReader.read(url, view: .json).text))
    #expect(ViewData.make(url, view: .table, sheet: 0) != nil && ViewData.make(url, view: .tree, sheet: 99) != nil)
}

@Test func damagedWorkbooksNeverCrash() throws {
    let good = try Data(contentsOf: fixture("fleet.xlsx")), url = try temp("x.xlsx", "")
    for i in stride(from: 0, to: good.count, by: 7) {
        var bad = good
        bad[i] ^= 0xFF
        try bad.write(to: url)
        if let book = Workbook(url: url) { for s in book.sheets.indices { _ = book.table(s) } }
    }
    let part = Array(#"<a x='1' y="&#x1F600;&bad;"><![CDATA[<b>]]>t&amp;</a><!-- c --><?p?><c r="A1"/>"#.utf8)
    for i in part.indices { for cut in [Data(part[..<i]), Data(part[i...])] {
        _ = XMLTokens.read(cut) { x in while x.next() != nil { _ = (x.text(), x.attribute("y"), x.cellReference()) } }
    } }
}

@Test func parallelPDFTextKeepsPageOrder() throws {
    let url = try temp("pages.pdf", ""), pages = 70
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    for n in 1...pages {
        pdf.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
        "This is the text of page number \(n)".draw(at: NSPoint(x: 20, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
        pdf.endPDFPage()
    }
    pdf.closePDF()
    let text = try FileReader.read(url).text
    #expect(text == (1...pages).map { "--- page \($0) of \(pages) ---\nThis is the text of page number \($0)\n" }.joined())
    #expect(try FileReader.read(url, limit: 16).nextOffset == 16)
}
