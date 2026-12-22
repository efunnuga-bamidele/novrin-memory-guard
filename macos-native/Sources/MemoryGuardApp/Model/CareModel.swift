import CareCore
import CareScanners
import Observation
import SwiftUI

enum SectionID: String, CaseIterable, Identifiable, Sendable {
    case smart, cleanup, protection, performance, apps, clutter, lens, memory
    var id: Self { self }
    /// The section of the service; nil for the pages that are not a scan of their own.
    var care: CareSection? { CareSection(rawValue: rawValue) }
    /// What Smart Care runs, in this order.
    static let smartParts: [SectionID] = [.cleanup, .protection, .performance, .apps, .clutter]
}

enum Phase: Sendable { case idle, scan, results, done }

struct Finish: Sendable {
    let report: RemovalReport
    /// Some of it went to the Trash, where it still takes up space.
    let trashed: Bool
}

/// What one section shows now.
@MainActor @Observable final class SectionState {
    fileprivate(set) var phase = Phase.idle
    var result: CareResult?
    var ticked: Set<ItemID> = []
    fileprivate(set) var progressText = ""
    /// Nil when it is not known.
    fileprivate(set) var fraction: Double?
    fileprivate(set) var error: String?
    fileprivate(set) var isRemoving = false
    fileprivate(set) var finish: Finish?
    // Smart Care only.
    fileprivate(set) var showing: SectionID?
    fileprivate(set) var step = 0
    /// The areas that the person unticked.
    var off: Set<SectionID> = []
    fileprivate(set) var failures: [SectionID: String] = [:]
    @ObservationIgnored fileprivate var run = 0
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    /// A Stop on its way to the service. The next scan waits for it, or it would be the one that is stopped.
    @ObservationIgnored fileprivate var stopping: Task<Void, Never>?
}

/// The review page of one section.
@MainActor @Observable final class ReviewManager {
    let section: SectionID
    fileprivate(set) var group: String { didSet { kind = nil; onlyTicked = false; refresh() } }
    var query = "" { didSet { refresh() } }
    var sort = SortOrder.size { didSet { refresh() } }
    private(set) var kind: ItemKind?
    private(set) var onlyTicked = false
    /// Everything that matches, in order. Kept, so that ticking one of 20,000 files does not sort them again.
    private(set) var rows: [CareItem] = []
    /// The line above the first row of each set of copies.
    private(set) var headings: [ItemID: String] = [:]
    private(set) var shown = 200
    @ObservationIgnored private let state: SectionState

    fileprivate init(_ section: SectionID, _ group: String, _ state: SectionState) {
        self.section = section; self.group = group; self.state = state
        refresh()
    }
    var current: CareGroup? { state.result?.group(group) }
    func open(_ id: String) { group = id }
    func filter(kind: ItemKind? = nil, onlyTicked: Bool = false) { self.kind = kind; self.onlyTicked = onlyTicked; refresh() }
    func showMore() { shown += 400 }
    func refresh() {
        shown = 200
        rows = Rules.list(current?.items ?? [], query: query, sort: sort, kind: kind, only: onlyTicked ? state.ticked : nil)
        headings = Rules.headings(rows, of: current?.items ?? [])
    }
    /// What may not be ticked now: the last of its set, whatever the list shows.
    var lastCopies: Set<ItemID> { Rules.lastCopies(state.result?.items() ?? [], state.ticked) }
    /// Ticks or unticks one row; false when it has to stay as it is.
    @discardableResult func tick(_ item: CareItem, _ on: Bool) -> Bool {
        guard on else { return state.ticked.remove(item.id) != nil }
        guard Rules.isTickable(item), !lastCopies.contains(item.id) else { return false }
        return state.ticked.insert(item.id).inserted
    }
    var allTicked: Bool {
        let target = Rules.tickAll(rows, state.ticked, on: true)
        return target.isSubset(of: state.ticked) && rows.contains { state.ticked.contains($0.id) }
    }
    func tickAll(_ on: Bool) { state.ticked = Rules.tickAll(rows, state.ticked, on: on) }
}

/// Everything the window shows and does, without a view. It removes nothing itself: only `CareService` does.
@MainActor @Observable final class CareModel {
    enum MainButton: String { case scan = "Scan", stop = "Stop", clean = "Clean", cleaning = "Cleaning", done = "Done" }

    private(set) var current = SectionID.smart
    private(set) var manager: ReviewManager?
    private(set) var toast: String?
    let performance = PerformanceState()
    @ObservationIgnored let pages: [SectionID: any SectionPage]
    @ObservationIgnored private let service: CareService
    @ObservationIgnored private let states = Dictionary(uniqueKeysWithValues: SectionID.allCases.map { ($0, SectionState()) })
    /// The shortest time a scan page stays up, so that it can be read. None with Reduce Motion.
    @ObservationIgnored private let pace: @MainActor (_ smart: Bool) -> Duration
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(service: CareService, pages: [any SectionPage] = allPages, pace: @escaping @MainActor (Bool) -> Duration = { _ in .zero }) {
        self.service = service
        self.pages = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
        self.pace = pace
    }

