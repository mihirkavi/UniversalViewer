import Foundation

/// The part of an Excel number format (ISO/IEC 29500-1, 18.8.31) that changes what a value means to a reader:
/// dates, times, percentages, decimals, thousands and currency. Any other format shows the number as it is.
public final class NumberFormat: Sendable, Equatable {
    enum Kind: Equatable { case date(hasTime: Bool), time, elapsed, number(decimals: Int, digits: Int, grouped: Bool, percent: Bool, prefix: String, suffix: String) }
    let kind: Kind
    private init(_ kind: Kind) { self.kind = kind }
    public static func == (a: NumberFormat, b: NumberFormat) -> Bool { a.kind == b.kind }

    static func builtIn(_ id: Int) -> NumberFormat? {
        switch id {
        case 14...17, 27...31, 34...36, 50...54, 57, 58: NumberFormat(.date(hasTime: false))
        case 22: NumberFormat(.date(hasTime: true))
        case 18...21, 32, 33, 45, 47, 55, 56: NumberFormat(.time)
        case 46: NumberFormat(.elapsed)
        default: [1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%", 37: "#,##0", 38: "#,##0", 39: "#,##0.00", 40: "#,##0.00"][id].flatMap(custom)
        }
    }

    static func custom(_ code: String) -> NumberFormat? {
        var pattern = "", literals = ["", ""], elapsed = false, seenDigit = false, isSplit = false
        var s = code.makeIterator()
        func literal(_ t: String) {
            literals[seenDigit ? 1 : 0] += t
            if seenDigit, t != " " { isSplit = true }
        }
        scan: while let c = s.next() {
            switch c {
            case ";": break scan // the first part is for positive numbers
            case "\"": while let q = s.next(), q != "\"" { literal(String(q)) }
            case "\\": if let e = s.next() { literal(String(e)) }
            case "_", "*": _ = s.next()
            case "[":
                var inside = ""
                while let q = s.next(), q != "]" { inside.append(q) }
                if inside.hasPrefix("$") { literal(String(inside.dropFirst().prefix { $0 != "-" })) }
                else if !inside.isEmpty, inside.lowercased().allSatisfy({ "hms".contains($0) }) { elapsed = true }
                else if inside.contains(where: { "<>=".contains($0) }) { return nil } // depends on the value
            case "$", "€", "£", "¥", "₹": literal(String(c))
            case " ", "(", ")", "-", "+": if c == " " { pattern.append(c); literal(" ") } else if c == "-", seenDigit { isSplit = true }
            default:
                if c == "0" || c == "#" || c == "?" {
                    if isSplit { return nil } // text between digits, as in a phone number: the plain number is never wrong
                    seenDigit = true
                }
                pattern.append(c)
            }
        }
        if elapsed { return NumberFormat(.elapsed) }
        let p = pattern.lowercased().trimmingCharacters(in: .whitespaces)
        if p.isEmpty || p.hasPrefix("general") || p.contains("@") { return nil }
        if !seenDigit || p.contains("y") || p.contains("d") || p.contains("h") {
            let hasTime = p.contains("h") || p.contains("s")
            if p.contains("y") || p.contains("d") { return NumberFormat(.date(hasTime: hasTime)) }
            if hasTime { return NumberFormat(.time) }
            return p.contains("m") ? NumberFormat(.date(hasTime: false)) : nil
        }
        if p.contains("s") { return NumberFormat(.time) }
        // Scientific, fractions and "in thousands" are shown as the plain number, which is never wrong.
        guard p.allSatisfy({ "0#,.% ".contains($0) }), !p.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces).hasSuffix(","), !p.contains(",.") else { return nil }
        let parts = p.split(separator: ".", omittingEmptySubsequences: false)
        return NumberFormat(.number(decimals: parts.count > 1 ? min(15, parts[1].count { $0 == "0" || $0 == "#" }) : 0, digits: min(30, parts[0].count { $0 == "0" }), grouped: parts[0].contains(","),
                                    percent: p.contains("%"), prefix: literals[0].trimmingCharacters(in: .whitespaces),
                                    suffix: literals[1].trimmingCharacters(in: .whitespaces).isEmpty ? "" : literals[1]))
    }

    /// The date or time a serial number stands for, in ISO 8601; nil if this is not a date format.
    func date(_ serial: Double, from1904: Bool) -> String? {
        guard serial >= 0, serial < 2_958_466 else { return nil }
        // Written by hand because String(format:) takes most of the time in a sheet full of dates.
        var out: [UInt8] = []
        out.reserveCapacity(24)
        func put(_ n: Int, _ width: Int) {
            var power = 1
            for _ in 1..<width { power *= 10 }
            while n / power > 9 { power *= 10 }
            while power > 0 { out.append(UInt8(48 + n / power % 10)); power /= 10 }
        }
        var days = Int(serial), ms = Int(((serial - Double(days)) * 86_400_000).rounded())
        if ms == 86_400_000 { days += 1; ms = 0 }
        func clock(_ extraDays: Int = 0) {
            let s = ms / 1000
            put(s / 3600 + extraDays * 24, 2); out.append(58); put(s / 60 % 60, 2); out.append(58); put(s % 60, 2)
            if ms % 1000 != 0 { out.append(46); put(ms % 1000, 3) }
        }
        func text() -> String { String(decoding: out, as: UTF8.self) }
        let hasTime: Bool
        switch kind {
        case .number: return nil
        case .elapsed: clock(days); return text()
        case .time:
            if days == 0 { clock(); return text() }
            hasTime = true
        case .date(let time): hasTime = time || ms != 0
        }
        if !from1904, days == 60 { // what Excel shows for it
            return "1900-02-29" + (hasTime ? { out.append(84); clock(); return text() }() : "")
        }
        if from1904 { days += 1462 } else if days < 60 { days += 1 } // Excel counts a 29 February 1900 that never was
        // Days since 1899-12-30 to a calendar date (Howard Hinnant, chrono-compatible date algorithms).
        let z = days - 25_569 + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1, month = mp < 10 ? mp + 3 : mp - 9, year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        put(year, 4); out.append(45); put(month, 2); out.append(45); put(day, 2)
        if hasTime { out.append(84); clock() }
        return text()
    }

    func show(_ number: String) -> String {
        guard case .number(let decimals, let minimum, let grouped, let percent, let prefix, let suffix) = kind,
              var value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")), value.isFinite else { return number }
        if percent { value *= 100 }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, decimals, .plain)
        var digits = "\(rounded.magnitude)"
        var fraction = ""
        if let dot = digits.firstIndex(of: ".") { fraction = String(digits[digits.index(after: dot)...]); digits = String(digits[..<dot]) }
        if digits.count < minimum { digits = String(repeating: "0", count: minimum - digits.count) + digits }
        if grouped {
            var out = "", left = digits.count
            for c in digits { out.append(c); left -= 1; if left > 0, left % 3 == 0 { out.append(",") } }
            digits = out
        }
        if decimals > 0 { digits += "." + fraction + String(repeating: "0", count: max(0, decimals - fraction.count)) }
        return (rounded < 0 ? "-" : "") + prefix + digits + (percent ? "%" : "") + suffix
    }
}
