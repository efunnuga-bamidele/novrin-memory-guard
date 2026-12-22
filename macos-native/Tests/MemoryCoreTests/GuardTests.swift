import Foundation
import Testing
@testable import MemoryCore

@Suite struct GuardTests {
    let fake = "/Applications/Fake.app/Contents/MacOS/Fake" // no bundle id: the SIGTERM path
    func rig(_ list: [ProcessReading], ids: [String: String] = [:]) throws -> (MemoryGuard, FakeMac, TempFolder) {
        let mac = FakeMac(), dir = try TempFolder()
        mac.set { $0.processes = list; $0.ids = ids }
        return (MemoryGuard(folder: dir.path, home: "/", system: mac, user: 501, own: 1234, clock: mac.clock), mac, dir)
    }

    @Test func bundleIdsComeFromXMLAndBinaryPlists() throws {
        let dir = try TempFolder(), mac = MacReadings()
        func make(_ name: String, _ id: String, _ format: PropertyListSerialization.PropertyListFormat) throws -> String {
            let bundle = "\(dir.path)/\(name).app"
            try FileManager.default.createDirectory(atPath: bundle + "/Contents", withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: format, options: 0).write(to: URL(fileURLWithPath: bundle + "/Contents/Info.plist"))
            return bundle
        }
        #expect(mac.bundleIdentifier(ofApp: try make("Xml", "com.example.xml", .xml)) == "com.example.xml")
        #expect(mac.bundleIdentifier(ofApp: try make("Bin", "com.example.binary", .binary)) == "com.example.binary")
        #expect(mac.bundleIdentifier(ofApp: try make("Odd", "bad id\"; do shell script \"x", .binary)) == nil)
        #expect(mac.bundleIdentifier(ofApp: dir.path + "/Missing.app") == nil)
    }

    @Test func onlyTheChosenAppsOwnUnchangedProcessesAreNamed() async throws {
        let first = [process(81, 1, fake), process(82, 81, fake + " Helper"), process(83, 81, fake + " Gpu"),
                     process(91, 1, fake, user: 502), process(92, 1, "/Applications/Decoy.app/Contents/MacOS/Decoy"), process(93, 92, fake)]
        let (mg, mac, dir) = try rig(first)
        let request = try await mg.prepareQuit("Fake")
        #expect(request.question == "Quit Fake?" && request.detail == "Fake is asked to quit, freeing under 0.1 GB. It may ask to save your work.")
        // 93 runs the same program from its own bundle path, so it counts with Fake.
        #expect(try await mg.confirmQuit(request) == .terminate([81, 82, 83, 93]))
        for changed in [process(82, 81, "/usr/bin/other"), process(82, 81, fake + " Helper", start: "b"), process(82, 1, fake + " Helper"), nil] {
            mac.set { $0.processes = first.filter { $0.pid != 82 } + (changed.map { [$0] } ?? []) }
            #expect(try await mg.confirmQuit(request) == .terminate([81, 83, 93]))
        }
        mac.set { $0.processes = [] }
        await #expect(throws: QuitError("Fake is no longer running.")) { try await mg.confirmQuit(request) }
        await #expect(throws: QuitError("Fake did not quit.")) { try await mg.finishQuit(request, .signalled(errors: [ESRCH, EPERM])) }
        #expect(throws: (any Error).self) { try dir.text("log.jsonl") }
        try await mg.finishQuit(request, .signalled(errors: [ESRCH])) // it had just exited
        #expect(try dir.text("log.jsonl").contains(#""kind":"action","action":"close","what":"Asked Fake to quit.","group":"Fake","freed":409600}"#))
    }

    @Test func terminalsSystemProcessesAndGoneAppsAreRefused() async throws {
        let (mg, _, _) = try rig([process(94, 1, "/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"), process(95, 94, "/opt/tool"),
                                  process(96, 1, "/usr/libexec/decoyd"), process(97, 1, "/opt/mine")])
        for (id, message) in [("process:/opt/tool", "No app with that name is running."), ("process:/opt/mine", "mine cannot be quit from Memory Guard."),
                              ("Terminal", "Terminal cannot be quit from Memory Guard: quitting a terminal ends everything running in it."),
                              ("process:/usr/libexec/decoyd", "decoyd cannot be quit from Memory Guard.")] {
            await #expect(throws: QuitError(message)) { try await mg.prepareQuit(id) }
        }
    }

