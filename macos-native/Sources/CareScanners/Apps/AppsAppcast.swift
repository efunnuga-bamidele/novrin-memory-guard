import Foundation

/// The newest release a Sparkle appcast offers this Mac.
enum AppsAppcast: Equatable {
    case release(build: String, short: String?)
    /// It is a good appcast, with nothing suitable in it.
    case nothing

    private struct Item {
        var fields: [String: String] = [:]
        var system: String?
        func field(_ name: String) -> String { AppsText.trimmed(fields[name] ?? "") }
    }

    /// Nil when the text is not a readable appcast.
    static func newest(_ text: String, macOS: String) -> AppsAppcast? {
        let xml = Array(text.utf8)
        var items: [Item] = [], trail: [String] = [], isInItem = false, field: String?
        let isGood = AppsXML.read(xml) { event in
            switch event {
            case .open(let name, let attributes):
                if name == "item", trail == ["rss", "channel"] { items.append(Item()); isInItem = true }
                else if isInItem, trail.count == 3 {
                    let last = items.count - 1
                    if fields.contains(name) { field = name; items[last].fields[name] = "" }
                    else if name == "enclosure" {
                        for key in fields.prefix(2) where (items[last].fields[key] ?? "").isEmpty { items[last].fields[key] = attributes[key] }
                        items[last].system = attributes["sparkle:os"]
                    }
                }
                trail.append(name)
            case .text(let bytes, let isRaw):
                guard let field, trail.count == 4, items[items.count - 1].fields[field, default: ""].utf16.count < 200 else { return }
                let text = String(decoding: bytes, as: UTF8.self)
                items[items.count - 1].fields[field, default: ""] += isRaw ? text : AppsXML.decoded(text)
            case .close(let name):
                trail.removeLast()
                if name == field { field = nil }
                if name == "item", trail.count == 2 { isInItem = false }
            }
        }
        guard isGood, rss.matches(text) else { return nil }
        var best: (build: String, short: String?)?
        for item in items where suits(item, macOS) {
            let build = item.field("sparkle:version"), short = item.field("sparkle:shortVersionString")
            if let best, AppsVersion.compare(build, best.build) <= 0 { continue }
            best = (build, version.matches(short) ? short : nil)
        }
        return best.map { .release(build: $0.build, short: $0.short) } ?? .nothing
    }

    private static func suits(_ item: Item, _ macOS: String) -> Bool {
        if !item.field("sparkle:channel").isEmpty { return false }
        if let system = item.system, !system.isEmpty, !["macos", "osx"].contains(system.lowercased()) { return false }
        let least = item.field("sparkle:minimumSystemVersion"), most = item.field("sparkle:maximumSystemVersion")
        if !least.isEmpty, AppsVersion(macOS) == nil || AppsVersion(least) == nil || AppsVersion.compare(least, macOS) > 0 { return false }
        if !most.isEmpty, AppsVersion.compare(macOS, most) > 0 { return false }
        let build = item.field("sparkle:version")
        return version.matches(build) && AppsVersion(build) != nil
    }

