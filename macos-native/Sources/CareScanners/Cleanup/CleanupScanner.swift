import CareCore
import Foundation
import System

/// What the Junk Cleanup view needs besides the items.
public struct CleanupData: Sendable, Equatable {
    /// The ids of the groups that could not be read in full: an empty one of these must not be called empty.
    public let unread: Set<String>
}

/// Junk Cleanup: caches, logs, developer leftovers, Mail's attachment copies and the Trash. Only reads.
/// Its groups are caches, browser, logs, dev, mail and trash; its data is `CleanupData`.
public struct CleanupScanner: SectionScanner {
    /// Cleanup only removes.
    public static let actions: [String: CareAction] = [:]

    private let applicationFolders: [String]?

    /// `applicationFolders`: where installed apps are, when not in the usual places.
    public init(applicationFolders: [String]? = nil) { self.applicationFolders = applicationFolders }

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        context.progress("Looking at your apps", 0)
        let running = await OpenPrograms.read(context.run)
        let folders = applicationFolders ?? ["/Applications", "/Applications/Utilities", "/System/Applications", "\(context.home)/Applications"]
        let apps = await AppNames(running: running, folders: folders, run: context.run)
        try Task.checkCancellation() // a tool that was cut short says nothing about the Mac

        var pass = CleanupPass(context: context, running: running, apps: apps)
        try pass.appCaches()
        try pass.containerCaches()
        try pass.webCaches()
        try pass.browserCaches()
        try pass.logs()
        try pass.developerFiles()
        try pass.mailCopies()
        try pass.trash()
        context.progress("Done", 1)
        return ScanFindings(groups: pass.draft.groups, limits: pass.draft.limits, data: CleanupData(unread: pass.draft.unread))
    }
}

/// One scan under way.
private struct CleanupPass {
    let context: ScanContext
    let running: OpenPrograms?
    let apps: AppNames
    var draft: SystemScan.Draft

    private static let day: TimeInterval = 24 * 3600
    private static let notWhole = "Memory Guard could not read all of it, so it stays."
    private static let openNow = "Open now: quit it first for a full clean"
    private static let unknown = "No installed app is known to use this"
    /// Folders of ~/Library/Caches that hold downloads or builds, slow to get back. Lower case.
    private static let developerCaches: Set = ["homebrew", "electron", "electron-builder", "ms-playwright", "ms-playwright-go", "pip", "cocoapods",
                                               "yarn", "go-build", "puppeteer", "cypress", "node-gyp", "pnpm", "pypoetry", "org.swift.swiftpm"]
    private static let developerFolders: [(path: String, what: String, detail: String, name: @Sendable (String) -> String)] = [
        ("Library/Developer/Xcode/DerivedData", "The Xcode build folder", "Xcode build files", withoutBuildHash),
        ("Library/Developer/Xcode/iOS DeviceSupport", "The Xcode device support folder", "Xcode files for a connected device", { $0 }),
        ("Library/Developer/CoreSimulator/Caches", "The simulator cache folder", "Simulator cache", { "Simulator \($0)" }),
        (".npm/_cacache", "The npm cache folder", "npm downloads", { "npm \($0)" }),
        (".gradle/caches", "The Gradle cache folder", "Gradle downloads", { "Gradle \($0)" }),
    ]
    private static let cacheNames = ["Cache": "web files", "Code Cache": "page scripts", "GPUCache": "graphics", "CachedData": "saved data",
                                     "DawnGraphiteCache": "graphics (Graphite)", "DawnWebGPUCache": "graphics (WebGPU)"]

    init(context: ScanContext, running: OpenPrograms?, apps: AppNames) {
        self.context = context
        self.running = running
        self.apps = apps
        draft = SystemScan.Draft([
            ItemGroup(id: "caches", title: "App caches", note: "Files that apps keep to start faster. Apps make them again when they need them.", items: []),
            ItemGroup(id: "browser", title: "Browser caches", note: "Copies of web pages and pictures. Sites may load a little slower the first time.", items: []),
            ItemGroup(id: "logs", title: "Logs", note: "Notes that apps write about what they did. Logs from the last day are not ticked.", items: []),
            ItemGroup(id: "dev", title: "Developer leftovers", note: "Downloads and build files from developer tools. They are downloaded or built again when needed.", items: []),
            ItemGroup(id: "mail", title: "Mail attachment copies", note: "Copies made when you opened an attachment in Mail. The originals stay in your messages.", items: []),
            ItemGroup(id: "trash", title: "Trash", note: "Things you already threw away. Removing them here is permanent.", items: []),
        ])
        if running == nil { draft.limit("Memory Guard could not see which apps are open, so no app or browser caches are ticked.") }
    }

