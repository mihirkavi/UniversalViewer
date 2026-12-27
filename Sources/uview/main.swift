import Foundation
import ViewerCore

// uview FILE...  prints one JSON object per file: what it is and how the app would show it.
struct Line: Encodable { let path: String; let identity: FileIdentity?; let error: String? }

let paths = CommandLine.arguments.dropFirst()
guard !paths.isEmpty, paths.first != "--help" else {
    print("usage: uview FILE...\nPrints one JSON object per file with its real type, media type and viewer.")
    exit(paths.isEmpty ? 2 : 0)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
var failed = false
for path in paths {
    let line: Line
    do { line = Line(path: path, identity: try FileIdentifier.identify(URL(fileURLWithPath: path)), error: nil) }
    catch { failed = true; line = Line(path: path, identity: nil, error: error.localizedDescription) }
    print(String(decoding: try encoder.encode(line), as: UTF8.self))
}
exit(failed ? 1 : 0)
