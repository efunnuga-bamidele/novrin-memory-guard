import CareCore
import Foundation
import Testing
@testable import CareScanners

private let megabyte = 1024 * 1024

@Suite struct LensTests {
    private func scan(_ home: TempHome, run: ToolRunner = ToolRunner { _, _, _ in "" }) async throws
        -> (tree: LensNode, disk: LensData.Disk, items: [FoundItem], limits: [String]) {
        let found = try await LensScanner().scan(ScanContext(home: home.path, now: Date(), run: run))
        let data = try #require(found.data as? LensData)
        #expect(found.groups.map(\.id) == ["tree"])
        return (data.tree, data.disk, found.groups[0].items, found.limits)
    }

    private func put(_ home: TempHome, _ rel: String, _ size: Int) { home.clutterPut(rel, clutterBlock(size)) }

    private func find(_ node: LensNode, _ name: String) -> LensNode? { ([node] + node.descendants).first { $0.name == name } }

    private func expectSums(_ tree: LensNode) {
        for node in [tree] + tree.descendants where node.isDirectory {
            #expect(node.bytes == node.rest + node.children.reduce(0) { $0 + $1.bytes }, "\(node.path)")
        }
    }

    @Test func theTreeAddsUpToTheDiskUseOfTheFolderHardLinksOnceLinksNotFollowed() async throws {
        let home = try TempHome()
        put(home, "Movies/a.mov", 3 * megabyte)
        #expect(link(home.at("Movies/a.mov"), home.at("Movies/again.mov")) == 0)
        put(home, ".hidden/x", 2 * megabyte)
        put(home, "Documents/one/two/three/four/five/six/deep", 2 * megabyte)
        put(home, "Documents/small", 9000)
        home.link("link", to: "/usr")
        let (tree, disk, items, _) = try await scan(home)
        #expect(tree.bytes == (try FileTree.size(of: home.path)))
        expectSums(tree)
        #expect(find(tree, ".hidden") != nil && find(tree, "four") != nil)
        #expect(find(tree, "five") == nil, "five levels at most")
        #expect(find(tree, "small") == nil)
        #expect(disk.total >= disk.free && disk.free > 0)
        #expect(Set(items.map(\.path)) == Set(tree.descendants.map(\.path)))
    }

