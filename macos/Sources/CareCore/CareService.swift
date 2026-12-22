import Foundation
import os

// MARK: What the window sees

/// Names one item of one scan. Only the service can make one, so a removal can never be asked for by path.
public struct ItemID: Hashable, Sendable, CustomStringConvertible {
    let number: Int
    public var description: String { "i\(number)" }
}

/// A listed item. The finding's own properties can be read straight from it.
@dynamicMemberLookup
public struct CareItem: Identifiable, Sendable {
    public let id: ItemID
    public let section: CareSection
    public private(set) var finding: FoundItem
    /// The same item with newer extra data. What may be removed stays with the service, whatever is changed here.
    public func with(meta: any Sendable) -> CareItem { var item = self; item.finding.meta = meta; return item }
    public subscript<Value>(dynamicMember key: KeyPath<FoundItem, Value>) -> Value { finding[keyPath: key] }
}

public struct ScanListing: Sendable {
    public let section: CareSection
    public let groups: [ItemGroup<CareItem>]
    public let limits: [String]
    public let data: (any Sendable)?
    public let time: Date
}

public enum ScanOutcome: Sendable {
    case found(ScanListing)
    /// Cancelled, or replaced by a newer scan of the same section.
    case stopped
    case failed(String)
}

public struct CareProgress: Sendable {
    public let section: CareSection
    public let text: String
    /// 0 to 1; nil when it is not known.
    public let fraction: Double?
}

public struct ConfirmPrompt: Sendable, Equatable {
    public let message: String
    public let detail: String
    /// The title of the button that goes ahead. The other one, the default, cancels.
    public let button: String

    public init(message: String, detail: String = "", button: String = "Continue") {
        self.message = message
        self.detail = detail
        self.button = button
    }
}

public struct RemovalReport: Sendable {
    public struct Failure: Sendable {
        public let id: ItemID
        public let name: String
        public let reason: String
    }
    /// Every item that left the lists, also where the same file was listed twice.
    public var removed: [ItemID] = []
    /// What was removed, also the part of an item that is in `failed` because the rest of it stayed.
    public var bytes = 0
    public var failed: [Failure] = []
}

public enum RemovalOutcome: Sendable {
    case finished(RemovalReport)
    /// The person said no.
    case declined
    /// Nothing was asked or removed, for this reason.
    case refused(String)
}

public enum ActionOutcome: Sendable, Equatable {
    case done(String?)
    case declined
    case failed(String)
}

public struct ActionContext: Sendable {
    public let home: String
    public let confirm: @Sendable (ConfirmPrompt) async -> Bool
    public let item: @Sendable (ItemID) async -> CareItem?
}

/// Something a section can do besides removing. It checks its own argument.
public typealias CareAction = @Sendable (_ argument: (any Sendable)?, _ context: ActionContext) async throws -> ActionOutcome

/// Everything the service needs from the system.
public struct CareDependencies: Sendable {
    /// Must be canonical (`realpath`), or nothing in it can be removed.
    public var home: String
    public var run: ToolRunner
    /// Moves a path to the Trash; see `TrashCan`.
    public var trash: @Sendable (String) async throws -> Void
    public var confirm: @Sendable (ConfirmPrompt) async -> Bool
    /// The names of the open apps in lower case; nil when that could not be found out.
    public var openApps: @Sendable () async -> Set<String>?
    /// Looks at what is open now, and answers whether the app that owns a cache folder of this name is; nil when that
    /// could not be found out. Left out, nothing with a `cacheFolder` can be removed.
    public var openOwners: @Sendable () async -> (@Sendable (_ cacheFolder: String) -> Bool)?
    /// The folders iCloud keeps in step; see `CloudFolders`.
    public var syncedFolders: @Sendable () async -> [String]
    public var thumbnail: @Sendable (String) async -> [UInt8]?
    public var progress: @Sendable (CareProgress) -> Void
    /// Records what was removed, and how many bytes.
    public var log: @Sendable (String, Int) -> Void
    public var now: @Sendable () -> Date