    @Test func anAppWithABundleIdIsAskedNotSignalled() async throws {
        let (mg, _, _) = try rig([process(92, 1, "/Applications/Decoy.app/Contents/MacOS/Decoy")], ids: ["/Applications/Decoy.app": "com.example.decoy"])
        #expect(try await mg.confirmQuit(mg.prepareQuit("com.example.decoy")) == .askApp(bundleIdentifier: "com.example.decoy"))
    }

    @Test func aTickLogsWarnsAndCarriesHistoryOver() async throws {
        let (mg, mac, dir) = try rig([process(81, 1, fake, kib: 3 << 20)])
        mac.set { $0.available = 4 }
        try dir.put("log.jsonl", #"{"time":"2026-12-21T10:00:00+00:00","kind":"action","action":"notify","what":"Warned: earlier."}"# + "\n")
        let (page, warnings) = await mg.tick()
        #expect(page.level == .high && page.history.warnings == 1 && page.explain.count == 3 && warnings.map(\.kind) == [.low])
        let lines = try dir.text("log.jsonl").split(separator: "\n"), time = LogTime.text(t0)
        #expect(lines[1] == #"{"time":"\#(time)","kind":"snapshot","level":"high","pressure":"ok","memory":{"total":107374182400,"available":4294967296,"used":103079215104,"compressed":0,"compressedOriginal":0},"swap":{"total":0,"used":0},"groups":[{"id":"Fake","name":"Fake","bytes":3221225472}]}"#)
        #expect(lines[2] == #"{"time":"\#(time)","kind":"action","action":"notify","what":"Warned: Memory is running low. Biggest now: Fake 3.0 GB.","group":"Fake","bytes":3221225472}"#)
        mac.set { $0.now = t0 + 60 }
        #expect(await mg.tick().page.history == { var h = HistoryCounts(); h.warnings = 2; h.slowdowns = 1; return h }())
    }

    @Test func popoverRatesNeedTwoReadsAndACounterThatDidNotReset() async throws {
        let (mg, mac, _) = try rig([])
        mac.set { $0.network = [(1000, 1000), (3000, 1_501_000), (10, 10)].map { NetworkCounters(received: $0.0, sent: $0.1) } }
        let one = await mg.popover()
        #expect(one.down == "–" && one.memory == nil && one.disk?.value == "40.0 GB" && one.disk?.sub == "free of 500 GB" && one.disk?.warn == true)
        _ = await mg.tick()
        mac.set { $0.now += 0.5 }
        let two = await mg.popover()
        #expect(two.down == "4 KB/s" && two.up == "3.0 MB/s" && two.memory?.value == "50%" && two.line == "Memory pressure is low")
        mac.set { $0.now += 2 }
        #expect(await mg.popover().down == "–")
    }

    @Test func activityReadings() {
        #expect(ProcessorTimes(idle: 175, total: 300).use(since: .init(idle: 100, total: 200)) == 25)
        #expect(ProcessorTimes(idle: 1, total: 2).use(since: nil) == nil && ProcessorTimes(idle: 1, total: 2).use(since: .init(idle: 1, total: 2)) == nil)
        #expect(NetworkCounters(links: [("lo0", 9999, 9999), ("en0", 1000, 3000), ("en5", 50, 70), ("utun4", 777, 777)]) == .init(received: 1050, sent: 3070))
        #expect(NetworkCounters(links: []) == nil)
        #expect(BatteryReading(percent: 81, charging: false, onPower: false, minutes: 292).left == "4:52")
        #expect(BatteryReading(percent: 60, charging: true, onPower: true, minutes: -1).left == nil)
    }

    @Test func theFirstArgumentIsReadFromAProcessesArguments() {
        let raw: [UInt8] = [2, 0, 0, 0] + Array("/bin/zsh\0\0\0\0-zsh\0-l\0HOME=/\0".utf8)
        #expect(raw.withUnsafeBytes(MacReadings.firstArgument) == "-zsh")
        #expect([UInt8](repeating: 0, count: 8).withUnsafeBytes(MacReadings.firstArgument) == nil)
    }
}
