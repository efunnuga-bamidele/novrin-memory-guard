import CareCore
import Foundation

/// What the Applications view shows besides the items.
public struct AppsData: Sendable, Equatable {
    public struct App: Sendable, Equatable, Identifiable {
        /// The bundle id. Two copies of an app share it; `id` tells them apart.
        public let appID: String
        public let name: String
        public let version: String?
        public let path: String
        public let bytes: Int
        /// What it keeps in the Library, also the part that stays.
        public let dataBytes: Int
        public let isRunning: Bool
        public let lastUsed: Date?
        public var id: String { path }

        public init(appID: String, name: String, version: String?, path: String, bytes: Int, dataBytes: Int, isRunning: Bool, lastUsed: Date?) {
            self.appID = appID
            self.name = name
            self.version = version
            self.path = path
            self.bytes = bytes
            self.dataBytes = dataBytes
            self.isRunning = isRunning
            self.lastUsed = lastUsed
        }
    }

    public let apps: [App]
    public init(apps: [App]) { self.apps = apps }
}

/// Applications: what is installed, the files each app keeps in the Library, and what deleted apps left behind.
/// A file is tied to an app only by an exact rule. Whatever cannot be decided is not offered.
public struct AppsScanner: SectionScanner {
    /// The groups' ids.
    public static let uninstallGroup = "uninstall", leftoversGroup = "leftovers"

    private let folders: [String]?

