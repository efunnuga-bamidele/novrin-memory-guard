import Foundation
import Testing
@testable import CareCore
@testable import CareScanners
@testable import MemoryGuardApp

private struct Empty: SectionScanner {
    func scan(_ context: ScanContext) async throws -> ScanFindings { ScanFindings(groups: []) }
}
@MainActor @Suite struct AppsTests {
    private func listed() -> CareResult {
        func app(_ path: String, _ id: String, _ name: String, _ bytes: Int, _ blocked: String? = nil) -> FoundItem {
            FoundItem(path: path, name: name, bytes: bytes, mode: .trash, blocked: blocked, kind: .app, appID: id)
        }
        func data(_ name: String, _ id: String, _ bytes: Int, _ blocked: String? = nil) -> FoundItem {
            FoundItem(path: "/x/\(name)", name: name, bytes: bytes, mode: .trash, blocked: blocked, kind: "App data", appID: id)
        }
        func info(_ path: String, _ id: String, used: Double?, isRunning: Bool = false) -> AppsData.App {
            .init(appID: id, name: id, version: "1.2", path: path, bytes: 0, dataBytes: 0, isRunning: isRunning, lastUsed: used.map { Date(timeIntervalSince1970: $0) })
        }
        let found = (items: [app("/a/One.app", "one", "One", 10), data("one.plist", "one", 1), data("one vault", "one", 500, "It stays."),
                                  app("/a/Two.app", "two", "Two", 100), app("/b/Two.app", "two", "Two copy", 100), data("two.plist", "two", 7, "Another copy of Two uses this too."),
                                  app("/a/Busy.app", "busy", "Busy", 50, "Quit Busy first."), data("busy.plist", "busy", 2, "Quit Busy first.")],
                          apps: [info("/a/One.app", "one", used: 900), info("/a/Two.app", "two", used: nil), info("/b/Two.app", "two", used: 100), info("/a/Busy.app", "busy", used: 500, isRunning: true)])
        return CareResult(groups: [CareGroup(id: "uninstall", title: "", items: found.items.enumerated().map { CareItem(id: ItemID(number: $0), section: .apps, finding: $1) }),
                                   CareGroup(id: "leftovers", title: "", items: [CareItem(id: ItemID(number: 99), section: .apps, finding: FoundItem(path: "/x/old", name: "Old", bytes: 5, mode: .trash))])],
                          data: AppsData(apps: found.apps))
    }
    private func model(_ check: @escaping CareAction) async -> (CareModel, CareResult) {
        let service = CareService(CareDependencies(home: "/x", run: ToolRunner { _, _, _ in nil }, trash: { _ in throw CareError("no") }, confirm: { _ in false },
                                                   openApps: { [] }, syncedFolders: { [] }), scanners: [.apps: Empty()], actions: [.apps: ["checkUpdates": check]])
        let model = CareModel(service: service)
        await model.scan(.apps)?.value
        return (model, model.state(.apps).result!)
    }
    private func names(_ result: CareResult, _ ids: Set<ItemID>) -> Set<String> { Set(result.items().filter { ids.contains($0.id) }.map(\.name)) }

    @Test func anAppTakesItsDataButNotWhatIsBlocked() {
        let result = listed(), one = AppsRules.entries(result)[0]
        let on = AppsRules.tick(AppLine(entry: one, item: one.app), true, [])
        #expect(names(result, on) == ["One", "one.plist"])
        #expect(names(result, AppsRules.tick(AppLine(entry: one, item: one.data[0]), false, on)) == ["One"])
        #expect(AppsRules.tick(AppLine(entry: one, item: one.app), false, on).isEmpty)
        let busy = AppsRules.entries(result)[3]
        #expect(AppsRules.tick(AppLine(entry: busy, item: busy.app), true, []).isEmpty)
        #expect(AppsRules.note(AppLine(entry: busy, item: busy.app)).hasPrefix("Quit Busy first. · Version 1.2 · last opened"))
    }
    @Test func twoCopiesShareDataThatStaysAndHaveRowsOfTheirOwn() {
        let result = listed(), twins = AppsRules.entries(result).filter { $0.app.appID == "two" }
        #expect(twins.count == 2 && twins.allSatisfy { $0.data.map(\.name) == ["two.plist"] })
        #expect(names(result, AppsRules.tick(AppLine(entry: twins[0], item: twins[0].app), true, [])) == ["Two"])
        let lines = AppsRules.lines(twins, open: Set(twins.map(\.id)))
        #expect(lines.count == 4 && Set(lines.map(\.id)).count == 4)
    }
    @Test func searchAndSort() {
        let result = listed(), all = AppsRules.entries(result)
        func order(_ sort: AppSort, _ query: String = "") -> [String] { AppsRules.shown(all, query: query, sort: sort).map(\.app.name) }
        #expect(order(.size) == ["One", "Two", "Two copy", "Busy"] && order(.name) == ["Busy", "One", "Two", "Two copy"])
        #expect(order(.used) == ["Two", "Two copy", "Busy", "One"] && order(.name, " TWO ") == ["Two", "Two copy"])
    }
    @Test func onlyThisListIsUninstalled() {
        let result = listed(), picked = AppsRules.picked(result, Set(result.items().filter { ["One", "one.plist", "Old"].contains($0.name) }.map(\.id)))
        #expect(picked.map(\.name) == ["One", "one.plist"])
        #expect(AppsRules.total(picked) == "1 app, 2 items in all · \(ByteText.short(11))" && AppsRules.total([]) == "No apps selected")
    }
    @Test func wordsForUpdatesNeverCallAnUncheckedAppCurrent() {
        func say(_ checked: Int, _ unchecked: Int) -> String { AppsRules.updates(AppUpdateReport(updates: [], checked: checked, unchecked: unchecked)) }
        #expect(say(0, 4) == "None of your apps could be checked" && say(3, 0) == "No newer versions found" && say(3, 4) == "No newer versions found · 4 could not be checked")
    }
    @Test func theReportStaysUntilANewScan() async {
        let report = AppUpdateReport(updates: [], checked: 2, unchecked: 1), desk = AppsDesk()
        let (model, result) = await model { argument, _ in await (argument as? AppUpdateReceiver)?.receive(report); return .done(nil) }
        await desk.check(result, model)
        #expect(desk.report(result) == report && desk.place(result) == .updates && !desk.isChecking)
        await model.scan(.apps)?.value
        let next = model.state(.apps).result!
        #expect(desk.report(next) == nil && desk.place(next) == .tiles)
    }
    @Test func aFailedCheckSaysWhyAndIsNoReport() async {
        let desk = AppsDesk(), (model, result) = await model { _, _ in .failed("No connection.") }
        await desk.check(result, model)
        #expect(desk.report(result) == nil && desk.failure == "No connection." && desk.place(result) == .tiles && model.toast == "No connection.")
    }
}
