import Foundation
import ViewerCore
import ViewerReader

let usage = """
usage: uview FILE...                         what each file really is, as JSON
       uview find WORDS... [--in FOLDER]     find files by name, best match first
       uview read FILE [--offset N]          the file as text (documents and PDFs included)
       uview show FILE                       open it in the Universal Viewer app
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
    index.refresh()
    let hits = index.search(words.dropFirst().joined(separator: " "))
    hits.forEach { print($0.path) }
    exit(hits.isEmpty ? 1 : 0)
case "read":
    let offset = option("--offset").flatMap(Int64.init) ?? 0
    guard words.count == 2 else { fail(usage, 2) }
    do {
        let reading = try FileReader.read(URL(fileURLWithPath: words[1]), offset: offset)
        print(reading.text)
        if let next = reading.nextOffset { FileHandle.standardError.write(Data("more: --offset \(next)\n".utf8)) }
    } catch { fail(error.localizedDescription) }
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
