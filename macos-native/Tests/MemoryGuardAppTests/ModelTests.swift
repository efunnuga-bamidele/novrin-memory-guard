import Foundation
import os
import Testing
@testable import CareCore
import CareScanners
@testable import MemoryGuardApp

/// Holds whoever waits until it is opened.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0
    func wait() async { arrivals += 1; if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    func arrived() async { while arrivals == 0 { await Task.yield() } }
}
private struct Scanner: SectionScanner {
    let body: @Sendable (ScanContext) async throws -> ScanFindings
    func scan(_ context: ScanContext) async throws -> ScanFindings { try await body(context) }
}

/// The model over the real service and a made-up home.
@MainActor private final class Rig {
    let home: String
    let model: CareModel
    let scans = OSAllocatedUnfairLock(initialState: [String]())
    var cache: String { home + "/Library/Caches/com.example.one" }

    init(gates: [CareSection: Gate] = [:], confirm: @escaping @Sendable () async -> Bool = { true }, openApps: Set<String>? = [], quit: String? = nil) throws {
        let made = NSTemporaryDirectory() + "mg-app-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: made + "/Library/Caches/com.example.one", withIntermediateDirectories: true)
        let real = try #require(realpath(made, nil)); defer { free(real) }
        home = String(cString: real)
        let cache = home + "/Library/Caches/com.example.one"
        try Data(count: 9000).write(to: URL(fileURLWithPath: cache + "/a"))
        var scanners: [CareSection: any SectionScanner] = [:]
        for section in CareSection.allCases {
            scanners[section] = Scanner { [scans, home] context in
                scans.withLock { $0.append("\(section)\(context.options.smart ? " smart" : "")") }
                await gates[section]?.wait()
                let items = section == .cleanup ? [FoundItem(path: cache, name: "One", bytes: 9000, mode: .delete, selected: true, quit: quit)]
                    : section == .clutter && !context.options.smart ? try (1...3).map { n in
                        let path = home + "/Documents/copy \(n)"
                        try FileManager.default.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
                        try Data(count: 900).write(to: URL(fileURLWithPath: path))
                        return FoundItem(path: path, name: "copy \(n)", bytes: 900, mode: .trash, set: "s")
                    } : []
                return ScanFindings(groups: [ItemGroup(id: section == .cleanup ? "caches" : "g", title: "G", items: items)])
            }
        }
        model = CareModel(service: CareService(CareDependencies(home: home, run: ToolRunner { _, _, _ in nil }, trash: { _ in throw CareError("no Trash here") },
            confirm: { _ in await confirm() }, openApps: { openApps }, syncedFolders: { [] }), scanners: scanners))
    }
    deinit { try? FileManager.default.removeItem(atPath: home) }
    var hasCache: Bool { FileManager.default.fileExists(atPath: cache) }
}

