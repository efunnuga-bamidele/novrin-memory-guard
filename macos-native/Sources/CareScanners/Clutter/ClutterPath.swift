import Foundation

/// Path text, byte for byte, for the Clutter and Lens scans. CareCore's own helpers for this are internal to it.
enum ClutterPath {
    /// The path below `folder`, without a leading slash; nil when `path` is not inside it.
    static func relative(_ path: String, to folder: String) -> String? {
        let all = path.utf8, prefix = folder.utf8
        guard all.count > prefix.count + 1, all.starts(with: prefix) else { return nil }
        let slash = all.index(all.startIndex, offsetBy: prefix.count)
        return all[slash] == UInt8(ascii: "/") ? String(path[all.index(after: slash)...]) : nil
    }

    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
    }

    /// In lower case, without the dot; "" when there is none.
    static func fileExtension(_ name: String) -> String {
        let bytes = name.utf8
        guard let dot = bytes.lastIndex(of: UInt8(ascii: ".")) else { return "" }
        return String(name[bytes.index(after: dot)...]).lowercased()
    }

    static func isHidden(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") }

    static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
}