    /// `openApps` and `syncedFolders` have no default: forgetting either would quietly weaken a safety rule.
    public init(home: String, run: ToolRunner,
                trash: @escaping @Sendable (String) async throws -> Void,
                confirm: @escaping @Sendable (ConfirmPrompt) async -> Bool,
                openApps: @escaping @Sendable () async -> Set<String>?,
                syncedFolders: @escaping @Sendable () async -> [String],
                openOwners: @escaping @Sendable () async -> (@Sendable (String) -> Bool)? = { nil },
                thumbnail: @escaping @Sendable (String) async -> [UInt8]? = { _ in nil },
                progress: @escaping @Sendable (CareProgress) -> Void = { _ in },
                log: @escaping @Sendable (String, Int) -> Void = { _, _ in },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.home = home
        self.run = run
        self.trash = trash
        self.confirm = confirm
        self.openApps = openApps
        self.syncedFolders = syncedFolders
        self.openOwners = openOwners
        self.thumbnail = thumbnail
        self.progress = progress
        self.log = log
        self.now = now
    }
}

// MARK: The service

/// Scans and removals for the care sections. The window only ever holds item ids: the file identities seen at the
/// scan stay here, and are checked again right before a removal.
public actor CareService {
    /// A finding with the identity its file had the moment the scan answered.
    private struct Seen: Sendable {
        var finding: FoundItem
        var identity: FileIdentity?
    }
    private struct Listed {
        var item: CareItem
        let identity: FileIdentity?
        var target: Target? { item.path.map { Target(path: $0, mode: item.mode, identity: identity) } }
    }
    private struct Run {
        let token: Int
        let gate: ProgressGate
        let task: Task<Void, Never>
        let answer: CheckedContinuation<ScanOutcome, Never>
    }
    /// One thing to remove, once, however often it is listed.
    private struct Choice {
        let id: ItemID
        let item: CareItem
        let target: Target
    }
    /// What goes with one choice.
    private struct Plan {
        /// What leaves the lists.
        var ids: [ItemID] = []
        /// For each set of copies it takes from, the members that nothing chosen takes.
        var others: [[Target]] = []
    }

    private let deps: CareDependencies
    private let scanners: [CareSection: any SectionScanner]
    private let actions: [CareSection: [String: CareAction]]
    private var items: [ItemID: Listed] = [:]
    private var running: [CareSection: Run] = [:]
    private var lastNumber = 0
    private var isRemoving = false
    private var waitingForRemoval: [CheckedContinuation<Void, Never>] = []

    public init(_ dependencies: CareDependencies, scanners: [CareSection: any SectionScanner],
                actions: [CareSection: [String: CareAction]] = [:]) {
        deps = dependencies
        self.scanners = scanners
        self.actions = actions
    }

    public func item(_ id: ItemID) -> CareItem? { items[id]?.item }

    // MARK: Scanning

    /// Scans a section, in place of a scan of it that is still running. Cancelling the calling task stops it.
    public func scan(_ section: CareSection, options: ScanOptions = ScanOptions()) async -> ScanOutcome {
        cancel(section)
        guard let scanner = scanners[section] else { return .failed("unknown section") }
        let token = nextNumber(), gate = ProgressGate(section: section, deps: deps)
        let context = ScanContext(home: deps.home, now: deps.now(), options: options, run: deps.run,
                                  thumbnail: deps.thumbnail, report: gate.report)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                let home = deps.home
                let task = Task.detached(priority: .userInitiated) {
                    do {
                        let findings = try await scanner.scan(context)
                        // Looked at here, at once: an edit made while the result waits to be listed counts as a change.
                        let seen = findings.groups.map { $0.items.map { Self.look(at: $0, home: home) } }
                        await self.list(findings, seen, section, token)
                    } catch is CancellationError {
                        await self.end(section, token, .failed("The scan ended early."))
                    } catch {
                        await self.end(section, token, .failed(error.localizedDescription))
                    }
                }
                running[section] = Run(token: token, gate: gate, task: task, answer: answer)
            }
        } onCancel: {
            Task { await self.end(section, token, .stopped) }
        }
    }

    public func cancel(_ section: CareSection) {
        if let run = running[section] { end(section, run.token, .stopped) }
    }

    private func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    /// Answers a scan, unless it was already answered or replaced.
    private func end(_ section: CareSection, _ token: Int, _ outcome: ScanOutcome) {
        guard let run = running[section], run.token == token else { return }
        running[section] = nil
        run.gate.close()
        run.task.cancel()
        run.answer.resume(returning: outcome)
    }

    private static func look(at finding: FoundItem, home: String) -> Seen {
        var seen = Seen(finding: finding)
        guard let path = finding.path, finding.blocked == nil else { return seen }
        guard let stat = try? FileStat(at: path) else { seen.finding.blocked = Reason.gone; return seen }
        seen.finding.blocked = Policy.refusal(path, mode: finding.mode, home: home, isDirectory: stat.isDirectory)
            ?? (stat.isLink ? Reason.isLink : nil)
        seen.identity = FileIdentity(stat)
        if finding.bytes == 0, !stat.isDirectory { seen.finding.bytes = stat.used }
        return seen
    }

    private func list(_ findings: ScanFindings, _ seen: [[Seen]], _ section: CareSection, _ token: Int) async {
        guard running[section]?.token == token else { return }
        let synced = await deps.syncedFolders()
        // A removal under way must keep the items, and the sets of copies, it was confirmed for.
        while isRemoving { await withCheckedContinuation { waitingForRemoval.append($0) } }
        guard running[section]?.token == token else { return }
        items = items.filter { $0.value.item.section != section }
        let groups = zip(findings.groups, seen).map { group, seen in
            ItemGroup(id: group.id, title: group.title, note: group.note, items: seen.map { add($0, to: section, synced: synced) })
        }
        end(section, token, .found(ScanListing(section: section, groups: groups, limits: findings.limits, data: findings.data, time: deps.now())))
    }

    private func add(_ seen: Seen, to section: CareSection, synced: [String]) -> CareItem {
        var finding = seen.finding
        if let path = finding.path, finding.blocked == nil {
            if finding.mode == .trash, CloudFolders.contain(path, synced) { finding.blocked = CloudFolders.reason }
            else if access(path, F_OK) != 0 { finding.blocked = Reason.gone } // removed while the result waited
        }
        finding.selected = finding.selected && finding.blocked == nil
            && finding.path.map { Policy.mayPreselect($0, mode: finding.mode, home: deps.home) } ?? false
        let item = CareItem(id: ItemID(number: nextNumber()), section: section, finding: finding)
        items[item.id] = Listed(item: item, identity: seen.identity)
        return item
    }

    // MARK: Removing

    /// Removes the chosen items after a confirm. Once confirmed it runs to its end, whatever happens to the calling task.
    public func remove(_ ids: [ItemID]) async -> RemovalOutcome {
        await Task { await removeChosen(ids) }.value
    }

    private func removeChosen(_ ids: [ItemID]) async -> RemovalOutcome {
        if isRemoving { return .refused("Something is already being removed.") }
        let (chosen, ticked) = choices(ids)
        if chosen.isEmpty { return .refused("Nothing is selected.") }
        isRemoving = true
        defer {
            isRemoving = false
            waitingForRemoval.forEach { $0.resume() }
            waitingForRemoval = []
        }
        guard await deps.confirm(Self.question(chosen.map(\.item))) else { return .declined }

        let synced = await deps.syncedFolders(), plans = plan(chosen, ticked)
        var report = RemovalReport(), gone = 0, partly = 0, keptApps: [String: String] = [:]
        var apps: Set<String>?, asked: Date?, owners: (@Sendable (String) -> Bool)?, askedOwners: Date?
        for (n, choice) in chosen.enumerated() {
            let item = choice.item, plan = plans[PathKey(choice.target.path)]!
            deps.progress(CareProgress(section: item.section, text: item.name, fraction: Double(n) / Double(chosen.count)))
            var kept: String?
            if let quit = item.quit { // its files are live while the app is open
                if asked.map({ deps.now().timeIntervalSince($0) > 0.5 }) ?? true { apps = await deps.openApps(); asked = deps.now() }
                if let apps { if apps.contains(quit.lowercased()) { kept = "Quit \(quit) first." } }
                else { kept = "Memory Guard could not check whether \(quit) is open." }
            }
            if kept == nil, let folder = item.cacheFolder {
                if askedOwners.map({ deps.now().timeIntervalSince($0) > 0.5 }) ?? true { owners = await deps.openOwners(); askedOwners = deps.now() }
                if let owners { if owners(folder) { kept = "Quit \(item.quit ?? "the app that uses it") first." } }
                else { kept = "Memory Guard could not check whether its app is open." }
            }
            if kept == nil, !item.finding.isApp, let app = item.appID { kept = keptApps[app] }
            if kept == nil, item.mode == .trash, CloudFolders.contain(choice.target.path, synced) { kept = CloudFolders.reason }
            let lastCopy = item.set == nil ? Reason.holdsLastCopy : Reason.lastCopy
            let fate = if let kept { Fate.kept(kept) } else {
                await Self.take(choice.target, others: plan.others, lastCopy: lastCopy, home: deps.home, trash: deps.trash)
            }
            switch fate {
            case .kept(let reason):
                report.failed.append(.init(id: choice.id, name: item.name, reason: reason))
                if item.finding.isApp, let app = item.appID { keptApps[app] = Reason.appKept }
                continue
            case .partly(let part):
                report.failed.append(.init(id: choice.id, name: item.name, reason: "\(Reason.onlyPart) \(part.cause.removalReason)"))
                report.bytes += part.freed
                partly += 1
                report.removed += forget(plan.ids, partOf: choice.target.path, left: part.left)
                continue
            case .removed:
                report.bytes += item.bytes
                gone += 1
            case .alreadyGone:
                // It may only have moved. Its data goes with an app that this run removed, never with one that vanished.
                if item.finding.isApp, let app = item.appID { keptApps[app] = Reason.appMoved }
            }
            report.removed += plan.ids // also where it is listed again
            plan.ids.forEach { items[$0] = nil }
        }
        func count(_ n: Int) -> String { "\(n) \(n == 1 ? "item" : "items")" }
        let done = (gone > 0 ? ["Removed \(count(gone))."] : []) + (partly > 0 ? ["Removed only part of \(count(partly))."] : [])
        if !done.isEmpty { deps.log(done.joined(separator: " "), report.bytes) }
        return .finished(report)
    }

    /// After a delete that stopped part-way: takes what went off the lists, and gives what stayed its new size, so that
    /// a second try does not count the same bytes again.
    private func forget(_ ids: [ItemID], partOf path: String, left: Int) -> [ItemID] {
        ids.filter { id in
            guard var listed = items[id], let own = listed.item.path else { return false }
            if TrashCan.isMissing(own) { items[id] = nil; return true }
            if own.sameBytes(as: path) {
                var finding = listed.item.finding
                finding.bytes = left
                listed.item = CareItem(id: id, section: listed.item.section, finding: finding)
                items[id] = listed
            }
            return false
        }
    }

    private enum Fate { case removed, alreadyGone, partly(Target.Partial), kept(String) }

    /// The last checks and the removal itself, back to back and off the actor, so that a large folder holds up nothing.
    private nonisolated static func take(_ target: Target, others: [[Target]], lastCopy: String, home: String,
                                         trash: @Sendable (String) async throws -> Void) async -> Fate {
        if let no = target.recheck(home: home) { return no == Reason.gone ? .alreadyGone : .kept(no) }
        guard others.allSatisfy({ $0.contains(where: \.survives) }) else { return .kept(lastCopy) }
        do {
            switch target.mode {
            case .delete: try target.deleteTellingPart()
            case .trash: try await trash(target.path)
            }
            return .removed
        } catch let part as Target.Partial { return .partly(part) } catch { return .kept(error.removalReason) }
    }

    /// One file can be listed in several groups: each path goes, and is counted, once, and not when a folder around
    /// it goes. An app goes before its data, so that its data can stay when macOS refuses the app.
    /// `ticked`: for every ticked path, the sets of copies it was ticked in.
    private func choices(_ ids: [ItemID]) -> (chosen: [Choice], ticked: [PathKey: Set<String>]) {
        var order: [PathKey] = [], byPath: [PathKey: Choice] = [:], ticked: [PathKey: Set<String>] = [:], done = Set<ItemID>()
        for id in ids where done.insert(id).inserted {
            guard let listed = items[id], listed.item.blocked == nil, let target = listed.target else { continue }
            let key = PathKey(target.path)
            if byPath[key] == nil { order.append(key); byPath[key] = Choice(id: id, item: listed.item, target: target) }
            if let set = listed.item.set { ticked[key, default: []].insert(set) }
        }
        let outer = order.filter { Self.taker(of: $0.path, in: byPath) == $0 }.map { byPath[$0]! }
        return (outer.filter(\.item.finding.isApp) + outer.filter { !$0.item.finding.isApp }, ticked)
    }

    /// The chosen path that takes `path` with it: itself or a folder around it. The outermost one, or nil.
    private static func taker<Value>(of path: String, in chosen: [PathKey: Value]) -> PathKey? {
        path.parentsAndSelf.lazy.map(PathKey.init).first { chosen[$0] != nil }
    }

    /// One pass over everything listed. A duplicate counts wherever its path was ticked (another group or section, or
    /// a folder around it); a set of similar photos (p1, p2, …) only through its own list.
    private func plan(_ chosen: [Choice], _ ticked: [PathKey: Set<String>]) -> [PathKey: Plan] {
        var plans = Dictionary(uniqueKeysWithValues: chosen.map { (PathKey($0.target.path), Plan()) }), free: [String: [Target]] = [:], takes: [PathKey: Set<String>] = [:]
        for (id, listed) in items.sorted(by: { $0.key.number < $1.key.number }) {
            guard let target = listed.target else { continue }
            let taker = Self.taker(of: target.path, in: plans)
            if let taker { plans[taker]!.ids.append(id) }
            guard let set = listed.item.set else { continue }
            guard let taker else { free[set, default: []].append(target); continue }
            if !Self.similarPhotos.matches(set) || ticked[PathKey(target.path)]?.contains(set) == true {
                takes[taker, default: []].insert(set)
            }
        }
        for (key, sets) in takes { plans[key]!.others = sets.map { free[$0] ?? [] } }
        return plans
    }

    private static let similarPhotos = Pattern(#"^p[0-9]+\z"#)

    private static func question(_ chosen: [CareItem]) -> ConfirmPrompt {
        func count(_ items: [CareItem]) -> String {
            "\(items.count) \(items.count == 1 ? "item" : "items") (\(ByteText.short(items.reduce(0) { $0 + $1.bytes })))"
        }
        let forGood = chosen.filter { $0.mode == .delete }, toTrash = chosen.filter { $0.mode == .trash }
        var detail: [String] = []
        if !forGood.isEmpty { detail.append("\(count(forGood)) will be deleted for good. This cannot be undone.") }
        if !toTrash.isEmpty { detail.append("\(count(toTrash)) will move to the Trash, where you can put them back.") }
        if forGood.contains(where: { $0.kind == .cookies }) { detail.append("Deleting cookies signs you out of websites.") }
        return ConfirmPrompt(message: "Remove \(count(chosen))?", detail: detail.joined(separator: "\n"), button: "Remove")
    }

    // MARK: Actions

    /// Runs a section's own action.
    public func act(_ section: CareSection, _ name: String, _ argument: (any Sendable)? = nil) async -> ActionOutcome {
        guard let action = actions[section]?[name] else { return .failed("Unknown action.") }
        let context = ActionContext(home: deps.home, confirm: deps.confirm, item: { [weak self] in await self?.item($0) })
        do { return try await action(argument, context) } catch { return .failed(error.localizedDescription) }
    }
}

