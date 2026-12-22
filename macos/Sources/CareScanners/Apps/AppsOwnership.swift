import CareCore

/// The Library folders the policy lets an uninstall take from.
enum AppsArea: String, CaseIterable, Sendable {
    case support = "Application Support", preferences = "Preferences", containers = "Containers", groupContainers = "Group Containers",
         savedState = "Saved Application State", webStorage = "HTTPStorages", webKit = "WebKit", launchAgents = "LaunchAgents",
         scripts = "Application Scripts", caches = "Caches", logs = "Logs", cookies = "Cookies"

    /// A plain name for what is in it.
    var label: String {
        switch self {
        case .support: "Support files"
        case .preferences: "Settings"
        case .containers: "App container"
        case .groupContainers: "Shared container"
        case .savedState: "Saved windows"
        case .webStorage: "Web storage"
        case .webKit: "Web data"
        case .launchAgents: "Background item"
        case .scripts: "Scripts"
        case .caches: "Cache"
        case .logs: "Logs"
        case .cookies: "Cookies"
        }
    }

    /// Apps also use their plain name here.
    var goesByName: Bool { self == .support || self == .caches || self == .logs }
    /// Folders macOS makes for one app or one maker's apps, by id.
    var isSandbox: Bool { self == .containers || isShared }
    /// Folders several apps can share, so an app's signature has to be asked.
    var isShared: Bool { self == .groupContainers || self == .scripts }

    /// The app id in the name of an entry that a deleted app may have left here; nil where leftovers are not looked for.
    func leftoverID(_ name: String) -> String? {
        let id: String? = switch self {
        case .containers, .webKit, .scripts, .groupContainers: name
        case .preferences, .launchAgents: AppsText.without(".plist", name)
        case .savedState: AppsText.without(".savedState", name)
        case .webStorage: AppsText.without(".binarycookies", name) ?? name
        case .support, .caches, .logs, .cookies: nil
        }
        return id.map(AppsID.bare)
    }
}

enum AppsID {
    private static let prefix = AppsPattern(#"^(?:[A-Z0-9]{4,}\.)?(?:(?:systemgroup|groups?|maccatalyst|iCloud)\.)?"#)
    private static let team = AppsPattern(#"^[A-Z0-9]{10}\."#)
    private static let reverseDNS = AppsPattern(#"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+){2,}\z"#)
    /// Ids that belong to macOS (is.workflow is Shortcuts, org.cups is printing) or to Novrin.
    private static let system = AppsPattern(#"^(com\.apple|is\.workflow|org\.cups)(\.|\z)|novrin"#, ignoringCase: true)

    /// A shared container's or script folder's id without its team or group prefix.
    static func bare(_ name: String) -> String { prefix.removed(from: name) }
    static func withoutTeam(_ name: String) -> String { team.removed(from: name) }
    /// Whether this can be the id of an app that somebody other than Apple or Novrin made.
    static func isForeign(_ id: String) -> Bool { reverseDNS.matches(id) && !system.matches(id) }
    /// The maker's part of an id: "com.foo".
    static func vendor(_ id: String) -> String { AppsText.parts(id.lowercased(), by: ".").prefix(2).joined(separator: ".") }
}

/// Which installed app a Library entry belongs to, by exact rules only.
struct AppsOwnership {
    private struct Holder { let id: String; let app: AppsInventory.App }
    private let holders: [Holder]
    private let byName: [String: AppsInventory.App]

    /// `known`: every app's own id and its helpers' ids.
    init(apps: [AppsInventory.App], known: [AppsInventory.Known]) {
        holders = known.filter { $0.id.utf8.contains(UInt8(ascii: ".")) }.map { Holder(id: AppsText.folded($0.id), app: $0.app) }
        var count: [String: Int] = [:], byName: [String: AppsInventory.App] = [:]
        for name in apps.lazy.flatMap(\.names) { count[name, default: 0] += 1 }
        for app in apps {
            for name in app.names where name.utf16.count >= 4 && name != "electron" && count[name] == 1 {
                // A folder named after a maker (Google) or a family (Foo, next to Foo Beta) may hold another app's files.
                let isShared = apps.contains { other in
                    guard other.number != app.number else { return false }
                    return AppsText.parts(AppsText.folded(other.id), by: ".").dropFirst().first == name
                        || other.names.contains { AppsText.starts($0, with: name + " ") }
                }
                if !isShared { byName[name] = app }
            }
        }
        self.byName = byName
    }

    /// The longest id wins, so com.foo never gets the files of com.foo.bar. Ids are compared without regard to case to
    /// find every app that may own the entry, but it is only given to one whose id is written the same.
    func owner(of name: String, in area: AppsArea) -> AppsInventory.App? {
        let entry = Entry(name, area, fold: AppsText.folded), hits = holders.filter { entry.carries($0.id) }
        guard let longest = hits.map(\.id.utf8.count).max() else { return area.goesByName ? byName[AppsText.folded(name)] : nil }
        let best = hits.filter { $0.id.utf8.count == longest }, app = best[0].app
        let isCertain = best.allSatisfy { $0.app.id == app.id } && app.id.utf8.contains(UInt8(ascii: ".")) && Entry(name, area, fold: { $0 }).carries(app.id)
        return isCertain ? app : nil
    }

    /// An entry's name, without the maker's team id where macOS puts one in front.
    private struct Entry {
        let whole: String
        let own: String?
        let bare: String?

        init(_ name: String, _ area: AppsArea, fold: (String) -> String) {
            whole = fold(name)
            own = area == .containers || area == .scripts ? fold(AppsID.withoutTeam(name)) : nil
            bare = area == .groupContainers ? fold(AppsID.bare(name)) : nil
        }

        /// `<id>`, `<id>.…`, a shared container `<team>.<id>` or `group.<id>`, or a helper's own container `<team>.<id>.…`.
        func carries(_ id: String) -> Bool {
            AppsText.isWithin(whole, id) || own.map { AppsText.isWithin($0, id) } ?? false || bare == id
        }
    }
}
