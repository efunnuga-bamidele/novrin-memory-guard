import Foundation

public enum Tone: String, Sendable { case ok, attention, unknown }

public struct CheckTile: Identifiable, Sendable, Equatable {
    public enum ID: String, Sendable, CaseIterable { case memory, apps, swap, safety, history }
    public struct Step: Sendable, Equatable { public var label, value: String }
    public var id: ID
    public var result, sub: String
    public var tone: Tone
    public var chip: String
    public var steps: [Step]

    init(_ id: ID, _ result: String, _ sub: String, _ tone: Tone, _ chip: String, _ steps: [(String, String)]) {
        self.id = id; self.result = result; self.sub = sub; self.tone = tone; self.chip = chip
        self.steps = steps.map { Step(label: $0.0, value: $0.1) }
    }
}

/// Everything the Memory page shows, as of one tick.
public struct MemoryPage: Sendable, Equatable {
    public var time: Date
    public var level: MemoryLevel
    /// macOS's own reading; nil when it could not be read.
    public var pressure: MemoryLevel?
    public var memory: MemoryReading
    public var swap: SwapReading
    /// The ten biggest.
    public var groups: [AppGroup]
    public var groupCount: Int
    public var overBudget: [String]
    public var settings: GuardSettings
    public var history: HistoryCounts
    /// 42 slices of the last 7 days: the highest used share in each.
    public var trend: [Double?]
    /// The log sheet's lines.
    public var explain: [String] = []

    // MARK: The check-up

    public var tiles: [CheckTile] { [memoryTile, appsTile, swapTile, safetyTile, historyTile] }
    public var tone: Tone { tiles.contains { $0.tone != .ok } ? .attention : .ok }
    public var headline: String {
        let looks = tiles.count { $0.tone != .ok }
        switch level {
        case .ok where looks > 0: return "Memory is in good shape. \(looks == 1 ? "One thing needs" : "\(looks) things need") a look."
        case .ok: return "Memory is in good shape. Nothing needs you."
        case .mild: return "Memory is tight. Quitting one app would help."
        case .high: return "Memory is nearly full. Quit an app now."
        }
    }

    private var memoryTile: CheckTile {
        let press = switch pressure { case .ok: "normal"; case .mild: "warn"; case .high: "critical"; case nil: "unknown" }
        let (sub, tone, chip): (String, Tone, String) = switch level {
        case .ok: ("Pressure is low", .ok, "Healthy")
        case .mild: ("Pressure is rising", .attention, "Tight")
        case .high: ("Pressure is high", .attention, "Very tight")
        }
        return CheckTile(.memory, "\(Words.size(memory.available)) free", sub, tone, chip, [
            ("In use", "\(Words.gb(memory.used)) of \(Words.size(memory.total))"), ("macOS memory pressure", press),
            ("Compressed", Words.size(memory.compressed)), ("Free for new apps", Words.size(memory.available))])
    }
    private var appsTile: CheckTile {
        guard let top = groups.first else { return CheckTile(.apps, "No apps found", "Nothing to measure", .ok, "Normal", []) }
        let chip = !overBudget.isEmpty ? "Over budget" : Double(top.bytes) > 0.3 * Double(max(1, memory.total)) ? "Large" : "Normal"
        return CheckTile(.apps, "\(top.shortName), \(Words.size(top.bytes))", "Biggest of \(Words.plural(groupCount, "app", "apps"))",
                         chip == "Normal" ? .ok : .attention, chip, groups.prefix(4).map { ($0.name, Words.size($0.bytes)) })
    }
    private var swapTile: CheckTile {
        let ratio = memory.compressed > 0 ? "\(Words.tenths(memory.compressedOriginal, of: memory.compressed)) to 1" : "none"
        let steps = [("Swap size", Words.size(swap.total)), ("In use", Words.size(swap.used)), ("Compression", ratio)]
        guard swap.total > 0 else { return CheckTile(.swap, "No swap", "macOS adds swap when it needs it", .ok, "Fine", steps) }
        let share = Double(swap.used) / Double(swap.total)
        return CheckTile(.swap, "\(Words.percent(share))% used", "\(Words.gb(swap.used)) of \(Words.size(swap.total))",
                         share < 0.5 ? .ok : .attention, share < 0.5 ? "Fine" : share < 0.8 ? "Filling" : "Nearly full", steps)
    }
    private var safetyTile: CheckTile {
        let steps = [("Memory Guard watching", "on"), ("macOS pressure reading", pressure == nil ? "unknown" : "on"),
                     ("Low-memory warnings", settings.warnLow ? "on" : "off")]
        return pressure == nil ? CheckTile(.safety, "Could not read every part", "Guard first, macOS last", .unknown, "Unknown", steps)
            : CheckTile(.safety, "All on", "Guard first, macOS last", .ok, "On", steps)
    }
    private var historyTile: CheckTile {
        CheckTile(.history, history.slowdowns > 0 ? Words.plural(history.slowdowns, "slowdown", "slowdowns") : "No freezes", "in the last 7 days",
                  history.warnings > 0 ? .attention : .ok, history.warnings > 0 ? Words.plural(history.warnings, "warning", "warnings") : "Quiet",
                  [("Slowdowns, last 7 days", "\(history.slowdowns)"), ("Warnings", "\(history.warnings)"), ("Apps quit", "\(history.quits)")])
    }