/// Byte counts as the app writes them.
public enum ByteText {
    public static func short(_ bytes: Int) -> String {
        let n = Double(bytes)
        if n >= 1e9 {
            let shown = n / 1e9
            // printf takes an exact half (only .25 and .75 are one) to the even digit; the app rounds it up.
            let isHalf = (shown * 4).truncatingRemainder(dividingBy: 2) == 1
            return String(format: "%.1f GB", isHalf ? shown.nextUp : shown)
        }
        if n >= 1e6 { return "\(Int((n / 1e6).rounded())) MB" }
        return "\(max(bytes > 0 ? 1 : 0, Int((n / 1e3).rounded()))) KB"
    }
}

/// Passes a scan's progress on: at most every 60 ms, and nothing once the scan is over.
private final class ProgressGate: Sendable {
    private struct State { var last: Date?; var isClosed = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let section: CareSection
    private let deps: CareDependencies

    init(section: CareSection, deps: CareDependencies) {
        self.section = section
        self.deps = deps
    }

    var report: @Sendable (String, Double?) -> Void {
        { [self] text, fraction in
            let now = deps.now()
            state.withLock { state in
                if state.isClosed { return }
                if fraction != 1, let last = state.last, now.timeIntervalSince(last) < 0.06 { return }
                state.last = now
                deps.progress(CareProgress(section: section, text: text, fraction: fraction))
            }
        }
    }

    func close() { state.withLock { $0.isClosed = true } }
}
