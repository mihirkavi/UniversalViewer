import Foundation

/// JSON (RFC 8259) that keeps what most readers lose: the order of keys, repeated keys and every digit of a number.
public enum JSONText {
    static let maxDepth = 200
    /// More values than this would fill the memory, so the file is only shown as text.
    static let maxValues = 3_000_000

    /// `lines` reads JSON Lines: one value after another. Nil if the text is not valid JSON.
    public static func parse(_ text: String, lines: Bool = false) -> Value? {
        var p = Parser(b: Array(text.utf8))
        guard lines else {
            guard let v = p.value(0) else { return nil }
            p.space()
            return p.i == p.b.count ? v : nil
        }
        var all: [Value] = []
        while true {
            p.space()
            if p.i == p.b.count { return .list(all) }
            guard let v = p.value(0) else { return nil }
            all.append(v)
        }
    }

    private struct Parser {
        let b: [UInt8]; var i = 0, count = 0
        mutating func space() { while i < b.count, b[i] == 32 || b[i] == 10 || b[i] == 13 || b[i] == 9 { i += 1 } }
        mutating func take(_ c: UInt8) -> Bool { space(); if i < b.count, b[i] == c { i += 1; return true }; return false }
        mutating func word(_ s: StaticString, _ v: Value) -> Value? {
            for k in 0..<s.utf8CodeUnitCount { guard i + k < b.count, b[i + k] == s.utf8Start[k] else { return nil } }
            i += s.utf8CodeUnitCount
            return v
        }
        mutating func value(_ depth: Int) -> Value? {
            space()
            count += 1
            guard i < b.count, depth < JSONText.maxDepth, count <= JSONText.maxValues else { return nil }
            switch b[i] {
            case 123:
                i += 1
                var fields: [Value.Field] = []
                if take(125) { return .record([]) }
                repeat {
                    space()
                    guard let key = string(), take(58), let v = value(depth + 1) else { return nil }
                    fields.append(.init(key, v))
                } while take(44)
                return take(125) ? .record(fields) : nil
            case 91:
                i += 1
                var items: [Value] = []
                if take(93) { return .list([]) }
                repeat { guard let v = value(depth + 1) else { return nil }; items.append(v) } while take(44)
                return take(93) ? .list(items) : nil
            case 34: return string().map(Value.text)
            case 116: return word("true", .bool(true))
            case 102: return word("false", .bool(false))
            case 110: return word("null", .null)
            default:
                let from = i
                while i < b.count, (48...57).contains(b[i]) || [43, 45, 46, 69, 101].contains(b[i]) { i += 1 }
                let s = String(decoding: b[from..<i], as: UTF8.self)
                return JSONText.isNumber(s) ? .number(s) : nil
            }
        }
        mutating func string() -> String? {
            guard i < b.count, b[i] == 34 else { return nil }
            i += 1
            let from = i
            while i < b.count, b[i] != 34, b[i] != 92 { guard b[i] >= 32 else { return nil }; i += 1 }
            guard i < b.count else { return nil }
            if b[i] == 34 { defer { i += 1 }; return String(decoding: b[from..<i], as: UTF8.self) }
            var out = Array(b[from..<i])
            while i < b.count {
                let c = b[i]; i += 1
                if c == 34 { return String(decoding: out, as: UTF8.self) }
                guard c == 92 else { guard c >= 32 else { return nil }; out.append(c); continue }
                guard i < b.count else { return nil }
                let e = b[i]; i += 1
                switch e {
                case 34, 47, 92: out.append(e)
                case 98: out.append(8)
                case 102: out.append(12)
                case 110: out.append(10)
                case 114: out.append(13)
                case 116: out.append(9)
                case 117:
                    guard var unit = hex() else { return nil }
                    if (0xD800..<0xDC00).contains(unit), i + 1 < b.count, b[i] == 92, b[i + 1] == 117 {
                        let back = i
                        i += 2
                        if let low = hex(), (0xDC00..<0xE000).contains(low) { unit = 0x10000 + (unit - 0xD800) << 10 + (low - 0xDC00) } else { i = back }
                    }
                    out += Array(String(Character(Unicode.Scalar(unit) ?? "\u{FFFD}")).utf8)
                default: return nil
                }
            }
            return nil
        }
        mutating func hex() -> UInt32? {
            guard i + 4 <= b.count, b[i..<(i + 4)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0 & 0xDF) }) else { return nil }
            defer { i += 4 }
            return UInt32(String(decoding: b[i..<(i + 4)], as: UTF8.self), radix: 16)
        }
    }

    /// Exactly the JSON number grammar, so 007 and +1 stay text.
    static func isNumber(_ s: String) -> Bool {
        let b = Array(s.utf8)
        var i = 0
        func digits() -> Bool { let from = i; while i < b.count, (48...57).contains(b[i]) { i += 1 }; return i > from }
        if i < b.count, b[i] == 45 { i += 1 }
        if i < b.count, b[i] == 48 { i += 1 } else if !digits() { return false }
        if i < b.count, b[i] == 46 { i += 1; if !digits() { return false } }
        if i < b.count, b[i] | 32 == 101 {
            i += 1
            if i < b.count, b[i] == 43 || b[i] == 45 { i += 1 }
            if !digits() { return false }
        }
        return i == b.count
    }

    /// Stops soon after `limit` bytes and says so.
    public static func write(_ value: Value, indent: Bool = true, limit: Int = .max) -> (text: String, isCut: Bool) {
        var out: [UInt8] = [], isCut = false, whole = 0
        /// What is written after this only closes brackets, and is taken off again: a cut text is always the start of the full one.
        func cut() { if !isCut { isCut = true; whole = out.count } }
        func line(_ depth: Int) { if indent { out.append(10); out += repeatElement(32, count: depth * 2) } }
        func string(_ s: String) {
            out.append(34)
            for c in s.utf8 {
                switch c {
                case 34, 92: out.append(92); out.append(c)
                case 10: out += [92, 110]
                case 13: out += [92, 114]
                case 9: out += [92, 116]
                case 0..<32: out += Array(String(format: "\\u%04x", c).utf8)
                default: out.append(c)
                }
            }
            out.append(34)
        }
        func fields(_ list: [Value.Field], _ depth: Int, compact: Bool) {
            out.append(123)
            for (n, f) in list.enumerated() {
                if out.count > limit { cut(); break }
                if n > 0 { out.append(44); if compact, indent { out.append(32) } }
                if !compact { line(depth + 1) }
                string(f.key)
                out.append(58)
                if indent { out.append(32) }
                put(f.value, depth + 1)
            }
            if !compact, !list.isEmpty { line(depth) }
            out.append(125)
        }
        func put(_ v: Value, _ depth: Int) {
            switch v {
            case .null: out += Array("null".utf8)
            case .bool(let b): out += Array((b ? "true" : "false").utf8)
            case .number(let s): out += Array(s.utf8)
            case .text(let s): string(s)
            case .record(let list): fields(list, depth, compact: false)
            case .list(let items):
                out.append(91)
                for (n, item) in items.enumerated() {
                    if out.count > limit { cut(); break }
                    if n > 0 { out.append(44) }
                    line(depth + 1)
                    put(item, depth + 1)
                }
                if !items.isEmpty { line(depth) }
                out.append(93)
            case .table(let t): // one row to a line, which stays readable and short
                out.append(91)
                for r in t.rows.indices {
                    if out.count > limit { cut(); break }
                    if r > 0 { out.append(44) }
                    line(depth + 1)
                    if case .record(let list) = t.record(r) { fields(list, depth + 1, compact: true) }
                }
                if !t.rows.isEmpty { line(depth) }
                out.append(93)
            }
        }
        put(value, 0)
        return (String(decoding: isCut ? out[..<whole] : out[...], as: UTF8.self), isCut)
    }
}
