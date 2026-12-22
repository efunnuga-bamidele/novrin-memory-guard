import CareCore
import CareScanners
import SwiftUI

@MainActor let allPages: [any SectionPage] = [SmartPage(), CleanupPage(), ProtectionPage(), PerformancePage(), AppsPage(), ClutterPage(), LensPage(), MemoryPlace()]

private func can(_ items: [CareItem]) -> [CareItem] { items.filter(Rules.isTickable) }
private func review(_ group: String, _ title: String = "Review") -> [Tile.Button] { [.init(title: title, action: .review([group]))] }

struct SmartPage: SectionPage {
    let id = SectionID.smart, title = "Smart Care", verb = "Checking your Mac…"
    let tagline = "One check of everything that keeps your Mac quick, tidy and safe."
    let features = ["Junk and leftovers", "Browser traces and safety", "Startup items and upkeep", "Apps and duplicate downloads"]
}

/// The memory page is drawn by its own view; see `MemorySlot`.
struct MemoryPlace: SectionPage {
    let id = SectionID.memory, title = "Memory", tagline = "", verb = "", features: [String] = []
}

struct CleanupPage: SectionPage {
    let id = SectionID.cleanup, title = "Junk Cleanup", verb = "Looking for leftovers…"
    let tagline = "Get back the space taken by files your apps can make again."
    let features = ["App and browser caches", "Old logs", "Developer leftovers", "Mail copies and the Trash"]
    /// The only groups Smart Care may clean.
    static let quick = ["caches", "browser", "logs"]

    static func line(_ group: CareGroup) -> String {
        let items = can(group.items)
        if !items.isEmpty { return "\(Rules.size(items)) · \(Rules.plural(items.count, "item"))\(group.isUnread ? " · not all could be read" : "")" }
        if group.isUnread { return "Could not be read" }
        return group.items.isEmpty ? "Nothing here" : "Nothing here that can be removed"
    }
    func summary(_ result: CareResult) -> Summary {
        let items = can(result.items()), ticked = items.filter(\.selected)
        if items.isEmpty {
            return result.hasUnread ? Summary("Nothing found in the folders that could be read", "Some folders could not be read. See below.")
                : Summary("No junk found", "There is nothing to clean up right now.")
        }
        return Summary("\(Rules.size(items)) could be cleared", ticked.isEmpty ? "Nothing is ticked for you. Review each area and choose."
            : "\(Rules.size(ticked)) was ticked for you. Review the rest before you remove it.")
    }
    func tiles(_ result: CareResult) -> [Tile] { result.groups.map { Tile(title: $0.title, sub: Self.line($0), buttons: review($0.id)) } }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? {
        let items = can(result.items(Self.quick)), picks = items.filter { $0.selected && ticked.contains($0.id) }
        if !picks.isEmpty { return SmartAnswer(value: "\(Rules.size(picks)) of junk", sub: "safe to clean", ids: picks.map(\.id)) }
        if !items.isEmpty { return SmartAnswer(value: "\(Rules.size(items)) to review", sub: "nothing is ticked") }
        return SmartAnswer(value: "No junk found", sub: result.hasUnread ? "but some folders could not be read" : "in caches and logs")
    }
}

struct ProtectionPage: SectionPage {
    let id = SectionID.protection, title = "Protection", verb = "Checking your browsers…"
    let tagline = "Decide what your browsers remember and what your apps may use."
    let features = ["Browsing history and cookies", "App permissions", "Malware scan with Novrin Shield"]

    private func line(_ group: CareGroup) -> String {
        let items = can(group.items), waiting = group.items.count - items.count
        if !items.isEmpty { return "\(Rules.plural(items.count, "file")) · \(Rules.size(items))\(waiting > 0 ? " · some browsers are still open" : "")" }
        if let blocked = group.items.first?.blocked { return blocked }
        return group.isUnread ? "Could not be read" : "Nothing found"
    }
    func summary(_ result: CareResult) -> Summary {
        if !result.items().isEmpty { return Summary("Browsing data to review", "Nothing is ticked. Choose what to remove; bookmarks and saved passwords are never offered.") }
        return Summary(result.hasUnread ? "Some browsing data could not be read" : "No browsing data found", "You can still check app permissions and malware below.")
    }
    func tiles(_ result: CareResult) -> [Tile] {
        let data = result.data as? ProtectionData, installed = data?.shield.isInstalled == true
        let malware = Tile(title: "Malware scan", sub: installed ? "Novrin Shield does the malware scan. Memory Guard does not look for malware."
            : "This is done by Novrin Shield, a separate app that is not installed. Memory Guard does not look for malware.",
            buttons: [.init(title: installed ? "Open Shield" : "Get Shield", action: .act("openShield"))])
        let panes = (data?.permissions ?? []).compactMap { p in PrivacyPane(permission: p.id).map { Tile.Button(title: p.name, action: .privacy($0)) } }
        return [malware] + result.groups.map { Tile(title: $0.title, sub: line($0), buttons: review($0.id)) }
            + [Tile(title: "App permissions", sub: "See which apps may use each of these, in System Settings.", buttons: panes, isWide: true)]
    }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? {
        if !result.items().isEmpty { return SmartAnswer(value: "Browsing data to review", sub: "nothing is removed unless you choose it") }
        return result.hasUnread ? SmartAnswer(value: "Not fully checked", sub: "some browsing data could not be read")
            : SmartAnswer(value: "No browsing data found", sub: "Memory Guard does not look for malware")
    }
}

