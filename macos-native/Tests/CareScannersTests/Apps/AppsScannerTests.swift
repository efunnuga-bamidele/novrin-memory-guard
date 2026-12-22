import CareCore
import Foundation
import Testing
@testable import CareScanners

@Suite struct AppsScannerTests {
    private func withoutFile(_ list: [String]) -> [String] { list.map { $0.hasSuffix("/x") ? String($0.dropLast(2)) : $0 }.sorted() }

    @Test func anAppIsOfferedWithTheFilesThatCarryItsIdAndNothingIsPreselected() async throws {
        let r = try AppsRig()
        r.app("Foo Writer", "com.foo.app", ["CFBundleShortVersionString": "2.1"]); r.app("Suite/Inner", "net.inner.app")
        r.app("Notes2", "com.apple.notes2"); r.app("Novrin Memory Guard", "org.novrin.memoryguard.mac")
        let mine = ["Application Support/com.foo.app/x", "Application Support/foo writer/x", "Preferences/com.foo.app.plist", "Preferences/com.foo.app.helper.plist",
                    "Containers/com.foo.app/x", "Group Containers/ABCDE12345.com.foo.app/x", "Group Containers/group.com.foo.app/x",
                    "Saved Application State/com.foo.app.savedState/x", "HTTPStorages/com.foo.app.binarycookies", "WebKit/com.foo.app/x", "LaunchAgents/com.foo.app.plist",
                    "Application Scripts/com.foo.app/x", "Caches/com.foo.app/x", "Logs/Foo Writer/x", "Cookies/com.foo.app.binarycookies"]
        for file in mine + ["Containers/org.gone.app/x", "Preferences/com.apple.finder.plist", "WebKit/Foo Writer/x"] { r.put("Library/\(file)") }
        let out = try await r.scan()
        #expect(out.data("com.foo.app") == withoutFile(mine))
        #expect(out.uninstall.filter { $0.kind == .app }.map(\.name).sorted() == ["Foo Writer", "Inner"])
        let all = out.uninstall + out.leftovers
        #expect(all.count > 15)
        for item in all {
            #expect(item.blocked == nil && item.mode == .trash && !item.selected)
            #expect(Policy.refusal(item.path!, mode: .trash, home: r.home.path) == nil)
        }
        #expect(out.uninstall.allSatisfy { $0.appID == ($0.quit == "Inner" ? "net.inner.app" : "com.foo.app") })
        let foo = try #require(out.apps.first { $0.appID == "com.foo.app" })
        #expect(foo.version == "2.1" && !foo.isRunning && foo.lastUsed == Date(timeIntervalSince1970: 1_767_348_000) && foo.bytes > 0 && foo.dataBytes > 0)
        for area in AppsArea.allCases { #expect(Policy.refusal(r.home.at("Library/\(area.rawValue)/com.foo.app"), mode: .trash, home: r.home.path) == nil) }
    }

    @Test func lookAlikeIdsLongerInstalledIdsAndSharedNamesAreNeverClaimed() async throws {
        let r = try AppsRig()
        r.app("Foo", "com.foo.app"); r.app("Short", "com.foo"); r.app("Longer", "com.foo.app.pro"); r.app("Host", "org.host.main")
        r.plist("Applications/Host.app/Contents/PlugIns/P.appex/Contents/Info.plist", ["CFBundleIdentifier": "com.foo.app.shared"])
        r.app("Same", "a.one.x"); r.app("Suite/Same", "b.two.x"); r.app("Google", "com.google.search"); r.app("Browser", "com.google.browser")
        r.app("Fire", "org.fire.x"); r.app("Fire Beta", "org.firebeta.x"); r.app("Abc", "q.abc.x")
        for name in ["com.foo.app2", "com.foo.apple", "com.foo.app-x", "xcom.foo.app", "com.foo.app.pro", "com.foo.app.pro.helper", "com.foo.app.shared",
                     "Com.Foo.App.Pro.x", "com.foobar", "Same", "Google", "Fire", "Abc", "Foo"] { r.put("Library/Application Support/\(name)/x") }
        r.put("Library/Group Containers/ABCDE12345.org.com.foo.app/x"); r.put("Library/Preferences/com.foo.app.plist")
        let out = try await r.scan()
        func support(_ names: String...) -> [String] { names.map { "Application Support/\($0)" } }
        #expect(out.data("com.foo.app") == ["Preferences/com.foo.app.plist"]) // and "Foo" is shorter than 4 letters
        // Com.Foo.App.Pro.x is written unlike the id, so it is nobody's.
        #expect(out.data("com.foo.app.pro") == support("com.foo.app.pro", "com.foo.app.pro.helper"))
        #expect(out.data("com.foo") == support("com.foo.app-x", "com.foo.app2", "com.foo.apple"))
        for id in ["a.one.x", "b.two.x", "com.google.search", "org.fire.x", "q.abc.x", "org.host.main"] { #expect(out.data(id) == [], "\(id)") }
    }

    @Test func aRunningAppIsBlockedWithItsDataAndTwoCopiesShareTheirs() async throws {
        let r = try AppsRig(ps: "/sbin/launchd\n~/Applications/Foo.app/Contents/MacOS/Foo\n~/Applications/Barista.app/x\n")
        r.app("Foo", "com.foo.app"); r.app("Bar", "com.bar.app"); r.app("Suite/Bar copy", "com.bar.app")
        r.put("Library/Preferences/com.foo.app.plist"); r.put("Library/Preferences/com.bar.app.plist")
        let items = try await r.scan().uninstall
        func blocked(_ name: String) -> [String?] { items.filter { $0.name == name }.map(\.blocked) }
        #expect(blocked("Foo") == ["Quit Foo first."] && blocked("com.foo.app.plist") == ["Quit Foo first."] && blocked("Bar") == [nil])
        #expect(blocked("com.bar.app.plist") == ["Another copy of Bar uses this too.", "Another copy of Bar copy uses this too."])
        let unknown = try AppsRig(ps: nil); unknown.app("Foo", "com.foo.app")
        #expect(try await unknown.scan().uninstall[0].blocked != nil)
    }

    @Test func leftoversAreOfferedOnlyWhenNothingSuggestsTheAppIsStillHere() async throws {
        let r = try AppsRig(mdfind: { $0.contains("org.unsure") ? nil : $0.contains("org.elsewhere") ? "/Volumes/X/E.app\n" : "" })
        r.app("Foo", "com.foo.app")
        r.plist("Applications/Foo.app/Contents/Library/LoginItems/H.app/Contents/Info.plist", ["CFBundleIdentifier": "io.helper.agent"])
        let clean = ["Containers/org.gone.app/x", "Preferences/org.gone.app.plist", "Saved Application State/org.gone.app.savedState/x", "HTTPStorages/org.gone.app/x",
                     "HTTPStorages/org.gone.app.binarycookies", "WebKit/org.gone.app/x", "Application Scripts/org.gone.app/x"]
        for file in clean { r.put("Library/\(file)") }
        r.plist("Library/LaunchAgents/org.gone.app.plist", ["ProgramArguments": ["/Applications/Gone of mg test.app/x"]])
        r.plist("Library/LaunchAgents/org.script.mine.plist", ["ProgramArguments": ["/bin/sh", "-c", "x"]])
        r.put("Library/LaunchAgents/org.odd.mine.plist", "not a plist")
        for name in ["com.foo.other", "com.foo", "io.helper.agent", "io.helper.other", "org.unsure.app", "org.elsewhere.app", "com.apple.x.y", "group.com.apple.notes",
                     "ABCDE12345.com.foo.gone", "is.workflow.my.app", "org.novrin.thing.x", "two.parts", "5F1C0E2A-1111-2222-3333-444455556666"] { r.put("Library/Containers/\(name)/x") }
        r.put("Library/Containers/org.fresh.app/Data/deep/file", at: appsRecent); r.age("Library/Containers/org.fresh.app", appsOld)
        r.put("Library/Application Support/org.gone.app/x"); r.put("Library/Preferences/org.gone.app.lockfile")
        let out = try await r.scan()
        #expect(out.left == withoutFile(clean + ["LaunchAgents/org.gone.app.plist", "Containers/org.fresh.app"]))
        let fresh = try #require(out.leftovers.first { $0.name == "org.fresh.app" })
        #expect(fresh.detail == "App container · org.fresh.app · used in the last 30 days, so check that the app is gone")
        #expect(out.leftovers.allSatisfy { !$0.selected })
        #expect(r.calls.value.contains { $0.last!.contains("kMDItemCFBundleIdentifier == 'org.gone.app'") })
        #expect(out.limits.contains("Spotlight"))
    }

    @Test func noLeftoversWhenSpotlightIsSilent() async throws {
        let r = try AppsRig(extra: { tool, _ in tool == "/usr/bin/mdfind" ? .some("") : nil }); r.put("Library/Containers/org.gone.app/x")
        let out = try await r.scan()
        #expect(out.left == [] && out.limits == "Leftovers were not looked for, because Spotlight search is not answering.")
    }

    @Test(arguments: [("Odd", "Contents/Info.plist"), ("Locked", "Contents/a")])
    func noLeftoversWhenAnInstalledAppCouldNotBeRead(_ name: String, _ file: String) async throws {
        let r = try AppsRig(); r.put("Library/Containers/org.gone.app/x"); r.put("Applications/\(name).app/\(file)", "broken")
        let out = try await r.scan()
        #expect(out.left == [] && out.limits.contains("could not be read: \(name).") && out.limits.contains("every installed app"))
    }

    @Test func aFolderThatCannotBeReadIsNamedNeverOffered() async throws {
        let r = try AppsRig(); r.app("Foo", "com.foo.app"); r.put("Library/Containers/org.gone.app/Data/x")
        for shut in ["Library/Containers", "Library/Containers/org.gone.app/Data"] {
            r.home.setMode(shut, 0)
            let out = try await r.scan()
            r.home.setMode(shut, 0o700)
            #expect(out.left == [] && out.limits.contains("Containers could not be read. Allow Full Disk Access"))
        }
    }

    @Test func aPropertyListWithDatesAndDataIsRead() async throws {
        let r = try AppsRig(); r.app("Dated", "com.dated.app", ["CFBundleShortVersionString": "3.2", "Made": appsOld, "Raw": Data([1])])
        let app = try await r.scan().apps[0]
        #expect(app.appID == "com.dated.app" && app.version == "3.2")
    }

    @Test func aBrowsersProfileIsShownAsStayingAndItsOtherDataCanStillGo() async throws {
        let r = try AppsRig(); r.app("Foo Web", "com.foo.web")
        r.put("Library/Application Support/Foo Web/Default/Bookmarks"); r.put("Library/Preferences/com.foo.web.plist")
        let items = try await r.scan().uninstall.filter { $0.kind == "App data" }
        #expect(items.map(\.blocked) == ["It can hold bookmarks or saved passwords, so it stays.", nil])
    }

    @Test func aHelpersContainerWithTheTeamIdInFrontBelongsToItsAppAStrangersDoesNot() async throws {
        let r = try AppsRig(); r.app("Foo", "com.foo.app")
        for path in ["Containers/ABCDE12345.com.foo.app.Helper", "Application Scripts/ABCDE12345.com.foo.app", "Containers/ABCDE12345.com.foo.apple",
                     "Containers/ABCDE12345.org.com.foo.app"] { r.put("Library/\(path)/x") }
        #expect(try await r.scan().data("com.foo.app") == ["Application Scripts/ABCDE12345.com.foo.app", "Containers/ABCDE12345.com.foo.app.Helper"])
    }

    @Test func aSharedOrScriptFolderIsALeftoverOnlyWhenNoInstalledAppSaysItUsesIt() async throws {
        func make(_ answer: String?) throws -> AppsRig {
            let r = try AppsRig(extra: { tool, _ in tool == "/usr/bin/codesign" ? .some(answer) : nil }); r.app("Foo", "com.foo.app")
            r.put("Library/Application Scripts/group.org.family.shared/x"); r.put("Library/Preferences/org.recent.tool.plist", at: appsRecent)
            for name in ["ABCDE12345.org.gone.app", "group.org.family.shared", "ABCDE12345.com.foo.x", "243LU875E5.groups.com.apple.podcasts"] { r.put("Library/Group Containers/\(name)/x") }
            return r
        }
        #expect(try await make("<array><string>group.org.family.shared</string></array>").scan().left == ["Group Containers/ABCDE12345.org.gone.app"])
        let out = try await make(nil).scan()
        #expect(out.left == [] && out.limits.contains("Shared folders"))
    }

    @Test func aSharedFolderThatAnotherAppUsesStaysWhenItsNamesakeGoes() async throws {
        func scan(_ other: String?) async throws -> [String: String?] {
            let r = try AppsRig(extra: { tool, arguments in
                guard tool == "/usr/bin/codesign" else { return nil }
                return arguments.last!.hasSuffix("Other.app") ? .some(other) : "<string>group.com.foo.app</string>"
            })
            r.app("Foo", "com.foo.app"); r.app("Other", "com.foo.other")
            r.plist("Applications/Foo.app/Contents/PlugIns/P.appex/Contents/Info.plist", ["CFBundleIdentifier": "com.foo.app.p"])
            r.put("Library/Group Containers/group.com.foo.app/x"); r.put("Library/Containers/com.foo.app/x")
            return Dictionary(uniqueKeysWithValues: try await r.scan().uninstall.map { ($0.path!.split(separator: "/").suffix(2).joined(separator: "/"), $0.blocked) })
        }
        let shared = "Group Containers/group.com.foo.app", own = "Containers/com.foo.app"
        let alone = try await scan("<plist></plist>"), used = try await scan("<string>group.com.foo.app</string>"), unread = try await scan(nil)
        #expect(alone[shared] == .some(nil), "its own helper is no other app")
        #expect(used[shared] == "Another app uses this too." && used[own] == .some(nil))
        #expect(unread[shared] == "Memory Guard could not see whether another app uses this too." && unread[own] == .some(nil))
    }

    @Test func aFolderThatOnlyAHelperOrADeeplyNestedAppUsesIsNoLeftover() async throws {
        let r = try AppsRig(extra: { tool, arguments in
            guard tool == "/usr/bin/codesign" else { return nil }
            let path = arguments.last!
            return path.hasSuffix("P.appex") ? "<string>group.org.helper.box</string>" : path.hasSuffix("Deep.app") ? "<string>group.org.nested.box</string>" : "<plist></plist>"
        })
        r.app("Foo", "com.foo.app"); r.plist("Applications/Foo.app/Contents/PlugIns/P.appex/Contents/Info.plist", ["CFBundleIdentifier": "com.foo.app.p"])
        r.app("A/B/Deep", "net.deep.app")
        for name in ["group.org.helper.box", "group.org.nested.box", "group.org.gone.box", "group.net.deep.more"] { r.put("Library/Group Containers/\(name)/x") }
        let out = try await r.scan()
        #expect(out.left == ["Group Containers/group.org.gone.box"])
        #expect(out.uninstall.map(\.name) == ["Foo"], "an app that deep is known, not offered")
    }

    @Test func aBackgroundItemOnADiskThatIsNotConnectedIsNoLeftover() async throws {
        let r = try AppsRig(); r.app("Foo", "com.foo.app")
        r.plist("Library/LaunchAgents/org.away.tool.plist", ["Program": "/Volumes/mg test, not connected/tool"])
        r.plist("Library/LaunchAgents/org.gone.tool.plist", ["Program": "/Applications/Gone of mg test.app/x"])
        #expect(try await r.scan().left == ["LaunchAgents/org.gone.tool.plist"])
    }

    /// A name that starts with a combining accent joins the "/" or "." before it into one character.
    @Test func namesThatStartWithACombiningAccentAreReadByBytes() async throws {
        let r = try AppsRig(ps: "~/Applications/\u{301}Foo.app/\u{301}x\n"); r.app("\u{301}Foo", "com.foo.app")
        r.put("Library/Containers/com.foo.app.\u{301}x/x"); r.put("Library/Containers/.\u{301}com.foo.app/x")
        let out = try await r.scan()
        #expect(out.uninstall.map(\.blocked) == ["Quit \u{301}Foo first.", "Quit \u{301}Foo first."])
    }

    @Test func whenMacOSRefusesTheAppItsDataStays() async throws {
        let tools = try AppsRig()
        let r = try Rig(openApps: { [] }, refuse: { $0.hasSuffix("Foo.app") }) { home, section in
            guard section == .apps else { return [] }
            return try await AppsScanner(folders: [home.at("Applications")]).scan(ScanContext(home: home.path, now: appsNow, run: tools.run)).groups
        }
        r.home.put("Applications/Foo.app/Contents/Info.plist", #"{ CFBundleIdentifier = "com.foo.app"; }"#); r.home.put("Library/Preferences/com.foo.app.plist")
        let items = try await r.items(.apps), report = try await r.remove(items.reversed())
        #expect(items.count == 2 && report.removed.isEmpty && report.failed.count == 2 && r.home.exists("Library/Preferences/com.foo.app.plist"))
    }

    @Test func aCancelledScanThrows() async throws {
        let r = try AppsRig(); r.app("Foo", "com.foo.app")
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; _ = try await r.scan() }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
