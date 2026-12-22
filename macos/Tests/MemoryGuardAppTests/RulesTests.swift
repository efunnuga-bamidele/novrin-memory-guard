import Foundation
import Testing
@testable import CareCore
@testable import MemoryGuardApp

private func item(_ n: Int, _ name: String, bytes: Int = 1, selected: Bool = false, blocked: String? = nil, set: String? = nil, path: String? = nil) -> CareItem {
    CareItem(id: ItemID(number: n), section: .clutter,
             finding: FoundItem(path: path ?? "/Users/x/Downloads/\(name)", name: name, bytes: bytes, mode: .trash, selected: selected, blocked: blocked, set: set))
}
private func ids(_ n: Int...) -> Set<ItemID> { Set(n.map(ItemID.init(number:))) }
private func result(_ items: [CareItem] = [], limits: [String] = [], unread: Bool = false) -> CareResult {
    CareResult(groups: [CareGroup(id: "g", title: "G", items: items, isUnread: unread)], limits: limits)
}

@Suite struct RulesTests {
    @Test func selectAllLeavesOneCopyOfEachSetOrNoneTickedPastABlockedCopy() {
        let l = [item(1, "a", set: "s"), item(2, "b", set: "s"), item(3, "c"), item(4, "d", blocked: "no")]
        #expect(Rules.tickAll(l, ids(1), on: true) == ids(2, 3))
        #expect(Rules.tickAll([item(1, "x", blocked: "no", set: "t"), item(2, "y", set: "t")], [], on: true) == ids(2))
        #expect(Rules.tickAll(l, ids(2, 9), on: false) == ids(9))
    }
    @Test func duplicateSetsStayTogetherInEveryOrder() {
        let l = [item(1, "a", bytes: 5, set: "s"), item(2, "m", bytes: 9), item(3, "b", bytes: 5, set: "s")]
        #expect(Rules.list(l).map(\.name) == ["m", "a", "b"])
        #expect(Rules.list(l, sort: .name).map(\.name) == ["a", "b", "m"])
        #expect(Rules.list(l, query: "DOWNLOADS/M").map(\.name) == ["m"])
    }
    @Test func theLastOfASetCannotBeTickedWhereverTheOthersAre() {
        let l = [item(1, "a", set: "s"), item(2, "b", set: "s"), item(3, "c", set: "s"), item(4, "b", path: "/Users/x/Downloads/b"), item(5, "a"), item(6, "z")]
        #expect(Rules.lastCopies(l, ids(1)) == [])
        #expect(Rules.lastCopies(l, ids(1, 2)) == ids(3))
        #expect(Rules.lastCopies(l, ids(3, 4)) == ids(1, 5)) // 2 goes too, by its path; 5 is 1 again
        #expect(Rules.lastCopies([item(1, "a", blocked: "no", set: "s"), item(2, "b", set: "s"), item(3, "c", set: "s")], ids(2)) == [])
    }
    @Test func aSimilarPhotoCountsOnlyInItsOwnList() {
        let l = [item(1, "a", set: "p1"), item(2, "b", set: "p1"), item(3, "a"), item(4, "b")]
        #expect(Rules.lastCopies(l, ids(3)) == [])
        #expect(Rules.lastCopies(l, ids(1)) == ids(2)) // 4 may still go: it is not a copy
        #expect(Rules.isSimilar("p12") && !Rules.isSimilar("p") && !Rules.isSimilar("p1f") && !Rules.isSimilar("d1"))
    }
    @Test func eachSetHasOneHeadingThatCountsTheWholeSet() {
        let l = [item(1, "a", set: "s"), item(2, "b", set: "s"), item(3, "c", set: "s"), item(4, "d", set: "p1"), item(5, "e", set: "p1"), item(6, "f")]
        #expect(Rules.headings(l, of: l) == [ItemID(number: 1): "3 copies · one always stays", ItemID(number: 4): "2 similar photos · one always stays"])
        #expect(Rules.headings([l[1]], of: l) == [ItemID(number: 2): "1 of 3 copies · one always stays"])
    }
    @Test func aFileThatIsNotOnThisMacIsNeverPreviewed() throws {
        let folder = NSTemporaryDirectory() + "mg-preview-\(UUID().uuidString)"; defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for name in ["a.png", "a.txt"] { try Data(count: 9000).write(to: URL(fileURLWithPath: folder + "/" + name)) }
        // A size without any blocks is what a file kept only in iCloud looks like.
        try Data().write(to: URL(fileURLWithPath: folder + "/away.png"))
        #expect(truncate(folder + "/away.png", 1 << 20) == 0)
        #expect(Previews.wanted(folder + "/a.png") == .thumbnail && Previews.wanted(folder + "/a.txt") == .icon && Previews.wanted(folder) == .icon)
        #expect(Previews.wanted(folder + "/away.png") == nil && Previews.wanted(folder + "/gone.png") == nil)
    }
    @Test func aLoneSurvivorIsNoLongerADuplicate() {
        let r = Rules.without(result([item(1, "a", set: "s"), item(2, "b", set: "s"), item(3, "c")]), ids(2))
        #expect(r.items().map(\.name) == ["c"])
    }
    @Test func onlyAllowedPreselectedItemsStartTicked() {
        #expect(Rules.defaults(result([item(1, "a", selected: true), item(2, "b", selected: true, blocked: "x"), item(3, "c")])) == ids(1))
    }
    @Test func aCheckIsWholeOnlyWhenEveryPartLeftNothingOut() {
        #expect(Rules.isWhole([result(), result()]))
        for bad in [nil, result(limits: ["x"]), result(unread: true)] { #expect(!Rules.isWhole([result(), bad])) }
    }
    @Test func tidyOnlyWhenAllWasCheckedAndNothingWasFound() {
        #expect(Rules.verdict([result()], ready: 0, found: 0).headline == "Your Mac looks tidy")
        let cases: [([CareResult?], Int, Int)] = [([result()], 0, 3), ([result(), nil], 0, 0), ([result(limits: ["x"])], 0, 0), ([result()], 2, 2)]
        for (r, ready, found) in cases { #expect(Rules.verdict(r, ready: ready, found: found).headline != "Your Mac looks tidy") }
        #expect(Rules.verdict([result(), nil], ready: 2, found: 2).sub.contains("could not be fully checked"))
    }
    @Test func eachPathCountsOnceAndPlacesReadWell() {
        #expect(Rules.once([item(1, "a", path: "/a"), item(2, "a", path: "/a"), item(3, "b", path: "/b")]).count == 2)
        #expect(Rules.place("/Users/x/Downloads/Old/a") == "Downloads › Old")
        #expect(Rules.place("/Users/x/a") == "Home")
    }
    @MainActor @Test func anUnreadGroupIsNeverCalledEmpty() {
        #expect(CleanupPage.line(CareGroup(id: "g", title: "G", items: [], isUnread: true)) == "Could not be read")
        #expect(CleanupPage().summary(result(unread: true)).headline == "Nothing found in the folders that could be read")
        #expect(ProtectionPage().summary(result(unread: true)).headline == "Some browsing data could not be read")
        #expect(ProtectionPage().smart(result(unread: true), ticked: [])?.value == "Not fully checked")
    }
}
