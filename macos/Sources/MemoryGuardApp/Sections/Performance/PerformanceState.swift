import CareCore
import CareScanners
import Observation

/// What is under way on the Performance page. The model keeps it, because a task goes on when its page is left.
@MainActor @Observable final class PerformanceState {
    enum Run: Equatable { case running, done, declined, failed(String) }
    fileprivate(set) var runs: [String: Run] = [:]
    /// The labels of the background items that macOS has not answered for yet.
    fileprivate(set) var waiting: Set<String> = []
    @ObservationIgnored fileprivate var answered: Set<String> = []
}

extension CareModel {
    func run(_ task: UpkeepTask) async {
        guard performance.runs[task.id] != .running else { return }
        performance.runs[task.id] = .running
        switch await act(.performance, "runTask", task.id) {
        case .done: performance.runs[task.id] = .done
        case .declined: performance.runs[task.id] = .declined
        case .failed(let why): performance.runs[task.id] = .failed(why); say("\(task.name): \(why)")
        }
    }
    /// The switch keeps showing the old state until macOS reports one. When it reports none, the state is no longer known.
    func turn(_ name: String, _ item: BackgroundItem, on: Bool) async {
        guard performance.waiting.insert(item.label).inserted else { return }
        performance.answered.remove(item.label)
        let outcome = await act(.performance, "setAgent", AgentSwitch(label: item.label, isOn: on))
        if !performance.answered.contains(item.label) { show(nil, of: item.label) }
        performance.waiting.remove(item.label)
        if case .failed(let why) = outcome { say("\(name): \(why)") }
    }
    /// What macOS says after a switch; see `PerformanceScanner.actions`.
    func agentReported(_ label: String, _ state: AgentState) {
        performance.answered.insert(label)
        show(state, of: label)
    }
}

/// What a background item's row says.
enum BackgroundRow {
    /// Why there is no switch; nil when there is one.
    static func fixed(_ item: BackgroundItem) -> String? {
        item.locked ?? (item.isSystem ? "System item" : nil) ?? (item.isDisabled == nil ? "Not known" : nil)
    }
    static func state(_ item: BackgroundItem, isWaiting: Bool) -> String {
        if isWaiting { return "Asking macOS…" }
        if item.isDisabled == true { return item.isLoaded == true ? "Off, still running" : "Off" }
        return item.isLoaded == false ? "On, not started" : "On"
    }
    static func none(_ result: CareResult) -> String {
        result.limits.isEmpty ? "None were found." : "None were found in what could be read."
    }
}