    @Test func onlyWhatThePolicyAllowsCanBeTickedAndNothingIsPreselected() async throws {
        let home = try TempHome()
        for rel in ["Downloads/a.dmg", "Library/Keychains/k", ".ssh/id", "Pictures/Old/My.photoslibrary/originals/1", "Pictures/Trip/1.jpg"] {
            put(home, rel, 2 * megabyte)
        }
        let items = try await scan(home).items
        func at(_ rel: String) throws -> FoundItem { try #require(items.first { $0.path == home.at(rel) }, "\(rel)") }
        for item in items {
            #expect(!item.selected && item.mode == .trash)
            if let blocked = item.blocked { #expect(!blocked.isEmpty) }
            else { #expect(Policy.refusal(item.path!, mode: .trash, home: home.path) == nil) }
        }
        for rel in ["Downloads/a.dmg", "Pictures/Trip", "Pictures/Trip/1.jpg"] { #expect(try at(rel).blocked == nil, "\(rel)") }
        for rel in ["Downloads", "Library", ".ssh", "Pictures/Old/My.photoslibrary"] {
            #expect(try at(rel).blocked == Policy.refusal(home.at(rel), mode: .trash, home: home.path), "\(rel)")
        }
        #expect(try at("Library/Keychains").blocked == "Apps keep their data here. Use Junk Cleanup or Applications for this folder.")
        #expect(try at("Pictures/Old").blocked == "There is a photo or media library, or a cloud folder, inside.")
    }

    @Test func appDataBrowserProfilesInstalledAppsAndFoldersHoldingACloudFolderCannotBeTicked() async throws {
        let home = try TempHome()
        for rel in ["Library/Application Support/Google/Chrome/Default/Login Data", "Library/Application Support/Foo/a",
                    "Applications/Foo.app/Contents/a", "Work/Dropbox/a", "Work2/a"] { put(home, rel, 2 * megabyte) }
        let items = try await scan(home).items
        func at(_ rel: String) throws -> FoundItem { try #require(items.first { $0.path == home.at(rel) }, "\(rel)") }
        for item in items where item.path!.contains("/Library/") { #expect(item.blocked != nil, "\(item.path!)") }
        #expect(try at("Applications/Foo.app").blocked == "Use Applications to uninstall this.")
        for rel in ["Work", "Work/Dropbox"] { #expect(try at(rel).blocked != nil, "\(rel)") }
        #expect(try at("Work2").blocked == nil)
    }

    @Test(.disabled(if: getuid() == 0)) func aFolderThatCannotBeReadIsFlaggedAndNamedNeverShownAsEmpty() async throws {
        let home = try TempHome(), shut = ["locked", "Documents/part/shut"]
        put(home, "Documents/a", 2 * megabyte); put(home, "Documents/part/a", 2 * megabyte)
        for rel in shut { home.put("\(rel)/x"); home.setMode(rel, 0) }
        defer { shut.forEach { home.setMode($0, 0o700) } }
        let (tree, _, items, limits) = try await scan(home)
        #expect(find(tree, "locked")?.isUnread == true && find(tree, "shut")?.isUnread == true)
        #expect(find(tree, "Documents")?.isPartial == true && tree.isPartial)
        #expect(items.first { $0.name == "part" }?.blocked == "Memory Guard could not look inside all of it, so it stays where it is.")
        #expect(items.first { $0.name == "shut" }?.blocked == "Memory Guard could not look inside, so it stays where it is.")
        #expect(Set(limits) == Set(["Some of Documents", "locked"].map {
            "\($0) could not be read, so its size is not fully counted. Full Disk Access may let Memory Guard read it."
        }))
    }

    @Test func aFolderThatICloudKeepsInStepIsNamed() async throws {
        let home = try TempHome()
        let limits = try await scan(home, run: ToolRunner { _, arguments, _ in arguments.last == "FXICloudDriveDesktop" ? "1" : "" }).limits
        #expect(limits == ["Desktop is only shown, because iCloud keeps it in step with your other devices."])
    }

    @Test func aWideHomeStaysBoundedAndStillAddsUp() throws {
        let home = try TempHome()
        for i in 0..<12 { for j in 0..<12 { put(home, "d\(i)/f\(j)", 5000 * (1 + (i + j) % 4)) } }
        let tree = try LensTree(limits: .init(wide: 8, deep: 5, smallest: 1, nodes: 50)).grow(home.path)
        #expect(tree.descendants.count + 1 == 50)
        #expect(tree.children.count == 8)
        #expect(tree.bytes == (try FileTree.size(of: home.path)))
        expectSums(tree)
        let counted = ([tree] + tree.descendants).reduce(0) { $0 + $1.restCount }
        #expect(counted > 0)
        #expect(LensTree.Limits() == .init(wide: 40, deep: 5, smallest: 1_000_000, nodes: 6000))
    }

    @Test func foldersNestedAsDeepAsPathsAllowAreMeasured() async throws {
        let home = try TempHome(), levels = (Int(PATH_MAX) - home.path.utf8.count - 10) / 2
        put(home, Array(repeating: "a", count: levels).joined(separator: "/") + "/f", 2 * megabyte)
        let (tree, _, _, limits) = try await scan(home)
        #expect(tree.bytes == (try FileTree.size(of: home.path)))
        #expect(limits.isEmpty)
    }

    @Test func aCancelledScanThrows() async throws {
        let home = try TempHome()
        await #expect(throws: CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try LensTree().grow(home.path)
            }.value
        }
    }
}
