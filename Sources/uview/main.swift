import Foundation
import ViewerCore
import ViewerReader

let usage = """
usage: uview FILE...                         what each file really is, as JSON
       uview find WORDS... [--in FOLDER]     find files by name, best match first
       uview read FILE [--offset N] [--page N]   the file as text (documents, PDFs and scans included)
       uview read FILE --view document|table|tree|json [--sheet NAME]   Excel, CSV, JSON, Markdown
       uview view FILE [--view V] [--sheet N]   one view as data for a program, as JSON
       uview pages FILE                      the page sizes of a PDF, as JSON
       uview render FILE PAGE WIDTH          one PDF page as a PNG, on standard output
       uview show FILE                       open it in the Universal Viewer app
       uview prepare                         get text recognition ready (once, after installing)
       uview mcp                             serve these to AI agents over MCP (stdio)
"""

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var words = Array(CommandLine.arguments.dropFirst())
/// Removes `--name value` from the arguments and returns the value.
@MainActor func option(_ name: String) -> String? {
    guard let i = words.firstIndex(of: name) else { return nil }
    guard i + 1 < words.count else { fail(usage, 2) }
    defer { words.removeSubrange(i...(i + 1)) }
    return words[i + 1]
}

switch words.first {
case nil: fail(usage, 2)
case "--help", "-h": print(usage)
case "mcp": MCPServer().run()
case "find":
    let folder = option("--in") ?? NSHomeDirectory()
    let index = FileIndex(root: URL(fileURLWithPath: folder))
    guard index.isFolder else { fail("There is no folder at \(folder).", 2) }
    index.refresh()
    let hits = index.search(words.dropFirst().joined(separator: " "))
    hits.forEach { print($0.path) }
    exit(hits.isEmpty ? 1 : 0)
case "read":
    let offset = option("--offset").flatMap(Int64.init) ?? 0
    let page = option("--page").flatMap { Int($0) }
    let sheet = option("--sheet"), name = option("--view"), view = name.flatMap(FileView.init)
    guard words.count == 2, name == nil || view != nil else { fail(usage, 2) }
    do {
        let reading = try FileReader.read(URL(fileURLWithPath: words[1]), offset: offset, page: page, view: view, sheet: sheet)
        if !reading.notes.isEmpty { FileHandle.standardError.write(Data((reading.notes.joined(separator: "\n") + "\n").utf8)) }
        // No line break is added to a part, so that parts join up exactly.
        print(reading.text, terminator: reading.nextOffset == nil && !reading.text.hasSuffix("\n") ? "\n" : "")
        if let next = reading.nextOffset { FileHandle.standardError.write(Data("more: --offset \(next)\n".utf8)) }
    } catch { fail(error.localizedDescription) }
case "view":
    let sheet = option("--sheet").flatMap { Int($0) }, view = option("--view").flatMap(FileView.init)
    guard words.count == 2 else { fail(usage, 2) }
    guard let data = ViewData.make(URL(fileURLWithPath: words[1]), view: view, sheet: sheet) else { fail("This file has no other views.") }
    FileHandle.standardOutput.write(data)
case "prepare": FileReader.prepare()
case "pages":
    guard words.count == 2 else { fail(usage, 2) }
    guard let sizes = FileReader.pdfPageSizes(URL(fileURLWithPath: words[1])) else { fail("This PDF is damaged or needs a password.") }
    print(String(decoding: try JSONEncoder().encode(sizes), as: UTF8.self))
case "render":
    guard words.count == 4, let page = Int(words[2]), let width = Int(words[3]) else { fail(usage, 2) }
    guard let png = FileReader.pdfPage(URL(fileURLWithPath: words[1]), page: page, width: width) else { fail("That page could not be drawn.") }
    FileHandle.standardOutput.write(png)
case "show":
    guard words.count == 2 else { fail(usage, 2) }
    if let problem = showInApp(words[1]) { fail(problem) }
default:
    struct Line: Encodable { let path: String; let identity: FileIdentity?; let error: String? }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var failed = false
    for path in words {
        let line: Line
        do { line = Line(path: path, identity: try FileIdentifier.identify(URL(fileURLWithPath: path)), error: nil) }
        catch { failed = true; line = Line(path: path, identity: nil, error: error.localizedDescription) }
        print(String(decoding: try encoder.encode(line), as: UTF8.self))
    }
    exit(failed ? 1 : 0)
}
