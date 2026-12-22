import Foundation

/// The app's wording of sizes and counts. A "GB" is 2^30 bytes, except on the popover's disk card, which
/// counts as Finder does.
enum Words {
    static let gib = 1 << 30

    /// `n / unit` to one decimal, halves rounded up. Integer arithmetic, so 0.25 GB always reads 0.3.
    static func tenths(_ n: Int, of unit: Int) -> String {
        let t = (max(0, n) * 10 + unit / 2) / unit
        return "\(t / 10).\(t % 10)"
    }

    static func gb(_ n: Int) -> String { tenths(n, of: gib) }
    static func size(_ n: Int) -> String { "\(gb(n)) GB" }
    static func freed(_ n: Int) -> String { n < gib / 20 ? "under 0.1 GB" : size(n) }
    static func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
    static func percent(_ share: Double) -> Int { Int((share * 100 + 0.5).rounded(.down)) }

    static func diskSize(_ n: Int) -> String {
        n >= 100_000_000_000 ? "\((n + 500_000_000) / 1_000_000_000) GB" : "\(tenths(n, of: 1_000_000_000)) GB"
    }

    static func rate(_ perSecond: Double?) -> String {
        guard let perSecond else { return "–" }
        return perSecond >= 1e6 ? "\(tenths(Int(perSecond), of: 1_000_000)) MB/s" : "\(Int((perSecond / 1e3).rounded())) KB/s"
    }
}

/// The log's times: local time with its offset, to the second.
enum LogTime {
    static func text(_ date: Date, in zone: TimeZone = .current) -> String {
        let offset = zone.secondsFromGMT(for: date)
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + offset
        var seconds = local, parts = tm()
        gmtime_r(&seconds, &parts)
        let minutes = abs(offset) / 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d", parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
                      parts.tm_hour, parts.tm_min, parts.tm_sec, offset >= 0 ? "+" : "-", minutes / 60, minutes % 60)
    }

    /// Reads "2026-12-21T12:00:00+00:00", with optional fractions and Z. A week's log is ten thousand of
    /// these, too many for a date formatter.
    static func date(_ text: String) -> Date? {
        let b = Array(text.utf8)
        func number(_ range: Range<Int>) -> Int? {
            guard range.upperBound <= b.count else { return nil }
            var n = 0
            for c in b[range] { guard (48...57).contains(c) else { return nil }; n = n * 10 + Int(c - 48) }
            return n
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10), let hour = number(11..<13),
              let minute = number(14..<16), let second = number(17..<19), (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second < 60, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58 else { return nil }
        var i = 19, fraction = 0.0, scale = 0.1
        if i < b.count, b[i] == 46 {
            i += 1
            while i < b.count, (48...57).contains(b[i]) { fraction += Double(b[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var offset = 0
        if i < b.count, b[i] == 43 || b[i] == 45, b.count == i + 6, let h = number(i + 1..<i + 3), let m = number(i + 4..<i + 6) {
            offset = (h * 60 + m) * (b[i] == 45 ? -60 : 60)
        } else if !(i + 1 == b.count && b[i] == 90) { return nil }
        var parts = tm()
        parts.tm_year = Int32(year - 1900); parts.tm_mon = Int32(month - 1); parts.tm_mday = Int32(day)
        parts.tm_hour = Int32(hour); parts.tm_min = Int32(minute); parts.tm_sec = Int32(second)
        return Date(timeIntervalSince1970: Double(timegm(&parts) - offset) + fraction)
    }
}
