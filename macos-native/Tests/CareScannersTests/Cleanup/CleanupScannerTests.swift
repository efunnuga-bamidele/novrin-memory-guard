import CareScanners
import Foundation
import Testing
@testable import CareCore

private let support = "Library/Application Support", box = "Library/Containers", xcode = "Library/Developer/Xcode"
private let full = ["Library/Caches/com.tinyspeck.slackmacgap/a", "Library/Caches/com.example.notes/a", "Library/Caches/com.apple.Music/a",
                    "Library/Caches/Google/Chrome/a", "Library/Caches/CloudKit/a", "Library/Caches/Homebrew/a", "Library/Caches/CocoaPods/a",
                    "\(box)/com.example.notes/Data/Library/Caches/one/a", "\(box)/com.example.notes/Data/Library/Caches/two/a",
                    "\(box)/com.example.notes/Data/Documents/private.txt", "\(support)/Google/Chrome/Default/Cache/a",
                    "\(support)/Google/Chrome/Default/Code Cache/a", "\(support)/Google/Chrome/Profile 1/GPUCache/a",
                    "\(support)/Google/Chrome/Default/Login Data", "\(support)/Google/Chrome/Default/Bookmarks", "\(support)/Google/Chrome/Default/History",
                    "\(support)/Firefox/Profiles/a.default/places.sqlite", "\(support)/Firefox/Profiles/a.default/logins.json",
                    "\(support)/Firefox/Profiles/a.default/key4.db", "Library/Logs/old.log", "Library/Logs/new.log",
                    "\(xcode)/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/a", "\(xcode)/iOS DeviceSupport/17.0/a",
                    "Library/Developer/CoreSimulator/Caches/dyld/a", ".npm/_cacache/content-v2/a", ".gradle/caches/8.0/a",
                    "\(Policy.mailCopies)/1234/Invoice.pdf", ".Trash/thrown away.txt"]

/// A made-up home with two installed apps, whose Info.plist the tool runner answers for.
struct CleanupRig {
    let home: TempHome

    init(_ files: [String] = []) throws {
        home = try TempHome()
        for file in files { home.put(file, String(repeating: "x", count: 5000)) }
        if files.contains("Library/Logs/old.log") {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 24 * 3600)], ofItemAtPath: home.at("Library/Logs/old.log"))
        }
        for app in ["Slack.app", "Nice Notes.app"] {
            try FileManager.default.createDirectory(atPath: home.at("apps/\(app)"), withIntermediateDirectories: true)
        }
    }

    var scanner: CleanupScanner { CleanupScanner(applicationFolders: [home.at("apps")]) }

    func run(_ ps: String?) -> ToolRunner {
        ToolRunner { tool, arguments, _ in
            if tool == "/bin/ps" { return ps }
            let ids = ["Slack.app": "com.tinyspeck.slackmacgap", "Nice Notes.app": "com.example.notes", "Google Chrome.app": "com.google.Chrome"]
            return arguments.last!.pathComponents.dropLast(2).last.flatMap { ids[$0] }
        }
    }

    func scan(ps: String? = "") async throws -> ScanFindings {
        try await scanner.scan(ScanContext(home: home.path, now: Date(), run: run(ps)))
    }

    func rel(_ items: [FoundItem]) -> [String] { items.map { $0.path!.below(home.path)! }.sorted() }
}

private extension ScanFindings {
    func items(_ id: String) -> [FoundItem] { groups.first { $0.id == id }!.items }
    func ticked(_ id: String) -> [FoundItem] { items(id).filter(\.selected) }
    var unread: Set<String>? { (data as? CleanupData)?.unread }
}