    // MARK: The areas

    mutating func appCaches() throws {
        for entry in draft.list(["caches"], at("Library/Caches"), "The app caches folder") {
            context.progress(entry.name, 0.1)
            if Self.developerCaches.contains(entry.name.lowercased()) {
                try add(entry.path, entry.stat, to: "dev", "Some developer caches", name: entry.name, detail: "Developer downloads")
            } else {
                try add(entry.path, entry.stat, to: "caches", "Some app caches", name: apps.name(entry.name), owner: owner(entry.name))
            }
        }
    }

    mutating func containerCaches() throws {
        for box in draft.list(["caches"], at("Library/Containers"), "The app containers folder") where box.stat.isDirectory {
            context.progress(box.name, 0.35)
            let inside = draft.list(["caches"], "\(box.path)/Data/Library/Caches", "Some app caches", many: true), name = apps.name(box.name)
            for entry in inside {
                try add(entry.path, entry.stat, to: "caches", "Some app caches", name: inside.count > 1 ? "\(name) (\(entry.name))" : name,
                        owner: owner(box.name))
            }
        }
    }

    /// Apps built on Chromium keep web caches beside their settings: Application Support/<App>/Cache.
    mutating func webCaches() throws {
        for box in draft.list(["caches"], at("Library/Application Support"), "The app data folder") where box.stat.isDirectory {
            for kind in Policy.cacheFolders {
                let path = SystemScan.join(box.path, kind)
                do {
                    let stat = try FileStat(at: path)
                    guard stat.isDirectory else { continue }
                    try add(path, stat, to: "caches", "Some app caches", name: "\(apps.name(box.name)): \(Self.cacheNames[kind] ?? kind)",
                            owner: owner(box.name))
                } catch let error as Errno {
                    // macOS closes some of its own folders to everyone; those hold no web caches.
                    if error == .noSuchFileOrDirectory || SystemScan.isApple(box.name) { continue }
                    draft.failed(["caches"], "Some app caches", many: true, error)
                }
            }
        }
    }

    mutating func browserCaches() throws {
        for profile in draft.profiles(home: context.home, for: ["browser"]) {
            context.progress(profile.label, 0.5)
            let isOpen = running?.names.contains(profile.browser.lowercased()) ?? false
            let owner = isOpen ? Owner(detail: Self.openNow, quit: profile.browser) : Owner(select: running != nil, quit: profile.browser)
            for entry in draft.list(["browser"], profile.path, "The \(profile.label) profile") where Policy.cacheFolders.contains(entry.name) {
                try add(entry.path, entry.stat, to: "browser", "Some browser caches",
                        name: "\(profile.label): \(Self.cacheNames[entry.name] ?? entry.name)", owner: owner)
            }
        }
    }

    mutating func logs() throws {
        for entry in draft.list(["logs"], at("Library/Logs"), "The logs folder") {
            context.progress(entry.name, 0.6)
            var newest = entry.stat.modified
            try FileTree.walk(entry.path) { newest = max(newest, $0.stat.modified); return .enter }
            let isOld = context.now.timeIntervalSince(newest) > Self.day
            try add(entry.path, entry.stat, to: "logs", "Some logs", name: apps.name(entry.name),
                    owner: isOld ? Owner(select: true) : Owner(detail: "Used in the last day"), date: newest)
        }
    }

    mutating func developerFiles() throws {
        for folder in Self.developerFolders {
            for entry in draft.list(["dev"], at(folder.path), folder.what) {
                context.progress(entry.name, 0.7)
                try add(entry.path, entry.stat, to: "dev", "Some developer files", name: folder.name(entry.name), detail: folder.detail)
            }
        }
    }

