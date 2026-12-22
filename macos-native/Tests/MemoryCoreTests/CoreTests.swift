import Foundation
import Testing
@testable import MemoryCore

@Suite struct CoreTests {
    @Test func countersFromThisMacGiveMemory() {
        // vm_stat prints free without the 69846 speculative pages; the counter holds both.
        let m = MemoryReading(total: 68_719_476_736, pageSize: 16384, freePages: 519_216 + 69_846, inactivePages: 1_668_885, compressorPages: 0, originalPages: 0)
        #expect(m.available == (519_216 + 1_668_885 + 69_846) * 16384 && m.used == m.total - m.available && m.compressed == 0)
        #expect([1, 2, 4, 3].map { MemoryLevel(pressure: $0) } == [.ok, .mild, .high, nil])
    }

    @Test func levelIsMacPressureRaisedByFreeMemory() {
        for (available, pressure, want) in [(50, .ok, .ok), (50, .mild, .mild), (50, .high, .high), (9, .ok, .mild), (4, .mild, .high), (50, nil, .ok)]
            as [(Int, MemoryLevel?, MemoryLevel)] { #expect(MemoryLevel(total: 100, available: available, pressure: pressure) == want) }
    }

    @Test func helpersJoinTheirAppAndOthersAreLeftOut() throws {
        let chrome = "/Applications/Google Chrome.app/Contents/"
        let list = AppGroup.list([
            process(1, 0, "/sbin/launchd", user: 0), process(610, 1, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            process(700, 1, chrome + "MacOS/Google Chrome", kib: 2_000_000), process(701, 700, chrome + "Helpers/Helper (Renderer).app/Contents/MacOS/Helper (Renderer)", kib: 1_500_000),
            process(800, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"), process(801, 800, "login", user: 0),
            process(802, 801, "-zsh"), process(803, 802, "/opt/homebrew/bin/node", kib: 900_000), process(900, 1, "/opt/homebrew/bin/redis-server"),
            process(950, 1, "/Applications/Slack.app/Contents/MacOS/Slack", user: 502), process(990, 1, "/Applications/Renamed.app/Contents/MacOS/R"),
            process(991, 990, "/Applications/Other.app/Contents/MacOS/Child"), process(30, 1, "/Applications/Cool Shell.app/Contents/MacOS/Cool Shell"),
        ], user: 501, own: 990) { $0.contains("Chrome") ? "com.google.Chrome" : $0.contains("Cool") ? "com.mitchellh.ghostty" : nil }
        let by = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        #expect(list[0].id == "com.google.Chrome" && list[0].bytes == 3_500_000 * 1024 && list[0].pids == [700, 701] && list[0].closable)
        #expect(list[0].shortName == "Chrome")
        #expect(by["Terminal"]?.reason == .terminal && by["Terminal"]?.pids == [800, 802, 803])
        #expect(by["Finder"]?.kind == .service && by["Finder"]?.closable == false)
        #expect(by["process:/opt/homebrew/bin/redis-server"]?.reason == .service && by["process:/opt/homebrew/bin/redis-server"]?.kind == .process)
        #expect(by["com.mitchellh.ghostty"]?.reason == .terminal)
        #expect(Set(list.map(\.name)) == ["Google Chrome", "Terminal", "Finder", "redis-server", "Cool Shell"])
    }

    @Test func settingsAreCleanedFieldByField() throws {
        func read(_ text: String) throws -> GuardSettings { GuardSettings(try JSONDecoder().decode(JSON.self, from: Data(text.utf8))) }
        #expect(try read("null") == GuardSettings())
        let s = try read(#"{"warnLow":"no","muted":["b","a","a","bad id",3],"budgets":{"x":1073741824,"y":1,"z z":1073741824,"w":1.5}}"#)
        #expect(s.warnLow && s.muted == ["a", "b"] && s.budgets == ["x": 1 << 30])
    }

    @Test func aChangeKeepsUnknownFieldsAndMutesMadeElsewhere() async throws {
        let dir = try TempFolder()
        let mg = MemoryGuard(folder: dir.path, home: "/", system: FakeMac())
        #expect(await mg.settings() == GuardSettings())
        #expect(try await !mg.change(.warnLow(false)).warnLow)
        #expect(try dir.text("settings.json") == "{\n \"warnLow\": false,\n \"muted\": [],\n \"budgets\": {}\n}") // as JSON.stringify(…, null, 1)
        try dir.put("settings.json", #"{"later":{"on":true,"n":1.5,"list":[1,null]},"muted":["a","b"]}"#)
        #expect(try await mg.change(.unmute("a")).muted == ["b"])
        #expect(try await mg.change(.warnLow(false)).muted == ["b"])
        try await mg.mute(app("com.c", 1, name: "C"))
        #expect(await mg.settings().muted == ["b", "com.c"])
        let raw = try JSONDecoder().decode(JSON.self, from: Data(dir.text("settings.json").utf8))
        #expect(raw["later"] == .object([.init("list", .array([.int(1), .null])), .init("n", .double(1.5)), .init("on", .bool(true))]))
    }

    @Test func aDamagedSettingsFileIsKeptAndAnUnreadableOneIsNotWrittenOver() async throws {
        let dir = try TempFolder(), mg = MemoryGuard(folder: dir.path, home: "/", system: FakeMac()), file = dir.path + "/settings.json"
        func others() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("damaged") } }
        for (n, text) in [#"{"muted":["a"]} x"#, "[1]"].enumerated() {
            try dir.put("settings.json", text)
            #expect(await mg.settings() == GuardSettings())
            _ = try await mg.change(.warnLow(false))
            #expect(try others().count == n + 1)
        }
        #expect(try others().contains { try dir.text($0) == #"{"muted":["a"]} x"# })
        guard getuid() != 0 else { return }
        try dir.put("settings.json", #"{"muted":["a"]}"#)
        #expect(chmod(file, 0) == 0)
        await #expect(throws: (any Error).self) { _ = try await mg.change(.warnLow(false)) }
        #expect(chmod(file, 0o600) == 0)
        #expect(try dir.text("settings.json") == #"{"muted":["a"]}"#)
    }

    @Test func logRotatesAndReadsNewestFirstWithinTheDaysAsked() throws {
        let dir = try TempFolder()
        var log = LogFile(folder: dir.path)
        func add(_ time: String, _ what: String) throws { try log.append([.init("time", .string(time)), .init("kind", .string("action")), .init("what", .string(what))], sync: true) }
        try add("2026-12-10T12:00:00Z", "old")
        log.limit = 1
        try add("2026-12-20T12:00:00Z", "one")
        #expect(log.entries(days: 7, now: t0).map(\.what) == ["one"])
        try add("2026-12-21T11:00:00Z", "t\"w\\o\n\u{1}é")
        #expect(FileManager.default.fileExists(atPath: dir.path + "/log.1.jsonl"))
        #expect(log.entries(days: 7, now: t0).map(\.what) == ["t\"w\\o\n\u{1}é", "one"])
        log.limit = 1 << 20
        try add("2026-12-21T11:30:00+00:00", "three") // read from where the last read ended
        #expect(log.entries(days: 7, now: t0).map(\.what) == ["three", "t\"w\\o\n\u{1}é", "one"])
        #expect(LogTime.text(t0, in: TimeZone(secondsFromGMT: -12600)!) == "2026-12-21T08:30:00-03:30")
        #expect(LogTime.date("2026-12-21T08:30:00-03:30") == t0 && LogTime.date("2026-12-21T12:00:00.500Z") == t0 + 0.5 && LogTime.date("today") == nil)
    }

    @Test func growthOverThirtyMinutes() {
        var g = Growth()
        for i in 0...31 { g.record([app("a", 1 + Double(i) * 0.06)], now: t0 + Double(i) * 60) }
        let now = t0 + 31 * 60, bytes = gb(1 + 31 * 0.06)
        #expect(abs(g.grew("a", to: bytes, now: now)! - gb(31 * 0.06)) <= 1)
        #expect(g.growing(app("a", 1.9), now: now) == nil) // under 2 GB now
        #expect(g.growing(app("a", 2.9), now: now)! >= gb(1.5))
        #expect(g.growing(app("a", 2.9, kind: .process), now: now) == nil)
        let count = g.samples.count
        g.record([], now: now + 10)
        #expect(g.samples.count == count) // under 50 s: no new sample
        var stale = [app("a", 2)]
        g.annotate(&stale, now: now + 200)
        #expect(stale[0].grew == nil)
        g.record([app("a", 1)], now: now + 60) // it shrank in between
        #expect(g.growing(app("a", 3), now: now + 60) == nil)
    }

    @Test func lowMemoryWarnsEveryTenMinutesAndABudgetOnceUntilUnderNinetyPercent() {
        var watch = Watch(), settings = GuardSettings()
        settings.budgets = ["a": 2 << 30]
        let alpha = app("a", 3, name: "Alpha")
        func warn(_ minute: Double, _ level: MemoryLevel, _ g: AppGroup) -> [MemoryWarning] {
            watch.warnings(level: level, groups: [g], growth: Growth(), settings: settings, now: t0 + minute * 60)
        }
        let first = warn(0, .high, alpha)
        #expect(first.map(\.kind) == [.low, .budget] && first[0].body == "Biggest now: Alpha 3.0 GB." && first[0].muteButton == nil)
        #expect(first[1].body == "Alpha uses 3.0 GB, over the 2.0 GB budget you set." && first[1].muteButton == "Mute Alpha")
        #expect(warn(9, .high, alpha).isEmpty)
        #expect(warn(31, .high, alpha).map(\.kind) == [.low]) // the budget stays disarmed
        #expect(warn(32, .ok, app("a", 1)).isEmpty) // under 90%: armed again
        #expect(warn(33, .ok, alpha).map(\.kind) == [.budget])
        watch = Watch(); settings.warnLow = false; settings.muted = ["a"]
        #expect(warn(0, .high, alpha).isEmpty)
    }

    @Test func aGrowingAppIsMentionedOnceInTwoHours() {
        var watch = Watch(), growth = Growth(), said: [Int] = []
        for minute in 0...200 {
            let g = app("a", 2 + Double(minute) * 0.06, name: "Alpha"), now = t0 + Double(minute) * 60
            growth.record([g], now: now)
            if !watch.warnings(level: .ok, groups: [g], growth: growth, settings: .init(), now: now).isEmpty { said.append(minute) }
        }
        #expect(said == [30, 150])
    }

    @Test func checkTilesWordsAndHeadline() {
        var history = HistoryCounts(); history.warnings = 2
        var p = page(groups: [app("com.google.Chrome", 4.1, name: "Google Chrome")], history: history)
        #expect(p.tiles.map(\.id) == CheckTile.ID.allCases && p.tiles[0].result == "4.0 GB free" && p.tiles[0].steps[0].value == "12.0 of 16.0 GB")
        #expect(p.tiles[1].result == "Chrome, 4.1 GB" && p.tiles[1].sub == "Biggest of 1 app")
        #expect(p.tiles[2].steps[2].value == "3.0 to 1" && p.tiles[4].chip == "2 warnings")
        #expect(p.headline == "Memory is in good shape. One thing needs a look.")
        p.level = .high
        #expect(p.headline == "Memory is nearly full. Quit an app now.")
        let text = String(describing: p.tiles).lowercased()
        for banned in ["virus", "malware", "threat", "protected", "protection", "secure", "anonymous"] { #expect(!text.contains(banned)) }
    }

    @Test func historyCountsExplainAndTrend() {
        let e = entries(#"""
        {"time":"2026-12-20T10:00:00Z","kind":"snapshot","level":"ok"}
        {"time":"2026-12-20T10:01:00Z","kind":"snapshot","level":"high","memory":{"available":1073741824},"groups":[{"name":"Alpha","bytes":3221225472}]}
        {"time":"2026-12-20T10:02:00Z","kind":"snapshot","level":"high"}
        {"time":"2026-12-20T10:03:00Z","kind":"action","action":"notify","what":"Warned."}
        """#)
        let h = HistoryCounts(e)
        #expect(h.warnings == 1 && h.slowdowns == 1 && h.quits == 0)
        #expect(History.explain(e) == ["2026-12-20T10:01:00Z: memory nearly full (1.0 GB free). Biggest: Alpha 3.0 GB.", "2026-12-20T10:03:00Z: Warned."])
        #expect(Words.freed(gb(1.0 / 30)) == "under 0.1 GB" && Words.size(1 << 28) == "0.3 GB")
        func snap(_ hours: Double, _ available: Int) -> String {
            #"{"time":"\#(LogTime.text(t0 - hours * 3600))","kind":"snapshot","memory":{"total":100,"available":\#(available)}}"#
        }
        let t = History.trend(entries([snap(1, 60), snap(1.5, 20), snap(200, 0), snap(167, 50)].joined(separator: "\n")), now: t0)
        #expect(t.count == 42 && t[41] == 0.8 && t[0] == 0.5 && t.compactMap { $0 }.count == 2)
    }

    @Test func rowsBudgetsAndMutedNames() {
        #expect(app("a", 4.6, budget: 4 << 30, grew: gb(2.1)).valueText == "4.6 of 4.0 GB budget · +2.1 GB in 30 min")
        #expect(app("a", 1, grew: gb(0.4)).valueText == "1.0 GB")
        let half = 1 << 29
        #expect(Budget.step(nil, bytes: gb(4.1), up: true) == gb(4.5) && Budget.step(nil, bytes: 0, up: true) == half)
        #expect(Budget.step(nil, bytes: gb(4.1), up: false) == nil && Budget.step(4 << 30, bytes: 0, up: true) == gb(4.5))
        #expect(Budget.step(4 << 30, bytes: 0, up: false) == gb(3.5) && Budget.step(half, bytes: 0, up: false) == nil && Budget.step(1024 << 30, bytes: 0, up: true) == nil)
        #expect(Budget.stepped(["a": half, "b": 1], .init(id: "a", name: "A", bytes: 0, budget: half), up: false) == ["b": 1])
        #expect(Budget.stepped([:], .init(id: "c", name: "C", bytes: 3 << 30, budget: nil), up: true) == ["c": 3 << 30])
        let p = page(groups: [app("com.a", 2, name: "A"), app("process:/x", 1, name: "x", kind: .process)])
        var s = GuardSettings(); s.budgets = ["com.a": 3 << 30, "com.gone": 2 << 30]; s.muted = ["com.a", "com.gone"]
        #expect(p.budgetRows(s).map(\.line) == ["2.0 GB · 3.0 GB budget", "Not running · 2.0 GB budget"])
        #expect(p.mutedRows(s).map(\.name) == ["A", "com.gone"] && p.appRows.map(\.share) == [1, 0.5])
    }
}
