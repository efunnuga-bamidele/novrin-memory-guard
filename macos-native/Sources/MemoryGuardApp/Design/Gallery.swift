#if DEBUG
import AppKit
import CareCore
import MemoryCore
@testable import CareScanners // its data types have no public initialisers
import SwiftUI

/// Shows the window with made-up results, for looking at the design. Debug builds only.
/// `swift run DesignGallery [section] [state] [WIDTHxHEIGHT]`; the states are in `Scene`.
/// Its files are in a made-up home in the temporary folder that goes when the gallery quits.
@MainActor public enum Gallery {
    enum Scene: String, CaseIterable { case start, scan, error, results, nothing, unread, review, removing, reviewremoving, failures, done, toast, calm, pressure, first, many, updates }

    public static func run() {
        let words = CommandLine.arguments.dropFirst(), app = NSApplication.shared
        let id = words.compactMap(SectionID.init).first ?? .smart, scene = words.compactMap(Scene.init).first ?? .start
        let size = words.compactMap { w -> CGSize? in let n = w.split(separator: "x").compactMap { Double($0) }; return n.count == 2 ? CGSize(width: n[0], height: n[1]) : nil }.first ?? CGSize(width: 1200, height: 740)
        guard let stand = try? Stand(scene) else { print("The made-up home could not be made."); return }
        app.setActivationPolicy(.accessory)
        signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
        let ends = [SIGTERM, SIGINT].map { DispatchSource.makeSignalSource(signal: $0, queue: .main) }
        let leave: @MainActor @Sendable () -> Void = { stand.clear(); exit(0) }
        for end in ends { end.setEventHandler { MainActor.assumeIsolated { leave() } }; end.resume() }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden; window.isReleasedWhenClosed = false
        let model = stand.model
        let actions = ShellActions(reveal: { model.say("Would show \($0)") }, openPrivacy: { model.say("Would open \($0.rawValue)") })
        let host = NSHostingView(rootView: RootView(model: model).environment(\.shellActions, actions).environment(stand.memory))
        host.sizingOptions = [] // as in the app
        window.contentView = host
        window.setContentSize(size); window.center(); window.orderFrontRegardless()
        let closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in MainActor.assumeIsolated { leave() } }
        print("pid \(getpid()) window \(window.windowNumber)"); fflush(stdout)
        Task { await stand.show(id, scene) }
        withExtendedLifetime((ends, closing)) { app.run() }
    }

    /// The model over the real service, a made-up home and made-up scanners.
    @MainActor private final class Stand {
        let home: String, model: CareModel, memory: MemoryModel
        private final class Link: @unchecked Sendable { @MainActor weak var model: CareModel? }

        init(_ scene: Scene) throws {
            let made = NSTemporaryDirectory() + "mg-gallery-\(UUID().uuidString)"
            try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
            guard let real = realpath(made, nil) else { throw CocoaError(.fileNoSuchFile) }
            let home = String(cString: real); free(real); self.home = home
            var scanners: [CareSection: any SectionScanner] = [:]
            for section in CareSection.allCases { scanners[section] = Made(section: section, scene: scene) }
            let link = Link()
            model = CareModel(service: CareService(CareDependencies(home: home, run: ToolRunner { _, _, _ in nil }, trash: { path in
                if scene == .failures, path.hasSuffix("1") || path.hasSuffix("4.dmg") { throw CareError("The file is locked.") }
                try FileManager.default.removeItem(atPath: path)
            }, confirm: { _ in
                if scene == .removing || scene == .reviewremoving { try? await Task.sleep(for: .seconds(3600)) }
                return true
            }, openApps: { scene == .failures ? ["firefox"] : [] }, syncedFolders: { [] }, progress: { p in Task { @MainActor in link.model?.progress(p) } }), scanners: scanners, actions: [.apps: ["checkUpdates": { receiver, _ in
                await (receiver as? AppUpdateReceiver)?.receive(AppUpdateReport(updates: [.init(name: "Kestrel", appID: "7", from: "8.0", to: "8.1.2", source: .app), .init(name: "Northwind", appID: "6", from: "7.4", to: "8.0", source: .store),
                    .init(name: "Field Recorder", appID: nil, from: "2.1", to: "2.2", source: .homebrew(command: "brew upgrade --cask field-recorder"))], checked: 31, unchecked: 18))
                return .done(nil)
            }], .performance: [
                "openLoginItems": { _, _ in .done("Would open Login Items") },
                "runTask": { id, _ in
                    try? await Task.sleep(for: .seconds(id as? String == "spotlight" ? 3600 : 1))
                    return id as? String == "memory" ? .declined : id as? String == "snapshots" ? .failed("macOS reported a problem, so this may not have finished.") : .done(nil)
                }, "setAgent": { change, _ in
                    guard let change = change as? AgentSwitch else { return .declined }
                    try? await Task.sleep(for: .seconds(change.label.hasSuffix("1") ? 3600 : 1))
                    if change.label.hasSuffix("2") { return .failed("macOS did not say whether that worked. Scan again.") }
                    await link.model?.agentReported(change.label, AgentState(isDisabled: !change.isOn, isLoaded: change.isOn))
                    return .done(nil)
                }]]))
            link.model = model
            memory = try GalleryMemory.model(home, scene.rawValue) { link.model?.say($0) }
        }
        func clear() { try? FileManager.default.removeItem(atPath: home) }

        func show(_ id: SectionID, _ scene: Scene) async {
            model.open(id)
            if id == .memory, scene != .scan { await memory.tick(); try? await Task.sleep(for: .seconds(4)); await memory.tick() } // the second one moves things
            guard scene != .start, id != .memory else { return }
            try? await Task.sleep(for: .milliseconds(400))
            let scan = model.scan(id)
            guard scene != .scan else { return }
            await scan?.value
            let all = model.state(id).result.map { Rules.tickAll(Rules.once($0.items()), [], on: true) } ?? []
            switch scene {
            case .review where id == .apps: if let r = model.here.result { (model.pages[.apps] as? AppsPage)?.desk.open(.uninstall, r); model.here.ticked = Set(AppsRules.entries(r).dropFirst(1).prefix(1).flatMap(\.all).map(\.id)) }
            case .updates: if let r = model.here.result { await (model.pages[.apps] as? AppsPage)?.desk.check(r, model) }
            case .removing where id == .performance:
                for task in UpkeepTask.all.prefix(5) + UpkeepTask.all.suffix(1) where task.id != "dns" { Task { await model.run(task) } }
                for item in model.here.result!.items().prefix(4).dropFirst() { if let meta = item.meta as? BackgroundItem { Task { await model.turn(item.name, meta, on: meta.isDisabled == true) } } }
            case .review where id == .clutter, .many where id == .clutter:
                model.review(id)
                for n in [0, 1, 3] { if let item = model.manager?.rows[n] { model.manager?.tick(item, true) } }
            case .review: model.review(id == .smart ? .cleanup : id)
            case .reviewremoving: model.review(id == .smart ? .cleanup : id); model.here.ticked.formUnion(all); await model.remove(Array(model.here.ticked), in: model.current)
            case .removing: if id != .smart { model.here.ticked.formUnion(all) }; await model.remove(model.chosen(id), in: id)
            case .done, .failures: await model.remove(id == .smart ? model.chosen(.smart) : Array(all), in: id)
            case .toast: model.say("Novrin Shield could not be opened. Is it still installed?")
            default: break
            }
        }
    }

    private struct Made: SectionScanner {
        let section: CareSection, scene: Scene
        func scan(_ context: ScanContext) async throws -> ScanFindings {
            let steps = ["Library/Caches/com.example.studio", "Library/Logs/Reports", "Library/Application Support/Atelier", "Downloads/Holiday pictures"]
            if scene == .scan {
                for n in 1..<100_000 { context.progress(steps[n / 6 % steps.count], section == .protection ? nil : min(0.68, Double(n) * 0.02)); try await Task.sleep(for: .milliseconds(120)); if context.options.smart, n > 14, section != .apps { break } }
            }
            if scene == .error { throw CareError("Your home folder could not be read.") }
            let unread = scene == .unread, limits = unread ? ["Safari could not be read. Allow Full Disk Access for Memory Guard to include it.", "Library/Mail could not be read."] : []
            if scene == .nothing || unread { return try await answer(context.home, items: false, unread: unread ? ["caches", "Safari"] : [], limits: limits) }
            return try await answer(context.home, items: true, unread: section == .cleanup ? ["mail"] : [], limits: section == .cleanup ? ["Library/Mail could not be read. Allow Full Disk Access for Memory Guard to include it."] : [])
        }
        private func answer(_ home: String, items: Bool, unread: Set<String>, limits: [String]) async throws -> ScanFindings {
            func put(_ rel: String, _ name: String, _ mb: Double, _ mode: RemovalMode = .trash, on: Bool = false, detail: String? = nil, set: String? = nil, days: Int = 40, kind: ItemKind? = nil, quit: String? = nil, app: String? = nil, blocked: String? = nil, meta: (any Sendable)? = nil) throws -> FoundItem {
                let url = URL(fileURLWithPath: home + "/" + rel)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("made up".utf8).write(to: url)
                return FoundItem(path: url.path, name: name, bytes: Int(mb * 1e6), detail: detail, mode: mode, selected: on, blocked: blocked, set: set, date: Date(timeIntervalSinceNow: -86400 * Double(days)), kind: kind, quit: quit, appID: app, meta: meta)
            }
            func group(_ id: String, _ title: String, _ note: String? = nil, _ found: () throws -> [FoundItem]) rethrows -> ItemGroup<FoundItem> { ItemGroup(id: id, title: title, note: note, items: items ? try found() : []) }
            /// Puts a small landscape, drawn here, in the file of a made-up picture.
            func picture(_ item: FoundItem, _ look: Int, shift: Double = 0) throws -> FoundItem {
                guard let path = item.path, path.hasSuffix(".png"), let canvas = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return item }
                func fill(_ hue: Double, _ light: Double, _ box: CGRect, round: Bool = false) {
                    canvas.setFillColor(NSColor(hue: (hue + Double(look) * 0.17).truncatingRemainder(dividingBy: 1), saturation: 0.5, brightness: light, alpha: 1).cgColor)
                    if round { canvas.fillEllipse(in: box) } else { canvas.fill(box) }
                }
                fill(0.55, 0.95, CGRect(x: 0, y: 0, width: 160, height: 120)); fill(0.12, 1, CGRect(x: 92 + shift * 3, y: 70, width: 30, height: 30), round: true)
                fill(0.4, 0.6, CGRect(x: -30 + shift * 3, y: -50, width: 130, height: 110), round: true); fill(0.36, 0.42, CGRect(x: 60, y: -60, width: 140, height: 100), round: true)
                if let image = canvas.makeImage() { try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
                return item
            }
            let names = ["Atelier", "Tidewater", "Paperlane", "Lumen Notes", "Orchard Mail", "Field Recorder", "Northwind", "Kestrel"]
            switch section {
            case .cleanup:
                return ScanFindings(groups: [
                    try group("caches", "App caches", "Files that apps keep to be quicker. They make them again when they need them.") { try names.enumerated().map { try put("Library/Caches/com.example.\($0)", $1, [812, 640.2, 388, 120, 96, 44.6, 12, 3.1][$0], .delete, on: $0 < 6, detail: "com.example.\($1.lowercased().filter { $0 != " " })") } },
                    try group("browser", "Browser caches", "Copies of web pages.") { [try put("Library/Caches/Firefox1", "Firefox", 734, .delete, on: true, quit: "firefox"), try put("Library/Caches/Fjord", "Fjord Browser", 220, .delete, on: true)] },
                    try group("logs", "Logs") { try (0..<5).map { try put("Library/Logs/log\($0).log", "Report \($0 + 1).log", 18 - Double($0) * 3, .delete, on: true) } },
                    try group("developer", "Developer leftovers", "Made again by the next build, which then takes longer.") { try (0..<3).map { try put("Library/Developer/Xcode/DerivedData/Project\($0)", "Project \($0 + 1)", 2400 - Double($0) * 700, .delete) } },
                    ItemGroup(id: "mail", title: "Mail copies", note: "Attachments that Mail saved a second time.", items: []),
                    try group("trash", "Trash", "What you have already thrown away.") { [try put(".Trash/Old.zip", "Old.zip", 1460, .delete)] },
                ], limits: limits, data: CleanupData(unread: unread))
            case .protection:
                let data = ProtectionData(shield: .init(isInstalled: false, path: ""), permissions: [("disk", "Full Disk Access"), ("camera", "Camera"), ("microphone", "Microphone"), ("screen", "Screen Recording"), ("accessibility", "Accessibility"), ("location", "Location"), ("automation", "Automation")].map { .init(id: $0.0, name: $0.1) }, unread: unread)
                return ScanFindings(groups: [
                    try group("Safari", "Safari", "History and cookies. Bookmarks and passwords are never offered.") { [try put("Library/Safari/History.db", "Browsing history", 48, .delete, kind: "history"), try put("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", "Cookies", 2.4, .delete, kind: .cookies)] },
                    try group("Firefox", "Firefox") { [try put("Library/Application Support/Firefox/Profiles/a/cookies.sqlite", "Cookies", 6.1, .delete, kind: .cookies, quit: "firefox"), try put("Library/Application Support/Firefox/Profiles/a/places.sqlite", "Browsing history", 31, .delete, kind: "history", blocked: "Kept with your bookmarks, so it cannot be removed here.")] },
                ], limits: limits, data: data)
            case .performance:
                let many = scene == .failures, own = many ? 30 : scene == .removing ? 4 : 9
                return ScanFindings(groups: [try group("agents", "Background items") { try (0..<own + (many ? 60 : 4)).map { n in
                    let isSystem = n >= own, label = isSystem ? "com.example.daemon.\(n)" : "com.example.agent.\(n)", off: Bool? = n == 6 ? nil : n % 4 == 2
                    let name = n == 5 ? "com.example.a-very-long-label.for-a-helper.that-keeps-a-folder-in-step.with-another-one.updater" : names[n % names.count]
                    return try put("Library/LaunchAgents/\(n).plist", name, 0.01, blocked: "", meta: BackgroundItem(label: label, isDisabled: off, isLoaded: off.map { !$0 && n != 3 }, program: "/Applications/\(name).app/Contents/MacOS/helper",
                        isMissing: n == 4, isSystem: isSystem, locked: isSystem ? nil : n == 6 ? "Not known" : n == 7 ? "Part of Novrin" : n == 8 ? "Linked from elsewhere" : nil))
                } }], limits: limits, data: PerformanceData(tasks: UpkeepTask.all, uptimeDays: 12))
            case .apps:
                let names = ["Atelier", "The Remarkably Long Named Companion for Field Recordings and Interviews, Professional Edition"] + names.dropFirst() + (1...60).map { "Utility \($0)" }
                return ScanFindings(groups: [
                    try group(AppsScanner.uninstallGroup, "Uninstall apps", "An app goes to the Trash together with its data.") { try names.enumerated().flatMap { n, name in
                        [try put("Applications/\(name).app", name, 2140 / Double(n + 1), detail: "Version \(n + 1).\(n * 3 % 7)", days: n * 40 + 3, kind: .app, app: "com.example.\(n)", blocked: n == 2 ? "Quit \(name) first." : nil), try put("Library/Application Support/\(name)", "\(name) data", 60 + Double(n) * 9, kind: "App data", app: "com.example.\(n)", blocked: n == 2 ? "Quit \(name) first." : nil)] } },
                    try group(AppsScanner.leftoversGroup, "Leftovers", "Data of apps that are no longer here.") { try (0..<6).map { try put("Library/Application Support/Gone\($0)", ["Sundial", "Pocket Draft", "Marble", "Quillworks", "Tern", "Old Sync"][$0], 210 - Double($0) * 32) } },
                ], limits: limits, data: AppsData(apps: names.enumerated().map { n, name in .init(appID: "com.example.\(n)", name: name, version: "\(n + 1).\(n * 3 % 7)", path: "\(home)/Applications/\(name).app", bytes: 0, dataBytes: 0, isRunning: n == 2, lastUsed: n % 5 == 4 ? nil : Date(timeIntervalSinceNow: -86400 * Double(n * 40 + 3))) }))
            case .clutter:
                return ScanFindings(groups: [
                    try group("duplicates", "Duplicates", "The same file more than once.") { try (0..<(scene == .many ? 400 : 5)).flatMap { n in try (0..<(n % 2 == 0 ? 3 : 2)).map { copy in
                        let name = n == 2 ? "The whole harbour from the old lighthouse on the last evening before we left.png" : "Harbour walk \(n + 1).\(n % 2 == 0 ? "png" : "mov")"
                        return try picture(put("Documents/Set\(n)/Copy \(copy + 1)/\(name)", name, 340 / Double(n + 1), detail: "Documents › Set \(n + 1) › Copy \(copy + 1)", set: "d\(n)"), n)
                    } } },
                    try group("similar", "Similar photos") { try (0..<7).map { try picture(put("Pictures/Shot\($0).png", "IMG_20\($0 + 14).png", 4.2, set: "p\($0 / 3 % 2 + 1)"), $0 / 3 % 2 + 7, shift: Double($0)) } },
                    try group("large", "Large and old files") { try (0..<4).map { try put("Movies/Take\($0).mov", "Interview take \($0 + 1).mov", 5200 - Double($0) * 1100, days: 400) } },
                    try group("downloads", "Old downloads") { try (0..<5).map { try put("Downloads/Installer\($0).dmg", "Installer \($0 + 1).dmg", 190 - Double($0) * 20) } },
                ], limits: limits, data: ClutterData(smart: false))
            case .lens:
                func node(_ path: String, _ mb: Double, _ kids: [LensNode] = [], rest: Double = 0, unread: Bool = false, partial: Bool = false) throws -> LensNode {
                    let whole = home + "/" + path, isFolder = !kids.isEmpty || rest > 0 || unread
                    if isFolder { try FileManager.default.createDirectory(atPath: whole, withIntermediateDirectories: true) } else { _ = try put(path, "", mb) }
                    return LensNode(path: whole, name: (path as NSString).lastPathComponent, bytes: Int((mb + rest) * 1e6) + kids.reduce(0) { $0 + $1.bytes }, isDirectory: isFolder, children: kids.sorted { $0.bytes > $1.bytes },
                                    rest: Int(rest * 1e6), restCount: rest > 0 ? 212 : 0, isUnread: unread, isPartial: partial)
                }
                var kids: [LensNode] = !unread.isEmpty && !items ? [try node("Safari", 0, unread: true), try node("Desktop", 0, unread: true)] : []
                if items {
                    let deep = try node("Movies/Harbour/Rushes", 0, (0..<30).map { try node("Movies/Harbour/Rushes/Take \($0).mov", 2600 / Double($0 + 1)) }, rest: 300)
                    kids = [try node("Movies", 0, [try node("Movies/Harbour", 0, [deep, try node("Movies/Harbour/Final cut of the harbour film with sound.mov", 6400)]), try node("Movies/Interview.mov", 9200)], rest: 90),
                            try node("Library", 0, [try node("Library/Caches", 0, rest: 5200), try node("Library/Mail", 0, unread: true), try node("Library/Application Support", 0, rest: 11800)], partial: true),
                            try node("Pictures", 0, names.enumerated().map { try node("Pictures/\($1)", 3000 / Double($0 + 1)) }, rest: 640), try node("Documents", 0, [try node("Documents/Thesis", 0, rest: 1900)], rest: 420),
                            try node("Downloads", 0, (0..<12).map { try node("Downloads/Installer \($0).dmg", 900 - Double($0) * 60) }), try node(".cargo", 0, rest: 2700), try node(".docker", 0, [try node(".docker/image.raw", 4100)]),
                            try node("Old machine backup before the move to Lisbon.dmg", 7300), try node("Backups", 0, unread: true), try node(".zsh_history.bak", 24)]
                    kids += try (0..<16).map { try node("Project \($0 + 1)", 0, rest: 1400 / Double($0 + 1)) }
                }
                var tree = LensNode(path: home, name: "Home", bytes: kids.reduce(items ? 730_000_000 : 0) { $0 + $1.bytes }, isDirectory: true, children: kids.sorted { $0.bytes > $1.bytes }, rest: items ? 730_000_000 : 0, restCount: items ? 84 : 0)
                tree.isPartial = items || !unread.isEmpty
                let found = tree.descendants.map { FoundItem(path: $0.path, name: $0.name, bytes: $0.bytes, mode: .trash, blocked: $0.isUnread ? "Memory Guard could not look inside, so it stays where it is." : nil) }
                return ScanFindings(groups: [ItemGroup(id: "tree", title: "Files and folders", items: found)], limits: items ? ["Backups could not be read, so its size is not fully counted. Full Disk Access may let Memory Guard read it."] : limits,
                                    data: LensData(tree: tree, disk: .init(total: 994_600_000_000, free: 312_400_000_000)))
            }
        }
    }
}
#endif
