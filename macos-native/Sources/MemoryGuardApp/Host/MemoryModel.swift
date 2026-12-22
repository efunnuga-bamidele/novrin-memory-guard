import AppKit
import CareCore
import MemoryCore
import Observation
import ServiceManagement

/// The live memory readings, the settings and the quit flow. The Memory page finds it with `@Environment(MemoryModel.self)`.
@MainActor @Observable final class MemoryModel {
    /// What it needs from the system.
    struct Actions {
        /// Shows a warning; its button mutes the app.
        var warn: @MainActor (MemoryWarning) -> Void
        /// Tells the person that something did not work.
        var say: @MainActor (String) -> Void
        var confirmQuit: @MainActor (QuitRequest) async -> Bool
        /// Asks every copy of the app to quit; false when it did not.
        var askToQuit: @MainActor (_ bundleID: String) async -> Bool
        /// SIGTERM; gives back the errno, or 0.
        var terminate: @MainActor (Int32) -> Int32
        var opensAtLogin: @MainActor () -> Bool
        var setOpensAtLogin: @MainActor (Bool) throws -> Void
    }
    /// As of the last tick; nil until the first.
    private(set) var page: MemoryPage?
    /// As they are on disk now.
    private(set) var settings = GuardSettings()
    private(set) var opensAtLogin: Bool
    /// The app being asked to quit.
    private(set) var quitting: AppGroup.ID?
    @ObservationIgnored let watcher: MemoryGuard
    @ObservationIgnored private let actions: Actions
    @ObservationIgnored private var warned: [AppGroup.ID: AppGroup] = [:]

    init(_ watcher: MemoryGuard, _ actions: Actions) {
        self.watcher = watcher; self.actions = actions
        opensAtLogin = actions.opensAtLogin()
    }

    /// At launch, every minute, and when the popover opens.
    func tick() async {
        let (new, warnings) = await watcher.tick()
        if page.map({ $0.time <= new.time }) ?? true { page = new; settings = new.settings }
        opensAtLogin = actions.opensAtLogin()
        for w in warnings { if let g = w.group { warned[g.id] = g }; actions.warn(w) }
    }
    /// What did not work is said to the person.
    func change(_ change: SettingsChange) async {
        do { settings = try await watcher.change(change); await tick() } catch { actions.say(error.localizedDescription) }
    }
    func setOpensAtLogin(_ on: Bool) {
        do { try actions.setOpensAtLogin(on) } catch { actions.say(error.localizedDescription) }
        opensAtLogin = actions.opensAtLogin()
    }
    /// From a notification's button.
    func mute(_ id: AppGroup.ID) async {
        guard let group = warned[id] ?? page?.groups.first(where: { $0.id == id }) else { return }
        do { try await watcher.mute(group); settings = await watcher.settings() } catch { actions.say(error.localizedDescription) }
    }

    func quit(_ id: AppGroup.ID) async -> ActionOutcome {
        guard quitting == nil else { return .declined }
        quitting = id
        defer { quitting = nil }
        do {
            let request = try await watcher.prepareQuit(id)
            guard await actions.confirmQuit(request) else { return .declined }
            let outcome: QuitRequest.Outcome = switch try await watcher.confirmQuit(request) {
            case .askApp(let bundleID): await actions.askToQuit(bundleID) ? .asked : .failed
            case .terminate(let pids): .signalled(errors: pids.map(actions.terminate).filter { $0 != 0 })
            }
            try await watcher.finishQuit(request, outcome)
        } catch { return .failed(error.message) }
        await tick()
        return .done(nil)
    }
}

extension MemoryModel.Actions {
    /// `window`: where the question is asked.
    static func live(_ launch: Launch, window: @escaping @MainActor () -> NSWindow?, warn: @escaping @MainActor (MemoryWarning) -> Void,
                     say: @escaping @MainActor (String) -> Void) -> Self {
        let confirm: @MainActor (QuitRequest) async -> Bool = { await Ask.confirm($0.question, $0.detail, "Quit", .informational, on: window()) }
        if launch.isTrial {
            return Self(warn: { _ in }, say: say, confirmQuit: confirm, askToQuit: { _ in false }, terminate: { _ in EPERM },
                        opensAtLogin: { false }, setOpensAtLogin: { _ in throw CareError(Launch.refusal ?? "") })
        }
        return Self(warn: warn, say: say, confirmQuit: confirm, askToQuit: { id in
            // The app may sit on a "save changes?" sheet: give the person a minute.
            let copies = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            guard !copies.isEmpty, copies.map({ $0.terminate() }).allSatisfy({ $0 }) else { return false }
            for _ in 0..<240 {
                if copies.allSatisfy(\.isTerminated) { return true }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return false
        }, terminate: { kill($0, SIGTERM) == 0 ? 0 : errno }, opensAtLogin: { SMAppService.mainApp.status == .enabled },
        setOpensAtLogin: { try $0 ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() })
    }
}