@MainActor @Suite struct ModelTests {
    @Test func theLastCopyCannotBeTickedAlsoWhenASearchHidesTheOthers() async throws {
        let rig = try Rig(), model = rig.model
        await model.scan(.clutter)?.value
        model.review(.clutter)
        let list = try #require(model.manager), copies = list.rows
        #expect(list.tick(copies[0], true) && list.tick(copies[1], true))
        list.query = "copy 3"
        #expect(list.rows.count == 1 && list.headings[copies[2].id] == "1 of 3 copies · one always stays")
        #expect(!list.tick(copies[2], true) && !model.here.ticked.contains(copies[2].id))
        #expect(list.tick(copies[0], false) && list.tick(copies[2], true))
    }
    @Test func aScanTicksWhatIsPreselectedAndCleanRemovesIt() async throws {
        let rig = try Rig(), model = rig.model
        model.open(.cleanup)
        #expect(model.button == .scan)
        await model.scan(.cleanup)?.value
        #expect(model.here.phase == .results && model.button == .clean && model.canPress)
        await model.remove(model.chosen(.cleanup), in: .cleanup)
        #expect(!rig.hasCache && model.here.phase == .done && model.here.finish?.report.removed.count == 1)
        #expect(model.here.finish?.trashed == false && model.here.ticked.isEmpty)
        model.press()
        #expect(model.here.phase == .idle && model.here.result == nil)
    }
    @Test func aSecondScanWhileOneRunsChangesNothing() async throws {
        let gate = Gate(), rig = try Rig(gates: [.cleanup: gate])
        let first = rig.model.scan(.cleanup)
        await gate.arrived()
        rig.model.scan(.cleanup)
        await gate.open(); await first?.value
        #expect(rig.scans.withLock { $0 } == ["cleanup"] && rig.model.state(.cleanup).phase == .results)
    }
    @Test func aStoppedScanCannotEndTheNextOne() async throws {
        let gate = Gate(), rig = try Rig(gates: [.cleanup: gate])
        let old = rig.model.scan(.cleanup)
        await gate.arrived()
        rig.model.stop(.cleanup)
        #expect(rig.model.state(.cleanup).phase == .idle)
        let new = rig.model.scan(.cleanup)
        await old?.value
        #expect(rig.model.state(.cleanup).phase == .scan) // the old one's end is not the new one's
        await gate.open(); await new?.value
        #expect(rig.model.state(.cleanup).phase == .results)
    }
    @Test func smartCareUsesAScanThePersonStartedAndStoppingItLeavesThatOne() async throws {
        let gate = Gate(), rig = try Rig(gates: [.cleanup: gate]), model = rig.model
        let own = model.scan(.cleanup)
        await gate.arrived()
        let smart = model.scan(.smart)
        while model.state(.smart).showing != .cleanup { await Task.yield() }
        model.stop(.smart)
        #expect(model.state(.smart).phase == .idle && model.state(.cleanup).phase == .scan)
        await gate.open(); await own?.value; await smart?.value
        #expect(model.state(.cleanup).phase == .results && rig.scans.withLock { $0 } == ["cleanup"])
    }
    @Test func smartCareRunsTheFiveSectionsAndAnUntickedAreaStays() async throws {
        let rig = try Rig(), model = rig.model
        await model.scan(.smart)?.value
        #expect(rig.scans.withLock { $0 } == ["cleanup smart", "protection smart", "performance smart", "apps smart", "clutter smart"])
        #expect(model.here.phase == .results && model.chosen(.smart).count == 1 && model.smartVerdict.headline == "Here is what can be tidied up")
        model.here.off.insert(.cleanup)
        #expect(model.chosen(.smart).isEmpty && !model.canPress && model.smartVerdict.headline == "Nothing is ticked")
        model.press()
        #expect(!model.here.isRemoving && rig.hasCache)
        model.here.off.remove(.cleanup)
        model.state(.cleanup).ticked = [] // unticked in the section itself
        #expect(model.chosen(.smart).isEmpty)
    }
    @Test func aRefusedOrDeclinedRemovalKeepsEverythingTicked() async throws {
        let gate = Gate(), rig = try Rig(confirm: { await gate.wait(); return false }), model = rig.model
        await model.scan(.smart)?.value
        let ids = model.chosen(.smart)
        let first = Task { await model.remove(ids, in: .smart) }
        await gate.arrived()
        #expect(model.button == .cleaning && !model.canPress)
        await model.remove(ids, in: .cleanup) // the service is still asking about the first one
        #expect(model.toast == "Something is already being removed." && model.state(.cleanup).phase == .results)
        await gate.open(); await first.value
        #expect(rig.hasCache && model.here.phase == .results && model.chosen(.smart) == ids)
    }
    @Test func whenNothingCouldGoTheReasonIsShown() async throws {
        let rig = try Rig(openApps: ["one"], quit: "One"), model = rig.model
        await model.scan(.cleanup)?.value
        await model.remove(model.chosen(.cleanup), in: .cleanup)
        #expect(rig.hasCache && model.toast == "One: Quit One first." && model.state(.cleanup).phase == .results)
        #expect(model.state(.cleanup).finish?.report.failed.count == 1)
    }
    @Test func aTickNobodyCanSeeAnyMoreIsGone() async throws {
        let rig = try Rig(), model = rig.model
        await model.scan(.cleanup)?.value
        let gone = try #require(model.chosen(.cleanup).first), last = ItemID(number: 999)
        let pair = [gone, last].map { CareItem(id: $0, section: .clutter, finding: FoundItem(path: "/x\($0)", name: "x", bytes: 1, mode: .trash, set: "s")) }
        let state = model.state(.clutter)
        state.result = CareResult(groups: [CareGroup(id: "duplicates", title: "", items: pair)]); state.ticked = [gone, last]
        await model.remove([gone], in: .cleanup)
        #expect(!rig.hasCache && state.result?.items().isEmpty == true && state.ticked.isEmpty)
    }
    @Test func reviewingLeftoversNeverTakesAnAppTickedOnItsOwnPage() throws {
        let model = try Rig().model, app = ItemID(number: 1), left = ItemID(number: 2)
        func group(_ id: String, _ item: ItemID) -> CareGroup {
            CareGroup(id: id, title: id, items: [CareItem(id: item, section: .apps, finding: FoundItem(path: "/\(id)", name: id, bytes: 1, mode: .trash))])
        }
        model.state(.apps).result = CareResult(groups: [group(AppsScanner.uninstallGroup, app), group(AppsScanner.leftoversGroup, left)])
        model.state(.apps).ticked = [app, left]
        #expect(model.picked.isEmpty)
        model.review(.apps, groups: [AppsScanner.leftoversGroup])
        #expect(model.picked.map(\.id) == [left])
    }
    @Test func aNewScanClosesTheManagerOfTheOldResult() async throws {
        let rig = try Rig(), model = rig.model
        await model.scan(.cleanup)?.value
        model.review(.cleanup)
        #expect(model.manager?.rows.count == 1 && model.manager?.allTicked == true && !model.showsButton)
        await model.scan(.cleanup)?.value
        #expect(model.manager == nil && model.state(.cleanup).phase == .results)
    }
    /// Ticking an app there would not tick its data.
    @Test func theReviewPageLeavesAppsToTheirOwnPage() {
        let groups = [AppsScanner.uninstallGroup, AppsScanner.leftoversGroup].map { CareGroup(id: $0, title: $0, items: []) }
        let model = CareModel(service: CareService(CareDependencies(home: "/", run: ToolRunner { _, _, _ in nil }, trash: { _ in }, confirm: { _ in false }, openApps: { [] }, syncedFolders: { [] }), scanners: [:]))
        #expect(model.reviewed(.apps, CareResult(groups: groups)).map(\.id) == [AppsScanner.leftoversGroup])
        #expect(model.reviewed(.cleanup, CareResult(groups: groups)).count == 2)
    }
}
