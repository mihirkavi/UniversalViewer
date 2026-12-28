import Foundation
import Testing
@testable import ViewerCore
@testable import ViewerReader

private func tree(_ files: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "uvtree-\(UUID().uuidString)")
    for (name, body) in files {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: url)
    }
    return root
}

@Test func findRanksExactNamesFirstAndSkipsMachineOutput() throws {
    let root = try tree(["a/My Lease.pdf": "", "lease": "", "b/lease.pdf": "", "node_modules/lease.js": "", ".hidden/lease": "", "Résumé.txt": ""])
    let index = FileIndex(root: root)
    index.refresh()
    #expect(index.search("lease").map { String($0.path.dropFirst(index.root.count + 1)) } == ["lease", "b/lease.pdf", "a/My Lease.pdf"])
    #expect(index.search("resume").count == 1)
    #expect(index.search("a lease pdf").count == 2)   // "a" is also a letter in "lease"
    #expect(index.search("nothing here").isEmpty && index.search(" ").isEmpty)
}

@Test func findSeesChangesAtOnce() throws {
    let root = try tree(["x/one.txt": ""])
    let index = FileIndex(root: root)
    index.refresh()
    try FileManager.default.createDirectory(at: root.appending(path: "x/new/deep"), withIntermediateDirectories: true)
    try Data().write(to: root.appending(path: "x/new/deep/two.txt"))
    index.refresh()
    #expect(index.search("two.txt").count == 1)
    try FileManager.default.removeItem(at: root.appending(path: "x"))
    index.refresh()
    #expect(index.search("txt").isEmpty)
}

@Test func readingInPartsLosesNothing() throws {
    let body = String(repeating: "aé€😀\n", count: 500)
    let url = try tree(["t.txt": body]).appending(path: "t.txt")
    for limit in [16, 17, 18, 19, 1000] {
        var whole = "", offset: Int64? = 0
        while let at = offset {
            let r = try FileReader.read(url, offset: at, limit: limit)
            whole += r.text
            offset = r.nextOffset
        }
        #expect(whole == body)
        var cut = "", next: Int64? = 0
        while let at = next { let s = FileReader.slice(body, offset: at, limit: limit); cut += s.0; next = s.1 }
        #expect(cut == body)
    }
}
