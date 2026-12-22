import Foundation

// Names and paths are taken apart by bytes or Unicode scalars, never by whole characters: a combining accent after a
// "/" or "." would otherwise hide it.

/// A fixed regular expression. End a pattern with `\z`, since `$` also matches before a final line break, and write
/// `[0-9]` for a digit, since `\d` also takes digits of other scripts.
struct AppsPattern: Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String, ignoringCase: Bool = false) {
        do { regex = try NSRegularExpression(pattern: pattern, options: ignoringCase ? .caseInsensitive : []) }
        catch { preconditionFailure("Bad pattern \(pattern): \(error)") }
    }

    func matches(_ text: String) -> Bool { first(in: text) != nil }

    /// The first match and its groups; "" for a group that took no part. Nil when nothing matches.
    func groups(in text: String) -> [String]? {
        first(in: text).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    /// `text` without the first match.
    func removed(from text: String) -> String {
        guard let match = first(in: text), let range = Range(match.range, in: text) else { return text }
        var rest = text.unicodeScalars
        rest.removeSubrange(range)
        return String(rest)
    }

    private func first(in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }
}

enum AppsText {
    /// Without white space at either end.
    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[first...last])
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    /// For comparing names: in lower case, with one spelling for each accent, as the disk compares them.
    static func folded(_ text: String) -> String { text.lowercased().precomposedStringWithCanonicalMapping }

    static func starts(_ text: String, with prefix: String) -> Bool { text.utf8.starts(with: prefix.utf8) }

    /// Whether `text` is `id`, or `id` followed by a dot and more.
    static func isWithin(_ text: String, _ id: String) -> Bool {
        let rest = text.utf8.dropFirst(id.utf8.count)
        return starts(text, with: id) && (rest.isEmpty || rest.first == UInt8(ascii: "."))
    }

    /// `text` without this ending; nil when it does not end so, or is nothing more than that.
    static func without(_ ending: String, _ text: String) -> String? {
        let count = ending.utf8.count
        guard text.utf8.count > count, text.utf8.suffix(count).elementsEqual(ending.utf8) else { return nil }
        return String(Substring(text.utf8.dropLast(count)))
    }

    static func parts(_ text: String, by separator: Character) -> [String] {
        text.utf8.split(separator: separator.asciiValue!, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    static func path(_ folder: String, _ rel: String) -> String { folder + "/" + rel }

    /// Also true for a link to something that exists.
    static func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }
}

/// Property lists of any format.
enum AppsPropertyList {
    /// Nil when it is not a dictionary or could not be read.
    static func read(_ path: String) -> [String: Any]? {
        // Never waits, should the path name a pipe.
        let file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var stat = stat()
        guard fstat(file, &stat) == 0, stat.st_mode & S_IFMT == S_IFREG, let data = try? handle.readToEnd() else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// A text or number as trimmed text; nil for anything else and for empty text.
    static func text(_ value: Any?) -> String? {
        let text: String
        switch value {
        case let value as String: text = AppsText.trimmed(value)
        case let value as NSNumber where CFGetTypeID(value) != CFBooleanGetTypeID(): text = value.stringValue
        default: return nil
        }
        return text.isEmpty ? nil : text
    }
}

/// `body` for every element, at most `limit` at a time, in the order of the list. Throws once the task is cancelled.
func appsConcurrentMap<Element: Sendable, Result: Sendable>(
    _ list: [Element], limit: Int, _ body: @escaping @Sendable (Int, Element) async throws -> Result
) async throws -> [Result] {
    try await withThrowingTaskGroup(of: (Int, Result).self) { group in
        var results = [Result?](repeating: nil, count: list.count), next = 0
        func startNext() throws {
            guard next < list.count else { return }
            try Task.checkCancellation()
            let index = next, element = list[index]
            next += 1
            group.addTask { (index, try await body(index, element)) }
        }
        for _ in 0..<limit { try startNext() }
        while let (index, result) = try await group.next() {
            results[index] = result
            try startNext()
        }
        try Task.checkCancellation()
        return results.compactMap { $0 }
    }
}
