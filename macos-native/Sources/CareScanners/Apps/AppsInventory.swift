import CareCore
import Foundation

/// Every app bundle in the application folders and one folder below them.
struct AppsInventory: Sendable {
    struct App: Sendable {
        /// Its place in `apps`. Two copies of an app share an id, never this.
        let number: Int
        let id: String
        let name: String
        /// The names its files may go by, folded.
        let names: [String]
        let version: String?
        let build: String?
        let feed: String?
        let path: String
        let isLink: Bool
        /// Apple's or Memory Guard's own, which is never offered.
        let isOffLimits: Bool
    }

    /// An id in use: an app's own, or that of a helper inside it.
    struct Known: Sendable {
        let id: String
        let app: App
    }

    private(set) var apps: [App] = []
    /// Names of the apps whose information could not be read.
    private(set) var unread: [String] = []
    /// Something may be installed whose id is not known.
    private(set) var isUnsure = false

    static func defaultFolders(home: String) -> [String] { ["/Applications", AppsText.path(home, "Applications")] }

    init(folders: [String]) async throws {
        var bundles: [FileTree.Entry] = [], isUnsure = false
        for folder in folders {
            for entry in FileTree.children(of: folder, onError: { _, _ in isUnsure = true }) {
                try Task.checkCancellation()
                if Self.isApp(entry) { bundles.append(entry) }
                else if entry.stat.isDirectory, entry.name.utf8.first != UInt8(ascii: ".") {
                    bundles += FileTree.children(of: entry.path, onError: { _, _ in isUnsure = true }).filter(Self.isApp)
                }
            }
        }
        self.isUnsure = isUnsure
        for bundle in bundles {
            try Task.checkCancellation()
            if let app = Self.app(bundle, number: apps.count) { apps.append(app) } else {
                unread.append(Self.name(of: bundle))
                self.isUnsure = true
            }
        }
    }

    /// The ids of the helpers inside the apps, and whether every one could be read.
    func helpers() throws -> (known: [Known], isUnsure: Bool) {
        var known: [Known] = [], isUnsure = false
        for app in apps {
            for folder in Self.helperFolders {
                try Task.checkCancellation()
                for helper in FileTree.children(of: AppsText.path(app.path, folder), onError: { _, _ in isUnsure = true }) where helper.stat.isDirectory {
                    let file = AppsText.path(helper.path, "Contents/Info.plist")
                    guard AppsText.exists(file) else { continue }
                    guard let info = AppsPropertyList.read(file) else { isUnsure = true; continue }
                    if let id = AppsPropertyList.text(info["CFBundleIdentifier"]) { known.append(Known(id: id, app: app)) }
                }
            }
        }
        return (known, isUnsure)
    }

    private static func app(_ bundle: FileTree.Entry, number: Int) -> App? {
        // An iPhone or iPad app on the Mac keeps its Info.plist behind WrappedBundle.
        let files = ["Contents/Info.plist", "WrappedBundle/Info.plist"].map { AppsText.path(bundle.path, $0) }
        guard let file = files.first(where: AppsText.exists), let info = AppsPropertyList.read(file) else { return nil }
        func text(_ key: String) -> String? { AppsPropertyList.text(info[key]) }
        guard let id = text("CFBundleIdentifier"), validID.matches(id) else { return nil }
        let name = name(of: bundle), build = text("CFBundleVersion")
        var names = [AppsText.folded(name)]
        if let other = text("CFBundleName").map(AppsText.folded), other != names[0] { names.append(other) }
        return App(number: number, id: id, name: name, names: names, version: text("CFBundleShortVersionString") ?? build, build: build,
                   feed: text("SUFeedURL"), path: bundle.path, isLink: bundle.stat.isLink,
                   isOffLimits: apple.matches(id) || own.matches(id) || own.matches(bundle.path))
    }

    private static func isApp(_ entry: FileTree.Entry) -> Bool {
        appEnding.matches(entry.name) && (entry.stat.isDirectory || entry.stat.isLink)
    }
    private static func name(of bundle: FileTree.Entry) -> String { appEnding.removed(from: bundle.name) }

    private static let helperFolders = ["Contents/Library/LoginItems", "Contents/PlugIns", "Contents/XPCServices"]
    private static let appEnding = AppsPattern(#"\.app\z"#, ignoringCase: true)
    private static let validID = AppsPattern(#"^[A-Za-z0-9][A-Za-z0-9._@+-]{0,199}\z"#)
    private static let apple = AppsPattern(#"^com\.apple\."#, ignoringCase: true)
    private static let own = AppsPattern(#"novrin.?memory.?guard|org\.novrin\.memoryguard"#, ignoringCase: true)
}
