import Testing
@testable import MemoryGuardApp

@Suite struct LookTests {
    private func names(_ count: Int, _ columns: Int, wide: Set<Int> = []) -> [Int] {
        Look.rows((0..<count).map { Tile(title: "\($0)", sub: "", isWide: wide.contains($0)) }, columns: columns).map(\.count)
    }
    private func result(unread: Bool, limits: [String] = []) -> CareResult {
        CareResult(groups: [CareGroup(id: "a", title: "A", items: [], isUnread: unread), CareGroup(id: "b", title: "B", items: [])], limits: limits)
    }

    @Test func tilesFillEveryRow() {
        #expect(names(5, 3) == [3, 2])
        #expect(names(7, 3) == [3, 2, 2])
        #expect(names(4, 3, wide: [0]) == [1, 3])
        #expect(names(2, 1) == [1, 1] && names(0, 3) == [])
    }
    @Test func aTileOverAnUnreadGroupIsMarked() {
        let mail = Tile(title: "A", sub: "", buttons: [.init(title: "Review", action: .review(["a"]))])
        let other = Tile(title: "B", sub: "", buttons: [.init(title: "Review", action: .review(["b"]))])
        #expect(Look.isUnread(mail, result(unread: true)) && !Look.isUnread(other, result(unread: true)) && !Look.isUnread(mail, result(unread: false)))
    }
    @Test func anUnreadGroupIsNeverCalledEmpty() {
        #expect(Look.emptyList(result(unread: true).group("a"), query: "") == "This could not be read, so it may not be empty.")
        #expect(Look.emptyList(result(unread: false).group("a"), query: " ") == "Nothing here.")
        #expect(Look.emptyList(result(unread: true).group("a"), query: "x") == "Nothing matches.")
    }
    @Test func whatCouldNotBeCheckedIsSaidEvenWithoutAReason() {
        #expect(Look.unchecked(result(unread: true)) == "Some folders could not be read")
        #expect(Look.unchecked(result(unread: false)) == nil)
        #expect(Look.unchecked(result(unread: false, limits: ["x", "y"])) == "2 areas could not be fully checked")
        #expect(Look.needsPrivacy(result(unread: true)) && Look.needsPrivacy(result(unread: false, limits: ["Allow Full Disk Access."])))
        #expect(!Look.needsPrivacy(result(unread: false, limits: ["Desktop could not be read."])))
    }
    @Test func theArrowKeysStayInTheList() {
        let rows = ["a", "b", "c"]
        #expect(Look.next(rows, after: nil, by: 1) == "a" && Look.next(rows, after: "gone", by: -1) == "c")
        #expect(Look.next(rows, after: "a", by: 1) == "b" && Look.next(rows, after: "c", by: 1) == "c" && Look.next(rows, after: "a", by: -1) == "a")
        #expect(Look.next([String](), after: "a", by: 1) == nil)
    }
}
