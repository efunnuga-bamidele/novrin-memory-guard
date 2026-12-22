import Foundation
import os
@testable import MemoryCore

let GB = Double(1 << 30)
func gb(_ n: Double) -> Int { Int(n * GB) }
let t0 = Date(timeIntervalSince1970: 1_797_854_400) // 2026-12-21T12:00:00Z

/// A folder in the temporary directory, removed when the test ends.
final class TempFolder: Sendable {
    let path = NSTemporaryDirectory() + "mg-\(UUID().uuidString)"
    init() throws { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func text(_ name: String) throws -> String { try String(contentsOfFile: path + "/" + name, encoding: .utf8) }
    func put(_ name: String, _ text: String) throws { try text.write(toFile: path + "/" + name, atomically: true, encoding: .utf8) }
}

/// A made-up Mac.
final class FakeMac: SystemReadings, Sendable {
    struct State: Sendable {
        var available = 50.0, pressure: MemoryLevel? = .ok, now = t0
        var processes: [ProcessReading] = [], ids: [String: String] = [:]
        var network: [NetworkCounters] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock(change) }
    var clock: @Sendable () -> Date { { self.state.withLock(\.now) } }

    func memory() -> MemoryReading {
        MemoryReading(total: 100 << 30, pageSize: 1 << 20, freePages: Int(state.withLock(\.available)) * 1024, inactivePages: 0, compressorPages: 0, originalPages: 0)
    }
    func swap() -> SwapReading { SwapReading(total: 0, used: 0) }
    func pressure() -> MemoryLevel? { state.withLock(\.pressure) }
    func processes() -> [ProcessReading] { state.withLock(\.processes) }
    func bundleIdentifier(ofApp path: String) -> String? { state.withLock { $0.ids[path] } }
    func processor() -> ProcessorTimes? { nil }
    func network() -> NetworkCounters? { state.withLock { $0.network.isEmpty ? nil : $0.network.removeFirst() } }
    func battery() -> BatteryReading? { nil }
    func disk(at path: String) -> DiskReading? { DiskReading(total: 500_000_000_000, free: 40_000_000_000) }
}

func process(_ pid: Int32, _ parent: Int32, _ command: String, user: uid_t = 501, kib: Int = 100, start: String = "a") -> ProcessReading {
    ProcessReading(pid: pid, parent: parent, user: user, bytes: kib * 1024, start: start, command: command)
}
func app(_ id: String, _ bytes: Double, name: String? = nil, kind: AppGroup.Kind = .app, budget: Int? = nil, grew: Int? = nil) -> AppGroup {
    AppGroup(id: id, name: name ?? id, kind: kind, bytes: gb(bytes), budget: budget, grew: grew)
}
func entries(_ lines: String) -> [LogEntry] {
    lines.split(separator: "\n").map { try! JSONDecoder().decode(LogEntry.self, from: Data($0.utf8)) }.reversed()
}
func page(level: MemoryLevel = .ok, groups: [AppGroup] = [], swap: SwapReading = .init(total: 0, used: 0), history: HistoryCounts = .init()) -> MemoryPage {
    var memory = MemoryReading(total: 16 << 30, pageSize: 1 << 30, freePages: 4, inactivePages: 0, compressorPages: 1, originalPages: 3)
    memory.used = 12 << 30
    return MemoryPage(time: t0, level: level, pressure: .ok, memory: memory, swap: swap, groups: groups, groupCount: groups.count, overBudget: [],
                      settings: .init(), history: history, trend: [])
}