    // MARK: Around the tiles

    private var pressureWord: String { switch level { case .ok: "low"; case .mild: "rising"; case .high: "high" } }
    public var liveLine: String { "Watching · pressure \(pressureWord)" }
    public var menuBarTip: String { "Memory Guard: \(Words.size(memory.available)) free · pressure \(pressureWord)" }
    public var menuBarNeedsAttention: Bool { level != .ok || !overBudget.isEmpty }
    /// Used share of memory, 0 to 1, for the gauge.
    public var usedShare: Double { memory.total > 0 ? Double(memory.used) / Double(memory.total) : 0 }
    public var usedPercent: Int { Words.percent(usedShare) }
    public var gaugeTone: Tone { level != .ok || usedShare >= 0.9 ? .attention : .ok }

    // MARK: Rows

    public struct AppRow: Identifiable, Sendable, Equatable {
        public var id, name: String
        /// "4.6 of 4.0 GB budget · +2.1 GB in 30 min"
        public var value: String
        /// Length of the bar, relative to the biggest app.
        public var share: Double
        /// Why there is no Quit button; nil when there is one.
        public var whyNot: String?
    }
    public var appRows: [AppRow] {
        let most = max(1, groups.map(\.bytes).max() ?? 0)
        return groups.map { AppRow(id: $0.id, name: $0.name, value: $0.valueText, share: Double($0.bytes) / Double(most), whyNot: $0.reasonText) }
    }

    public struct BudgetRow: Identifiable, Sendable, Equatable {
        public var id, name: String
        /// nil when the app is not running.
        public var bytes: Int?
        public var budget: Int?
        public var line: String { "\(bytes.map(Words.size) ?? "Not running") · \(budget.map { "\(Words.size($0)) budget" } ?? "No budget")" }
        public var canRaise: Bool { Budget.step(budget, bytes: bytes, up: true) != nil }
        public var canLower: Bool { budget != nil }
        /// Lowering this one takes the budget away.
        public var lowerRemoves: Bool { Budget.step(budget, bytes: bytes, up: false) == nil }
    }
    /// The running apps, then the budgets of apps not running.
    public func budgetRows(_ settings: GuardSettings) -> [BudgetRow] {
        let running = groups.filter { $0.kind == .app }.map { BudgetRow(id: $0.id, name: $0.name, bytes: $0.bytes, budget: settings.budgets[$0.id]) }
        let seen = Set(running.map(\.id))
        return running + settings.budgets.filter { !seen.contains($0.key) }.sorted { $0.key < $1.key }.map { BudgetRow(id: $0.key, name: $0.key, bytes: nil, budget: $0.value) }
    }
    public func mutedRows(_ settings: GuardSettings) -> [(id: String, name: String)] {
        settings.muted.map { id in (id, groups.first { $0.id == id }?.name ?? id) }
    }
}

extension AppGroup {
    var valueText: String {
        var text = budget.map { "\(Words.gb(bytes)) of \(Words.size($0)) budget" } ?? Words.size(bytes)
        if let grew, grew >= 1 << 29 { text += " · +\(Words.size(grew)) in 30 min" }
        return text
    }
    var reasonText: String? {
        switch reason {
        case .terminal: "Terminal: quitting it ends what runs in it"
        case .service: "System: keeps the Mac working"
        case nil: nil
        }
    }
}

/// Budgets move in steps of 0.5 GB, from 0.5 to 1024 GB.
public enum Budget {
    /// The next budget that way, or nil. Without one, up starts at the app's size rounded up.
    static func step(_ budget: Int?, bytes: Int?, up: Bool) -> Int? {
        let half = 1 << 29
        let steps: Int
        if let budget { steps = up ? budget / half + 1 : (budget + half - 1) / half - 1 }
        else if up { steps = max(1, ((bytes ?? 0) + half - 1) / half) }
        else { return nil }
        return (1...2048).contains(steps) ? steps * half : nil
    }

    /// The budgets after one press of − or +; lowering past 0.5 GB removes the budget.
    public static func stepped(_ budgets: [String: Int], _ row: MemoryPage.BudgetRow, up: Bool) -> [String: Int] {
        var out = budgets
        if let next = step(row.budget, bytes: row.bytes, up: up) { out[row.id] = next } else if !up { out[row.id] = nil }
        return out
    }
}
