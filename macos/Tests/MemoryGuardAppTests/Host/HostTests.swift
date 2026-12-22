import AppKit
import CareCore
import CareScanners
import MemoryCore
import os
import Testing
@testable import MemoryGuardApp

/// A made-up home, removed at the end.
private final class Home: Sendable {
    let path: String
    init() throws {
        let made = NSTemporaryDirectory() + "mg-host-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        let real = try #require(realpath(made, nil)); defer { free(real) }
        path = String(cString: real)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func put(_ name: String, _ data: Data) throws -> String {
        let file = path + "/" + name
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: file))
        return file
    }
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + name) }
}

@Suite struct LaunchTests {
    /// Run with `swift test -c release -Xswiftc -enable-testing --filter LaunchTests` to check the other half.
    @Test func onlyADebugBuildTakesAMadeUpHome() throws {
        let made = try Home(), real = try Home()
        let launch = Launch(environment: ["MG_HOME": made.path, "MG_SUPPORT": made.path + "/s"], userHome: real.path)
        #if DEBUG
        #expect(launch.isTrial && launch.home == made.path && launch.support == made.path + "/s")
        #else
        #expect(!launch.isTrial && launch.home == real.path && launch.support == real.path + "/Library/Application Support/Novrin Memory Guard")
        #expect(Launch.refusal == nil)
        #endif
        let plain = Launch(environment: [:], userHome: real.path)
        #expect(!plain.isTrial && plain.home == real.path)
    }
    @Test func onlyMacOSOpeningItAtLoginKeepsTheWindowShut() {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        #expect(!Launch.wasAtLogin(nil) && !Launch.wasAtLogin(event))
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        #expect(Launch.wasAtLogin(event))
    }
    @Test func aSecondCopyDoesNotGetTheLock() throws {
        let home = try Home(), first = InstanceLock(folder: home.path)
        #expect(first != nil && InstanceLock(folder: home.path) == nil)
    }
}

@Suite struct ToolsTests {
    @Test func readsLargeOutputAndErrorsAtOnce() async {
        let r = await Tools.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero >&2; head -c 5000000 /dev/zero; exit 3"], timeout: .seconds(20))
        #expect(r.status == 3 && r.output.count == 5_000_000 && r.error.count == 3_000_000 && r.text == nil)
    }
    @Test func stopsWhatTakesTooLongOrSaysTooMuch() async {
        let start = ContinuousClock.now
        // The shell ignores the polite signal, and its child holds the pipe.
        #expect(await Tools.run("/bin/sh", ["-c", "trap '' TERM; sleep 20"], timeout: .milliseconds(200)).status == nil)
        #expect(await Tools.run("/usr/bin/yes", [], timeout: .seconds(20), limit: 1 << 20).status == nil)
        #expect(await Tools.run("/no/such/tool", [], timeout: .seconds(1)).status == nil)
        #expect(ContinuousClock.now - start < .seconds(10))
    }
    /// An app opened from Finder has no language set; ps then hides every letter that is not plain English.
    @Test func toolsAnswerInFullLettersWhateverTheAppWasStartedWith() async {
        #expect(await Tools.run("/bin/sh", ["-c", "echo $LC_ALL"], timeout: .seconds(5)).text == "en_US.UTF-8\n")
    }
    @Test func aRunningAppWithAnAccentInItsNameIsSeen() async throws {
        let home = try Home(), app = home.path + "/Café.app/Contents/MacOS"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: app + "/Café")
        let program = Process(); program.executableURL = URL(fileURLWithPath: app + "/Café"); program.arguments = ["20"]
        try program.run(); defer { program.terminate() }
        #expect(await OpenPrograms.read(Tools.runner)?.names.contains("café") == true)
    }
    @Test func stopsWithItsTask() async {
        let task = Task { await Tools.run("/bin/sleep", ["20"], timeout: .seconds(30)) }, start = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value.status == nil && ContinuousClock.now - start < .seconds(10))
    }
}

@Suite struct AdminTests {
    @Test func quotesTheFixedTextAndTellsCancelledFromFailed() {
        #expect(LiveCare.script(#"echo "a\b""#, "Why") == #"do shell script "echo \"a\\b\"" with prompt "Why" with administrator privileges"#)
        #expect(LiveCare.outcome(ToolResult(status: 0)) == .done)
        #expect(LiveCare.outcome(ToolResult(status: 1, error: Data("User canceled. (-128)".utf8))) == .cancelled)
        #expect(LiveCare.outcome(ToolResult(status: 1, error: Data("no".utf8))) == .failed("no"))
    }
}

#if DEBUG
@Suite struct LiveCareTests {
    private func live(_ home: Home) -> LiveCare { LiveCare(launch: Launch(environment: ["MG_HOME": home.path])) }

