import CareCore
import Foundation

/// What is running now.
public struct OpenPrograms: Sendable {
    /// In lower case: every app a program is inside, and the program itself. This is what `CareDependencies.openApps` needs.
    public private(set) var names: Set<String> = []
    /// The paths of those apps.
    private(set) var bundles: Set<String> = []

    /// Nil when `ps` did not answer.
    public static func read(_ run: ToolRunner) async -> OpenPrograms? {
        guard let text = await run("/bin/ps", ["-axo", "comm="]) else { return nil }
        var open = OpenPrograms()
        for line in SystemScan.split(text, at: "\n") {
            let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if command.isEmpty { continue }
            let parts = SystemScan.split(command, at: "/"), program = parts.last!
            open.names.insert((SystemScan.appName(program) ?? program).lowercased())
            for (n, part) in parts.enumerated() {
                guard let app = SystemScan.appName(part) else { continue }
                open.names.insert(app.lowercased())
                open.bundles.insert(parts[...n].joined(separator: "/"))
            }
        }
        return open
    }
}

extension OpenPrograms {
    /// What `CareDependencies.openOwners` needs: a look at what is open now, that knows cache folders by name.
    public static func owners(_ run: ToolRunner) async -> (@Sendable (_ cacheFolder: String) -> Bool)? {
        guard let running = await read(run) else { return nil }
        let apps = await AppNames(running: running, folders: [], run: run)
        if apps.isUnsure { return nil }
        return { apps.isOpen($0) }
    }
}

/// Names cache folders after their apps, and tells whether that app is open.
struct AppNames: Sendable {
    private let running: OpenPrograms?
    private var byID: [String: String] = [:]
    private var openIDs: Set<String> = []
    /// The id of an open app could not be read, so nobody can say that its caches are free.
    private(set) var isUnsure = false

    /// Cache folders named after a maker whose name is not in its app's bundle id.
    private static let makers = ["bravesoftware": "com.brave.browser"]

    /// `folders`: where installed apps are.
    init(running: OpenPrograms?, folders: [String], run: ToolRunner) async {
        self.running = running
        let installed = folders.flatMap { FileTree.children(of: $0) }
            .compactMap { entry in SystemScan.appName(entry.name, anyCase: true).map { (path: entry.path, name: $0) } }
        // Of macOS only what a person opens and quits: Safari, Music. Its services are always running.
        let open = (running?.bundles ?? []).filter { !SystemScan.starts($0, with: "/System/") || $0.contains("/System/Applications/") }
        let ids = await Self.bundleIDs(open.union(installed.map(\.path)), run)
        for app in installed { if let id = ids[app.path] { byID[id] = app.name } }
        openIDs = Set(open.compactMap { ids[$0] })
        isUnsure = open.contains { ids[$0] == nil && Self.hidesID($0) }
    }

    /// The app's name, or the folder's own when no app is known for it.
    func name(_ folder: String) -> String {
        let parts = SystemScan.split(Self.key(folder), at: ".")
        for count in stride(from: parts.count, to: 1, by: -1) {
            if let app = byID[parts[..<count].joined(separator: ".")] { return app }
        }
        return folder
    }

    func isOpen(_ folder: String) -> Bool {
        guard let running else { return false }
        let key = Self.key(folder)
        // Visual Studio Code keeps its files in "Code", and only its helpers are called that.
        return running.names.contains(key) || running.names.contains("\(key) helper") || openIDs.contains { Self.owns($0, key) }
    }
    /// Whether an installed app is known to own the folder. Of any other, "not open" means only that nobody can tell.
    func isKnown(_ folder: String) -> Bool {
        let key = Self.key(folder)
        return byID.contains { Self.owns($0.key, key) || $0.value.lowercased() == key }
    }
    private static func owns(_ id: String, _ key: String) -> Bool {
        id == key || SystemScan.starts(key, with: "\(id).") || SystemScan.starts(id, with: "\(key).") || id == makers[key]
            || SystemScan.split(id, at: ".").dropFirst().contains(key) // "Google" belongs to com.google.chrome
    }
    /// Whether an app has an id that the tool did not give, rather than none.
    private static func hidesID(_ bundle: String) -> Bool {
        let file = "\(bundle)/Contents/Info.plist"
        guard FileManager.default.fileExists(atPath: file) else { return false }
        guard let info = NSDictionary(contentsOfFile: file) else { return true }
        return info["CFBundleIdentifier"] is String
    }

    /// Without a team id in front of the bundle id, in lower case.
    private static func key(_ folder: String) -> String {
        let bytes = folder.utf8, team = bytes.prefix(10)
        let hasTeam = team.count == 10 && team.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
            && bytes.dropFirst(10).first == UInt8(ascii: ".")
        return (hasTeam ? String(decoding: bytes.dropFirst(11), as: UTF8.self) : folder).lowercased()
    }

    /// Asks eight at a time.
    private static func bundleIDs(_ bundles: Set<String>, _ run: ToolRunner) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            var waiting = bundles.makeIterator(), ids: [String: String] = [:]
            func askNext() {
                guard !Task.isCancelled, let bundle = waiting.next() else { return }
                group.addTask { (bundle, await bundleID(bundle, run)) }
            }
            for _ in 0..<8 { askNext() }
            while let (bundle, id) = await group.next() {
                ids[bundle] = id
                askNext()
            }
            return ids
        }
    }

    private static func bundleID(_ bundle: String, _ run: ToolRunner) async -> String? {
        let plist = "\(bundle)/Contents/Info.plist"
        let text = await run("/usr/bin/plutil", ["-extract", "CFBundleIdentifier", "raw", plist])
        guard let id = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty else { return nil }
        return id
    }
}
