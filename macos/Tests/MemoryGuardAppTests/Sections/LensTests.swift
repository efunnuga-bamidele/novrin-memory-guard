import Foundation
import Testing
@testable import CareCore
@testable import CareScanners
@testable import MemoryGuardApp

private func id(_ n: Int) -> ItemID { ItemID(number: n) }
private func item(_ n: Int, _ path: String, blocked: String? = nil) -> CareItem {
    CareItem(id: id(n), section: .lens, finding: FoundItem(path: path, name: (path as NSString).lastPathComponent, bytes: 10, mode: .trash, blocked: blocked))
}
private func node(_ path: String, _ bytes: Int, folder: Bool = true, _ children: [LensNode] = [], rest: Int = 0, count: Int = 0, unread: Bool = false, partial: Bool = false) -> LensNode {
    LensNode(path: path, name: (path as NSString).lastPathComponent, bytes: bytes, isDirectory: folder, children: children, rest: rest, restCount: count, isUnread: unread, isPartial: partial)
}

@Suite struct LensTests {
    // 1 is a folder, 2 is in it, 3 is in 2, 4 only starts with the same letters.
    private let index = LensIndex([item(1, "/h/a"), item(2, "/h/a/b"), item(3, "/h/a/b/c"), item(4, "/h/ab"), item(5, "/h/no", blocked: "Stays.")])