    public init() { folders = nil }
    /// Looks for apps in these folders only.
    init(folders: [String]) { self.folders = folders }

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        context.progress("Installed apps", 0)
        var limits = Limits()
        let inventory = try await AppsInventory(folders: folders ?? AppsInventory.defaultFolders(home: context.home))
        if !inventory.unread.isEmpty {
            let names = inventory.unread.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: ", ")
            limits.add("Left out because their information could not be read: \(names).")
        }
        let helpers = try inventory.helpers()
        let known = inventory.apps.map { AppsInventory.Known(id: $0.id, app: $0) } + helpers.known
        let entries = try Self.entries(home: context.home, &limits)

        // Asked once, and only when some shared folder needs it.
        let signatures = entries.contains { $0.area.isShared } ? try await Self.signatures(inventory.apps.map(\.path) + helpers.paths, context.run) : []
        let (uninstall, apps) = try await Self.installed(context, inventory, known, signatures, entries, &limits)
        let leftovers = try await Self.leftovers(context, inventory, known, signatures, entries, isUnsure: inventory.isUnsure || helpers.isUnsure, &limits)
        context.progress("Applications", 1)
        return ScanFindings(groups: [
            ItemGroup(id: Self.uninstallGroup, title: "Uninstall apps",
                      note: "Apps and the files they keep in your Library. They go to the Trash.", items: uninstall),
            ItemGroup(id: Self.leftoversGroup, title: "Leftovers",
                      note: "Settings and data of apps that are no longer installed. They go to the Trash, so you can put them back. An app on a disk that is not connected looks deleted too.", items: leftovers),
        ], limits: limits.sentences, data: AppsData(apps: apps))
    }

    private static let isPrivate = "It can hold bookmarks or saved passwords, so it stays."

    /// What could not be checked: each sentence once, in the order found.
    private struct Limits {
        private(set) var sentences: [String] = []
        mutating func add(_ sentence: String) { if !sentences.contains(sentence) { sentences.append(sentence) } }
        mutating func noAccess(_ what: String) {
            add("\(what) could not be read. Allow Full Disk Access for Memory Guard to include it.")
        }
    }

    /// What the signature of an app or a helper says it may use; nil when it could not be read.
    private struct Signature: Sendable {
        let path: String
        let text: String?
    }

    /// A shared folder can carry a name unlike its app's, so every installed app is asked which ones it uses,
    /// and so is every helper inside it: an extension can have a shared folder that its app does not name.
    private static func signatures(_ paths: [String], _ run: ToolRunner) async throws -> [Signature] {
        try await appsConcurrentMap(paths, limit: 6) { _, path in
            Signature(path: path, text: await run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", path]))
        }
    }

    /// Why a shared folder stays when `app` goes: another app uses it, or may.
    private static func sharer(of folder: String, besides app: AppsInventory.App, _ signatures: [Signature]) -> String? {
        let others = signatures.filter { $0.path != app.path && !AppsText.starts($0.path, with: app.path + "/") }
        if others.contains(where: { $0.text.map { claims($0, folder) } ?? false }) { return "Another app uses this too." }
        return others.contains { $0.text == nil } ? "Memory Guard could not see whether another app uses this too." : nil
    }

    private struct LibraryEntry: Sendable {
        let area: AppsArea
        let file: FileTree.Entry
    }

    private static func entries(home: String, _ limits: inout Limits) throws -> [LibraryEntry] {
        var entries: [LibraryEntry] = []
        for area in AppsArea.allCases {
            try Task.checkCancellation()
            let files = FileTree.children(of: AppsText.path(home, "Library/\(area.rawValue)"), onError: { _, _ in limits.noAccess("Library › \(area.rawValue)") })
            entries += files.filter { !$0.stat.isLink && $0.name.utf8.first != UInt8(ascii: ".") }.map { LibraryEntry(area: area, file: $0) }
        }
        return entries
    }

    // MARK: Installed apps and their data

    private static func installed(_ context: ScanContext, _ inventory: AppsInventory, _ known: [AppsInventory.Known], _ signatures: [Signature], _ entries: [LibraryEntry],
                                  _ limits: inout Limits) async throws -> ([FoundItem], [AppsData.App]) {
        let apps = inventory.apps.filter { !$0.isOffLimits && !$0.isLink }
        let programs = await context.run("/bin/ps", ["-axo", "comm="]).map { AppsText.parts($0, by: "\n") }
        let ownership = AppsOwnership(apps: inventory.apps, known: known)
        var data: [String: [LibraryEntry]] = [:]
        for entry in entries {
            try Task.checkCancellation()
            if let app = ownership.owner(of: entry.file.name, in: entry.area) { data[app.id, default: []].append(entry) }
        }
        let opened = try await appsConcurrentMap(apps, limit: 6) { _, app in await lastUsed(app.path, context.run) }

        var items: [FoundItem] = [], list: [AppsData.App] = []
        for (index, app) in apps.enumerated() {
            context.progress(app.name, 0.1 + 0.6 * Double(index) / Double(apps.count))
            let isRunning = programs.map { $0.contains { AppsText.starts($0, with: app.path + "/") } }
            let busy: String? = switch isRunning {
            case true?: "Quit \(app.name) first."
            case false?: nil
            case nil: "Memory Guard could not tell whether it is running. Scan again."
            }
            let hasTwin = inventory.apps.contains { $0.number != app.number && $0.id == app.id }
            let twin = hasTwin ? "Another copy of \(app.name) uses this too." : nil

            let bytes = try FileTree.size(of: app.path) { _, _ in
                limits.add("Parts of some apps could not be read, so they may be larger than shown.")
            }
            items.append(FoundItem(path: app.path, name: app.name, bytes: bytes, detail: app.version.map { "Version \($0)" }, mode: .trash,
                                   blocked: busy ?? Policy.refusal(app.path, mode: .trash, home: context.home),
                                   kind: .app, quit: app.name, appID: app.id))
            var dataBytes = 0
            for entry in data[app.id] ?? [] {
                let file = entry.file, isRefused = Policy.refusal(file.path, mode: .trash, home: context.home) != nil
                // Shown but kept, so that nobody thinks the uninstall took it.
                if isRefused, !Policy.isVaultName(AppsID.bare(file.name)) { continue }
                let bytes = try FileTree.size(of: file.path) { _, _ in
                    if !isRefused { limits.noAccess("Part of Library › \(entry.area.rawValue)") }
                }
                let blocked = try isRefused ? isPrivate : busy ?? twin ?? (entry.area.isShared ? sharer(of: file.name, besides: app, signatures) : nil) ?? (FileTree.isVault(file.path) ? isPrivate : nil)
                items.append(FoundItem(path: file.path, name: file.name, bytes: bytes, detail: "\(app.name): \(entry.area.label.lowercased())",
                                       mode: .trash, blocked: blocked, kind: "App data", quit: app.name, appID: app.id))
                dataBytes += bytes
            }
            list.append(AppsData.App(appID: app.id, name: app.name, version: app.version, path: app.path, bytes: bytes, dataBytes: dataBytes,
                                     isRunning: isRunning ?? false, lastUsed: opened[index]))
        }
        return (items, list)
    }

    private static let usedDate = AppsPattern(#"^([0-9]{4}-[0-9]{2}-[0-9]{2}) ([0-9]{2}:[0-9]{2}:[0-9]{2}) ([+-][0-9]{4})\z"#)

    /// When Spotlight last saw it opened.
    private static func lastUsed(_ path: String, _ run: ToolRunner) async -> Date? {
        guard let answer = await run("/usr/bin/mdls", ["-raw", "-name", "kMDItemLastUsedDate", path]),
              let parts = usedDate.groups(in: AppsText.trimmed(answer)) else { return nil }
        return try? Date("\(parts[1])T\(parts[2])\(parts[3])", strategy: Date.ISO8601FormatStyle(timeZoneSeparator: .omitted))
    }

    // MARK: What deleted apps left

    private struct Candidate: Sendable {
        let id: String
        let entry: LibraryEntry
    }

    private static func leftovers(_ context: ScanContext, _ inventory: AppsInventory, _ known: [AppsInventory.Known], _ signatures: [Signature], _ entries: [LibraryEntry],
                                  isUnsure: Bool, _ limits: inout Limits) async throws -> [FoundItem] {
        let unknown = "Leftovers were not looked for, because "
        if isUnsure {
            limits.add("\(unknown)Memory Guard could not read every installed app.")
            return []
        }
        let candidates = try candidates(entries, known, home: context.home)
        if candidates.isEmpty { return [] }
        // Spotlight answers "nothing found" when it is switched off, so it must first find something that is always there.
        guard let probe = await search("kMDItemCFBundleIdentifier == 'com.apple.finder'", context.run), !probe.isEmpty else {
            limits.add("\(unknown)Spotlight search is not answering.")
            return []
        }
        let gone = try await goneIDs(candidates, context, &limits)
        let left = candidates.filter { gone.contains($0.id) }

        if left.contains(where: { $0.entry.area.isShared }), signatures.contains(where: { $0.text == nil }) {
            limits.add("Shared folders of deleted apps were left out, because Memory Guard could not see which ones your apps use.")
        }
        var items: [FoundItem] = []
        for candidate in left {
            try Task.checkCancellation()
            let area = candidate.entry.area, file = candidate.entry.file
            if area.isShared, signatures.contains(where: { $0.text.map { claims($0, file.name) } ?? true }) { continue }
            if area == .launchAgents, !isOrphan(agent: file.path) { continue }
            let (newest, bytes, isWhole) = try measure(file)
            guard isWhole else { limits.noAccess("Part of Library › \(area.rawValue)"); continue }
            let isRecent = context.now.timeIntervalSince(newest) < 30 * 24 * 3600
            // A settings file can belong to a tool that is no app; a sandbox folder cannot.
            if isRecent && !area.isSandbox { continue }
            if try FileTree.isVault(file.path) { continue }
            let note = isRecent ? " · used in the last 30 days, so check that the app is gone" : ""
            items.append(FoundItem(path: file.path, name: candidate.id, bytes: bytes, detail: "\(area.label) · \(file.name)\(note)", mode: .trash,
                                   date: newest, kind: ItemKind(rawValue: area.label)))
        }
        return items
    }

    /// The entries whose name alone does not tie them to an installed app or its maker.
    private static func candidates(_ entries: [LibraryEntry], _ known: [AppsInventory.Known], home: String) throws -> [Candidate] {
        let ids = Set(known.map { $0.id.lowercased() }), vendors = Set(ids.map(AppsID.vendor))
        return try entries.compactMap { entry in
            try Task.checkCancellation()
            guard let id = entry.area.leftoverID(entry.file.name), AppsID.isForeign(id),
                  Policy.refusal(entry.file.path, mode: .trash, home: home) == nil, !vendors.contains(AppsID.vendor(id)) else { return nil }
            let low = id.lowercased()
            if ids.contains(where: { AppsText.starts(low, with: $0) || AppsText.starts($0, with: low) }) { return nil }
            return Candidate(id: id, entry: entry)
        }
    }

    /// The ids of which Spotlight knows no app, nor any other app of the same maker, on any disk.
    private static func goneIDs(_ candidates: [Candidate], _ context: ScanContext, _ limits: inout Limits) async throws -> Set<String> {
        var seen = Set<String>()
        let ids = candidates.map(\.id).filter { seen.insert($0).inserted }
        let answers = try await appsConcurrentMap(ids, limit: 6) { index, id in
            context.progress(id, 0.7 + 0.2 * Double(index) / Double(ids.count))
            return await search("kMDItemCFBundleIdentifier == '\(id)' || kMDItemCFBundleIdentifier == '\(AppsID.vendor(id)).*'c", context.run)
        }
        if answers.contains(nil) { limits.add("Some possible leftovers were left out, because Spotlight search did not answer.") }
        return Set(zip(ids, answers).filter { $0.1 == "" }.map(\.0))
    }

    private static func search(_ query: String, _ run: ToolRunner) async -> String? {
        await run("/usr/bin/mdfind", [query]).map(AppsText.trimmed)
    }

    /// Whether an app's signature names this folder as one it uses.
    private static func claims(_ entitlements: String, _ folder: String) -> Bool {
        entitlements.utf8.contains(">\(folder)<".utf8)
    }

    /// A background item may be a person's own script or a command-line service: only one whose program is gone is left over.
    private static func isOrphan(agent file: String) -> Bool {
        guard let agent = AppsPropertyList.read(file),
              let program = AppsPropertyList.text(agent["Program"]) ?? AppsPropertyList.text((agent["ProgramArguments"] as? [Any])?.first),
              program.utf8.first == UInt8(ascii: "/") else { return false }
        // A program on a disk that is not connected now is not gone.
        let parts = AppsText.parts(program, by: "/")
        if parts.count > 2, parts[1] == "Volumes", TrashCan.isMissing("/Volumes/\(parts[2])") { return false }
        return TrashCan.isMissing(program)
    }

    /// Disk use and the newest change inside; not whole when part of it could not be read.
    private static func measure(_ file: FileTree.Entry) throws -> (newest: Date, bytes: Int, isWhole: Bool) {
        var newest = file.stat.modified, bytes = file.stat.used, isWhole = true
        try FileTree.walk(file.path, onError: { _, _ in isWhole = false }) { entry in
            newest = max(newest, entry.stat.modified)
            bytes += entry.stat.used
            return .enter
        }
        return (newest, bytes, isWhole)
    }
}

private extension FileStat {
    var modified: Date {
        Date(timeIntervalSince1970: Double(raw.st_mtimespec.tv_sec) + Double(raw.st_mtimespec.tv_nsec) / 1e9)
    }
}
