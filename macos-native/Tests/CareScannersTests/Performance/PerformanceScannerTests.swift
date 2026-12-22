import CareScanners
import Foundation
import Testing
@testable import CareCore

private let user = "gui/\(getuid())", launchctl = "/bin/launchctl", program = "/bin/sh"

private func agent(_ label: String, _ program: String = program) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: ["Label": label, "ProgramArguments": [program]]), as: UTF8.self)
}
private let list = [("home/Library/LaunchAgents/a.plist", agent("com.acme.sync")),
                    ("home/Library/LaunchAgents/b.plist", agent("com.acme.off", "/Applications/Not Here At All.app/Contents/MacOS/x")),
                    ("home/Library/LaunchAgents/c.plist", agent("com.apple.thing")), ("home/Library/LaunchAgents/d.plist", agent("org.novrin.shield")),
                    ("home/Library/LaunchAgents/e.plist", "broken"), ("home/Library/LaunchAgents/n.txt", "x"),
                    ("agents/f.plist", agent("com.other.helper")), ("daemons/g.plist", agent("com.acme.daemon"))]

/// Launchd files kept as JSON, a launchctl that remembers, and stand-ins for the admin prompt and the confirm.
/// `stuck`: launchctl verbs that fail.
final class PerformanceRig: Sendable {
    let root: TempHome
    let ran = Box<[[String]]>([]), admins = Box<[String]>([]), asked = Box<[ConfirmPrompt]>([]), opened = Box<[String]>([])
    let states = Box<[AgentState]>([])
    let actions: [String: CareAction]
    private let run: ToolRunner
    private let answer: Bool

    init(_ files: [(String, String)] = [], stuck: Set<String> = [], answer: Bool = true, password: AdminRunner.Outcome = .done, isMute: Bool = false) throws {
        root = try TempHome()
        for (path, text) in files { root.put(path, text) }
        self.answer = answer
        let disabled = Box<Set<String>>(["com.acme.off"]), loaded = Box<Set<String>>(["com.acme.sync", "com.acme.daemon"])
        run = ToolRunner { [ran] tool, arguments, _ in
            if tool == "/usr/bin/plutil" { return try? String(contentsOfFile: arguments.last!, encoding: .utf8) }
            if arguments[0] == "print-disabled" {
                let lines = disabled.value.map { "\t\t\"\($0)\" => disabled\n" }.joined()
                return isMute ? nil : "\tdisabled services = {\n\(lines)\t\t\"com.acme.sync2\" => enabled\n\t}\n"
            }
            if arguments[0] == "list" { return "PID\tStatus\tLabel\n" + loaded.value.map { "-\t0\t\($0)\n" }.joined() }
            ran.update { $0.append([tool] + arguments) }
            if stuck.contains(arguments[0]) { return nil }
            let label = arguments[1].pathComponents.last!
            switch arguments[0] {
            case "disable": disabled.update { _ = $0.insert(label) }
            case "enable": disabled.update { _ = $0.remove(label) }
            case "bootout": loaded.update { _ = $0.remove(label) }
            case "bootstrap": loaded.update { _ = $0.insert("com.acme.sync") }
            default: break
            }
            return ""
        }
        actions = PerformanceScanner.actions(run: run, admin: AdminRunner { [admins] command, _ in
            admins.update { $0.append("\(command)") }
            return password
        }, openURL: { [opened] url in opened.update { $0.append(url.absoluteString) } }, onAgentState: { [states] _, state in states.update { $0.append(state) } })
    }

    func scan() async throws -> ScanFindings {
        try await PerformanceScanner(systemAgents: root.at("agents"), systemDaemons: root.at("daemons"))
            .scan(ScanContext(home: root.at("home"), now: Date(), run: run))
    }

    func act(_ name: String, _ argument: (any Sendable)? = nil) async throws -> ActionOutcome {
        try await actions[name]!(argument, ActionContext(home: root.at("home"), confirm: { [asked, answer] question in
            asked.update { $0.append(question) }
            return answer
        }, item: { _ in nil }))
    }

    func turn(_ isOn: Bool, _ label: String = "com.acme.sync") async throws -> ActionOutcome { try await act("setAgent", AgentSwitch(label: label, isOn: isOn)) }
}

