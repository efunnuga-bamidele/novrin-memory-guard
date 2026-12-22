import Foundation
import Testing
@testable import CareCore
@testable import CareScanners
@testable import MemoryGuardApp

private func agent(_ label: String = "com.example.sync", off: Bool? = false, loaded: Bool? = true, system: Bool = false, locked: String? = nil) -> BackgroundItem {
    BackgroundItem(label: label, isDisabled: off, isLoaded: loaded, program: "/Applications/Sync.app/x", isMissing: false, isSystem: system, locked: locked)
}
private struct Scanner: SectionScanner {
    func scan(_ context: ScanContext) async throws -> ScanFindings {
        ScanFindings(groups: [ItemGroup(id: "agents", title: "A", items: [agent(), agent(system: true)].map { FoundItem(path: nil, name: "Sync", mode: .trash, blocked: "", meta: $0) })])
    }
}
@MainActor private final class Link { weak var model: CareModel? }

@MainActor private func items(_ model: CareModel) -> [BackgroundItem] { model.state(.performance).result?.items().compactMap { $0.meta as? BackgroundItem } ?? [] }

@MainActor @Suite struct PerformanceTests {
    /// A model whose actions are stand-ins: nothing here reaches launchctl or a real task.
    private func model(_ actions: (Link) -> [String: CareAction]) async -> CareModel {
        let link = Link(), home = NSTemporaryDirectory()
        let model = CareModel(service: CareService(CareDependencies(home: home, run: ToolRunner { _, _, _ in nil }, trash: { _ in throw CareError("no") },
            confirm: { _ in false }, openApps: { [] }, syncedFolders: { [] }), scanners: [.performance: Scanner()], actions: [.performance: actions(link)]))
        link.model = model
        await model.scan(.performance)?.value
        return model
    }
    @Test func aSwitchShowsWhatMacOSReportsAlsoWhenItFailed() async {
        let model = await model { link in ["setAgent": { _, _ in
            await MainActor.run {
                guard let model = link.model else { return }
                #expect(items(model)[0].isDisabled == false && model.performance.waiting == ["com.example.sync"]) // not the hoped-for state
            }
            await link.model?.agentReported("com.example.sync", AgentState(isDisabled: true, isLoaded: true))
            return .failed("still running")
        }] }
        await model.turn("Sync", items(model)[0], on: false)
        #expect(items(model) == [agent(off: true), agent(system: true)]) // a system item of the same label is another one
        #expect(model.performance.waiting.isEmpty && model.toast == "Sync: still running")
    }
    @Test func aSwitchThatMacOSDidNotAnswerForIsNotKnown() async {
        let model = await model { _ in ["setAgent": { _, _ in .failed("no answer") }] }
        await model.turn("Sync", items(model)[0], on: false)
        #expect(BackgroundRow.fixed(items(model)[0]) == "Not known")
    }
    @Test func aTaskSaysHowItEnded() async {
        let model = await model { _ in ["runTask": { id, _ in id as? String == "dns" ? .done(nil) : id as? String == "memory" ? .declined : .failed("why") }] }
        for task in UpkeepTask.all.prefix(3) { await model.run(task) }
        #expect(model.performance.runs == ["dns": .done, "memory": .declined, "spotlight": .failed("why")])
        #expect(model.toast == "Rebuild the Spotlight index: why")
    }
    @Test func aRowSaysWhyThereIsNoSwitch() {
        #expect(BackgroundRow.fixed(agent()) == nil && BackgroundRow.fixed(agent(system: true)) == "System item")
        #expect(BackgroundRow.fixed(agent(locked: "Part of Novrin")) == "Part of Novrin" && BackgroundRow.fixed(agent(off: nil)) == "Not known")
        #expect(BackgroundRow.state(agent(off: true), isWaiting: false) == "Off, still running" && BackgroundRow.state(agent(loaded: false), isWaiting: false) == "On, not started")
        #expect(BackgroundRow.state(agent(), isWaiting: true) == "Asking macOS…")
    }
    @Test func unreadItemsAreNeverCalledNone() {
        let page = PerformancePage(), unread = CareResult(groups: [], limits: ["x"])
        #expect(page.summary(unread).headline == "Not all background items could be read" && page.smart(unread, ticked: [])?.value == "Not fully checked")
        #expect(BackgroundRow.none(unread) != BackgroundRow.none(CareResult(groups: [])))
        #expect(page.summary(CareResult(groups: [])).headline == "No background items start with your Mac")
    }
}