struct PerformancePage: SectionPage {
    let id = SectionID.performance, title = "Performance", verb = "Looking at what starts by itself…", canClean = false
    let tagline = "Decide what runs in the background, and fix the odd hiccup."
    let features = ["Background items you can switch off", "Apps that open at login", "Upkeep tasks for when something misbehaves"]

    private func starting(_ result: CareResult) -> Int {
        result.items(["agents"]).compactMap { $0.meta as? BackgroundItem }.filter { $0.isDisabled != true && !$0.isMissing }.count
    }
    private func count(_ n: Int) -> String { n > 0 ? Rules.plural(n, "background item") : "No background items" }
    /// None are known to start, but not all could be read.
    private func isUnclear(_ result: CareResult) -> Bool { starting(result) == 0 && !result.limits.isEmpty }
    func summary(_ result: CareResult) -> Summary {
        let n = starting(result), days = (result.data as? PerformanceData)?.uptimeDays
        return Summary(isUnclear(result) ? "Not all background items could be read" : "\(count(n)) \(n == 1 ? "starts" : "start") with your Mac",
                       days.map { $0 > 0 ? "Your Mac has been on for \(Rules.plural($0, "day")) without a restart." : "Your Mac was restarted within the last day." } ?? "")
    }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? {
        isUnclear(result) ? SmartAnswer(value: "Not fully checked", sub: "some background items could not be read") : SmartAnswer(value: count(starting(result)), sub: "start with your Mac")
    }
    func resultsView(_ result: CareResult, _ model: CareModel) -> AnyView? { AnyView(PerformanceView(result: result, model: model)) }
}

struct AppsPage: SectionPage {
    let id = SectionID.apps, title = "Applications", verb = "Going through your apps…", canClean = false
    let tagline = "Remove apps completely, and see which ones have a newer version."
    let ownGroups = [AppsScanner.uninstallGroup]
    let features = ["Uninstall an app together with its data", "Find what deleted apps left behind", "Check for newer versions"]
    let desk = AppsDesk()

    private func counts(_ result: CareResult) -> (apps: Int, left: [CareItem]) {
        (result.items([AppsScanner.uninstallGroup]).filter { $0.kind == .app }.count, result.items([AppsScanner.leftoversGroup]))
    }
    private func leftovers(_ result: CareResult) -> String {
        let left = counts(result).left
        if !left.isEmpty { return "\(Rules.plural(left.count, "item")) from deleted apps, \(Rules.size(left))" }
        return result.limits.isEmpty ? "None found" : "None found in the areas that could be checked"
    }
    func summary(_ result: CareResult) -> Summary {
        let n = counts(result).apps
        return Summary(n > 0 ? "\(Rules.plural(n, "app")) on this Mac" : "No apps to list", "Nothing is removed until you choose it and confirm.")
    }
    func resultsView(_ result: CareResult, _ model: CareModel) -> AnyView? {
        AnyView(AppsResults(result: result, tiles: tiles(result, model), desk: desk, model: model))
    }
    private func updates(_ result: CareResult, _ model: CareModel) -> Tile {
        let report = desk.report(result), hasMore = desk.isChecking || report != nil
        return Tile(title: "Updates", sub: desk.isChecking ? "Checking…" : report.map(AppsRules.updates) ?? desk.failure ?? "Asks each app’s update address, the App Store and Homebrew",
                    buttons: [.init(title: hasMore ? "Show" : "Check for updates", action: .run {
                        if hasMore { desk.open(.updates, result) } else { Task { await desk.check(result, model) } }
                    })])
    }
    private func tiles(_ result: CareResult, _ model: CareModel) -> [Tile] {
        let n = counts(result)
        return [Tile(title: "Uninstall apps", sub: n.apps > 0 ? "\(Rules.plural(n.apps, "app")), \(Rules.size(result.items([AppsScanner.uninstallGroup]))) with their data" : "No apps to list",
                     buttons: n.apps > 0 ? [.init(title: "Choose apps", action: .run { desk.open(.uninstall, result) })] : []),
                Tile(title: "Leftovers", sub: leftovers(result), buttons: n.left.isEmpty ? [] : review(AppsScanner.leftoversGroup)), updates(result, model)]
    }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? {
        let n = counts(result)
        return SmartAnswer(value: Rules.plural(n.apps, "app"), sub: !n.left.isEmpty ? "\(Rules.plural(n.left.count, "leftover")) to review"
            : result.limits.isEmpty ? "No leftovers found" : "Some areas could not be checked")
    }
}