private func error(_ outcome: ActionOutcome) -> String { if case .failed(let text) = outcome { text } else { "" } }

@Suite struct PerformanceScannerTests {
    @Test(.disabled(if: getuid() == 0)) func aSystemItemWhoseFileIsLockedIsNamedAndIsNoFailure() async throws {
        let rig = try PerformanceRig([("daemons/com.acme.vpn.plist", "secret"), ("home/Library/LaunchAgents/own.plist", "secret")])
        let files = ["daemons/com.acme.vpn.plist", "home/Library/LaunchAgents/own.plist"]
        files.forEach { rig.root.setMode($0, 0) }
        defer { files.forEach { rig.root.setMode($0, 0o600) } }
        let found = try await rig.scan(), metas = found.groups[0].items.map { $0.meta as! BackgroundItem }
        #expect(metas.map(\.label) == ["com.acme.vpn"] && metas[0].isSystem && !metas[0].isMissing && metas[0].locked == "Only its name can be read")
        #expect(found.limits == ["1 of your background items could not be read."], "the person's own is still said to be unread")
    }
    @Test func listsTheItemsWithTheirStateAndNothingIsRemovable() async throws {
        let found = try await PerformanceRig(list).scan(), items = found.groups[0].items, metas = items.map { $0.meta as! BackgroundItem }
        let by = Dictionary(uniqueKeysWithValues: zip(metas.map(\.label), zip(items, metas)))
        #expect(by.keys.sorted() == ["com.acme.daemon", "com.acme.off", "com.acme.sync", "com.other.helper", "org.novrin.shield"])
        #expect(items.allSatisfy { $0.path == nil && $0.blocked == "" })
        #expect(metas.map(\.isSystem) == [false, false, false, true, true], "the person's own come first")
        let sync = try #require(by["com.acme.sync"]?.1), off = try #require(by["com.acme.off"])
        #expect(sync.isDisabled == false && sync.isLoaded == true && sync.program == program && !sync.isMissing && !sync.isSystem && sync.locked == nil)
        #expect(off.0.name == "Not Here At All" && off.1.isMissing && off.1.isDisabled == true)
        #expect(by["com.other.helper"]?.1.isSystem == true && by["com.acme.daemon"]?.1.isLoaded == nil && by["org.novrin.shield"]?.1.locked != nil)
        #expect(found.limits == ["1 of your background items could not be read."])
        #expect(metas.count { $0.isDisabled != true && !$0.isMissing } == 4, "what the window counts as starting with the Mac")
        let data = try #require(found.data as? PerformanceData)
        #expect(data.uptimeDays >= 0 && data.tasks.count == 6)
    }

    @Test func whenLaunchctlDoesNotAnswerTheStateIsUnknownAndLocked() async throws {
        let found = try await PerformanceRig(list, isMute: true).scan()
        let sync = try #require(found.groups[0].items.compactMap { $0.meta as? BackgroundItem }.first { $0.label == "com.acme.sync" })
        #expect(sync.isDisabled == nil && sync.locked == "Not known")
        #expect(found.limits.first == "macOS did not say which background items are on.")
    }

    @Test func setAgentSwitchesKeepsTheFileAndSaysWhatHappened() async throws {
        let rig = try PerformanceRig(list), file = "home/Library/LaunchAgents/a.plist", id = "\(user)/com.acme.sync"
        #expect(try await rig.turn(false) == .done(nil))
        #expect(try await rig.turn(true) == .done(nil))
        #expect(rig.states.value.map(\.isDisabled) == [true, false] && rig.states.value.map(\.isLoaded) == [false, true])
        #expect(rig.ran.value == [[launchctl, "disable", id], [launchctl, "bootout", id], [launchctl, "enable", id], [launchctl, "bootstrap", user, rig.root.at(file)]])
        #expect(rig.root.exists(file))
        let stuck = try PerformanceRig(list, stuck: ["disable"])
        #expect(try await error(stuck.turn(false)).contains("did not turn it off"))
        #expect(stuck.ran.value.count == 1, "not stopped when it could not be switched off")
        #expect(stuck.states.value.map(\.isDisabled) == [false], "the state is told on failure too")
        #expect(try await error(PerformanceRig(list, stuck: ["bootout"]).turn(false)).contains("still running"))
        #expect(try await error(PerformanceRig(list, stuck: ["bootstrap"]).turn(true, "com.acme.off")).contains("has not started"))
        #expect(try await error(PerformanceRig(list, isMute: true).turn(false)).contains("did not say"))
    }

