import Foundation
import Testing
@testable import ViewerCore

private func kinds(_ name: String, _ text: String) -> [String] {
    let units = Array(text.utf16)
    return SyntaxScanner(fileName: name)!.scan(text).map { "\($0.kind):" + String(decoding: units[$0.range], as: UTF16.self) }
}

@Test func syntaxFamilies() {
    #expect(kinds("a.swift", "let x = \"a\\\"b\" // é 1") == ["keyword:let", "string:\"a\\\"b\"", "comment:// é 1"])
    #expect(kinds("a.js", "u = `a\nb` + 0x1F /* c\n") == ["string:`a\nb`", "number:0x1F", "comment:/* c\n"])
    #expect(kinds("a.py", "def f(): '''x\ny''' # it's") == ["keyword:def", "string:'''x\ny'''", "comment:# it's"])
    #expect(kinds("a.rs", "fn f<'a>(x)") == ["keyword:fn"])
    #expect(kinds("a.sql", "SELECT 1 -- x") == ["keyword:SELECT", "number:1", "comment:-- x"])
    #expect(kinds("a.json", "{\"k\": true}") == ["string:\"k\"", "keyword:true"])
    #expect(kinds("a.html", "<a href=\"x\">it's</a><!-- c -->") == ["keyword:<a", "name:href", "string:\"x\"", "keyword:</a", "comment:<!-- c -->"])
    #expect(kinds("a.yml", "u: http://x.y/#z") == [])
    #expect(SyntaxScanner(fileName: "a.txt") == nil)
}

@Test func scannerSurvivesAnyText() {
    let hostile = ["\"\\", "'''", "/*", "<", "<!--", "\u{1F600}'\u{1F600}", "`\\", "#", "@", "0."]
    for name in ["a.swift", "a.js", "a.py", "a.html", "a.sql", "a.css"] { for a in hostile { for b in hostile {
        let text = a + b, tokens = SyntaxScanner(fileName: name)!.scan(text)
        #expect(tokens.allSatisfy { $0.range.upperBound <= text.utf16.count && !$0.range.isEmpty })
    } } }
}
