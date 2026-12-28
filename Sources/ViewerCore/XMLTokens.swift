import Foundation

/// Walks through XML without building anything, so that sheets with millions of cells open quickly.
/// Reads only elements, attributes and text: no DTDs, no entities beyond the five standard ones and character numbers.
package struct XMLTokens {
    package enum Kind { case start, end, text }
    private let b: UnsafeBufferPointer<UInt8>
    private var i = 0
    private var name = 0..<0, attributes = 0..<0, words = 0..<0, isRaw = false, owesEnd = false

    /// Runs `body` over the document. Returns nil for an encoding other than UTF-8 or UTF-16.
    package static func read<T>(_ data: Data, _ body: (inout XMLTokens) -> T) -> T? {
        var data = data
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { return nil }
            data = Data(text.utf8)
        }
        return data.withUnsafeBytes { raw in
            var tokens = XMLTokens(b: raw.bindMemory(to: UInt8.self))
            return body(&tokens)
        }
    }
    private init(b: UnsafeBufferPointer<UInt8>) { self.b = b }

    package mutating func next() -> Kind? {
        if owesEnd { owesEnd = false; return .end } // <a/> is a start and an end
        while i < b.count {
            if b[i] != 60 {
                let from = i
                i = find(60, from: i)
                (words, isRaw) = (from..<i, false)
                return .text
            }
            if has("<!--") { skip(past: "-->"); continue }
            if has("<![CDATA[") {
                let from = i + 9
                skip(past: "]]>")
                (words, isRaw) = (from..<max(from, i - 3), true)
                return .text
            }
            if has("<?") { skip(past: "?>"); continue }
            if has("<!") { skip(past: ">"); continue }
            let isEnd = i + 1 < b.count && b[i + 1] == 47
            var j = i + (isEnd ? 2 : 1), from = j
            while j < b.count, b[j] > 32, b[j] != 62, b[j] != 47 { if b[j] == 58 { from = j + 1 }; j += 1 } // drop a namespace prefix
            name = min(from, j)..<j
            let start = j
            var quote: UInt8 = 0
            while j < b.count, quote != 0 || b[j] != 62 {
                if quote != 0 { if b[j] == quote { quote = 0 } } else if b[j] == 34 || b[j] == 39 { quote = b[j] }
                j += 1
            }
            attributes = start..<j
            i = min(b.count, j + 1)
            if isEnd { return .end }
            owesEnd = j > start && j <= b.count && b[j - 1] == 47
            return .start
        }
        return nil
    }

    /// Skips to the end of the element just started.
    package mutating func skipElement() {
        var depth = 1
        while depth > 0, let kind = next() { if kind == .start { depth += 1 } else if kind == .end { depth -= 1 } }
    }

    package func isNamed(_ s: StaticString) -> Bool {
        name.count == s.utf8CodeUnitCount && memcmp(b.baseAddress! + name.lowerBound, s.utf8Start, name.count) == 0
    }

    /// An attribute by its name without a prefix, or with one to tell apart `id` and `r:id`.
    package func attribute(_ wanted: StaticString) -> String? { range(wanted).map { decode($0) } }

    /// A cell reference such as BC12, as a column counted from 0 and a row counted from 1.
    package func cellReference() -> (column: Int, row: Int)? {
        guard let r = range("r") else { return nil }
        var column = 0, row = 0
        for k in r {
            if (65...90).contains(b[k]), column < 100_000 { column = column * 26 + Int(b[k]) - 64 }
            else if (48...57).contains(b[k]), row < 100_000_000 { row = row * 10 + Int(b[k]) - 48 } else { return nil }
        }
        return column > 0 ? (column - 1, row) : nil
    }

    private func range(_ wanted: StaticString) -> Range<Int>? {
        var j = attributes.lowerBound
        let end = attributes.upperBound, length = wanted.utf8CodeUnitCount
        while j < end {
            while j < end, b[j] <= 32 || b[j] == 47 { j += 1 }
            let whole = j
            var from = j
            while j < end, b[j] != 61, b[j] > 32 { if b[j] == 58 { from = j + 1 }; j += 1 }
            let to = j
            while j < end, b[j] != 34, b[j] != 39 { j += 1 }
            guard j < end else { return nil }
            let quote = b[j], value = j + 1
            j = value
            while j < end, b[j] != quote { j += 1 }
            if to - from == length, memcmp(b.baseAddress! + from, wanted.utf8Start, length) == 0 { return value..<j }
            if from != whole, to - whole == length, memcmp(b.baseAddress! + whole, wanted.utf8Start, length) == 0 { return value..<j }
            j += 1
        }
        return nil
    }

    package func text() -> String { isRaw ? String(decoding: b[words], as: UTF8.self) : decode(words) }

    private func decode(_ range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        let bytes = b[range]
        guard bytes.contains(38) else { return String(decoding: bytes, as: UTF8.self) }
        var out: [UInt8] = [], j = range.lowerBound
        while j < range.upperBound {
            if b[j] == 38, let end = b[j..<min(range.upperBound, j + 12)].firstIndex(of: 59) {
                let entity = String(decoding: b[(j + 1)..<end], as: UTF8.self)
                let known = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"][entity]
                let number = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : entity.hasPrefix("#") ? UInt32(entity.dropFirst()) : nil
                if let shown = known ?? number.flatMap(Unicode.Scalar.init).map({ String(Character($0)) }) {
                    out += Array(shown.utf8)
                    j = end + 1
                    continue
                }
            }
            out.append(b[j])
            j += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func find(_ byte: UInt8, from: Int) -> Int {
        guard from < b.count, let hit = memchr(b.baseAddress! + from, Int32(byte), b.count - from) else { return b.count }
        return UnsafeRawPointer(hit) - UnsafeRawPointer(b.baseAddress!)
    }
    private func has(_ s: StaticString) -> Bool {
        i + s.utf8CodeUnitCount <= b.count && memcmp(b.baseAddress! + i, s.utf8Start, s.utf8CodeUnitCount) == 0
    }
    private mutating func skip(past s: StaticString) {
        while i < b.count {
            i = find(s.utf8Start.pointee, from: i)
            if has(s) { i += s.utf8CodeUnitCount; return }
            i += 1
        }
        i = min(i, b.count)
    }
}
