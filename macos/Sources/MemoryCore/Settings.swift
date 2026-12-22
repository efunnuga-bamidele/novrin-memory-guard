import Foundation

public struct GuardSettings: Sendable, Equatable {
    public var warnLow = true
    public var muted: [String] = []
    public var budgets: [String: Int] = [:]
    public init() {}

    static func isIDByte(_ c: UInt8) -> Bool { isLetterOrDigit(c) || "._@+-".utf8.contains(c) }
    private static func isLetterOrDigit(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
    static func isValidID(_ id: String) -> Bool {
        id.utf8.first.map(isLetterOrDigit) ?? false && id.utf8.count <= 200 && id.utf8.allSatisfy(isIDByte)
    }

    /// Every field checked on its own; anything wrong is replaced by its default.
    init(_ json: JSON) {
        if case .bool(let on)? = json["warnLow"] { warnLow = on }
        if case .array(let ids)? = json["muted"] { setMuted(ids.compactMap(\.string)) }
        if case .object(let fields)? = json["budgets"] { setBudgets(Dictionary(fields.compactMap { f in f.value.int.map { (f.key, $0) } }, uniquingKeysWith: { $1 })) }
    }

    mutating func setMuted(_ ids: [String]) { muted = Set(ids.filter(Self.isValidID)).sorted() }
    mutating func setBudgets(_ new: [String: Int]) {
        budgets = new.filter { Self.isValidID($0.key) && (256 << 20...1024 << 30).contains($0.value) }
    }
}

/// One change from the window. It names what to unmute rather than sending a muted list, which may be
/// stale: a notification can mute an app meanwhile.
public enum SettingsChange: Sendable, Equatable {
    case warnLow(Bool), budgets([String: Int]), unmute(String)
}

/// settings.json, shared with the earlier Memory Guard. Fields this version does not know are kept.
struct SettingsFile {
    let folder: String
    private var url: URL { URL(fileURLWithPath: folder + "/settings.json") }
    private struct Malformed: Error {}

    /// Only a missing file is empty. One that cannot be read throws, so that nothing is written over it.
    private func raw() throws -> JSON {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .object([]) }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data), case .object = json else { throw Malformed() }
        return json
    }

    /// The settings now; the usual ones while the file cannot be read.
    func load() -> GuardSettings { GuardSettings((try? raw()) ?? .object([])) }

    /// Keeps a damaged file under a name of its own, never over an earlier one.
    private func setAside() throws {
        let day = Date.now.formatted(.iso8601.year().month().day())
        for n in 1... {
            let name = "settings damaged \(day)\(n == 1 ? "" : " \(n)").json"
            do { return try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: name)) }
            catch CocoaError.fileWriteFileExists { continue }
        }
    }

    @discardableResult func change(_ edit: (inout GuardSettings) -> Void) throws -> GuardSettings {
        let old: JSON
        do { old = try raw() } catch is Malformed { try setAside(); old = .object([]) }
        var settings = GuardSettings(old)
        edit(&settings)
        var fields: [JSON.Field] = [.init("warnLow", .bool(settings.warnLow)), .init("muted", .array(settings.muted.map(JSON.string))),
            .init("budgets", .object(settings.budgets.sorted { $0.key < $1.key }.map { .init($0.key, .int($0.value)) }))]
        if case .object(let all) = old { fields += all.filter { !["warnLow", "muted", "budgets"].contains($0.key) } }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(JSON.object(fields).text(indent: 0).utf8).write(to: url, options: .atomic)
        return settings
    }
}

/// JSON whose objects are written in the order given, as the earlier app wrote its files.
enum JSON: Sendable, Equatable, Decodable {
    struct Field: Sendable, Equatable {
        var key: String, value: JSON
        init(_ key: String, _ value: JSON) { self.key = key; self.value = value }
    }
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSON]), object([Field])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self).sorted { $0.key < $1.key }.map { Field($0.key, $0.value) }) }
    }

    subscript(key: String) -> JSON? {
        if case .object(let fields) = self { return fields.first { $0.key == key }?.value }
        return nil
    }
    var int: Int? { if case .int(let v) = self { v } else { nil } }
    var string: String? { if case .string(let v) = self { v } else { nil } }

    /// One line, or with `indent` one space deeper per level.
    func text(indent: Int? = nil) -> String {
        func list(_ open: String, _ parts: [String], _ close: String) -> String {
            guard let indent, !parts.isEmpty else { return open + parts.joined(separator: ",") + close }
            let pad = "\n" + String(repeating: " ", count: indent)
            return open + parts.map { pad + " " + $0 }.joined(separator: ",") + pad + close
        }
        let deeper = indent.map { $0 + 1 }
        switch self {
        case .null: return "null"
        case .bool(let v): return v ? "true" : "false"
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        case .string(let v): return Self.quoted(v)
        case .array(let v): return list("[", v.map { $0.text(indent: deeper) }, "]")
        case .object(let v): return list("{", v.map { Self.quoted($0.key) + (indent == nil ? ":" : ": ") + $0.value.text(indent: deeper) }, "}")
        }
    }

    private static func quoted(_ text: String) -> String {
        var out = "\""
        for u in text.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case _ where u.value < 32: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}