    mutating func mailCopies() throws {
        for entry in draft.list(["mail"], at(Policy.mailCopies), "Mail's attachment folder") {
            context.progress("Mail attachment copies", 0.85)
            // Mail makes one folder for each attachment.
            let files = entry.stat.isDirectory ? FileTree.children(of: entry.path).filter { !SystemScan.Draft.isFinderFile($0.name) } : []
            let name = files.first.map { $0.name + (files.count > 1 ? " and \(files.count - 1) more" : "") } ?? entry.name
            try add(entry.path, entry.stat, to: "mail", "Some Mail attachment copies", name: name, mode: .trash, date: entry.stat.modified)
        }
    }

    /// Everything in the Trash is listed, even what cannot be removed: it must not look empty when it is not.
    mutating func trash() throws {
        for entry in draft.list(["trash"], at(".Trash"), "The Trash") {
            context.progress(entry.name, 0.9)
            try add(entry.path, entry.stat, to: "trash", "Some things in the Trash", name: entry.name, detail: "In the Trash", keepsAll: true)
        }
    }

    // MARK: Listing

    /// What the app that owns a cache means for it.
    private struct Owner {
        var select = false
        var detail: String?
        /// Both asked again when it is removed, also when the app was open now.
        var quit: String?
        var folder: String?
    }

    private func owner(_ folder: String) -> Owner {
        if SystemScan.isApple(folder) { return Owner(detail: apps.isOpen(folder) ? Self.openNow : "macOS cache", folder: folder) }
        let found = apps.name(folder), name = found == folder ? nil : found
        if apps.isOpen(folder) { return Owner(detail: Self.openNow, quit: name, folder: folder) }
        let isKnown = apps.isKnown(folder)
        return Owner(select: running != nil && !apps.isUnsure && isKnown, detail: isKnown ? nil : Self.unknown, quit: name, folder: folder)
    }

    /// Measures something and lists it, unless there is nothing to offer. `what` names it if it cannot be read;
    /// `keepsAll` lists it whatever is found.
    private mutating func add(_ path: String, _ stat: FileStat, to group: String, _ what: String, name: String, mode: RemovalMode = .delete,
                              detail: String? = nil, owner: Owner = Owner(), date: Date? = nil, keepsAll: Bool = false) throws {
        try Task.checkCancellation()
        let refusal = Policy.refusal(path, mode: mode, home: context.home, isDirectory: stat.isDirectory)
        if !keepsAll, refusal != nil || stat.isLink { return }
        var isWhole = true, isClosed = false
        let bytes = try FileTree.size(of: path) { failed, error in
            isWhole = false
            if failed.utf8.elementsEqual(path.utf8) { isClosed = true }
            draft.failed([group], what, many: true, error)
        }
        if !keepsAll, isClosed || (isWhole && bytes == 0) { return } // unreadable (said in limits), or empty
        // Deleting for good would take the part that can be reached and leave the rest.
        let blocked = refusal ?? (mode == .delete && !isWhole ? Self.notWhole : nil)
        draft.add(FoundItem(path: path, name: name, bytes: bytes, detail: detail ?? owner.detail, mode: mode,
                            selected: owner.select && isWhole && blocked == nil, blocked: blocked, date: date, quit: owner.quit, cacheFolder: owner.folder), to: group)
    }

    private func at(_ rel: String) -> String { SystemScan.join(context.home, rel) }

    /// "App-abc…" (28 letters) is the build folder of "App".
    @Sendable private static func withoutBuildHash(_ name: String) -> String {
        let tail = name.utf8.suffix(29)
        guard tail.count == 29, tail.first == UInt8(ascii: "-"), tail.dropFirst().allSatisfy({ (97...122).contains($0) }) else { return name }
        return String(decoding: name.utf8.dropLast(29), as: UTF8.self)
    }
}

private extension FileStat {
    var modified: Date {
        Date(timeIntervalSince1970: TimeInterval(raw.st_mtimespec.tv_sec) + TimeInterval(raw.st_mtimespec.tv_nsec) / 1e9)
    }
}
