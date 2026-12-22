import Foundation
import MemoryCore

/// What the Memory page draws, without a view.
enum MemoryLook {
    static func name(_ id: CheckTile.ID) -> String {
        switch id { case .memory: "Memory"; case .apps: "Top apps"; case .swap: "Swap"; case .safety: "Safety net"; case .history: "History" }
    }
    static func colour(_ tone: Tone) -> Hex { switch tone { case .ok: 0x2DD4BF; case .attention: 0xFBBF24; case .unknown: 0x94A3B8 } }
    /// The gauge's own colour goes one step further than a tile's: a nearly full memory is red.
    static func colour(_ page: MemoryPage) -> Hex { page.level == .high ? 0xFF7A85 : colour(page.gaugeTone) }

    // MARK: The chart

    /// The parts of the trend with readings. A slice without one is a gap: nobody knows what memory did then.
    static func runs(_ trend: [Double?]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for i in trend.indices where trend[i] != nil {
            if let last = out.last, last.upperBound == i { out[out.count - 1] = last.lowerBound..<i + 1 } else { out.append(i..<i + 1) }
        }
        return out
    }
    /// The slice with a reading that is nearest to a place across the chart, 0 to 1.
    static func nearest(_ trend: [Double?], to place: Double) -> Int? {
        trend.indices.filter { trend[$0] != nil }.min { abs(middle($0, trend.count) - place) < abs(middle($1, trend.count) - place) }
    }
    static func middle(_ slice: Int, _ count: Int) -> Double { (Double(slice) + 0.5) / Double(max(count, 1)) }

    private static let week = 7 * 86400.0
    /// "Mon 14:00 to 18:00: up to 78% in use"
    static func reading(_ slice: Int, _ trend: [Double?], ending now: Date, _ zone: TimeZone = .current) -> String {
        let length = week / Double(max(trend.count, 1)), from = now.addingTimeInterval(Double(slice - trend.count) * length)
        let share = trend[slice].map { "up to \(Int(($0 * 100).rounded()))% in use" } ?? "no reading"
        return "\(text(from, "EEE HH:mm", zone)) to \(text(from.addingTimeInterval(length), "HH:mm", zone)): \(share)"
    }
    struct Day: Equatable { let name: String, start: Double, middle: Double }
    /// The days under the chart. One with less than a third of its width there gets no name: it would not fit.
    static func days(ending now: Date, _ zone: TimeZone = .current) -> [Day] {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let first = now.addingTimeInterval(-week)
        return (0...7).compactMap { n in
            guard let day = calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: first)), let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            let a = max(0, day.timeIntervalSince(first) / week), b = min(1, next.timeIntervalSince(first) / week)
            return b - a < 1.0 / 21 ? nil : Day(name: text(day, "EEE", zone), start: a, middle: (a + b) / 2)
        }
    }
    private static func text(_ date: Date, _ format: String, _ zone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = zone; f.dateFormat = format
        return f.string(from: date)
    }

    // MARK: Budgets

    /// The rows with a budget, and the running apps that could get one.
    static func budgets(_ page: MemoryPage, _ settings: GuardSettings) -> (set: [MemoryPage.BudgetRow], open: [MemoryPage.BudgetRow]) {
        let rows = page.budgetRows(settings)
        return (rows.filter { $0.budget != nil }, rows.filter { $0.budget == nil && $0.canRaise })
    }
}

/// Saves one after the other. Each looks at the settings only when the one before is on disk, so two quick presses both count.
@MainActor final class SaveQueue {
    private var last: Task<Void, Never>?
    @discardableResult func add(_ save: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = last, next = Task { await before?.value; await save() }
        last = next
        return next
    }
}
