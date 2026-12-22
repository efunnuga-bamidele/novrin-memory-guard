/// How an item leaves: to the Trash, where it can be put back, or for good.
public enum RemovalMode: Sendable {
    case trash, delete
}

/// What Memory Guard may remove, and how. Every removal passes through `refusal`; only `CareService` removes.
public enum Policy {
    // MARK: What scanners look for

    /// Chromium browsers' folders in Application Support.
    public static let chromiumBrowsers = ["Google/Chrome", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Chromium", "Vivaldi", "Arc/User Data"]
    // Browsing data that may be deleted, by exact name inside a browser profile. Never bookmarks or passwords;
    // Firefox history lives in the same file as its bookmarks (places.sqlite), so it is not here.
    public static let chromiumFiles = ["History", "History-journal", "Cookies", "Cookies-journal", "Network/Cookies", "Network/Cookies-journal"]
    public static let cacheFolders = ["Cache", "Code Cache", "GPUCache", "CachedData", "DawnGraphiteCache", "DawnWebGPUCache"]
    public static let firefoxFiles = ["cookies.sqlite", "cookies.sqlite-wal", "cookies.sqlite-shm"]
    public static let safariFiles = ["Library/Safari/History.db", "Library/Safari/History.db-wal", "Library/Safari/History.db-shm",
                                     "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"]
    /// Mail's copies of opened attachments, below the home folder.
    public static let mailCopies = "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"

    /// A Photos, Music or similar library, which is a folder that looks like one file.
    public static func isLibraryPackage(_ name: String) -> Bool { libraryPackage.matches(name) }
    /// A folder that a cloud service keeps in step: removing there removes everywhere.
    public static func isCloudFolder(_ name: String) -> Bool { cloudFolder.matches(name) }
    /// App data that holds browser profiles (bookmarks, saved passwords) or a password manager's vault.
    public static func isVaultName(_ name: String) -> Bool { vaultName.matches(name) }

    // MARK: The rule

    /// The reason `path` may not be removed with `mode`, or nil when it may. `home` must be canonical.
    /// `isDirectory`: false when `path` is known to be a file, so that a file called "Dropbox (1).pdf" is not taken
    /// for a cloud folder; nil when it is not known.
    public static func refusal(_ path: String, mode: RemovalMode, home: String, isDirectory: Bool? = nil) -> String? {
        guard isPlain(path) else { return never }
        if own.matches(path) { return "This belongs to Memory Guard itself." }
        if mode == .trash, installedApp.matches(path) { return appPart.count(in: path) == 1 ? nil : never }
        guard let rel = path.below(home) else { return never }
        let allowed = switch mode {
        case .delete: isDeletable(rel)
        case .trash: isTrashable(rel, isDirectory: isDirectory)
        }
        return allowed ? nil : never
    }

    /// Whether a scan may tick this for the person. Only what is made again by itself: never their own files, apps,
    /// history or cookies.
    static func mayPreselect(_ path: String, mode: RemovalMode, home: String) -> Bool {
        guard mode == .delete, let rel = path.below(home), !safariFiles.contains(rel) else { return false }
        return rel.below("Library/Application Support") == nil || cacheFolders.contains(rel.pathComponents.last!)
    }

    private static let never = "Memory Guard never removes this."

    /// Absolute, with no empty, "." or ".." part, and no trailing slash.
    private static func isPlain(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { return false }
        return path.pathComponents.dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    // MARK: Deleting for good

    /// Folders whose contents (never the folder itself) may be deleted for good.
    private static let deleteRoots = ["Library/Caches", "Library/Logs", ".Trash", "Library/Developer/Xcode/DerivedData",
                                      "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
                                      ".npm/_cacache", ".gradle/caches"]
    private static let appleCaches: Set = ["CloudKit", "FamilyCircle"]
    private static let sandboxCache = Pattern(#"^Library/Containers/[^/]+/Data/Library/(Caches|Logs)/.+"#)
    private static let chromiumProfile = Pattern(#"^(Default|Profile [0-9]+|Guest Profile)\z"#)

    private static func isDeletable(_ rel: String) -> Bool {
        for root in deleteRoots {
            if let rest = rel.below(root) { return root != "Library/Caches" || !appleCaches.contains(rest.pathComponents[0]) }
        }
        if sandboxCache.matches(rel) || safariFiles.contains(rel) { return true }
        guard let support = rel.below("Library/Application Support") else { return false }
        for browser in chromiumBrowsers {
            guard let rest = support.below(browser), let profile = rest.pathComponents.first, chromiumProfile.matches(profile),
                  let name = rest.below(profile) else { continue }
            return chromiumFiles.contains(name) || cacheFolders.contains(name)
        }
        let parts = support.pathComponents
        if parts.count > 3, parts[0] == "Firefox", parts[1] == "Profiles" { return parts.count == 4 && firefoxFiles.contains(parts[3]) }
        return parts.count == 2 && cacheFolders.contains(parts[1]) // an Electron app's own cache folders: <App>/Cache
    }

    // MARK: Moving to the Trash

    /// App data an uninstall may put in the Trash: exactly one level below these, in Library.
    private static let appData: Set = ["Application Support", "Preferences", "Containers", "Group Containers", "Saved Application State",
                                       "HTTPStorages", "WebKit", "LaunchAgents", "Application Scripts", "Caches", "Logs", "Cookies"]
    private static let homeFolders: Set = ["applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures",
                                           "public", "sites"]

    private static func isTrashable(_ rel: String, isDirectory: Bool?) -> Bool {
        if rel.below(mailCopies) != nil { return true }
        let parts = rel.pathComponents
        if parts[0] == "Library" {
            guard parts.count == 3, appData.contains(parts[1]) else { return false }
            let name = withoutTeam(parts[2])
            return !neverAppData.matches(name) && (parts[1] == "Caches" || parts[1] == "Logs" || !isVaultName(name))
        }
        if parts[0].lowercased() == "library" { return false } // the same folder on a disk that ignores case
        if parts.contains(where: { $0.utf8.first == UInt8(ascii: ".") || isLibraryPackage($0) }) { return false }
        if (isDirectory == false ? parts.dropLast() : parts[...]).contains(where: isCloudFolder) { return false }
        if parts[0] == "Applications" {
            return parts.count <= 3 && appName.matches(parts.last!) && !parts.dropLast().contains(where: appName.matches)
        }
        return !(parts.count == 1 && homeFolders.contains(parts[0].lowercased()))
    }

    /// A team id in front ("2BUA8C4S2C.com.foo") must not hide whose folder it is.
    private static func withoutTeam(_ name: String) -> String {
        let head = Array(name.utf8.prefix(11))
        guard head.count == 11, head[10] == UInt8(ascii: "."),
              head[..<10].allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return name }
        return String(name[name.utf8.index(name.startIndex, offsetBy: 11)...])
    }

    // MARK: Names

    private static let own = Pattern(#"novrin.?memory.?guard|org\.novrin\.memoryguard"#, ignoringCase: true)
    static let installedApp = Pattern(#"^/Applications/(?:[^/]+/)?[^/]+\.app\z"#, ignoringCase: true)
    private static let appPart = Pattern(#"\.app(/|\z)"#, ignoringCase: true)
    private static let appName = Pattern(#"\.app\z"#, ignoringCase: true)
    private static let libraryPackage = Pattern(
        #"\.(photoslibrary|musiclibrary|tvlibrary|aplibrary|migratedphotolibrary|imovielibrary|fcpbundle|sparsebundle)\z"#, ignoringCase: true)
    private static let neverAppData = Pattern(
        #"^((groups?\.)?com\.apple(\.|\z)|ByHost\z|\.GlobalPreferences|AddressBook\z|MobileSync\z|CloudDocs\z|Knowledge\z|CallHistory|com\.apple|Apple\z|Keychains\z)"#,
        ignoringCase: true)
    private static let vaultName = Pattern(
        #"^(Google|Firefox|Mozilla|BraveSoftware|Microsoft Edge.*|Chromium|Vivaldi|Arc|Opera.*|com\.operasoftware\..*|Orion|Zen|LibreWolf|Waterfox|Tor ?Browser.*|Thunderbird|Yandex.*|Comet|Dia|Floorp|Sidekick|Whale|Naver|Maxthon|SeaMonkey|Pale ?Moon|Camino|Sigma ?OS.*|Min)\z|1password|agilebits|bitwarden|keepass|lastpass|dashlane|enpass|proton.?pass|strongbox|duckduckgo|kagi|nordpass|roboform|siber|keeper|passwarden|padloc|buttercup|secrets"#,
        ignoringCase: true)
    private static let cloudFolder = Pattern(
        #"^(Dropbox|OneDrive|Google ?Drive|iCloud Drive|pCloud ?Drive|MEGA|MEGAsync|Nextcloud|ownCloud|Creative Cloud Files|Synology ?Drive|Proton ?Drive|Tresorit|Seafile)( |-|\(|\z)|^Box( |-|\(|\z)|^Sync\z|^.+ Dropbox\z"#,
        ignoringCase: true)
}
