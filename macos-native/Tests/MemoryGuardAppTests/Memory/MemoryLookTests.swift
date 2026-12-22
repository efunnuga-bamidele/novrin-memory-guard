import Foundation
import Testing
@testable import MemoryCore
@testable import MemoryGuardApp

@MainActor @Suite struct MemoryLookTests {
    private let utc = TimeZone(secondsFromGMT: 0)!, noon = Date(timeIntervalSince1970: 1_797_854_400) // Monday 2026-12-21 12:00
    private func page(_ level: MemoryLevel, groups: [AppGroup] = []) -> MemoryPage {
        MemoryPage(time: noon, level: level, pressure: level, memory: MemoryReading(total: 100, pageSize: 1, freePages: 50, inactivePages: 0, compressorPages: 0, originalPages: 0),
                   swap: .init(total: 0, used: 0), groups: groups, groupCount: groups.count, overBudget: [], settings: .init(), history: .init(), trend: [])
    }

    @Test func aGapInTheReadingsStaysAGap() {
        #expect(MemoryLook.runs([nil, 0.1, 0.2, nil, nil, 0.3]) == [1..<3, 5..<6] && MemoryLook.runs([nil, nil]) == [])
    }
    @Test func thePointerFindsTheNearestSliceWithAReading() {
        let trend: [Double?] = [0.1, nil, nil, 0.4]
        #expect([0.0, 0.45, 0.55, 2].map { MemoryLook.nearest(trend, to: $0) } == [0, 0, 3, 3] && MemoryLook.nearest([nil], to: 0) == nil)
    }
    @Test func aSliceSaysItsTimeAndItsShare() {
        var trend = [Double?](repeating: nil, count: 42); trend[41] = 0.776
        #expect(MemoryLook.reading(41, trend, ending: noon, utc) == "Mon 08:00 to 12:00: up to 78% in use")
        #expect(MemoryLook.reading(0, trend, ending: noon, utc) == "Mon 12:00 to 16:00: no reading")
    }
    @Test func theDaysStandWhereTheyAreAndSliversHaveNoName() {
        let days = MemoryLook.days(ending: noon, utc)
        #expect(days.map(\.name) == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun", "Mon"] && abs(days[1].start - 0.5 / 7) < 1e-9 && abs(days[1].middle - 1 / 7.0) < 1e-9)
        #expect(MemoryLook.days(ending: noon - 9 * 3600, utc).count == 7) // three hours of today
    }
    @Test func theGaugeTurnsRedOnlyWhenMemoryIsNearlyFull() {
        #expect(MemoryLook.colour(page(.ok)) == MemoryLook.colour(.ok) && MemoryLook.colour(page(.mild)) == MemoryLook.colour(.attention))
        #expect(![MemoryLook.colour(.ok), MemoryLook.colour(.attention)].contains(MemoryLook.colour(page(.high))))
    }
    @Test func budgetsAreApartFromTheAppsThatCouldGetOne() {
        let groups = ["a", "b"].map { AppGroup(id: $0, name: $0, kind: .app, bytes: 1 << 30) } + [AppGroup(id: "huge", name: "huge", kind: .app, bytes: 2000 << 30)]
        var settings = GuardSettings(); settings.budgets = ["b": 1 << 30, "gone": 1 << 30]
        let out = MemoryLook.budgets(page(.ok, groups: groups), settings)
        #expect(out.set.map(\.id) == ["b", "gone"] && out.open.map(\.id) == ["a"])
    }
    @Test func quickPressesAreSavedOneAfterTheOther() async {
        let queue = SaveQueue()
        var saved = 0
        for _ in 0..<5 { queue.add { let old = saved; try? await Task.sleep(for: .milliseconds(5)); saved = old + 1 } }
        await queue.add {}.value
        #expect(saved == 5)
    }
}