    @Test func bubblesAreWhereTheOldWindowPutThem() {
        let cases: [([Int], Double, Double, [[Double]])] = [
            ([400, 100], 600, 400, [[218.431373, 200, 156.862745], [460, 200, 78.431373]]),
            ([9000, 5200, 5200, 1300, 700, 0, 40], 640, 470, [[221.590933, 194.215278, 126.146556], [448.669487, 194.215278, 95.886136], [363.374384, 371.590933, 95.886136], [356.985505, 76.921491, 47.943068], [278.018322, 37.703525, 35.180594], [351.437138, 148.980963, 6.307328], [351.717309, 244.771163, 8.40977]]),
            ([5_000_000_000, 3_000_000_000, 3_000_000_000, 1_000_000_000, 1_000_000_000, 1_000_000_000, 200_000_000], 300, 600, [[160.494908, 250.016392, 72.186866], [160.494908, 381.006439, 55.915706], [57.359443, 330.772, 55.915706], [234.451865, 327.836415, 32.282948], [266.273315, 268.360769, 32.282948], [256.336614, 201.643311, 32.282948], [212.991844, 177.515229, 14.437373]])
        ]
        for (sizes, w, h, want) in cases {
            let got = Lens.layout(sizes, in: CGSize(width: w, height: h))
            #expect(got.count == want.count)
            for (a, b) in zip(got, want) { #expect(abs(a.x - b[0]) < 1e-5 && abs(a.y - b[1]) < 1e-5 && abs(a.r - b[2]) < 1e-5, "\(sizes)") }
        }
    }
    @Test func noTwoBubblesTouchAndAllAreInside() {
        for (w, h) in [(640.0, 470.0), (430, 330), (300, 600)] {
            for n in [1, 2, 12, 41] {
                for even in [true, false] {
                    var sizes = (0..<n).map { even ? 5_000_000_000 : Int(4e11 / pow(Double($0 + 1), 2.4)) }
                    if n > 2, !even { sizes[2] = 0 }
                    let c = Lens.layout(sizes, in: CGSize(width: w, height: h))
                    #expect(c == Lens.layout(sizes, in: CGSize(width: w, height: h)))
                    for (i, a) in c.enumerated() {
                        #expect(a.r > 0 && a.x - a.r >= -0.5 && a.x + a.r <= w + 0.5 && a.y - a.r >= -0.5 && a.y + a.r <= h + 0.5)
                        #expect(c.dropFirst(i + 1).allSatisfy { hypot(a.x - $0.x, a.y - $0.y) >= a.r + $0.r - 0.5 })
                    }
                }
            }
        }
        #expect(Lens.layout([], in: CGSize(width: 9, height: 9)).isEmpty && Lens.layout([5], in: .zero) == [Lens.Circle(x: 0, y: 0, r: 0)])
    }
    @Test func theZoomTurnsTheBubbleIntoTheMapAndBack() {
        let box = CGSize(width: 600, height: 400), spot = Lens.Circle(x: 400, y: 100, r: 50)
        #expect(Lens.Pose.near(spot, in: box) == Lens.Pose(scale: 4, x: -400, y: 400, opacity: 0))
        #expect(Lens.Pose.far(spot, in: box) == Lens.Pose(scale: 0.25, x: 100, y: -100, opacity: 0))
    }
    @Test func aFolderCoversWhatIsInItSoOnlyTheFolderIsSent() {
        #expect(Lens.topmost([id(2), id(1), id(3), id(4), id(99)], index) == [id(1), id(4)])
        #expect(Lens.tick([id(3), id(4)], id(1), on: true, index) == [id(4), id(1)])
        #expect(Lens.tick([id(1), id(4)], id(1), on: false, index) == [id(4)])
        #expect(Lens.cover("/h/a/b/c", ["/h/a"]) == "/h/a" && Lens.cover("/h/ab", ["/h/a"]) == nil && Lens.cover("/h/a", ["/h/a"]) == nil)
    }
    @Test func onlyWhatIsOfferedCanBeTicked() {
        let folder = node("/h", 100, [node("/h/a", 50, [node("/h/a/b", 20)]), node("/h/ab", 9), node("/h/no", 5), node("/h/new", 5)], rest: 31, count: 3)
        let entries = Lens.entries(of: folder, index)
        func marks(_ ticked: Set<ItemID>) -> [Lens.Mark] { entries.map { Lens.mark($0, ticked, Lens.paths(ticked, index)) } }
        #expect(marks([]).map(\.isFixed) == [false, false, true, true, true] && marks([])[2].why == "Stays.")
        #expect(marks([id(3)])[0] == Lens.Mark(isMixed: true, isFixed: false))
        let inside = Lens.entries(of: folder.children[0], index)[0]
        #expect(Lens.mark(inside, [id(1)], ["/h/a"]) == Lens.Mark(isOn: true, isFixed: true, why: "Included with a"))
    }
    @Test func theKindsAreToldApartAndAnUnreadFolderIsNeverEmpty() {
        let folder = node("/h", 100, [node("/h/a", 50, [node("/h/a/b", 1)], partial: true), node("/h/f", 9, folder: false), node("/h/.x", 5), node("/h/shut", 0, unread: true)], rest: 36, count: 3)
        let entries = Lens.entries(of: folder, index)
        #expect(entries.map(\.kind) == [.folder, .file, .hidden, .unread, .smaller] && entries.map(\.canOpen) == [true, false, false, false, false])
        #expect(entries[0].size == "1 KB+" && entries[3].size == "Not read" && entries[2].spoken == ".x, hidden folder, 1 KB")
        #expect(Lens.entries(of: node("/h", 4, rest: 4), index).isEmpty, "a remainder of no files is only the folder itself")
        #expect(Lens.note(node("/h", 0, unread: true)) == "Memory Guard could not read this folder." && Lens.note(node("/h", 0)) == "There is nothing here.")
        #expect(Lens.note(node("/h", 0, partial: true))?.contains("may be larger") == true && Lens.note(node("/h", 4, rest: 4, count: 1)) == nil)
    }
    @Test func theHeadlineSaysWhatIsUsedAndWhatIsFree() {
        func summary(unread: Bool = false, partial: Bool = false) -> Summary {
            Lens.summary(LensData(tree: node("/h", 3_100_000_000, unread: unread, partial: partial), disk: .init(total: 500_000_000_000, free: 200_000_000_000)))
        }
        #expect(summary() == Summary("Your home folder uses 3.1 GB", "200.0 GB free of 500.0 GB on this disk"))
        let nothing = LensData(tree: node("/h", 0, partial: true), disk: .init(total: 5, free: 2))
        #expect(Lens.summary(nothing).headline == "Your home folder could not be read", "not \"at least 0 KB\"")
        #expect(summary(partial: true).headline.contains("at least") && summary(unread: true).headline == "Your home folder could not be read" && Lens.summary(nil).headline == "Nothing was measured")
    }
    @MainActor @Test func comingBackReturnsToTheFolderAndANewScanStartsAtTheTop() {
        let place = LensPlace(), tree = node("/h", 9, [node("/h/a", 5)])
        var result = CareResult(groups: [CareGroup(id: "tree", title: "", items: [item(1, "/h/a"), item(4, "/h/ab")])], time: Date(timeIntervalSince1970: 1))
        #expect(place.trail(tree, result).count == 1 && place.index(result).byID.count == 2)
        place.trail.append(tree.children[0])
        result.groups[0].items.removeLast() // another section removed it
        #expect(place.trail(tree, result).count == 2 && place.index(result).byPath["/h/ab"] == nil)
        result.time = Date(timeIntervalSince1970: 2)
        #expect(place.trail(tree, result).map(\.path) == ["/h"])
    }
}
