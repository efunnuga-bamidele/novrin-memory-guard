import CareCore
import Darwin
import Foundation
import System

/// What the Performance view needs besides the items.
public struct PerformanceData: Sendable {
    public let tasks: [UpkeepTask]
    /// Whole days since the Mac was started.
    public let uptimeDays: Int
}

/// The `meta` of each Performance item.
public struct BackgroundItem: Sendable, Equatable {
    public let label: String
    /// Nil when not known.
    public var isDisabled: Bool?
    public var isLoaded: Bool?
    public let program: String
    /// Its program is certainly gone.
    public let isMissing: Bool
    public let isSystem: Bool
    /// Why the person's own item cannot be switched here, or what is not known about a system item.
    public let locked: String?
}

/// Performance: what starts in the background, and the upkeep tasks Memory Guard offers. Only reads.
/// Its one group is agents, whose items cannot be removed; its data is `PerformanceData`.
public struct PerformanceScanner: SectionScanner {
    private let systemAgents: String
    private let systemDaemons: String

    public init(systemAgents: String = "/Library/LaunchAgents", systemDaemons: String = "/Library/LaunchDaemons") {
        self.systemAgents = systemAgents
        self.systemDaemons = systemDaemons
    }

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        let state = await LaunchState.read(context.run)
        var items: [(meta: BackgroundItem, name: String)] = [], unread = (own: 0, system: 0)
        for (folder, isSystem, isDaemon) in [(LaunchAgent.folder(home: context.home), false, false), (systemAgents, true, false), (systemDaemons, true, true)] {
            context.progress(folder)
            let agents = try await LaunchAgent.read(folder, context.run, namesShut: isSystem) { if isSystem { unread.system += 1 } else { unread.own += 1 } }
            for agent in agents where !SystemScan.isApple(agent.label) {
                // Daemons belong to the system, which launchd's list for this person does not cover.
                let meta = Self.describe(agent, isSystem: isSystem, state: isDaemon ? LaunchState() : state)
                items.append((meta, Self.app(agent.program) ?? agent.label))
            }
        }
        try Task.checkCancellation()

        var limits: [String] = []
        if state.disabled == nil || state.loaded == nil { limits.append("macOS did not say which background items are on.") }
        if unread.own > 0 { limits.append("\(unread.own) of your background items could not be read.") }
        if unread.system > 0 { limits.append("\(unread.system) system background items could not be read.") }
        items.sort { a, b in a.meta.isSystem == b.meta.isSystem ? a.name.localizedCompare(b.name) == .orderedAscending : b.meta.isSystem }
        let found = items.map { meta, name in
            FoundItem(path: nil, name: name, detail: meta.label, mode: .trash, blocked: "", kind: meta.isSystem ? "System" : "Yours", meta: meta)
        }
        return ScanFindings(groups: [ItemGroup(id: "agents", title: "Background items", note: "Small programs that apps start for you.", items: found)],
                            limits: limits, data: PerformanceData(tasks: UpkeepTask.all, uptimeDays: Self.uptimeDays))
    }

    private static func describe(_ agent: LaunchAgent, isSystem: Bool, state: LaunchState) -> BackgroundItem {
        var disabled: Bool?, loaded: Bool?
        if let off = state.disabled, let on = state.loaded { disabled = off[agent.label] ?? agent.isOff; loaded = on.contains(agent.label) }
        let locked: String? = if isSystem { agent.isShut ? "Only its name can be read" : nil }
            else if agent.isLink { "Linked from elsewhere" }
            else if isNovrin(agent.label) { "Part of Novrin" }
            else if !isPlainLabel(agent.label) { "Cannot be changed here" }
            else if disabled == nil { "Not known" }
            else { nil }
        return BackgroundItem(label: agent.label, isDisabled: disabled, isLoaded: loaded, program: agent.program,
                              isMissing: isMissing(agent.program), isSystem: isSystem, locked: locked)
    }

    static func isNovrin(_ label: String) -> Bool { SystemScan.starts(label.lowercased(), with: "org.novrin.") }

    /// Safe to hand to launchctl.
    static func isPlainLabel(_ label: String) -> Bool {
        (1...200).contains(label.utf8.count) && label.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        }
    }

    /// Only a file that is certainly absent counts as gone: not one that cannot be seen, or sits on a disk that is not
    /// connected.
    private static func isMissing(_ program: String) -> Bool {
        guard program.utf8.first == UInt8(ascii: "/"), !program.utf8.contains(0) else { return false }
        func isGone(_ path: String) -> Bool {
            var info = stat()
            return stat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
        }
        let parts = SystemScan.split(program, at: "/")
        if parts.count > 2, parts[1] == "Volumes", !parts[2].isEmpty, isGone("/Volumes/\(parts[2])") { return false }
        return isGone(program)
    }

    /// The name of the app that a program is inside.
    private static func app(_ program: String) -> String? {
        SystemScan.split(program, at: "/").dropLast().lazy.compactMap { SystemScan.appName($0) }.first
    }

    /// Counts the time asleep too.
    private static var uptimeDays: Int { Int(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 86_400_000_000_000) }
}
