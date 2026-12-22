/// A version as apps write them: "1.2.3 (456)", "2.0-beta.3", "v1.4".
struct AppsVersion {
    private let numbers: [String]
    /// How finished a test release is, and its number.
    private let preview: (rank: Int, number: String)?
    private let build: String?

    /// Nil when the text does not start with a number.
    init?(_ text: String?) {
        guard let text, let match = Self.whole.groups(in: AppsText.trimmed(text)), match[2].utf16.count <= 60 else { return nil }
        numbers = AppsText.parts(match[1], by: ".")
        build = Self.buildNumber.groups(in: match[2])?[1]
        let rest = AppsText.trimmed(Self.buildNumber.removed(from: match[2]))
        preview = Self.previewName.groups(in: rest).map { (Self.ranks[$0[1].lowercased()]!, $0[2].isEmpty ? "0" : $0[2]) }
    }

    /// Above 0 when `a` is newer than `b`. 0 when equal, or when either cannot be read as a version.
    static func compare(_ a: String?, _ b: String?) -> Int {
        guard let a = AppsVersion(a), let b = AppsVersion(b) else { return 0 }
        for index in 0..<max(a.numbers.count, b.numbers.count) {
            let order = compare(digits: index < a.numbers.count ? a.numbers[index] : "0", index < b.numbers.count ? b.numbers[index] : "0")
            if order != 0 { return order }
        }
        switch (a.preview, b.preview) {
        case (nil, nil): break
        case (nil, _?): return 1
        case (_?, nil): return -1
        case (let x?, let y?):
            let order = x.rank != y.rank ? (x.rank - y.rank).signum() : compare(digits: x.number, y.number)
            if order != 0 { return order }
        }
        guard let x = a.build, let y = b.build else { return 0 }
        return compare(digits: x, y)
    }

    /// Digits only, of any length.
    private static func compare(digits a: String, _ b: String) -> Int {
        let a = Array(a.utf8.drop { $0 == UInt8(ascii: "0") }), b = Array(b.utf8.drop { $0 == UInt8(ascii: "0") })
        if a.count != b.count { return (a.count - b.count).signum() }
        return a == b ? 0 : a.lexicographicallyPrecedes(b) ? -1 : 1
    }

    private static let whole = AppsPattern(#"^v?([0-9]{1,40}(?:\.[0-9]{1,40}){0,9})([^\n\r\u2028\u2029]{0,60})\z"#, ignoringCase: true)
    private static let buildNumber = AppsPattern(#"\(([0-9]{1,40})\)\z"#)
    private static let previewName = AppsPattern(#"^[-. ]?(dev|alpha|a|beta|b|pre|rc)(?!(?-i:[A-Za-z]))[-. ]?([0-9]{0,40})"#, ignoringCase: true)
    private static let ranks = ["dev": 0, "alpha": 1, "a": 1, "beta": 2, "b": 2, "pre": 3, "rc": 4]
}
