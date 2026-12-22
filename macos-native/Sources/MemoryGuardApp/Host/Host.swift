import AppKit
import CareCore
import MemoryCore
import SwiftUI

/// Starts the app: the window, the menu bar item and the live system calls.
@MainActor public enum Host {
    private static var app: AppHost?
    public static func run() {
        let launch = Launch()
        guard let lock = InstanceLock(folder: launch.support) else {
            // Another copy is running: it shows its window, and this one goes.
            DistributedNotificationCenter.default().postNotificationName(InstanceLock.show, object: launch.support, userInfo: nil, deliverImmediately: true)
            return
        }
        let host = AppHost(launch, lock)
        app = host // NSApplication does not keep its delegate
        NSApplication.shared.delegate = host
        NSApplication.shared.run()
    }
}

@MainActor final class AppHost: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let launch: Launch, lock: InstanceLock
    private(set) var window: NSWindow?
    private(set) var menuBar: MenuBar?
    private(set) var care: CareModel!
    private(set) var memory: MemoryModel!
    private var notices: Notices?
    private var jobs: [Task<Void, Never>] = []
    private var isAsking = false
    private var awake: (any NSObjectProtocol)?
    #if DEBUG
    private var driver: Driver?
    #endif

    init(_ launch: Launch, _ lock: InstanceLock) {
        self.launch = launch; self.lock = lock
        super.init()
        let watcher = MemoryGuard(folder: launch.support, home: launch.home)
        memory = MemoryModel(watcher, .live(launch, window: { [weak self] in self?.window }, warn: { [weak self] in self?.notices?.show($0) },
                                            say: { [weak self] in self?.say($0) }))
        let (progress, report) = AsyncStream.makeStream(of: CareProgress.self) // keeps their order
        let service = LiveCare(launch: launch).service(
            confirm: { [weak self] in await self?.confirm($0) ?? false }, progress: { report.yield($0) },
            log: { what, bytes in Task { await watcher.logCare(what, freed: bytes) } },
            onAgentState: { [weak self] label, state in await self?.care.agentReported(label, state) })
        care = CareModel(service: service, pace: { Self.pace(smart: $0, isCalm: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) })
        jobs.append(Task { [weak self] in for await p in progress { self?.care.progress(p) } })
    }
    /// The page has time to settle in.
    static func pace(smart: Bool, isCalm: Bool) -> Duration { isCalm ? .zero : .milliseconds(smart ? 1100 : 1400) }
    private func confirm(_ p: ConfirmPrompt) async -> Bool {
        isAsking = true; defer { isAsking = false }
        return await Ask.confirm(p.message, p.detail, p.button, .warning, on: window)
    }
    /// In the window, which opens for it: a mute can fail while it is closed.
    private func say(_ text: String) {
        if window == nil { show(.memory) }
        care.say(text)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let atLogin = Launch.wasAtLogin(NSAppleEventManager.shared().currentAppleEvent)
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.make(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Novrin Memory Guard")
        if !launch.isTrial { notices = Notices(open: { [weak self] in self?.show(.memory) }, mute: { [weak self] id in Task { await self?.memory.mute(id) } }) }
        menuBar = MenuBar(memory) { [weak self] in self?.show($0) }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showAgain), name: InstanceLock.show, object: launch.support,
                                                            suspensionBehavior: .deliverImmediately)
        // Without this macOS slows the timers of an app that has no window, and a warning would come late.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching memory")
        jobs.append(Task { [memory] in
            await memory!.watcher.logStart()
            repeat { await memory!.tick() } while (try? await Task.sleep(for: .seconds(60), tolerance: .seconds(3))) != nil
        })
        followPage()
        if !atLogin { show(nil) }
        #if DEBUG
        if launch.isTrial { driver = Driver(self, launch.support) }
        #endif
    }
    private func followPage() {
        withObservationTracking { menuBar?.update() } onChange: { [weak self] in Task { @MainActor in self?.followPage() } }
    }

    /// A removal that has begun is finished first, or a folder would stay half deleted and nobody would hear of it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard care.isRemoving else { return .terminateNow }
        if isAsking { show(nil); return .terminateCancel }
        Task {
            while care.isRemoving { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: The window

    @objc private func showAgain() { show(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { show(nil); return false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opens the window, at a section when one is given.
    func show(_ section: SectionID?) {
        if let section { care.open(section) }
        NSApp.setActivationPolicy(.regular) // while the window is open it can be found in the Dock and with Command-Tab
        let window = window ?? makeWindow()
        self.window = window
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Memory Guard"
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(srgbRed: 16 / 255, green: 6 / 255, blue: 58 / 255, alpha: 1)
        window.isReleasedWhenClosed = false; window.isRestorable = false; window.tabbingMode = .disallowed
        let host = NSHostingView(rootView: RootView(model: care).environment(memory))
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: 940, height: 620)
        window.delegate = self
        window.center()
        return window
    }
    /// The views go with the window, so nothing is drawn while it is closed. The model stays, with its results.
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil; window?.delegate = nil; window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