    /// The real scanner, `ps` and rules on a made-up home.
    @Test func removesTheCacheOfAnAppThatIsNotOpen() async throws {
        let home = try Home(), name = "com.example.novrin-made-up"
        _ = try home.put("Library/Caches/\(name)/a", Data(count: 3_000_000))
        let service = live(home).service(confirm: { _ in true }, progress: { _ in }, log: { _, _ in }, onAgentState: { _, _ in })
        guard case .found(let listing) = await service.scan(.cleanup) else { Issue.record("no listing"); return }
        let item = try #require(listing.groups.flatMap(\.items).first { $0.path?.hasSuffix(name) == true })
        guard case .finished(let report) = await service.remove([item.id]) else { Issue.record("not finished"); return }
        #expect(report.removed == [item.id] && report.failed.isEmpty && !home.has("Library/Caches/\(name)"))
    }
    @Test func aTestCopyTrashesOnlyInsideItsHome() async throws {
        let home = try Home(), other = try Home(), can = live(home).trashCan
        let mine = try home.put("Downloads/a.bin", Data(count: 1)), theirs = try other.put("b.bin", Data(count: 1))
        try await can.trash(mine)
        let trashed = try FileManager.default.contentsOfDirectory(atPath: home.path + "/.Trash")
        #expect(!home.has("Downloads/a.bin") && trashed.count == 1)
        await #expect(throws: CareError.self) { try await can.trash(theirs) }
        #expect(other.has("b.bin"))
    }
    @Test func aTestCopyChangesNothingElse() async throws {
        let live = live(try Home()), refusal = try #require(Launch.refusal)
        #expect(await live.admin("/usr/bin/true", prompt: "x") == .failed(refusal))
        #expect(await live.runner("/bin/launchctl", ["list"]) != nil)
        for word in ["enable", "disable", "bootstrap", "bootout"] { #expect(!LiveCare.onlyReads("/bin/launchctl", [word])) }
        for tool in ["/usr/bin/osascript", "/usr/bin/open", "/usr/bin/qlmanage"] { #expect(!LiveCare.onlyReads(tool, [])) }
    }
}
#endif

@MainActor @Suite struct AskTests {
    @Test func returnMeansCancel() {
        let alert = Ask.alert("Quit A?", "Why", "Quit", .warning)
        #expect(alert.buttons.map(\.title) == ["Quit", "Cancel"] && alert.buttons.map(\.keyEquivalent) == ["", "\r"])
    }
    @Test func scansPauseUnlessMotionIsReduced() {
        #expect(AppHost.pace(smart: false, isCalm: false) == .milliseconds(1400) && AppHost.pace(smart: true, isCalm: false) == .milliseconds(1100))
        #expect(AppHost.pace(smart: true, isCalm: true) == .zero)
    }
}

/// One made-up app, run from its bundle.
private struct OneApp: SystemReadings {
    let id: String?
    func memory() -> MemoryReading { MemoryReading(total: 16 << 30, pageSize: 1 << 30, freePages: 1, inactivePages: 0, compressorPages: 0, originalPages: 0) }
    func swap() -> SwapReading { SwapReading(total: 0, used: 0) }
    func pressure() -> MemoryLevel? { .high }
    func processes() -> [ProcessReading] {
        [ProcessReading(pid: 4242, parent: 1, user: getuid(), bytes: 3 << 30, start: "a", command: "/Applications/Example.app/Contents/MacOS/Example")]
    }
    func bundleIdentifier(ofApp path: String) -> String? { id }
    func processor() -> ProcessorTimes? { nil }
    func network() -> NetworkCounters? { nil }
    func battery() -> BatteryReading? { nil }
    func disk(at path: String) -> DiskReading? { nil }
}
@MainActor private final class Calls { var asked: [String] = [], signalled: [Int32] = [], warned: [String] = [], said: [String] = [] }

@MainActor @Suite struct MemoryModelTests {
    private func model(_ home: Home, id: String?, confirm: Bool = true, asks: Bool = true, errno: Int32 = 0) -> (MemoryModel, Calls) {
        let calls = Calls()
        return (MemoryModel(MemoryGuard(folder: home.path, home: home.path, system: OneApp(id: id)), .init(
            warn: { calls.warned.append($0.title) }, say: { calls.said.append($0) }, confirmQuit: { _ in confirm },
            askToQuit: { calls.asked.append($0); return asks }, terminate: { calls.signalled.append($0); return errno },
            opensAtLogin: { false }, setOpensAtLogin: { _ in throw CareError("no") })), calls)
    }
    @Test func aTickFillsThePageAndWarns() async throws {
        let (model, calls) = model(try Home(), id: "com.example.app")
        await model.tick()
        #expect(model.page?.groups.map(\.name) == ["Example"] && model.page?.menuBarNeedsAttention == true && calls.warned == ["Memory is running low"])
    }
    @Test func quitsOnlyAfterAYesAndByTheRightWay() async throws {
        let home = try Home()
        let (no, none) = model(home, id: "com.example.app", confirm: false)
        #expect(await no.quit("com.example.app") == .declined && none.asked.isEmpty)
        let (yes, asked) = model(home, id: "com.example.app")
        #expect(await yes.quit("com.example.app") == .done(nil) && asked.asked == ["com.example.app"] && asked.signalled.isEmpty && yes.quitting == nil)
        let (stays, _) = model(home, id: "com.example.app", asks: false)
        #expect(await stays.quit("com.example.app") == .failed("Example did not quit."))
        let (plain, signalled) = model(home, id: nil)
        await plain.tick()
        let id = try #require(plain.page?.groups.first?.id)
        #expect(await plain.quit(id) == .done(nil) && signalled.signalled == [4242] && signalled.asked.isEmpty)
        let (denied, _) = model(home, id: nil, errno: EPERM)
        #expect(await denied.quit(id) == .failed("Example did not quit."))
    }
    @Test(.disabled(if: getuid() == 0)) func saysWhenTheSettingsCannotBeChanged() async throws {
        let home = try Home(), (model, calls) = model(home, id: "com.example.app")
        let text = #"{"muted":["a"]}"#, file = home.path + "/settings.json"
        _ = try home.put("settings.json", Data(text.utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        await model.tick()
        await model.change(.warnLow(false))
        await model.mute("com.example.app")
        model.setOpensAtLogin(true)
        #expect(calls.said.count == 3 && calls.said.last == "no" && !calls.said.contains(""))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == text, "it was not written over")
    }
}
