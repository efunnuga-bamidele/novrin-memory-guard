/// Runs one fixed command as administrator, through macOS's own password prompt. It takes only `StaticString`s, so no
/// text that came from a scan or the window can ever get in.
public struct AdminRunner: Sendable {
    public enum Outcome: Sendable, Equatable {
        case done, cancelled
        case failed(String)
    }
    private let body: @Sendable (_ command: StaticString, _ prompt: StaticString) async -> Outcome

    public init(_ body: @escaping @Sendable (_ command: StaticString, _ prompt: StaticString) async -> Outcome) { self.body = body }

    public func callAsFunction(_ command: StaticString, prompt: StaticString) async -> Outcome { await body(command, prompt) }
}

/// One of the upkeep tasks that Memory Guard offers. The table is fixed.
public struct UpkeepTask: Identifiable, Sendable {
    enum Work: Sendable {
        case admin(command: StaticString, prompt: StaticString)
        /// Run as the person.
        case tool(String, [String])
    }

    public let id: String
    public let name: String
    public let why: String
    let detail: String
    let button: String
    let work: Work

    public var needsAdmin: Bool { if case .admin = work { true } else { false } }

    public static let all: [UpkeepTask] = [
        UpkeepTask(id: "dns", name: "Clear the DNS cache", why: "For when a website has moved and your Mac still looks in the old place.",
                   detail: "Your Mac forgets the website addresses it looked up and asks for them again. Nothing of yours is removed.",
                   button: "Clear the cache",
                   work: .admin(command: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder", prompt: "Memory Guard wants to clear the DNS cache.")),
        UpkeepTask(id: "memory", name: "Clear inactive memory", why: "Empties the file cache. macOS manages memory itself, so this is rarely needed.",
                   detail: "macOS manages memory by itself. This mostly clears files it keeps in spare memory, so apps may open a little slower until the cache fills again.",
                   button: "Clear memory", work: .admin(command: "/usr/sbin/purge", prompt: "Memory Guard wants to clear inactive memory.")),
        UpkeepTask(id: "spotlight", name: "Rebuild the Spotlight index", why: "For when search misses files you know are there.",
                   detail: "Your Mac reads this disk again to build a new index. Search is incomplete until that is done, which can take hours.",
                   button: "Rebuild", work: .admin(command: "/usr/bin/mdutil -E /", prompt: "Memory Guard wants to rebuild the Spotlight index.")),
        UpkeepTask(id: "quicklook", name: "Refresh Quick Look previews", why: "For when file previews look wrong or stay blank.",
                   detail: "Saved previews are cleared. Your Mac makes each one again when you next look at the file.",
                   button: "Refresh", work: .tool("/usr/bin/qlmanage", ["-r", "cache"])),
        UpkeepTask(id: "openwith", name: "Rebuild the Open With menu", why: "For when the menu lists an app twice or leaves one out.",
                   detail: "Your Mac looks through its apps again and rebuilds the list of what can open each kind of file. This can take a few minutes.",
                   button: "Rebuild",
                   work: .tool("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                               ["-r", "-domain", "local", "-domain", "system", "-domain", "user"])),
        UpkeepTask(id: "snapshots", name: "Remove old local snapshots", why: "Time Machine keeps some on this disk. Removing older ones can free space.",
                   detail: "This removes older Time Machine snapshots kept on this disk, which are used to restore recent files. It cannot be undone. Backups on other disks are not touched.",
                   button: "Remove snapshots",
                   work: .admin(command: "/usr/bin/tmutil thinlocalsnapshots / 10000000000 4", prompt: "Memory Guard wants to remove older local snapshots.")),
    ]
}
