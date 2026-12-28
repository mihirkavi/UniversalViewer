import Foundation
import ViewerCore

/// Reads the words and table values out of Pages, Numbers and Keynote files.
/// Apple does not publish the format. It is a ZIP of `.iwa` parts: Snappy-packed Protocol Buffers messages.
/// Anything unexpected is skipped, so an unknown version gives less text rather than wrong text.
struct IWork {
    private struct Object { let part: String; let type: Int; let fields: Message }
    private var objects: [UInt64: Object] = [:]
    private var order: [UInt64] = []

    init?(_ url: URL) {
        var file = url
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { file = url.appending(path: "Index.zip") }
        guard let zip = try? ZipArchive(url: file) else { return nil }
        var budget = 256 << 20
        for entry in zip.entries where entry.name.hasSuffix(".iwa") && !entry.name.contains("Stylesheet") && !entry.name.contains("TemplateSlide") {
            guard budget > 0, let packed = zip.contents(of: entry), let data = Self.unpack([UInt8](packed), limit: budget) else { continue }
            budget -= data.count
            read(data, part: entry.name)
        }
        guard !order.isEmpty else { return nil }
    }

    // MARK: Text

    var text: String {
        if let show = first(type: 2), first(type: 5) != nil { return slides(show) }
        if let document = first(type: 1), document.fields.references(1).contains(where: { objects[$0]?.type == 2 }) { return sheets(document) }
        // Pages: the body, then text boxes, notes and headers.
        let storages = order.compactMap { objects[$0] }.filter(isText)
        let body = storages.filter { $0.fields.number(1) == 0 }, other = storages.filter { $0.fields.number(1) != 0 }
        return ((body + other).map(words) + tables(in: nil)).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func slides(_ show: Object) -> String {
        let nodes = show.fields.message(3)?.references(2) ?? []
        let slides = nodes.compactMap { node -> Object? in
            guard let id = objects[node]?.fields.references(2).first else { return nil }
            return objects[id]
        }
        return slides.enumerated().map { index, slide in
            let found = order.compactMap { objects[$0] }.filter { $0.part == slide.part && isText($0) }
            let shown = found.filter { $0.fields.number(1) != 4 }.map(words), notes = found.filter { $0.fields.number(1) == 4 }.map(words)
            var lines = ["--- slide \(index + 1) ---"] + (shown + tables(in: slide.part)).filter { !$0.isEmpty }
            let note = notes.filter { !$0.isEmpty }.joined(separator: "\n")
            if !note.isEmpty { lines.append("Notes: " + note) }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private func sheets(_ document: Object) -> String {
        let inCells: UInt64? = 5
        let sheets = document.fields.references(1).compactMap { objects[$0] }.map { sheet in
            let tables = sheet.fields.references(2).compactMap { objects[$0] }.filter { $0.type == 6000 }
                .compactMap { $0.fields.references(2).first.flatMap { objects[$0] } }.map(table)
            return (["--- sheet: \(sheet.fields.string(1) ?? "") ---"] + tables).joined(separator: "\n")
        }
        let boxes = order.compactMap { objects[$0] }.filter { isText($0) && $0.fields.number(1) != inCells }.map(words).filter { !$0.isEmpty }
        return (sheets + (boxes.isEmpty ? [] : ["--- text boxes ---"] + boxes)).joined(separator: "\n\n")
    }

    private func tables(in part: String?) -> [String] {
        order.compactMap { objects[$0] }.filter { $0.type == 6001 && (part == nil || $0.part == part) }.map(table)
    }

    private func isText(_ o: Object) -> Bool { o.type == 2001 || o.type == 2005 }
    private func words(_ o: Object) -> String {
        o.fields.strings(3).joined().replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tables

    private func table(_ model: Object) -> String {
        guard let store = model.fields.message(4), let tiles = store.message(3) else { return "" }
        func list(_ field: Int) -> [UInt64: Message] {
            guard let id = store.references(field).first, let entries = objects[id]?.fields.messages(3) else { return [:] }
            return Dictionary(entries.compactMap { e in e.number(1).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        }
        let strings = list(4), rich = list(17)
        let height = Int(clamping: tiles.number(2) ?? 256)
        var rows: [Int: [Int: String]] = [:]
        for tile in tiles.messages(1).prefix(20_000) where rows.count < 1_000_000 {
            guard let id = tile.references(2).first, let body = objects[id]?.fields, let first = tile.number(1), first < 100_000, height <= 65_536 else { continue }
            for row in body.messages(5) {
                guard let cells = row.bytes(6), let offsets = row.bytes(7), let number = row.number(1), number < 1_000_000 else { continue }
                let scale = (row.number(8) ?? 0) == 1 ? 4 : 1
                for column in 0..<(offsets.count / 2) {
                    let raw = Int(Int16(bitPattern: UInt16(offsets.little(column * 2, 2)!)))
                    guard raw >= 0, let value = cell(cells, raw * scale, strings, rich), !value.isEmpty else { continue }
                    rows[Int(first) * height + Int(number), default: [:]][column] = value
                }
            }
        }
        var lines = [model.fields.string(8).map { "Table: \($0)" } ?? "Table"]
        var budget = 64 << 20 // empty cells cost space too
        for (_, cells) in rows.sorted(by: { $0.key < $1.key }) {
            budget -= cells.values.reduce(cells.keys.max() ?? 0) { $0 + $1.utf8.count }
            guard budget > 0 else { lines.append("(the rest of this table is too large)"); break }
            lines.append((0...(cells.keys.max() ?? 0)).map { cells[$0] ?? "" }.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    private func cell(_ b: ArraySlice<UInt8>, _ at: Int, _ strings: [UInt64: Message], _ rich: [UInt64: Message]) -> String? {
        guard b.little(at, 1) == 5, let type = b.little(at + 1, 1), let flags = b.little(at + 8, 4) else { return nil }
        var p = at + 12
        func next(_ bit: UInt64, _ size: Int) -> Int? {
            guard flags & bit != 0 else { return nil }
            defer { p += size }
            return p
        }
        let decimal = next(0x1, 16), double = next(0x2, 8), seconds = next(0x4, 8), string = next(0x8, 4), richText = next(0x10, 4)
        func real(_ at: Int?) -> Double? { at.flatMap { b.little($0, 8) }.map(Double.init(bitPattern:)) }
        switch type {
        case 2, 10: return decimal.flatMap { Self.decimal(b, $0) } ?? real(double).map { "\($0)" }
        case 3: return string.flatMap { b.little($0, 4) }.flatMap { strings[$0]?.string(3) }
        case 5:
            guard let s = real(seconds), abs(s) < 1e11 else { return nil }
            let date = ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: s))
            return date.hasSuffix("T00:00:00Z") ? String(date.prefix(10)) : String(date.dropLast())
        case 6: return real(double).map { $0 == 0 ? "FALSE" : "TRUE" }
        case 7: return real(double).map { "\($0) s" }
        case 8: return "#ERROR"
        case 9:
            guard let at = richText, let key = b.little(at, 4), let payload = rich[key]?.references(9).first,
                  let storage = objects[payload]?.fields.references(1).first, let text = objects[storage] else { return "[formatted text]" }
            return words(text)
        default: return nil
        }
    }

    /// IEEE 754-2008 decimal128, so 0.1 comes out as 0.1.
    private static func decimal(_ b: ArraySlice<UInt8>, _ at: Int) -> String? {
        guard let low = b.little(at, 8), let high = b.little(at + 8, 8) else { return nil }
        let exponent = Int((high >> 49) & 0x3FFF) - 6176
        guard (-60...60).contains(exponent) else { return nil }
        var value = Decimal(high & 0x1_FFFF_FFFF_FFFF) * Decimal(sign: .plus, exponent: 0, significand: Decimal(UInt64.max) + 1) + Decimal(low)
        value = Decimal(sign: high >> 63 == 1 ? .minus : .plus, exponent: exponent, significand: value)
        return "\(value)"
    }

    // MARK: Container

    private func first(type: Int) -> Object? { order.lazy.compactMap { objects[$0] }.first { $0.type == type } }

    private mutating func read(_ data: [UInt8], part: String) {
        var at = 0
        while let length = data[...].varint(&at), length > 0, length <= UInt64(data.count - at) {
            let info = Message(data[at..<(at + Int(length))])
            at += Int(length)
            for message in info.messages(2) {
                guard let size = message.number(3), size <= UInt64(data.count - at) else { return }
                if let id = info.number(1), let type = message.number(1), objects[id] == nil {
                    objects[id] = Object(part: part, type: Int(clamping: type), fields: Message(data[at..<(at + Int(size))]))
                    order.append(id)
                }
                at += Int(size)
            }
        }
    }

    /// Snappy blocks, each after a zero byte and a three-byte length.
    static func unpack(_ data: [UInt8], limit: Int) -> [UInt8]? {
        var out: [UInt8] = [], at = 0
        while at < data.count {
            guard data[at] == 0, let length = data[...].little(at + 1, 3).map(Int.init), at + 4 + length <= data.count,
                  snappy(data[(at + 4)..<(at + 4 + length)], into: &out, limit: limit) else { return nil }
            at += 4 + length
        }
        return out
    }

    private static func snappy(_ b: ArraySlice<UInt8>, into out: inout [UInt8], limit: Int) -> Bool {
        var i = 0
        guard let size = b.varint(&i), size <= UInt64(max(0, limit - out.count)) else { return false }
        let start = out.count, end = start + Int(size)
        while i < b.count {
            let tag = b.little(i, 1)!; i += 1
            var length = Int(tag >> 2) + 1
            if tag & 3 == 0 {
                if length > 60 {
                    guard let long = b.little(i, length - 60) else { return false }
                    i += length - 60
                    length = Int(long) + 1
                }
                guard length <= b.count - i, length <= end - out.count else { return false }
                out += b[(b.startIndex + i)..<(b.startIndex + i + length)]
                i += length
                continue
            }
            let extra = [0, 1, 2, 4][Int(tag & 3)]
            guard var distance = b.little(i, extra).map(Int.init) else { return false }
            i += extra
            if tag & 3 == 1 { length = Int(tag >> 2) & 7 + 4; distance |= Int(tag >> 5) << 8 }
            guard distance > 0, distance <= out.count - start, length <= end - out.count else { return false }
            for _ in 0..<length { out.append(out[out.count - distance]) }
        }
        return out.count == end
    }
}

/// The fields of one Protocol Buffers message, read without a schema.
private struct Message {
    private enum Value { case number(UInt64), bytes(ArraySlice<UInt8>) }
    private var fields: [(Int, Value)] = []

    init(_ data: ArraySlice<UInt8>) {
        var at = 0
        while at < data.count, let key = data.varint(&at) {
            let field = Int(clamping: key >> 3)
            switch key & 7 {
            case 0:
                guard let v = data.varint(&at) else { return }
                fields.append((field, .number(v)))
            case 1: at += 8
            case 5: at += 4
            case 2:
                guard let length = data.varint(&at), length <= UInt64(max(0, data.count - at)) else { return }
                let from = data.startIndex + at
                fields.append((field, .bytes(data[from..<(from + Int(length))])))
                at += Int(length)
            default: return
            }
        }
    }

    func number(_ f: Int) -> UInt64? { for (n, v) in fields where n == f { if case .number(let x) = v { return x } }; return nil }
    private func all(_ f: Int) -> [ArraySlice<UInt8>] { fields.compactMap { if $0.0 == f, case .bytes(let b) = $0.1 { b } else { nil } } }
    func bytes(_ f: Int) -> ArraySlice<UInt8>? { all(f).first }
    func messages(_ f: Int) -> [Message] { all(f).map(Message.init) }
    func message(_ f: Int) -> Message? { bytes(f).map(Message.init) }
    func strings(_ f: Int) -> [String] { all(f).map { String(decoding: $0, as: UTF8.self) } }
    func string(_ f: Int) -> String? { strings(f).first }
    func references(_ f: Int) -> [UInt64] { messages(f).compactMap { $0.number(1) } }
}

private extension ArraySlice<UInt8> {
    /// Little-endian integer at an offset from the start of the slice, or nil outside it.
    func little(_ at: Int, _ size: Int) -> UInt64? {
        guard at >= 0, size <= 8, at <= count - size else { return nil }
        var v: UInt64 = 0
        for i in 0..<size { v |= UInt64(self[startIndex + at + i]) << (8 * UInt64(i)) }
        return v
    }
    func varint(_ at: inout Int) -> UInt64? {
        var v: UInt64 = 0, shift: UInt64 = 0
        while at < count, shift < 64 {
            let byte = self[startIndex + at]
            at += 1
            v |= UInt64(byte & 127) << shift
            if byte < 128 { return v }
            shift += 7
        }
        return nil
    }
}