    @Test func setAgentRefusesOddNamesApplesNovrinsAndWhatIsNotThereNow() async throws {
        let rig = try PerformanceRig(list + [("home/Library/LaunchAgents/odd.plist", agent("com.acme/x")), ("home/Library/LaunchAgents/sp.plist", agent("com acme"))])
        rig.root.link("home/Library/LaunchAgents/link.plist", to: rig.root.at("agents/f.plist"))
        for label in ["com acme", "com.acme/x", "com.acme\"x", "com.acme'x", "com.acme.sync\n", "", String(repeating: "a", count: 201), "com.apple.thing",
                      "COM.apple.thing", "org.novrin.shield", "com.not.there", "com.other.helper", "com.acme.daemon"] {
            #expect(try await !error(rig.turn(false, label)).isEmpty, "\(label)")
        }
        for argument in [nil, "com.acme.sync", 7] as [(any Sendable)?] { #expect(try await !error(rig.act("setAgent", argument)).isEmpty) }
        rig.root.remove("home/Library/LaunchAgents/a.plist")
        #expect(try await !error(rig.turn(false)).isEmpty)
        #expect(rig.ran.value.isEmpty)
    }

    @Test func runTaskRunsOnlyTheFixedCommandsEachAfterItsOwnConfirm() async throws {
        let fixed = ["dns": "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder", "memory": "/usr/sbin/purge",
                     "spotlight": "/usr/bin/mdutil -E /", "snapshots": "/usr/bin/tmutil thinlocalsnapshots / 10000000000 4"]
        let rig = try PerformanceRig()
        for (n, task) in UpkeepTask.all.enumerated() {
            let (admins, ran) = (rig.admins.value.count, rig.ran.value.count)
            #expect(try await rig.act("runTask", task.id) == .done(nil))
            #expect(rig.asked.value.count == n + 1 && !rig.asked.value[n].detail.isEmpty && !rig.asked.value[n].button.isEmpty)
            #expect(task.needsAdmin == (fixed[task.id] != nil))
            #expect(rig.admins.value.count - admins == (task.needsAdmin ? 1 : 0) && rig.ran.value.count - ran == (task.needsAdmin ? 0 : 1))
            if task.needsAdmin { #expect(rig.admins.value.last == fixed[task.id]) }
        }
        #expect(rig.ran.value.map { $0[0] } == ["/usr/bin/qlmanage", "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"])
        let asked = rig.asked.value
        #expect(asked[5].button == "Remove snapshots" && asked[5].detail.contains("cannot be undone"))
        #expect(asked[2].detail.contains("Search is incomplete") && asked[1].detail.contains("macOS manages memory by itself"))
        for line in rig.admins.value + rig.ran.value.map({ $0.joined(separator: " ") }) { #expect(!line.split(separator: " ").contains("rm")) }
    }

    @Test func runTaskRunsAndClaimsNothingWhenUnknownDeclinedOrCancelled() async throws {
        let rig = try PerformanceRig()
        for id in ["constructor", "0", "nope", "", nil, 7] as [(any Sendable)?] { #expect(try await rig.act("runTask", id) == .failed("Unknown task.")) }
        #expect(rig.asked.value.isEmpty)
        let no = try PerformanceRig(answer: false)
        for task in UpkeepTask.all { #expect(try await no.act("runTask", task.id) == .declined) }
        #expect(no.admins.value.isEmpty && no.ran.value.isEmpty)
        #expect(try await PerformanceRig(password: .cancelled).act("runTask", "memory") == .declined)
        #expect(try await PerformanceRig(password: .failed("x")).act("runTask", "memory") == .failed("macOS reported a problem, so this may not have finished."))
    }

    @Test func openLoginItemsOpensThatPane() async throws {
        let rig = try PerformanceRig()
        #expect(try await rig.act("openLoginItems") == .done(nil))
        #expect(rig.opened.value == ["x-apple.systempreferences:com.apple.LoginItems-Settings.extension"])
    }
}
