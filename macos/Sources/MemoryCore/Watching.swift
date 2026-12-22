import Foundation

/// The sizes of the last 35 minutes, one sample a minute.
struct Growth: Sendable {
    struct Sample: Sendable { var time: Date, bytes: [String: Int] }
    private(set) var samples: [Sample] = []

    mutating func record(_ groups: [AppGroup], now: Date) {
        if let last = samples.last, (0..<50).contains(now.timeIntervalSince(last.time)) { return }
        samples.append(Sample(time: now, bytes: Dictionary(groups.map { ($0.id, $0.bytes) }, uniquingKeysWith: { $1 })))
        samples.removeAll { !(0...35 * 60).contains(now.timeIntervalSince($0.time)) }
    }

    private func base(_ id: String, _ now: Date) -> Int? {
        samples.firstIndex { now.timeIntervalSince($0.time) >= 30 * 60 && $0.bytes[id] != nil }
    }

    func grew(_ id: String, to bytes: Int, now: Date) -> Int? {
        guard samples.last?.bytes[id] != nil, let i = base(id, now) else { return nil }
        return bytes - samples[i].bytes[id]!
    }

    /// Notes each group's growth, unless the newest sample is too old to speak for now.
    func annotate(_ groups: inout [AppGroup], now: Date) {
        let fresh = samples.last.map { now.timeIntervalSince($0.time) <= 150 } ?? false
        for i in groups.indices { groups[i].grew = fresh ? grew(groups[i].id, to: groups[i].bytes, now: now) : nil }
    }

    /// The growing-app rule: at least 1.5 GB more in 30 minutes, 2 GB now, never down by over 256 MB between.
    func growing(_ g: AppGroup, now: Date) -> Int? {
        guard g.kind == .app, g.bytes >= 2 << 30, let by = grew(g.id, to: g.bytes, now: now), by >= 3 << 29 else { return nil }
        var peak = 0
        for bytes in samples[base(g.id, now)!...].compactMap({ $0.bytes[g.id] }) + [g.bytes] {
            if peak - bytes > 256 << 20 { return nil }
            peak = max(peak, bytes)
        }
        return by
    }
}

/// A warning for the UI host to show as a notification. Clicking it opens the Memory page.
public struct MemoryWarning: Sendable, Equatable {
    public enum Kind: String, Sendable { case low, growing, budget }
    public var kind: Kind
    public var title, body: String
    /// The app it is about, or for low memory the biggest one that may be quit.
    public var group: AppGroup?
    /// The notification's button, which calls `MemoryGuard.mute`; nil when there is none.
    public var muteButton: String? { kind == .low ? nil : group.map { "Mute \($0.name)" } }
}

/// What to warn about, and when each warning last went out.
struct Watch: Sendable {
    private var low: Date?
    private var grown: [String: Date] = [:], overBudget: [String: Date] = [:], armed: [String: Bool] = [:]

    mutating func warnings(level: MemoryLevel, groups: [AppGroup], growth: Growth, settings: GuardSettings, now: Date) -> [MemoryWarning] {
        func passed(_ last: Date?, _ minutes: Double) -> Bool { last.map { now.timeIntervalSince($0) >= minutes * 60 } ?? true }
        let muted = Set(settings.muted)
        var out: [MemoryWarning] = []
        if level == .high, settings.warnLow, passed(low, 10) {
            low = now
            let biggest = groups.prefix(3).map { "\($0.name) \(Words.size($0.bytes))" }.joined(separator: ", ")
            out.append(MemoryWarning(kind: .low, title: "Memory is running low", body: "Biggest now: \(biggest.isEmpty ? "nothing large" : biggest).",
                                     group: groups.first { $0.closable && !muted.contains($0.id) }))
        }
        for g in groups where !muted.contains(g.id) && passed(grown[g.id], 120) {
            guard let by = growth.growing(g, now: now) else { continue }
            grown[g.id] = now
            out.append(MemoryWarning(kind: .growing, title: "\(g.name) keeps growing", body: "\(g.name) grew \(Words.size(by)) in 30 minutes and now uses "
                + "\(Words.size(g.bytes)). Quitting and reopening it gives the memory back.", group: g))
        }
        for (id, budget) in settings.budgets.sorted(by: { $0.key < $1.key }) {
            let g = groups.first { $0.id == id }, used = g?.bytes ?? 0
            if Double(used) < 0.9 * Double(budget) { armed[id] = true } // warned once, until it has been under 90%
            guard let g, used > budget, !muted.contains(id), armed[id] != false, passed(overBudget[id], 30) else { continue }
            armed[id] = false
            overBudget[id] = now
            out.append(MemoryWarning(kind: .budget, title: "\(g.name) is over its budget",
                                     body: "\(g.name) uses \(Words.size(used)), over the \(Words.size(budget)) budget you set.", group: g))
        }
        return out
    }
}
