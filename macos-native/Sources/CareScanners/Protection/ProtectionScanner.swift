import CareCore
import Foundation

/// What the Protection view needs besides the items.
public struct ProtectionData: Sendable, Equatable {
    public struct Shield: Sendable, Equatable {
        public let isInstalled: Bool
        public let path: String
    }
    /// A kind of app permission that has its own page in System Settings.
    public struct Permission: Identifiable, Sendable, Equatable {
        public let id: String
        public let name: String
    }
    public let shield: Shield
    public let permissions: [Permission]
    /// The ids of the groups that could not be read in full: an empty one of these must not be called empty.
    public let unread: Set<String>
}

/// Protection: browsing history and cookies in each browser profile, whether Novrin Shield is here, and the app
/// permissions macOS can show. Only reads, and only ever names the files the policy lists.
/// Its groups are history and cookies; its data is `ProtectionData`.
public struct ProtectionScanner: SectionScanner {
    public static let shieldPath = "/Applications/Novrin Shield.app"
    private static let download = URL(string: "https://github.com/efunnuga-bamidele/novrin-shield/releases/latest")!
    private static let permissions: [ProtectionData.Permission] = [
        .init(id: "camera", name: "Camera"), .init(id: "microphone", name: "Microphone"), .init(id: "screen", name: "Screen recording"),
        .init(id: "location", name: "Location"), .init(id: "accessibility", name: "Accessibility"),
        .init(id: "automation", name: "Automation"), .init(id: "disk", name: "Full Disk Access"),
    ]

    private let shield: String

    public init(shield: String = ProtectionScanner.shieldPath) { self.shield = shield }

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        context.progress("Checking which browsers are open", 0)
        let running = await OpenPrograms.read(context.run)
        try Task.checkCancellation() // a tool that was cut short says nothing about the Mac

        var pass = ProtectionPass(running: running)
        let profiles = pass.draft.profiles(home: context.home, for: ["history", "cookies"])
        for (n, profile) in profiles.enumerated() {
            context.progress(profile.label, 0.1 + 0.6 * Double(n) / Double(profiles.count))
            try pass.offer(Policy.chromiumFiles, below: profile.path, browser: profile.browser, label: profile.label)
        }
        context.progress("Safari", 0.75)
        try pass.offer(Policy.safariFiles, below: context.home, browser: "Safari", label: "Safari")
        context.progress("Firefox", 0.85)
        let firefox = pass.draft.list(["cookies"], "\(context.home)/Library/Application Support/Firefox/Profiles", "The Firefox folder")
            .filter(\.stat.isDirectory)
        for profile in firefox {
            // "a1b2.work" is the profile "work".
            let parts = SystemScan.split(profile.name, at: "."), name = parts.count > 1 ? parts.dropFirst().joined(separator: ".") : profile.name
            try pass.offer(Policy.firefoxFiles, below: profile.path, browser: "Firefox", label: firefox.count > 1 ? "Firefox (\(name))" : "Firefox")
        }
        context.progress("Done", 1)
        let data = ProtectionData(shield: .init(isInstalled: access(shield, F_OK) == 0, path: shield), permissions: Self.permissions,
                                  unread: pass.draft.unread)
        return ScanFindings(groups: pass.draft.groups, limits: pass.draft.limits, data: data)
    }

    /// "openShield", without an argument: the malware scan belongs to Novrin Shield, so this opens it, or the page to get
    /// it from. `openURL` opens a page in the person's browser.
    public static func actions(run: ToolRunner, openURL: @escaping @Sendable (URL) async throws -> Void,
                               shield: String = shieldPath) -> [String: CareAction] {
        ["openShield": { _, _ in
            if access(shield, F_OK) != 0 {
                try await openURL(download)
                return .done("Novrin Shield is not installed. Its download page is open in your browser.")
            }
            if await run("/usr/bin/open", ["-a", shield]) == nil { return .failed("Novrin Shield did not open.") }
            return .done("Novrin Shield is open. Start the malware scan there.")
        }]
    }
}

/// One scan under way.
private struct ProtectionPass {
    let running: OpenPrograms?
    var draft = SystemScan.Draft([
        ItemGroup(id: "history", title: "Browsing history", note: "The list of sites you visited. Remove all the files of one browser together. Firefox keeps its history and bookmarks in one file, so its history is not offered.", items: []),
        ItemGroup(id: "cookies", title: "Cookies", note: "Small files that keep you signed in to websites. Removing them signs you out. Remove all the files of one browser together.", items: []),
    ])

    /// Offers those of `files`, paths below `base`, that exist. Never ticked: they are the person's own.
    mutating func offer(_ files: [String], below base: String, browser: String, label: String) throws {
        var folders: [(path: String, names: [String])] = []
        for file in files {
            let parts = SystemScan.split(file, at: "/"), folder = ([base] + parts.dropLast()).joined(separator: "/")
            if let n = folders.firstIndex(where: { $0.path == folder }) { folders[n].names.append(parts.last!) }
            else { folders.append((folder, [parts.last!])) }
        }
        for folder in folders {
            try Task.checkCancellation()
            // The same folder can hold history and cookies, so an unreadable one counts for both groups.
            let about = Set(folder.names.map(Self.group)).sorted()
            for entry in draft.list(about, folder.path, "The \(label) data folder") where folder.names.contains(entry.name) && entry.stat.isFile {
                let group = Self.group(entry.name)
                draft.add(FoundItem(path: entry.path, name: "\(label) \(group)\(Self.helper(entry.name))", bytes: entry.stat.used, mode: .delete,
                                    selected: false, blocked: blocked(browser), kind: group == "cookies" ? .cookies : nil, quit: browser), to: group)
            }
        }
    }

    private func blocked(_ browser: String) -> String? {
        guard let running else { return "Memory Guard could not check whether \(browser) is open. Scan again." }
        return running.names.contains(browser.lowercased()) ? "Quit \(browser) first." : nil
    }

    private static func group(_ file: String) -> String { file.lowercased().contains("cookies") ? "cookies" : "history" }

    /// What to call the small files a browser keeps beside its database.
    private static func helper(_ file: String) -> String {
        if file.hasSuffix("-journal") { return " (unfinished changes)" }
        if file.hasSuffix("-wal") { return " (latest changes)" }
        return file.hasSuffix("-shm") ? " (helper file)" : ""
    }
}