@Suite struct CleanupScannerTests {
    @Test func findsEveryGroupAndOffersOnlyWhatThePolicyAllows() async throws {
        let rig = try CleanupRig(full), found = try await rig.scan()
        #expect(found.groups.map(\.id) == ["caches", "browser", "logs", "dev", "mail", "trash"])
        #expect(found.limits == [] && found.unread == [])
        for group in found.groups {
            #expect(!group.items.isEmpty, "\(group.id)")
            for item in group.items {
                #expect(item.blocked == nil && item.bytes > 0, "\(item.path!)")
                #expect(Policy.refusal(item.path!, mode: item.mode, home: rig.home.path) == nil, "\(item.path!)")
                #expect(item.mode == (group.id == "mail" ? .trash : .delete), "\(item.path!)")
            }
        }
        #expect(rig.rel(found.items("dev")) == [".gradle/caches/8.0", ".npm/_cacache/content-v2", "Library/Caches/CocoaPods", "Library/Caches/Homebrew",
                                                "Library/Developer/CoreSimulator/Caches/dyld", "\(xcode)/DerivedData/App-abcdefghijklmnopqrstuvwxyzab",
                                                "\(xcode)/iOS DeviceSupport/17.0"])
        #expect(found.items("dev").contains { $0.name == "App" }, "an Xcode build folder is named after its project")
        #expect(found.items("mail").map(\.name) == ["Invoice.pdf"])
        let kept = ["Login Data", "Bookmarks", "History", "places.sqlite", "logins.json", "key4.db", "CloudKit", "Documents"]
        for item in found.groups.flatMap(\.items) { #expect(!kept.contains { item.path!.contains($0) }, "\(item.path!)") }
    }

    @Test func cachesCarryTheirAppsNameAndMacOSCachesAreNotTicked() async throws {
        let caches = try await CleanupRig(full).scan().items("caches")
        func by(_ end: String) throws -> FoundItem { try #require(caches.first { $0.path!.hasSuffix(end) }) }
        #expect(try by("com.tinyspeck.slackmacgap").name == "Slack")
        #expect(try by("Caches/one").name == "Nice Notes (one)")
        #expect(try by("Caches/Google").name == "Google")
        #expect(try by("com.apple.Music").detail == "macOS cache")
        // Google has no app installed here, so nobody can say whether it is open.
        #expect(Set(caches.filter { !$0.selected }.map(\.name)) == ["com.apple.Music", "Google"])
        #expect(try by("Caches/Google").detail == "No installed app is known to use this")
        // A ticked cache whose app is known names it, so the removal asks again whether it is open.
        #expect(try by("com.tinyspeck.slackmacgap").quit == "Slack")
        #expect(try by("Caches/one").quit == "Nice Notes")
    }

    @Test func nothingInDevMailOrTrashIsTickedNorAFreshLog() async throws {
        let rig = try CleanupRig(full), found = try await rig.scan()
        for id in ["dev", "mail", "trash"] { #expect(found.ticked(id).isEmpty, "\(id)") }
        #expect(rig.rel(found.ticked("logs")) == ["Library/Logs/old.log"])
        #expect(found.ticked("browser").count == 3)
    }

    @Test func theCachesOfAnOpenAppOrBrowserAreNotTicked() async throws {
        let rig = try CleanupRig(full)
        let found = try await rig.scan(ps: "\(rig.home.at("apps"))/Slack.app/Contents/MacOS/Slack\n/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n")
        func cache(_ name: String) throws -> FoundItem { try #require(found.items("caches").first { $0.name == name }) }
        #expect(try !cache("Slack").selected && cache("Slack").detail == "Open now: quit it first for a full clean")
        #expect(try !cache("Google").selected)
        #expect(found.ticked("browser").isEmpty)
        #expect(try cache("Nice Notes").selected, "an app that is not open stays ticked")
    }

    @Test func everyCacheSaysWhoseItIsAlsoWhenThatAppWasOpen() async throws {
        let rig = try CleanupRig(full), chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n"
        for ps in ["", chrome] {
            let found = try await rig.scan(ps: ps)
            #expect(found.items("browser").allSatisfy { $0.quit == "Google Chrome" })
            #expect(found.items("caches").allSatisfy { $0.cacheFolder != nil })
        }
        let isOpen = try #require(await OpenPrograms.owners(rig.run(chrome)))
        #expect(isOpen("Google") && isOpen("com.google.Chrome.helper") && !isOpen("com.example.notes"))
        #expect(await OpenPrograms.owners(rig.run(nil)) == nil)
    }

    @Test func anAppIsOpenAlsoWhenOnlyItsHelperCarriesTheFoldersName() async throws {
        let rig = try CleanupRig(["\(support)/Code/Cache/a", "Library/Caches/com.apple.Safari/a"])
        let code = "/Applications/Visual Studio Code.app/Contents", safari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"
        let ps = "\(code)/MacOS/Electron\n\(code)/Frameworks/Code Helper.app/Contents/MacOS/Code Helper\n\(safari)\n"
        let run = ToolRunner { tool, arguments, _ in tool == "/bin/ps" ? ps : arguments.last!.hasSuffix("Safari.app/Contents/Info.plist") ? "com.apple.Safari\n" : nil }
        let isOpen = try #require(await OpenPrograms.owners(run))
        #expect(isOpen("Code") && isOpen("com.apple.Safari") && !isOpen("com.apple.Music"))
        let caches = try await rig.scanner.scan(ScanContext(home: rig.home.path, now: Date(), run: run)).items("caches")
        #expect(caches.count == 2 && caches.allSatisfy { !$0.selected && $0.detail == "Open now: quit it first for a full clean" })
    }
    @Test func anOpenAppWhoseIdCannotBeReadLeavesNoCacheTickedOrRemovable() async throws {
        let rig = try CleanupRig(full), ps = "\(rig.home.at("apps"))/Odd.app/Contents/MacOS/Odd\n"
        #expect(await OpenPrograms.owners(rig.run(ps)) != nil, "a program without an Info.plist has no id")
        rig.home.put("apps/Odd.app/Contents/Info.plist", "not a property list")
        #expect(await OpenPrograms.owners(rig.run(ps)) == nil)
        #expect(try await rig.scan(ps: ps).ticked("caches").isEmpty)
    }

    @Test func whenTheOpenAppsCannotBeListedNoCacheIsTicked() async throws {
        let found = try await CleanupRig(full).scan(ps: nil)
        #expect(found.ticked("caches").isEmpty && found.ticked("browser").isEmpty)
        #expect(found.limits.joined().contains("could not see which apps are open"))
    }

    @Test(.disabled(if: getuid() == 0)) func aFolderThatCannotBeReadIsNamedNeverCalledEmpty() async throws {
        let rig = try CleanupRig(full + ["\(support)/Shut/Cache/a"])
        let shut = [".Trash", "Library/Caches/com.example.notes", Policy.mailCopies]
        for path in shut { rig.home.setMode(path, 0) }
        defer { for path in shut { rig.home.setMode(path, 0o700) } }
        let found = try await rig.scan()
        #expect(found.limits.contains("The Trash could not be read. Give Memory Guard Full Disk Access to include it."))
        #expect(found.limits.contains("Some app caches could not be read. Give Memory Guard Full Disk Access to include them."))
        #expect(found.limits.contains("Mail's attachment folder could not be read. Give Memory Guard Full Disk Access to include it."))
        #expect(!found.items("caches").contains { $0.path!.hasSuffix("Caches/com.example.notes") }, "an unreadable cache is not offered as 0 KB")
        #expect(found.items("trash").isEmpty && found.unread == ["trash", "caches", "mail"])
        #expect(found.groups.last?.note?.hasSuffix("include it.") == true)
    }

    @Test(.disabled(if: getuid() == 0)) func anAppFolderThatCannotBeReadIsNamedButNotMacOSsOwn() async throws {
        let rig = try CleanupRig(["\(support)/com.apple.TCC/x", "\(support)/Shut/Cache/a"])
        rig.home.setMode("\(support)/com.apple.TCC", 0)
        defer { for name in ["com.apple.TCC", "Shut"] { rig.home.setMode("\(support)/\(name)", 0o700) } }
        #expect(try await rig.scan().limits == [])
        rig.home.setMode("\(support)/Shut", 0)
        #expect(try await rig.scan().limits == ["Some app caches could not be read. Give Memory Guard Full Disk Access to include them."])
    }

    @Test(.disabled(if: getuid() == 0)) func aCacheThatCouldOnlyBePartlyReadIsNotTicked() async throws {
        let rig = try CleanupRig(["Library/Caches/com.half/a", "Library/Caches/com.half/shut/b"])
        rig.home.setMode("Library/Caches/com.half/shut", 0)
        defer { rig.home.setMode("Library/Caches/com.half/shut", 0o700) }
        let found = try await rig.scan()
        #expect(found.items("caches").count == 1 && found.ticked("caches").isEmpty && found.limits.count == 1)
    }

    @Test(.disabled(if: getuid() == 0)) func whatCouldNotBeReadInFullCannotBeDeletedForGoodInAnyGroup() async throws {
        let halves = ["Library/Caches/com.half", "\(support)/Google/Chrome/Default/Cache", "Library/Logs/half", ".npm/_cacache/half", ".Trash/half"]
        let mail = "\(Policy.mailCopies)/half", rig = try CleanupRig((halves + [mail]).flatMap { ["\($0)/a", "\($0)/shut/b"] })
        for path in halves + [mail] { rig.home.setMode("\(path)/shut", 0) }
        defer { for path in halves + [mail] { rig.home.setMode("\(path)/shut", 0o700) } }
        let items = try await rig.scan().groups.flatMap(\.items)
        #expect(rig.rel(items.filter { $0.mode == .delete }) == halves.sorted())
        for item in items {
            // The Trash takes a folder whole, so that one may still go.
            #expect(item.blocked == (item.mode == .delete ? "Memory Guard could not read all of it, so it stays." : nil) && !item.selected, "\(item.path!)")
        }
    }

    @Test func linksAreNotFollowedAndATrashItemThatMayNotGoIsStillShown() async throws {
        let rig = try CleanupRig(["elsewhere/a", ".Trash/novrin-memory-guard.dmg", "Library/x"])
        rig.home.link("Library/Caches", to: rig.home.at("elsewhere"))
        let found = try await rig.scan()
        #expect(found.items("caches").isEmpty && found.unread == ["caches"])
        #expect(found.limits == ["The app caches folder is kept somewhere else through a link, so it was left alone."])
        #expect(found.items("trash").count == 1 && found.items("trash")[0].blocked != nil)
    }

    @Test func aNameThatStartsWithACombiningAccentIsHandledLikeAnyOther() async throws {
        let rig = try CleanupRig([".Trash/\u{301}a", "\(support)/\u{301}App/Cache/a"])
        let found = try await rig.scan(ps: "/Applications/\u{301}App.app/Contents/MacOS/x\n")
        #expect(found.items("trash").count == 1 && found.items("trash")[0].blocked == nil)
        #expect(found.items("caches").count == 1 && found.ticked("caches").isEmpty, "its app is open")
    }

    @Test func aCancelledScanGivesNoAnswer() async throws {
        let rig = try CleanupRig(full)
        await #expect(throws: CancellationError.self) {
            try await Task { withUnsafeCurrentTask { $0?.cancel() }; return try await rig.scan() }.value
        }
    }

    @Test func theServiceKeepsEveryTickAndBlocksNothing() async throws {
        let rig = try CleanupRig(full), found = try await rig.scan(), home = rig.home
        let service = CareService(CareDependencies(home: home.path, run: rig.run(""), trash: { _ in }, confirm: { _ in false }, openApps: { [] },
                                                   syncedFolders: { [] }), scanners: [.cleanup: rig.scanner])
        guard case .found(let listing) = await service.scan(.cleanup) else { Issue.record("no listing"); return }
        let items = listing.groups.flatMap(\.items)
        #expect(items.allSatisfy { $0.blocked == nil })
        #expect(rig.rel(items.filter(\.selected).map(\.finding)) == rig.rel(found.groups.flatMap(\.items).filter(\.selected)))
    }

    @Test func anEmptyMacHasNothingAndNoLimits() async throws {
        let found = try await CleanupRig().scan()
        #expect(found.groups.count == 6 && found.groups.allSatisfy(\.items.isEmpty) && found.limits == [] && found.unread == [])
    }
}