    /// Text that may be shown as a version.
    static let version = AppsPattern(#"^[0-9A-Za-z][A-Za-z0-9_ .()+,-]{0,63}\z"#)
    private static let rss = AppsPattern(#"<rss[\s>]"#)
    private static let fields = ["sparkle:version", "sparkle:shortVersionString", "sparkle:minimumSystemVersion", "sparkle:maximumSystemVersion", "sparkle:channel"]
}

/// A small strict XML reader, one pass over the text.
enum AppsXML {
    enum Event {
        case open(String, [String: String])
        /// Raw text stands for itself; other text may hold references such as `&amp;`.
        case text(ArraySlice<UInt8>, isRaw: Bool)
        case close(String)
    }

    /// False when the text is not well formed or declares a document type (so no entities are ever expanded).
    static func read(_ xml: [UInt8], _ visit: (Event) -> Void) -> Bool {
        var stack: [String] = [], at = 0, roots = 0
        while at < xml.count {
            let tag = xml[at...].firstIndex(of: UInt8(ascii: "<")), text = xml[at..<(tag ?? xml.count)]
            if !stack.isEmpty { visit(.text(text, isRaw: false)) }
            else if !AppsText.trimmed(String(decoding: text, as: UTF8.self)).isEmpty { return false }
            guard let tag else { break }
            if let (start, end) = skipped.first(where: { xml[tag...].starts(with: $0.0.utf8) }) {
                let from = tag + start.utf8.count
                guard let stop = find(Array(end.utf8), in: xml, from: from) else { return false }
                if start == "<![CDATA[" {
                    if stack.isEmpty { return false }
                    visit(.text(xml[from..<stop], isRaw: true))
                }
                at = stop + end.utf8.count
                continue
            }
            var cursor = Cursor(xml: xml, at: tag + 1)
            if cursor.take("/") {
                guard let name = cursor.name(), cursor.space() >= 0, cursor.take(">"), stack.popLast() == name else { return false }
                visit(.close(name))
            } else {
                guard let first = cursor.next, !isLaterOnly(first), let name = cursor.name(), stack.count <= 60 else { return false }
                if stack.isEmpty { roots += 1; if roots > 1 { return false } }
                var attributes: [String: String] = [:]
                while let (key, value) = cursor.attribute() { attributes[key] = decoded(value) }
                cursor.space()
                let isEmpty = cursor.take("/")
                guard cursor.take(">") else { return false }
                visit(.open(name, attributes))
                if isEmpty { visit(.close(name)) } else { stack.append(name) }
            }
            at = cursor.at
        }
        return roots == 1 && stack.isEmpty
    }

    private static let skipped = [("<!--", "-->"), ("<![CDATA[", "]]>"), ("<?", "?>")]

    private static func find(_ needle: [UInt8], in xml: [UInt8], from: Int) -> Int? {
        var at = from
        while let start = xml[at...].firstIndex(of: needle[0]) {
            if xml[start...].starts(with: needle) { return start }
            at = start + 1
        }
        return nil
    }

    /// May stand in a name, but not first.
    private static func isLaterOnly(_ byte: UInt8) -> Bool { !(byte == UInt8(ascii: "_") || (65...90).contains(byte) || (97...122).contains(byte)) }

    private struct Cursor {
        let xml: [UInt8]
        var at: Int
        var next: UInt8? { at < xml.count ? xml[at] : nil }

        mutating func take(_ character: Unicode.Scalar) -> Bool {
            guard next == UInt8(ascii: character) else { return false }
            at += 1
            return true
        }

        @discardableResult mutating func space() -> Int {
            let start = at
            while let next, next == 0x20 || (0x09...0x0D).contains(next) { at += 1 }
            return at - start
        }

        mutating func name() -> String? {
            let start = at
            while let next, !isLaterOnly(next) || (48...58).contains(next) || next == UInt8(ascii: ".") || next == UInt8(ascii: "-") { at += 1 }
            return at > start ? String(decoding: xml[start..<at], as: UTF8.self) : nil
        }

        /// ` name="value"`; nil, without moving, when there is none here.
        mutating func attribute() -> (String, String)? {
            let start = at
            if space() > 0, let first = next, !isLaterOnly(first), let name = name() {
                space()
                if take("=") {
                    space()
                    if let quote = next, quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'"),
                       let end = xml[(at + 1)...].firstIndex(where: { $0 == quote || $0 == UInt8(ascii: "<") }), xml[end] == quote {
                        let value = String(decoding: xml[(at + 1)..<end], as: UTF8.self)
                        at = end + 1
                        return (name, value)
                    }
                }
            }
            at = start
            return nil
        }
    }

    private static let reference = AppsPattern(#"^(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7}))\z"#)
    private static let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]

    /// With the references written out. One that means nothing stays as it is.
    static func decoded(_ text: String) -> String {
        var pieces = AppsText.parts(text, by: "&")[...], out = pieces.removeFirst()
        for piece in pieces {
            let name = String(Substring(piece.utf8.prefix { $0 != UInt8(ascii: ";") }))
            if name.utf8.count < piece.utf8.count, let character = character(name) {
                out += character + String(Substring(piece.utf8.dropFirst(name.utf8.count + 1)))
            } else { out += "&" + piece }
        }
        return out
    }

    private static func character(_ name: String) -> String? {
        if let known = named[name] { return known }
        guard let match = reference.groups(in: name), let code = match[1].isEmpty ? UInt32(match[2]) : UInt32(match[1], radix: 16), code > 0 else { return nil }
        return Unicode.Scalar(code).map { String($0) }
    }
}