struct ClutterPage: SectionPage {
    let id = SectionID.clutter, title = "My Clutter", verb = "Looking through your files…"
    let tagline = "Find the large, old and repeated files in your own folders, then decide what goes."
    let features = ["Files you have more than once", "Photos that look almost the same", "Files of 50 MB or more", "Downloads left alone for 30 days"]

    private func onlyDownloads(_ r: CareResult) -> Bool { (r.data as? ClutterData)?.smart == true }
    /// The copies beyond the first of each set.
    private func copies(_ items: [CareItem]) -> (sets: Int, extra: Int, bytes: Int) {
        var seen = Set<String?>(), extra = 0, bytes = 0
        for item in items where !seen.insert(item.set).inserted { extra += 1; bytes += item.bytes }
        return (seen.count, extra, bytes)
    }
    func summary(_ result: CareResult) -> Summary {
        if !can(result.items()).isEmpty { return Summary("Some files are worth a look", "Nothing is ticked until you tick it. What you remove goes to the Trash.") }
        if !result.limits.isEmpty { return Summary("Nothing found so far", "Some places could not be checked. They are listed below.") }
        return Summary("Nothing to sort out", onlyDownloads(result) ? "Only Downloads was checked." : "No copies, similar photos, large files or old downloads were found.")
    }
    func tiles(_ result: CareResult) -> [Tile] {
        func tile(_ id: String, _ title: String, wide: Bool = false, _ say: ([CareItem]) -> String) -> Tile {
            guard let group = result.group(id) else {
                return Tile(title: title, sub: "Smart Care checks only Downloads. Scan to check your other folders too.", buttons: [.init(title: "Scan", action: .rescan)], isWide: wide)
            }
            let items = can(group.items)
            if items.isEmpty { return Tile(title: title, sub: result.limits.isEmpty ? "None found" : "None found in the places that could be checked", isWide: wide) }
            return Tile(title: title, sub: say(items), buttons: review(id), isWide: wide)
        }
        return [tile("duplicates", onlyDownloads(result) ? "Duplicate downloads" : "Duplicates", wide: true) {
            "\(Rules.plural(copies($0).extra, "extra copy", "extra copies")). Keeping one of each could free up to \(ByteText.short(copies($0).bytes))."
        }, tile("similar", "Similar photos") { "\(Rules.plural($0.count, "photo")) in \(Rules.plural(copies($0).sets, "set")), \(Rules.size($0))" },
        tile("large", "Large and old files") { "\(Rules.plural($0.count, "file")), \(Rules.size($0))" },
        tile("downloads", "Old downloads") { "\(Rules.plural($0.count, "item")), \(Rules.size($0))" }]
    }
    func smart(_ result: CareResult, ticked: Set<ItemID>) -> SmartAnswer? {
        let extra = copies(can(result.items(["duplicates"]))).extra, old = can(result.items(["downloads"])).count
        if extra > 0 { return SmartAnswer(value: Rules.plural(extra, onlyDownloads(result) ? "duplicate download" : "duplicate file"), sub: "to review") }
        if old > 0 { return SmartAnswer(value: Rules.plural(old, "old download"), sub: "to review") }
        return result.limits.isEmpty ? SmartAnswer(value: "No duplicates found", sub: onlyDownloads(result) ? "in Downloads" : "in your folders")
            : SmartAnswer(value: "Not fully checked", sub: "Review shows what could not be read")
    }
}

struct LensPage: SectionPage {
    let id = SectionID.lens, title = "Space Lens", verb = "Measuring your folders…", canClean = false
    let tagline = "See which folders fill your disk, and walk into any of them."
    let features = ["Your home folder drawn to size", "Hidden files counted too", "Remove what you no longer need"]
    private let place = LensPlace()
    func summary(_ result: CareResult) -> Summary { Lens.summary(result.data as? LensData) }
    func resultsView(_ result: CareResult, _ model: CareModel) -> AnyView? {
        (result.data as? LensData).map { AnyView(LensView(tree: $0.tree, result: result, place: place, model: model)) }
    }
}