    func state(_ id: SectionID) -> SectionState { states[id]! }
    var here: SectionState { state(current) }
    /// The sidebar shows only its emblems then.
    var isCompact: Bool { current == .memory || here.phase != .idle || manager != nil }

    func open(_ id: SectionID) { closeManager(); current = id }

    // MARK: The round button

    var button: MainButton {
        if here.isRemoving { return .cleaning }
        return switch here.phase {
        case .idle: .scan
        case .scan: .stop
        case .results: .clean
        case .done: .done
        }
    }
    var showsButton: Bool { current != .memory && manager == nil && !(here.phase == .results && !pages[current]!.canClean) }
    var canPress: Bool { button != .cleaning && (button != .clean || !chosen(current).isEmpty) }
    func press() {
        guard canPress else { return }
        switch button {
        case .scan: scan(current)
        case .stop: stop(current)
        case .clean: let id = current; Task { await remove(chosen(id), in: id) }
        case .done: startOver()
        case .cleaning: break
        }
    }
    func startOver() {
        guard !here.isRemoving, here.phase != .scan else { return }
        closeManager()
        here.phase = .idle; here.result = nil; here.finish = nil
    }

    // MARK: Scanning

    /// A second call while a scan runs changes nothing.
    @discardableResult func scan(_ id: SectionID) -> Task<Void, Never>? {
        let s = state(id)
        guard s.phase != .scan, !s.isRemoving, id != .memory else { return s.task }
        if manager?.section == id { closeManager() }
        s.run += 1
        s.phase = .scan; s.result = nil; s.ticked = []; s.error = nil; s.progressText = ""; s.fraction = nil; s.finish = nil; s.showing = nil
        let run = s.run
        s.task = Task { if id == .smart { await smartScan(s, run) } else { await sectionScan(id, s, run) } }
        return s.task
    }
    private func sectionScan(_ id: SectionID, _ s: SectionState, _ run: Int) async {
        async let settle: Void? = try? Task.sleep(for: pace(false))
        await s.stopping?.value
        guard s.run == run else { return }
        let outcome = await service.scan(id.care!)
        _ = await settle
        if s.run == run { take(id, outcome) }
    }
    private func take(_ id: SectionID, _ outcome: ScanOutcome) {
        let s = state(id)
        if manager?.section == id { closeManager() } // its list belongs to the older result
        s.finish = nil
        if case .found(let listing) = outcome {
            let result = CareResult(listing)
            s.result = result; s.ticked = Rules.defaults(result); s.error = nil; s.phase = .results
            return
        }
        s.phase = .idle; s.result = nil; s.ticked = []
        if case .failed(let why) = outcome { s.error = "The scan could not finish. \(why)" } else { s.error = nil }
    }
    func stop(_ id: SectionID) {
        let s = state(id)
        guard s.phase == .scan else { return }
        s.run += 1; s.phase = .idle
        // Smart Care stops only the scan it started, never one the person started in a section.
        let target = id == .smart ? s.showing.flatMap { state($0).phase == .scan ? nil : $0 } : id
        if let target, let section = target.care { state(target).stopping = Task { await service.cancel(section) } }
    }
    func progress(_ p: CareProgress) {
        guard let id = SectionID(rawValue: p.section.rawValue) else { return }
        for (key, s) in [(id, state(id)), (.smart, state(.smart))] where s.phase == .scan || s.isRemoving {
            if key == .smart, !s.isRemoving {
                guard s.showing == id else { continue }
                s.fraction = (Double(s.step) + (p.fraction ?? 0)) / Double(SectionID.smartParts.count)
            } else { s.fraction = p.fraction }
            s.progressText = p.text
        }
    }

    // MARK: Smart Care: every section in turn

