import Foundation
import Testing
@testable import CareCore

@Suite struct CareServiceTests {
    @Test func nothingGoesWithoutTheConfirmWhichSaysWhatIsPermanent() async throws {
        let r = try Rig(answer: { false }) { home, _ in one([row(home.put("Library/Caches/a"), 2_000_000, .delete), row(home.put("Downloads/b"), 1_000_000)]) }
        guard case .declined = await r.service.remove(try await r.items().map(\.id)) else { Issue.record("not declined"); return }
        #expect(r.home.exists("Library/Caches/a") && r.trashed.value.isEmpty)
        #expect(r.asked.value == [ConfirmPrompt(message: "Remove 2 items (3 MB)?", detail: """
            1 item (2 MB) will be deleted for good. This cannot be undone.
            1 item (1 MB) will move to the Trash, where you can put them back.
            """, button: "Remove")])
    }

    @Test func removesByIdOnly() async throws {
        let r = try Rig { home, _ in one([row(home.put("Library/Caches/a"), 5, .delete), row(home.put("Downloads/b"), 7)]) }
        let items = try await r.items()
        guard case .refused = await r.service.remove([ItemID(number: 999)]) else { Issue.record("not refused"); return }
        let out = try await r.remove(items)
        #expect(out.removed.count == 2 && out.bytes == 12)
        #expect(r.trashed.value == [r.home.at("Downloads/b")])
        #expect(!r.home.exists("Library/Caches/a"))
    }

    @Test func aScannerCannotOfferWhatThePolicyRefuses() async throws {
        let r = try Rig { home, _ in one([row(home.put(".ssh/id"), selected: true)]) }
        let item = try await r.items()[0]
        #expect(item.blocked != nil && !item.selected)
        guard case .refused = await r.service.remove([item.id]) else { Issue.record("not refused"); return }
    }

    @Test func onlyWhatIsMadeAgainByItselfIsEverPreselected() async throws {
        let support = "Library/Application Support/Google/Chrome/Default"
        let r = try Rig { home, _ in
            one(["Library/Caches/a", "\(support)/Cache", "\(support)/History", "\(support)/Cookies", "Library/Safari/History.db"].map { row(home.put($0), 1, .delete, selected: true) }
                + [row(home.put("Documents/a"), selected: true), row(home.put("Downloads/a"), selected: true, set: "s"), row(home.put("Applications/A.app/a").replacingOccurrences(of: ".app/a", with: ".app"), selected: true)])
        }
        let items = try await r.items()
        #expect(items.allSatisfy { $0.blocked == nil })
        #expect(items.filter(\.selected).map(\.name) == ["a", "Cache"])
    }

    @Test func aFileReplacedChangedOrLinkedElsewhereWhileTheConfirmWasOpenIsKept() async throws {
        let r = try Rig { home, _ in one(["a", "b", "d/c"].map { row(home.put("Downloads/\($0)")) }) }
        let home = r.home
        r.answer.value = {
            home.move("Downloads/a", "Downloads/a.old"); home.put("Downloads/a", "new")
            home.put("Downloads/b", "edited, longer")
            home.move("Downloads/d", "Downloads/real"); home.link("Downloads/d", to: home.at("Downloads/real"))
            return true
        }
        let out = try await r.remove(try await r.items())
        #expect(out.removed.isEmpty && out.failed.count == 3 && r.trashed.value.isEmpty)
    }

    /// Only the inode tells these from what was scanned: size and time are the same, or do not count.
    @Test func anotherFileOrFolderInTheSamePlaceIsKept() async throws {
        let put: @Sendable (TempHome, String) -> Void = { home, name in
            home.put(name)
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: home.at(name))
        }
        let r = try Rig { home, _ in
            for name in ["Library/Caches/dir/f", "Library/Caches/f", "Downloads/a"] { put(home, name) }
            return one([row(home.at("Library/Caches/dir"), 1, .delete), row(home.at("Library/Caches/f"), 1, .delete), row(home.at("Downloads/a"))])
        }
        let home = r.home
        r.answer.value = {
            for name in ["Library/Caches/dir", "Library/Caches/f", "Downloads/a"] { home.move(name, name + ".old") }
            for name in ["Library/Caches/dir/other", "Library/Caches/f", "Downloads/a"] { put(home, name) }
            return true
        }
        let out = try await r.remove(try await r.items())
        #expect(out.failed.map(\.reason) == Array(repeating: Reason.changed, count: 3))
        #expect(home.exists("Library/Caches/dir/other") && home.exists("Library/Caches/f") && r.trashed.value.isEmpty)
    }

    @Test func deletingAFolderLeavesWhatItsLinksPointTo() async throws {
        let r = try Rig { home, _ in home.put("Documents/keep/a"); home.put("Library/Caches/c/f"); home.link("Library/Caches/c/link", to: home.at("Documents/keep"))
            return one([row(home.at("Library/Caches/c"), 1, .delete)]) }
        #expect(try await r.remove(try await r.items()).removed.count == 1)
        #expect(!r.home.exists("Library/Caches/c") && r.home.exists("Documents/keep/a"))
    }

    /// Read in full at the scan, but part of it may not be changed.
    @Test(.disabled(if: getuid() == 0)) func aDeleteThatStopsPartWaySaysSoAndCountsWhatItFreed() async throws {
        let r = try Rig { home, _ in
            for n in 0..<40 { home.put("Library/Caches/c/f\(n)", String(repeating: "x", count: 5000)) }
            home.put("Library/Caches/c/shut/b", String(repeating: "x", count: 5000)); home.setMode("Library/Caches/c/shut", 0o500)
            return one([row(home.at("Library/Caches/c"), try FileTree.size(of: home.at("Library/Caches/c")), .delete)])
        }
        let folder = r.home.at("Library/Caches/c"), items = try await r.items(), before = try FileTree.size(of: folder)
        let first = try await r.remove(items), left = try FileTree.size(of: folder)
        #expect(left > 0 && left < before)
        #expect(first.removed.isEmpty && first.bytes == before - left)
        #expect(first.failed.map(\.reason) == ["Only part of it was deleted. macOS did not allow it."])
        #expect(r.logged.value == ["Removed only part of 1 item. \(before - left)"])
        r.home.setMode("Library/Caches/c/shut", 0o700)
        let second = try await r.remove(items)
        #expect(second.removed.count == 1 && first.bytes + second.bytes == before, "no byte is counted twice")
    }

    @Test func oneCopyOfASetSurvivesEvenIfTheUntickedCopyVanished() async throws {
        let scan: @Sendable (TempHome, CareSection) -> [ItemGroup<FoundItem>] = { home, _ in one(["1", "2", "3"].map { row(home.put("Downloads/\($0)", "same"), 4, set: "s") }) }
        let all = try Rig(scan: scan)
        #expect(try await all.remove(try await all.items()).failed.count == 3)
        #expect(all.trashed.value.isEmpty)
        let two = try Rig(scan: scan), items = try await two.items()
        two.home.remove("Downloads/3")
        _ = try await two.remove(Array(items.prefix(2)))
        #expect(two.trashed.value.isEmpty, "the kept copy is gone, so neither other copy may go")
    }

    @Test func theLastCopySurvivesAcrossGroupsAndInsideATickedFolder() async throws {
        let scan: @Sendable (TempHome, CareSection) -> [ItemGroup<FoundItem>] = { home, _ in
            let a = home.put("Downloads/a", "same"), b = home.put("Downloads/old/b", "same")
            return [ItemGroup(id: "duplicates", title: "D", items: [row(a, 4, set: "s"), row(b, 4, set: "s")]),
                    ItemGroup(id: "large", title: "L", items: [row(a, 4), row(b, 4)]), ItemGroup(id: "downloads", title: "O", items: [row(home.at("Downloads/old"), 4)])]
        }
        for pick in [[(0, 0), (1, 1)], [(1, 0), (1, 1)], [(0, 0), (2, 0)], [(1, 0), (2, 0)]] {
            let r = try Rig(scan: scan), groups = try await r.groups()
            let out = try await r.remove(pick.map { groups[$0.0].items[$0.1] })
            #expect(r.trashed.value.isEmpty && out.failed.count == 2, "\(pick)")
        }
        let r = try Rig(scan: scan), groups = try await r.groups()
        let out = try await r.remove([groups[0].items[0], groups[1].items[0]])
        #expect(r.trashed.value.count == 1 && out.bytes == 4 && out.removed.count == 2)
        #expect(r.asked.value[0].message.contains("1 item "))
    }

    /// p1, p2, … are photos that only look alike: ticked in another list, or in a folder, each may go.
    @Test func similarPhotosAreHeldBackOnlyThroughTheirOwnList() async throws {
        let scan: @Sendable (TempHome, CareSection) -> [ItemGroup<FoundItem>] = { home, _ in
            let photos = ["a", "b"].map { home.put("Pictures/t/\($0)") }
            return [ItemGroup(id: "s", title: "S", items: photos.map { row($0, set: "p1") }), ItemGroup(id: "l", title: "L", items: photos.map { row($0) }),
                    ItemGroup(id: "f", title: "F", items: [row(home.at("Pictures/t"))])]
        }
        let own = try Rig(scan: scan)
        _ = try await own.remove(try await own.groups()[0].items)
        #expect(own.trashed.value.isEmpty)
        let other = try Rig(scan: scan)
        _ = try await other.remove(try await other.groups()[1].items)
        #expect(other.trashed.value.count == 2)
        let both = try Rig(scan: scan), groups = try await both.groups()
        _ = try await both.remove(groups[0].items + groups[2].items)
        #expect(both.trashed.value.isEmpty, "ticked in their own list too, so the folder may not take both")
    }

    @Test func filesOfAnOpenAppAreKeptAlsoWhenNobodyCanTell() async throws {
        for (open, gone) in [(["safari"], 0), (nil, 0), ([], 1)] as [(Set<String>?, Int)] {
            let r = try Rig(openApps: { open }) { home, _ in one([row(home.put("Library/Caches/h"), 1, .delete, quit: "Safari")]) }
            #expect(try await r.remove(try await r.items(.protection)).removed.count == gone)
        }
    }

    @Test func whenMacOSRefusesAnAppItsDataStays() async throws {
        for (refused, left) in [(true, 0), (false, 2)] {
            let r = try Rig(refuse: { refused && $0.hasSuffix("Foo.app") }) { home, _ in
                home.put("Applications/Foo.app/Contents/a"); home.put("Library/Containers/com.foo.app/a")
                return one([row(home.at("Library/Containers/com.foo.app"), kind: "App data", app: "com.foo"), row(home.at("Applications/Foo.app"), kind: .app, app: "com.foo")])
            }
            let out = try await r.remove(try await r.items(.apps))
            #expect(r.trashed.value.count == left)
            if refused { #expect(out.failed.map(\.reason) == [Reason.refused, Reason.appKept]) }
        }
    }

    @Test func anAppThatMovedSinceTheScanKeepsItsData() async throws {
        let r = try Rig { home, _ in
            home.put("Applications/Foo.app/Contents/a"); home.put("Library/Containers/com.foo.app/a")
            return one([row(home.at("Applications/Foo.app"), kind: .app, app: "com.foo"), row(home.at("Library/Containers/com.foo.app"), kind: "App data", app: "com.foo")])
        }
        let items = try await r.items(.apps)
        r.home.put("Applications/Sub/a"); r.home.move("Applications/Foo.app", "Applications/Sub/Foo.app")
        let out = try await r.remove(items)
        #expect(r.trashed.value.isEmpty && out.failed.map(\.reason) == [Reason.appMoved])
    }

    @Test func aCacheWhoseOwnerIsOpenAtRemovalStaysAlsoWhenNobodyCanTell() async throws {
        let answers: [((@Sendable (String) -> Bool)?, Int)] = [({ $0 == "com.foo" }, 0), (nil, 0), ({ _ in false }, 1)]
        for (owners, gone) in answers {
            let r = try Rig(openOwners: { owners }) { home, _ in
                one([FoundItem(path: home.put("Library/Caches/com.foo"), name: "Foo", bytes: 1, mode: .delete, cacheFolder: "com.foo")]) }
            #expect(try await r.remove(try await r.items(.cleanup)).removed.count == gone)
        }
    }

    /// Caches and logs change all the time; a file in the Trash or of a developer tool should not.
    @Test func aFileThatChangedIsNotDeletedForGoodUnlessItIsACacheOrLog() async throws {
        let names = [".Trash/a", "Library/Developer/CoreSimulator/Caches/a", "Library/Caches/a", "Library/Logs/a"]
        let r = try Rig { home, _ in one(names.map { row(home.put($0, "x"), 1, .delete) }) }
        let items = try await r.items(.cleanup)
        #expect(items.allSatisfy { $0.blocked == nil })
        for name in names {
            let file = try FileHandle(forWritingTo: URL(fileURLWithPath: r.home.at(name)))
            try file.seekToEnd(); try file.write(contentsOf: Data("more".utf8)); try file.close()
        }
        let out = try await r.remove(items)
        #expect(out.failed.map(\.reason) == [Reason.changed, Reason.changed] && out.removed.count == 2)
        #expect(names.map(r.home.exists) == [true, true, false, false])
    }

    @Test func nothingICloudKeepsInStepCanGoAlsoWhenThatStartsAfterTheScan() async throws {
        let on = Box(true)
        let r = try Rig(synced: { on.value ? [$0.at("Desktop")] : [] }) { home, _ in one([row(home.put("Desktop/a"))]) }
        #expect(try await r.items()[0].blocked?.contains("iCloud") == true)
        on.value = false
        let items = try await r.items()
        #expect(items[0].blocked == nil)
        on.value = true
        _ = try await r.remove(items)
        #expect(r.trashed.value.isEmpty)
    }

    /// Until a scan started by a test has run, however busy the machine is, and a moment more for its result to arrive.
    private func hasRun(_ scans: Box<Int>, _ times: Int) async {
        for _ in 0..<1000 where scans.value < times { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
    }

    @Test func aRescanWhileTheConfirmIsOpenCannotMakeItForgetCopies() async throws {
        let scans = Box(0)
        let r = try Rig { home, _ in
            let files = ["a", "b"].map { home.at("Downloads/\($0)") }
            if scans.update({ $0 += 1; return $0 }) > 1 { return one(files.map { row($0, 4) }) }
            for name in ["a", "b"] { home.put("Downloads/\(name)", "same") }
            return [ItemGroup(id: "d", title: "D", items: files.map { row($0, 4, set: "s") }), ItemGroup(id: "l", title: "L", items: files.map { row($0, 4) })]
        }
        let groups = try await r.groups(), service = r.service
        r.answer.value = { [weak service] in Task { await service?.scan(.clutter) }; await hasRun(scans, 2); return true }
        _ = try await r.remove(groups[1].items)
        #expect(scans.value == 2 && r.trashed.value.isEmpty)
    }

    @Test func aCopyEditedWhileItsScanWaitedForAConfirmIsNoLongerACopy() async throws {
        let scans = Box(0)
        let r = try Rig { home, section in
            if section == .cleanup { return one([row(home.put("Library/Caches/x"), 1, .delete)]) }
            defer { scans.update { $0 += 1 } }
            return one(["a", "b"].map { row(home.put("Downloads/\($0)", "same"), 4, set: "s") })
        }
        let home = r.home, service = r.service, waiting = Box<Task<ScanOutcome, Never>?>(nil), first = try await r.items(.cleanup)
        r.answer.value = {
            waiting.value = Task { await service.scan(.clutter) }
            await hasRun(scans, 1)
            home.put("Downloads/b", "edited, longer")
            return true
        }
        _ = try await r.remove(first)
        guard case .found(let listing) = await waiting.value?.value else { Issue.record("no scan"); return }
        r.answer.value = { true }
        _ = try await r.remove(listing.groups[0].items.filter { $0.name == "a" })
        #expect(r.trashed.value.isEmpty)
    }

    @Test func appDataWithSavedPasswordsInsideStaysWhateverTheFolderIsCalled() async throws {
        let r = try Rig { home, _ in home.put("Library/Application Support/Unknown Browser/Default/Login Data"); return one([row(home.at("Library/Application Support/Unknown Browser"), kind: "App data", app: "x")]) }
        #expect(try await r.remove(try await r.items(.apps)).failed.map(\.reason) == [Reason.isPrivate])
        #expect(r.trashed.value.isEmpty)
    }

    @Test(.disabled(if: getuid() == 0)) func appDataThatCannotBeFullyReadCountsAsPrivate() async throws {
        let r = try Rig { home, _ in home.put("Library/Containers/com.foo/Data/a"); home.setMode("Library/Containers/com.foo/Data", 0); return one([row(home.at("Library/Containers/com.foo"))]) }
        defer { r.home.setMode("Library/Containers/com.foo/Data", 0o700) }
        #expect(try await r.remove(try await r.items(.apps)).failed.map(\.reason) == [Reason.isPrivate])
        #expect(r.trashed.value.isEmpty)
    }

    @Test func theLastCopySurvivesWhenBothAreTickedInAnotherSection() async throws {
        let r = try Rig { home, section in one(["a", "b"].map { row(home.put("Downloads/\($0)", "same"), 4, set: section == .clutter ? "s" : nil) }) }
        _ = try await r.items(.clutter)
        _ = try await r.remove(try await r.items(.lens))
        #expect(r.trashed.value.isEmpty)
    }

    @Test func twentyThousandItemsReachTheConfirmQuickly() async throws {
        let r = try Rig(answer: { false }) { home, _ in home.put("Downloads/x"); return one((0..<20_000).map { i in
            let path = home.at("Downloads/f\(i)"); close(open(path, O_CREAT | O_WRONLY, 0o600)); return row(path) }) }
        let ids = try await r.items().map(\.id)
        let took = await ContinuousClock().measure { _ = await r.service.remove(ids) }
        #expect(r.asked.value.count == 1)
        #expect(took < .seconds(2))
    }

    @Test func cancellingTheCallerDoesNotCutARemovalShort() async throws {
        let r = try Rig { home, _ in home.put("Library/Application Support/Foo/a"); return one([row(home.at("Library/Application Support/Foo")), row(home.put("Downloads/b"))]) }
        let items = try await r.items(), caller = Box<Task<RemovalReport, any Error>?>(nil), started = AsyncStream<Void>.makeStream()
        r.answer.value = { for await _ in started.stream { break }; caller.value?.cancel(); return true }
        caller.value = Task { try await r.remove(items) }
        started.continuation.yield()
        #expect(try await caller.value?.value.removed.count == 2)
    }

    @Test func aStoppedScanAnswersAtOnceAndListsNothing() async throws {
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let r = try Rig { home, _ in started.continuation.yield(); await Task.detached { for await _ in release.stream { break } }.value; return one([row(home.put("Downloads/a"))]) }
        let service = r.service
        for byCaller in [false, true] {
            let scan = Task { await service.scan(.clutter) }
            for await _ in started.stream { break }
            if byCaller { scan.cancel() } else { await service.cancel(.clutter) }
            guard case .stopped = await scan.value else { Issue.record("not stopped"); return }
        }
        release.continuation.finish()
    }

    @Test func whatCouldNotBeReadReachesTheWindowAndAFailedScanIsNotAnEmptyOne() async throws {
        let r = try Rig { _, section in if section == .lens { throw CareError("The disk went away.") }; return [] }
        guard case .found(let listing) = await r.service.scan(.clutter), case .failed(let why) = await r.service.scan(.lens) else { Issue.record("wrong outcome"); return }
        #expect(listing.limits == ["Desktop could not be read."] && why == "The disk went away.")
    }

    @Test func unknownActionsDoNothing() async throws {
        let r = try Rig { _, _ in [] }
        #expect(await r.service.act(.cleanup, "toString") == .failed("Unknown action."))
    }
}
