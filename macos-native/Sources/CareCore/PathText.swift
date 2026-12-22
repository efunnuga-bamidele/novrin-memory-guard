import Foundation

// Path text is compared byte for byte. Swift's own String comparison works on whole characters, so a "/" followed
// by a combining accent would not count as a separator, and two spellings of one accent would count as equal.

extension String {
    /// The path below `folder`, without a leading slash; nil when this is not inside it.
    func below(_ folder: String) -> String? {
        let all = utf8, prefix = folder.utf8
        guard all.count > prefix.count + 1, all.starts(with: prefix) else { return nil }
        let slash = all.index(all.startIndex, offsetBy: prefix.count)
        return all[slash] == UInt8(ascii: "/") ? String(self[all.index(after: slash)...]) : nil
    }

    var pathComponents: [String] {
        utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    func appendingPath(_ name: String) -> String {
        utf8.last == UInt8(ascii: "/") ? self + name : self + "/" + name
    }

    /// The folders around this absolute path, outermost first, then the path itself. "/" is left out.
    var parentsAndSelf: [String] {
        var out: [String] = [], text = self
        let ends = text.withUTF8 { bytes in bytes.indices.dropFirst().filter { bytes[$0] == UInt8(ascii: "/") } }
        out.reserveCapacity(ends.count + 1)
        for end in ends { out.append(String(text[..<text.utf8.index(text.startIndex, offsetBy: end)])) }
        out.append(text)
        return out
    }

    func sameBytes(as other: String) -> Bool {
        var a = self, b = other
        return a.withUTF8 { a in b.withUTF8 { b in a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0) } }
    }
}

/// A path as a dictionary key, compared byte for byte.
struct PathKey: Hashable {
    let path: String
    init(_ path: String) { self.path = path }
    static func == (a: PathKey, b: PathKey) -> Bool { a.path.sameBytes(as: b.path) }
    func hash(into hasher: inout Hasher) {
        var text = path
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}

/// A fixed regular expression. It matches Unicode scalars, not whole characters. End a pattern with `\z`: here `$`
/// also matches before a final line break, which a file name can hold.
struct Pattern: Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String, ignoringCase: Bool = false) {
        do { regex = try NSRegularExpression(pattern: pattern, options: ignoringCase ? .caseInsensitive : []) }
        catch { preconditionFailure("Bad pattern \(pattern): \(error)") }
    }

    func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: Self.all(text)) != nil }
    func count(in text: String) -> Int { regex.numberOfMatches(in: text, range: Self.all(text)) }
    private static func all(_ text: String) -> NSRange { NSRange(location: 0, length: text.utf16.count) }
}