    private func smartScan(_ s: SectionState, _ run: Int) async {
        s.failures = [:]; s.off = []
        for (n, id) in SectionID.smartParts.enumerated() {
            s.step = n; s.showing = id; s.progressText = ""; s.fraction = Double(n) / Double(SectionID.smartParts.count)
            await state(id).stopping?.value
            guard s.run == run else { return }
            async let settle: Void? = try? Task.sleep(for: pace(true))
            // A scan that the person started there is waited for and used, not cut short.
            let outcome: ScanOutcome? = state(id).phase == .scan ? nil : await service.scan(id.care!, options: ScanOptions(smart: true))
            _ = await settle
            guard s.run == run else { return }
            if outcome == nil || state(id).phase == .scan {
                while state(id).phase == .scan { await state(id).task?.value; await Task.yield() }
                guard s.run == run else { return }
            } else if let outcome { take(id, outcome) }
            if state(id).result == nil { s.failures[id] = state(id).error ?? "" }
        }
        s.showing = nil; s.result = CareResult(groups: []); s.phase = .results
    }
    func smartAnswer(_ id: SectionID) -> SmartAnswer? {
        let s = state(id)
        return s.result.flatMap { pages[id]?.smart($0, ticked: s.ticked) }
    }
    var smartVerdict: Summary {
        let results = SectionID.smartParts.map { state($0).result }
        let found = zip(SectionID.smartParts, results).reduce(0) { n, part in
            n + (part.1.flatMap { pages[part.0]?.smart($0, ticked: Rules.defaults($0)) }?.ids.count ?? 0)
        }
        return Rules.verdict(results, ready: chosen(.smart).count, found: found)
    }
    /// What Clean would remove.
    func chosen(_ id: SectionID) -> [ItemID] {
        guard id == .smart else { return Array(state(id).ticked) }
        return SectionID.smartParts.filter { !state(.smart).off.contains($0) }.flatMap { smartAnswer($0)?.ids ?? [] }
    }

    // MARK: Removing

    var isRemoving: Bool { states.values.contains(where: \.isRemoving) }

    func remove(_ ids: [ItemID], in id: SectionID) async {
        let s = state(id)
        guard !s.isRemoving, s.phase != .scan, !ids.isEmpty else { return }
        s.isRemoving = true; s.fraction = nil; s.progressText = ""
        let outcome = await service.remove(ids)
        s.isRemoving = false
        switch outcome {
        case .declined: break
        case .refused(let why): say(why)
        case .finished(let report):
            let went = Set(report.removed)
            let trashed = states.values.flatMap { $0.result?.items() ?? [] }.contains { went.contains($0.id) && $0.mode == .trash }
            for x in states.values where x.result != nil { x.result = Rules.without(x.result!, went); x.ticked.formIntersection(x.result!.items().map(\.id)) }
            s.finish = Finish(report: report, trashed: trashed)
            if manager?.section == id { closeManager() } else { manager?.refresh() }
            s.phase = !went.isEmpty ? .done : s.result != nil ? .results : .idle
            if went.isEmpty, let first = report.failed.first { say("\(first.name): \(first.reason)") }
        }
    }

    // MARK: The manager, and everything else

    func review(_ id: SectionID, groups: [String] = []) {
        guard let result = state(id).result else { return }
        current = id
        guard let group = groups.first ?? reviewed(id, result).first?.id else { return } // the section's own page then
        manager = ReviewManager(id, group, state(id))
    }
    /// The groups that the review page lists.
    func reviewed(_ id: SectionID, _ result: CareResult) -> [CareGroup] {
        result.groups.filter { !(pages[id]?.ownGroups.contains($0.id) ?? false) }
    }
    /// What the Remove button of the review page takes: only what that page lists.
    var picked: [CareItem] {
        guard let id = manager?.section, let result = state(id).result else { return [] }
        return reviewed(id, result).flatMap(\.items).filter { state(id).ticked.contains($0.id) }
    }
    func closeManager() { if manager != nil { manager = nil } }

    /// One of a section's own actions, such as "openShield". What it says is shown.
    @discardableResult func act(_ id: SectionID, _ name: String, _ argument: (any Sendable)? = nil) async -> ActionOutcome {
        let outcome = await service.act(id.care!, name, argument)
        switch outcome {
        case .done(let text): if let text { say(text) }
        case .failed(let why): say(why)
        case .declined: break
        }
        return outcome
    }
    /// How a background item stands now; nil when that is not known.
    func show(_ stand: AgentState?, of label: String) {
        let s = state(.performance)
        guard var result = s.result else { return }
        for n in result.groups.indices {
            result.groups[n].items = result.groups[n].items.map { item in
                guard var meta = item.meta as? BackgroundItem, meta.label == label, !meta.isSystem else { return item }
                meta.isDisabled = stand?.isDisabled; meta.isLoaded = stand?.isLoaded
                return item.with(meta: meta)
            }
        }
        s.result = result
    }
    func say(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { toast = nil } }
    }
}

extension CareResult {
    init(_ listing: ScanListing) {
        let unread = (listing.data as? any UnreadGroups)?.unread ?? []
        self.init(groups: listing.groups.map { CareGroup(id: $0.id, title: $0.title, note: $0.note, items: $0.items, isUnread: unread.contains($0.id)) },
                  limits: listing.limits, data: listing.data, time: listing.time)
    }
}
/// Section data that names the groups it could not read in full.
protocol UnreadGroups { var unread: Set<String> { get } }
extension CleanupData: UnreadGroups {}
extension ProtectionData: UnreadGroups {}
