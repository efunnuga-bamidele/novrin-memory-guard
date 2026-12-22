import Foundation

/// An app with everything started from it, or a program that belongs to no app.
public struct AppGroup: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case app, service, process }
    public enum Reason: String, Sendable { case terminal, service }

    public var id, name: String
    public var kind: Kind
    public var bundle: String?
    public var bytes: Int
    public var pids: [Int32] = []
    /// Why it is never offered for quitting; nil when it may be.
    public var reason: Reason?
    public var budget: Int?
    /// Growth over the last 30 minutes, when known.
    public var grew: Int?

    public var closable: Bool { reason == nil }
    public var over: Bool { budget.map { bytes > $0 } ?? false }

    /// "Chrome" for Google Chrome: the word of the name that ends the id, else the first word.
    public var shortName: String {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let last = id.split(separator: ".").last?.lowercased()
        return words.first { $0.lowercased() == last } ?? words.first ?? name
    }
}

extension AppGroup {
    private static let systemPrefixes = ["/System/Library/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/", "/private/", "/Library/Developer/"]
    // Quitting a terminal ends everything running in it.
    private static let terminals: Set = ["Terminal", "iTerm", "iTerm2", "Ghostty", "kitty", "Alacritty", "WezTerm", "Warp", "Hyper", "Tabby", "Rio"]
    private static let terminalIDs: Set = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.mitchellh.ghostty", "dev.commandline.waveterm", "com.termius-dmg.mac"]

    static func isSystemPath(_ path: String) -> Bool { !path.hasPrefix("/") || systemPrefixes.contains { path.hasPrefix($0) } }

    /// The outermost app bundle a path is inside.
    static func bundle(of command: String) -> String? {
        if let inside = command.range(of: ".app/", options: .literal) { return String(command[..<inside.lowerBound]) + ".app" }
        return command.hasSuffix(".app") ? command : nil
    }

    /// The user's processes by app, largest first. Each joins the nearest ancestor that runs from an app
    /// bundle, so helpers and a terminal's shells count with it. Memory Guard and its children are left out.
    static func list(_ processes: [ProcessReading], user: uid_t, own: Int32?, identifier: (String) -> String?) -> [AppGroup] {
        let byPid = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
        func ancestry(_ p: ProcessReading) -> some Sequence<ProcessReading> { sequence(first: p) { byPid[$0.parent] }.prefix(64) }
        func app(_ p: ProcessReading) -> String? {
            for q in ancestry(p) {
                if q.user == user, let found = bundle(of: q.command) { return found }
                if q.parent <= 1 { break }
            }
            return nil
        }
        var groups: [String: AppGroup] = [:]
        for p in processes where p.user == user {
            if let own, ancestry(p).contains(where: { $0.pid == own }) { continue }
            let group: AppGroup
            if let bundle = app(p) {
                let name = String((bundle as NSString).lastPathComponent.dropLast(4)), found = identifier(bundle)
                let system = isSystemPath(bundle), terminal = terminals.contains(name) || found.map(terminalIDs.contains) ?? false
                group = AppGroup(id: found ?? plainID(name), name: name, kind: system ? .service : .app, bundle: bundle, bytes: 0,
                                 reason: system ? .service : terminal ? .terminal : nil)
            } else {
                group = AppGroup(id: "process:\(p.command)", name: (p.command as NSString).lastPathComponent,
                                 kind: isSystemPath(p.command) ? .service : .process, bytes: 0, reason: .service)
            }
            groups[group.id, default: group].bytes += p.bytes
            groups[group.id]!.pids.append(p.pid)
        }
        return groups.values.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }

    private static func plainID(_ name: String) -> String {
        String(decoding: name.utf16.map { $0 < 128 && GuardSettings.isIDByte(UInt8($0)) ? UInt8($0) : 45 }, as: UTF8.self)
    }
}
