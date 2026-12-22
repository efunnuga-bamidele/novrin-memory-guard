import Foundation

/// Watches memory. The UI host calls `tick` at launch and every 60 seconds, shows the warnings it returns,
/// and carries out the quits a person confirmed.
public actor MemoryGuard {
    private let system: any SystemReadings
    private let home: String
    private let user: uid_t
    private let own: Int32?
    private let clock: @Sendable () -> Date
    private let settingsFile: SettingsFile
    private var log: LogFile
    private var identifiers: [String: String?] = [:]
    private var growth = Growth(), watch = Watch()
    private var counters: Activity.Counters?
    private var page: MemoryPage?

    /// `folder` holds settings.json and log.jsonl: ~/Library/Application Support/Novrin Memory Guard in the app.
    public init(folder: String, home: String, system: any SystemReadings = MacReadings(), user: uid_t = getuid(),
                own: Int32? = getpid(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.system = system; self.home = home; self.user = user; self.own = own; self.clock = clock
        settingsFile = SettingsFile(folder: folder)
        log = LogFile(folder: folder)
    }

    private func groups(_ processes: [ProcessReading]) -> [AppGroup] {
        AppGroup.list(processes, user: user, own: own) { bundle in
            if let known = identifiers[bundle] { return known }
            let id = system.bundleIdentifier(ofApp: bundle)
            identifiers[bundle] = .some(id)
            return id
        }
    }

    // MARK: Watching

    /// Reads memory, logs it, and says what to warn about.
    public func tick() -> (page: MemoryPage, warnings: [MemoryWarning]) {
        let now = clock(), memory = system.memory(), pressure = system.pressure(), settings = settingsFile.load()
        var all = groups(system.processes())
        for i in all.indices { all[i].budget = settings.budgets[all[i].id] }
        growth.annotate(&all, now: now)
        let week = log.entries(days: 7, now: now)
        var new = MemoryPage(time: now, level: MemoryLevel(total: memory.total, available: memory.available, pressure: pressure), pressure: pressure,
                             memory: memory, swap: system.swap(), groups: Array(all.prefix(10)), groupCount: all.count,
                             overBudget: all.filter(\.over).map(\.id), settings: settings, history: HistoryCounts(week), trend: History.trend(week, now: now))
        snapshot(new)
        growth.record(all, now: now)
        let warnings = watch.warnings(level: new.level, groups: all, growth: growth, settings: settings, now: now)
        for w in warnings {
            let about: [JSON.Field] = w.group.map { [.init("group", .string($0.id)), .init("bytes", .int($0.bytes))] } ?? []
            action(w.kind == .low ? "notify" : w.kind.rawValue, "Warned: \(w.title). \(w.body)", about)
        }
        new.explain = History.explain(Array(log.entries(days: 7, now: now).prefix(500)))
        page = new
        return (new, warnings)
    }

    /// The popover, from the last tick and the counters now. The first read after a while has no rates.
    public func popover() -> Popover {
        Popover(Activity(system, home: home, now: clock(), last: &counters), page: page)
    }

    // MARK: Settings

    public func settings() -> GuardSettings { settingsFile.load() }

    /// Changes the settings as they are on disk now, not as the window last saw them.
    public func change(_ change: SettingsChange) throws -> GuardSettings {
        try settingsFile.change { s in
            switch change {
            case .warnLow(let on): s.warnLow = on
            case .budgets(let new): s.setBudgets(new)
            case .unmute(let id): s.muted.removeAll { $0 == id }
            }
        }
    }

    /// Mutes the growing-app and budget warnings of one app, from its notification.
    public func mute(_ group: AppGroup) throws {
        try settingsFile.change { $0.setMuted($0.muted + [group.id]) }
        action("mute", "Muted warnings for \(group.name).", [.init("group", .string(group.id))])
    }

    // MARK: The log

    public func logStart() { action("start", "Memory Guard started.") }
    /// What the care sections did.
    public func logCare(_ what: String, freed: Int) { action("care", what, [.init("freed", .int(freed))]) }

    // A log that cannot be written (a full disk) must not stop the warnings.
    private func action(_ name: String, _ what: String, _ extra: [JSON.Field] = []) {
        try? log.append([.init("time", .string(LogTime.text(clock()))), .init("kind", .string("action")), .init("action", .string(name)),
                         .init("what", .string(what))] + extra, sync: true)
    }
    private func snapshot(_ p: MemoryPage) {
        let m = p.memory
        try? log.append([.init("time", .string(LogTime.text(p.time))), .init("kind", .string("snapshot")), .init("level", .string(p.level.rawValue)),
            .init("pressure", p.pressure.map { .string($0.rawValue) } ?? .null),
            .init("memory", .object([.init("total", .int(m.total)), .init("available", .int(m.available)), .init("used", .int(m.used)),
                                     .init("compressed", .int(m.compressed)), .init("compressedOriginal", .int(m.compressedOriginal))])),
            .init("swap", .object([.init("total", .int(p.swap.total)), .init("used", .int(p.swap.used))])),
            .init("groups", .array(p.groups.prefix(5).map { .object([.init("id", .string($0.id)), .init("name", .string($0.name)), .init("bytes", .int($0.bytes))]) }))],
            sync: false)
    }

    // MARK: Quitting an app

    /// First step: what to ask the person. Throws for terminals, system processes and anything not run from an app.
    public func prepareQuit(_ id: AppGroup.ID) throws(QuitError) -> QuitRequest {
        let processes = system.processes()
        guard let g = groups(processes).first(where: { $0.id == id }) else { throw QuitError("No app with that name is running.") }
        if g.reason == .terminal { throw QuitError("\(g.name) cannot be quit from Memory Guard: quitting a terminal ends everything running in it.") }
        if !g.closable { throw QuitError("\(g.name) cannot be quit from Memory Guard.") }
        let pids = Set(g.pids)
        return QuitRequest(group: g, processes: processes.filter { pids.contains($0.pid) })
    }

    /// Second step, once the person said yes: how to ask the app. The question can stay open a long time and
    /// a pid be used again, so only processes still the ones the person saw are named.
    public func confirmQuit(_ request: QuitRequest) throws(QuitError) -> QuitRequest.Method {
        if let bundle = request.group.bundle, identifiers[bundle] ?? nil != nil { return .askApp(bundleIdentifier: request.group.id) }
        let now = Dictionary(system.processes().map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
        let same = request.processes.filter { was in
            now[was.pid].map { $0.parent == was.parent && $0.command == was.command && $0.start == was.start } ?? false
        }
        if same.isEmpty { throw QuitError("\(request.group.name) is no longer running.") }
        return .terminate(same.map(\.pid))
    }

    /// Last step: what came of it. Logs the quit, or throws what to tell the person.
    public func finishQuit(_ request: QuitRequest, _ outcome: QuitRequest.Outcome) throws(QuitError) {
        switch outcome {
        case .asked: break
        case .signalled(let errors) where errors.allSatisfy { $0 == ESRCH }: break // it had just exited
        case .signalled, .failed: throw QuitError("\(request.group.name) did not quit.")
        }
        action("close", "Asked \(request.group.name) to quit.", [.init("group", .string(request.group.id)), .init("freed", .int(request.group.bytes))])
    }
}

public struct QuitError: Error, Sendable, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}

public struct QuitRequest: Sendable {
    /// Both are polite: the app may ask to save, or refuse. Never force.
    public enum Method: Sendable, Equatable {
        case askApp(bundleIdentifier: String)
        /// SIGTERM to exactly these.
        case terminate([Int32])
    }
    public enum Outcome: Sendable {
        /// The app took the request.
        case asked
        /// SIGTERM was sent; the errno of each one that failed.
        case signalled(errors: [Int32])
        case failed
    }
    public let group: AppGroup
    let processes: [ProcessReading]
    public var question: String { "Quit \(group.name)?" }
    public var detail: String { "\(group.name) is asked to quit, freeing \(Words.freed(group.bytes)). It may ask to save your work." }
}
