import Foundation

/// A Frigate time: Unix seconds with a fractional part, the way Frigate sends it.
///
/// Decodes from a number, a numeric string, an RFC 3339 string or `null` (zero).
public struct Timestamp: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    /// Seconds since the Unix epoch.
    public var seconds: Double

    public init(_ seconds: Double) { self.seconds = seconds }

    public init(_ date: Date) { seconds = date.timeIntervalSince1970 }

    /// The current time.
    public static var now: Timestamp { Timestamp(Date()) }

    /// True when the timestamp is unset (zero).
    public var isZero: Bool { seconds == 0 }

    /// The time as a `Date`, or nil when it isn't finite.
    public var date: Date? { seconds.isFinite ? Date(timeIntervalSince1970: seconds) : nil }

    /// Adds seconds, which may be negative.
    public func offset(by seconds: TimeInterval) -> Timestamp { Timestamp(self.seconds + seconds) }

    public static func + (t: Timestamp, s: TimeInterval) -> Timestamp { t.offset(by: s) }
    public static func - (t: Timestamp, s: TimeInterval) -> Timestamp { t.offset(by: -s) }
    public static func < (a: Timestamp, b: Timestamp) -> Bool { a.seconds < b.seconds }

    /// Plain decimal with no exponent, the way Frigate puts times in IDs and URLs: `1734567890.123456`, `1734567890`.
    public var description: String { Self.plain(seconds) }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            seconds = 0
            return
        }
        if (try? c.decode(Bool.self)) != nil {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "a timestamp can't be a boolean")
        }
        if let n = try? c.decode(Double.self) {
            seconds = n
            return
        }
        let raw = try c.decode(String.self)
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty {
            seconds = 0
        } else if let n = Self.number(s) {
            seconds = n
        } else if let n = Self.rfc3339(s) {
            seconds = n
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad timestamp \(raw.debugDescription)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(seconds)
    }

    /// A finite decimal number, optionally with an exponent. No "nan", "inf" or hex.
    static func number(_ s: String) -> Double? {
        let allowed = Set("0123456789+-.eE")
        guard s.allSatisfy({ allowed.contains($0) }), s.contains(where: \.isNumber), let d = Double(s), d.isFinite
        else { return nil }
        return d
    }

    /// `YYYY-MM-DD[T ]HH:MM:SS[.frac][Z|±HH:MM]`. No zone means UTC.
    static func rfc3339(_ s: String) -> Double? {
        let b = Array(s.utf8)
        func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func num(_ from: Int, _ to: Int) -> Int? {
            guard to <= b.count, from < to else { return nil }
            var n = 0
            for c in b[from..<to] {
                guard digit(c) else { return nil }
                n = n * 10 + Int(c - 48)
            }
            return n
        }
        guard b.count >= 19, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
            [UInt8(ascii: "T"), UInt8(ascii: "t"), UInt8(ascii: " ")].contains(b[10]),
            b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":"),
            let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10),
            let h = num(11, 13), let mi = num(14, 16), let sec = num(17, 19),
            (1...12).contains(mo), d >= 1, d <= daysInMonth(y, mo), h <= 23, mi <= 59, sec <= 60
        else { return nil }
        var i = 19
        var frac = 0.0
        if i < b.count, b[i] == UInt8(ascii: ".") {
            let start = i + 1
            i = start
            while i < b.count, digit(b[i]) { i += 1 }
            guard i > start, let f = Double("0." + String(decoding: b[start..<i], as: UTF8.self)) else { return nil }
            frac = f
        }
        var offset = 0
        if i < b.count {
            let c = b[i]
            if (c == UInt8(ascii: "Z") || c == UInt8(ascii: "z")) && i + 1 == b.count {
                offset = 0
            } else if c == UInt8(ascii: "+") || c == UInt8(ascii: "-"), b.count == i + 6, b[i + 3] == UInt8(ascii: ":"),
                let oh = num(i + 1, i + 3), let om = num(i + 4, i + 6)
            {
                offset = (oh * 3600 + om * 60) * (c == UInt8(ascii: "+") ? 1 : -1)
            } else {
                return nil
            }
        }
        let days = daysFromCivil(y, mo, d)
        return Double(days * 86400 + h * 3600 + mi * 60 + sec - offset) + frac
    }

    static func daysInMonth(_ y: Int, _ m: Int) -> Int {
        switch m {
        case 2: return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    static func daysFromCivil(_ year: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// Shortest round-trip digits, written out without an exponent.
    static func plain(_ d: Double) -> String {
        guard d.isFinite else { return "\(d)" }
        if d == 0 { return "0" }
        var s = "\(d)"
        if s.hasSuffix(".0") { s.removeLast(2) }
        guard let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) else { return s }
        let exp = Int(s[s.index(after: e)...]) ?? 0
        var mantissa = String(s[..<e])
        let negative = mantissa.hasPrefix("-")
        if negative { mantissa.removeFirst() }
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        let fracPart = parts.count > 1 ? String(parts[1]) : ""
        var digits = intPart + fracPart
        var point = intPart.count + exp
        if point <= 0 {
            digits = String(repeating: "0", count: 1 - point) + digits
            point = 1
        } else if point > digits.count {
            digits += String(repeating: "0", count: point - digits.count)
        }
        var out = String(digits.prefix(point))
        let rest = digits.dropFirst(point).reversed().drop { $0 == "0" }.reversed()
        if !rest.isEmpty { out += "." + String(rest) }
        return (negative ? "-" : "") + out
    }
}
