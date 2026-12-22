import CareCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CareScanners

@Suite struct ClutterTests {
    // MARK: Duplicates

    @Test func threeCopiesAreOneSetWithTheOriginalFirstAndSameSizeHeadAndTailAloneIsNotACopy() async throws {
        let home = try TempHome()
        home.clutterPut("Downloads/film.mov", clutterBlock(1_200_000), clutterDate("2020-01-01T00:00:00Z"))
        home.clutterPut("Documents/film copy.mov", clutterBlock(1_200_000), clutterDate("2021-01-01T00:00:00Z"))
        home.clutterPut("Documents/film.mov", clutterBlock(1_200_000), clutterDate("2023-01-01T00:00:00Z"))
        var odd = clutterBlock(1_200_000)
        odd[600_000] = 9
        home.clutterPut("Documents/odd.mov", odd)
        home.clutterPut("Documents/small a", clutterBlock(900_000))
        home.clutterPut("Documents/small b", clutterBlock(900_000))
        let list = try await home.clutterScan().clutterItems("duplicates")
        #expect(list.map { "\($0.detail!)/\($0.name)" } == ["Documents/film.mov", "Documents/film copy.mov", "Downloads/film.mov"])
        #expect(Set(list.map(\.set)).count == 1)
        #expect(try #require(list.first?.set).wholeMatch(of: /[0-9a-f]{64}/) != nil)
    }

    @Test func oneFileUnderTwoNamesIsNotACopy() async throws {
        let home = try TempHome()
        home.clutterPut("Documents/a.bin", clutterBlock(1_500_000))
        #expect(link(home.at("Documents/a.bin"), home.at("Documents/b.bin")) == 0)
        #expect(try await home.clutterScan().clutterItems("duplicates").isEmpty)
        home.clutterPut("Documents/c.bin", clutterBlock(1_500_000))
        #expect(try await home.clutterScan().clutterItems("duplicates").count == 2, "a real copy pairs with only one of the two names")
    }

    @Test func aFileThatChangesWhileItIsReadHasNoHash() throws {
        let home = try TempHome(), reader = ClutterReader()
        home.clutterPut("a", clutterBlock(3 << 20), clutterDate("2020-01-01T00:00:00Z"))
        let file = try home.clutterFile("a")
        #expect(try reader.whole(file) != nil)
        var steps = 0
        #expect(try reader.whole(file) { _ in steps += 1; if steps == 1 { home.clutterTouch("a", Date()) } } == nil)
        #expect(steps == 3, "it was read to its end, and only then found to have changed")
        #expect(try reader.whole(file) == nil, "changed since the scan saw it")
    }

    @Test(.disabled(if: getuid() == 0)) func aFileThatMayNotBeOpenedIsCounted() async throws {
        let home = try TempHome()
        for name in ["a", "b"] { home.clutterPut("Documents/\(name).bin", clutterBlock(1_100_000)) }
        home.setMode("Documents/a.bin", 0)
        let found = try await home.clutterScan()
        #expect(try found.clutterItems("duplicates").isEmpty)
        #expect(found.limits.contains { $0.hasPrefix("1 file could not be opened to look for copies.") })
    }

    // MARK: Where it looks

    @Test func skipsDotFoldersProjectsPackagesCloudFoldersLinksAndFilesThatAreNotOnThisMac() async throws {
        let home = try TempHome(), data = clutterBlock(1_300_000)
        home.clutterPut("Documents/seen.bin", data)
        for rel in [".secret/a.bin", "Documents/.hidden/a.bin", "Documents/.a.bin", "Documents/app/src/a.bin", "Documents/node_modules/a.bin",
                    "Library/a.bin", "Applications/a.bin", "Pictures/Photos Library.photoslibrary/a.bin", "Documents/Letter.pages/a.bin",
                    "Downloads/X.app/a.bin", "Code/a.bin", "Dropbox/a.bin"] { home.clutterPut(rel, data) }
        for project in ["Documents/app", "Code"] { home.put("\(project)/.git/HEAD") }
        home.link("Documents/link.bin", to: home.at("Documents/seen.bin"))
        home.link("Movies", to: home.at("Library"))
        home.clutterPutAway("Documents/away.bin", 1_300_000)
        home.clutterPutAway("Documents/away2.bin", 1_300_000)
        let found = try await home.clutterScan()
        #expect(try found.clutterItems("duplicates").isEmpty)
        for name in ["Code", "Dropbox", "Movies"] { #expect(found.limits.contains { $0.hasPrefix("\(name) ") }, "\(name)") }
        home.clutterPut("Projects/seen too.bin", data)
        #expect(try await home.clutterScan().clutterNames("duplicates") == ["seen too.bin", "seen.bin"], "other top-level folders are searched")
    }

    @Test func aFileTakenOffThisMacAfterItWasFoundIsNotOpened() throws {
        let home = try TempHome()
        home.clutterPutAway("away.jpg", 90_000)
        let file = try home.clutterFile("away.jpg")
        #expect(!file.isFresh)
        #expect(try ClutterReader().whole(file) == nil)
    }

    @Test func aFolderThatICloudKeepsInStepIsNamedAndNotSearched() async throws {
        let home = try TempHome()
        for name in ["a", "b"] { home.clutterPut("Documents/\(name).bin", clutterBlock(1_100_000)) }
        let found = try await home.clutterScan(run: ToolRunner { _, arguments, _ in arguments.last == "FXICloudDriveDocuments" ? "1\n" : "" })
        #expect(try found.clutterItems("duplicates").isEmpty)
        #expect(found.limits == ["Documents was not searched, because iCloud keeps it in step: removing a file there removes it from your other devices."])
    }

    @Test func aNameThatStartsWithACombiningAccentKeepsItsFolder() async throws {
        let home = try TempHome()
        for folder in ["Documents", "Downloads"] { home.clutterPut("\(folder)/\u{301}x/\u{301}a.bin", clutterBlock(1_100_000)) }
        let list = try await home.clutterScan().clutterItems("duplicates")
        #expect(list.map(\.detail) == ["Documents › \u{301}x", "Downloads › \u{301}x"])
    }

    // MARK: Similar photos

    @Test func nearIdenticalPhotosTakenTogetherFormASetAndPlainDistantOrIdenticalOnesDoNot() async throws {
        let home = try TempHome(), start = clutterDate("2024-05-01T10:00:00Z")
        var shots: [String: [UInt8]] = [:]
        func shot(_ name: String, _ thumbnail: [UInt8], _ minutes: Double, _ data: Data? = nil) {
            shots[home.clutterPut("Pictures/\(name)", data ?? clutterBlock(60_000) + Data(name.utf8), start + minutes * 60)] = thumbnail
        }
        shot("one.jpg", clutterGrey(), 0)
        shot("two.jpg", clutterGrey([1, 9]), 5, clutterBlock(90_000, 7))
        shot("same.jpg", clutterGrey(), 6, clutterBlock(60_000) + Data("one.jpg".utf8))
        shot("later.jpg", clutterGrey(), 200)
        shot("flat1.png", [UInt8](repeating: 200, count: 72), 0)
        shot("flat2.png", [UInt8](repeating: 201, count: 72), 1)
        shot("tiny.jpg", clutterGrey(), 2, clutterBlock(40_000))
        let away = home.clutterPutAway("Pictures/away.jpg", 90_000), known = shots
        let found = try await home.clutterScan(thumbnail: { path in
            #expect(path != away, "opening it would download it")
            return known[path]
        })
        #expect(found.limits == [])
        let similar = try found.clutterItems("similar")
        #expect(similar.map(\.set) == ["p1", "p1"], "the service treats sets with these names as merely similar")
        #expect(similar.first?.name == "two.jpg", "the largest file comes first")
        #expect(try #require(found.groups.first { $0.id == "similar" }?.note).contains("Photos library are not looked at"))
    }

    @Test func setsDoNotChainWhicheverPhotoCameFirst() throws {
        let a = try #require(SimilarPhotos.hash(clutterGrey())), b = try #require(SimilarPhotos.hash(clutterGrey([0, 8, 16, 24, 32])))
        let c = try #require(SimilarPhotos.hash(clutterGrey([0, 8, 16, 24, 32, 40, 48, 56, 2, 10])))
        for order in [[a, b, c], [b, a, c], [c, b, a]] {
            let sets = SimilarPhotos.group(order.enumerated().map { .init(hash: $1, file: fake($0)) })
            #expect(sets.count == 1)
            #expect(!sets.contains { set in set.contains { $0.hash == a } && set.contains { $0.hash == c } })
        }
    }

    @Test func atMost8PreviewsAtOnceOnlyTheNewest4000AndAFailedPreviewIsReported() async throws {
        struct Count { var now = 0, most = 0, asked = Set<String>() }
        let count = Box(Count())
        let result = try await SimilarPhotos.find((0..<4005).map(fake), known: [:], reader: ClutterReader(), thumbnail: { path in
            count.update { $0.now += 1; $0.most = max($0.most, $0.now); $0.asked.insert(path) }
            try? await Task.sleep(for: .microseconds(200))
            count.update { $0.now -= 1 }
            return nil
        }, isFresh: { _ in true }, progress: { _, _ in })
        #expect(count.value.most == 8)
        #expect(count.value.asked.count == 4000)
        #expect(!count.value.asked.contains("/4") && count.value.asked.contains("/5"))
        #expect(result.skipped == 5 && result.failed == 4000)
    }

    private func fake(_ n: Int) -> ClutterFile {
        let date = Date(timeIntervalSince1970: Double(n) / 1000)
        return ClutterFile(path: "/\(n)", name: "\(n).jpg", size: 60_000, bytes: 60_000, inode: ino_t(n), device: 1, modified: date, born: date, opened: date)
    }

    @Test func aPreviewIsNineByEightGreyBytesFromTheTopLeft() async throws {
        let home = try TempHome(), path = home.put("p.png", "")
        let canvas = try #require(CGContext(data: nil, width: 180, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        canvas.fill([CGRect(x: 0, y: 80, width: 90, height: 80)]) // the top left quarter; the rest stays black
        let image = try #require(canvas.makeImage())
        let file = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, image, nil)
        #expect(CGImageDestinationFinalize(file))
        for grey in [PictureThumbnail.grey(image), await PictureThumbnail.grey(path)] {
            let grey = try #require(grey)
            #expect(grey.count == 72)
            #expect(grey[0] > 200 && grey[8] < 50 && grey[63] < 50 && grey[71] < 50)
        }
        #expect(await PictureThumbnail.grey(home.at("missing.png")) == nil)
    }

    // MARK: Large files and downloads

    @Test func largeFilesHaveAKindAFolderAndWhenMacOSSaysTheyWereLastOpened() async throws {
        let home = try TempHome()
        home.clutterPut("Movies/trip/film.mp4", clutterBlock(51_000_000))
        home.clutterPut("Documents/disk.dmg", clutterBlock(50_000_000, 2))
        home.clutterPut("Documents/less.zip", clutterBlock(49_000_000, 3))
        let list = try await home.clutterScan(run: ToolRunner { tool, arguments, _ in
            guard tool.contains("mdls") else { return "" }
            return arguments.dropFirst(3).map { $0.hasSuffix(".mp4") ? "2022-03-04 05:06:07 +0000" : "(null)" }.joined(separator: "\0")
        }).clutterItems("large")
        #expect(list.map { [$0.name, $0.kind!.rawValue, $0.detail!] } == [["film.mp4", "Movies", "Movies › trip"], ["disk.dmg", "Disk images", "Documents"]])
        #expect(list[0].date == clutterDate("2022-03-04T05:06:07Z"))
        #expect(abs(try #require(list[1].date).timeIntervalSinceNow) < clutterDay)
    }

    @Test func downloadsAreOnlyWhatHasBeenThereUntouchedFor30DaysNeverAFolderHoldingAProjectOrALibrary() async throws {
        let home = try TempHome()
        for rel in ["setup.dmg", "pack/a/b.txt", "work/repo/.git/HEAD", "old/Pics.photoslibrary/x", ".hidden"] { home.put("Downloads/\(rel)") }
        home.put("Downloads/empty", "")
        home.put("Documents/other.txt")
        home.link("Downloads/link", to: "/usr")
        home.clutterPut("Downloads/unzipped.txt", clutterBlock(1), clutterDate("2015-01-01T00:00:00Z"))
        #expect(try await home.clutterScan().clutterNames("downloads") == [], "a new arrival with an old date is not old")
        let later = try await home.clutterScan(now: Date() + 31 * clutterDay)
        #expect(try later.clutterNames("downloads") == ["pack", "setup.dmg", "unzipped.txt"])
        #expect(try later.clutterItems("downloads").allSatisfy { $0.bytes > 0 && $0.date != nil })
        let soon = Date() + 40 * clutterDay
        home.clutterTouch("Downloads/pack/a/b.txt", soon - clutterDay)
        #expect(try await !home.clutterScan(now: soon).clutterNames("downloads").contains("pack"), "a recent change deep inside keeps the folder")
    }

    // MARK: The whole scan

    @Test func smartLooksOnlyInDownloadsForCopiesFrom100KBAndOldItems() async throws {
        let home = try TempHome(), previews = Box(0)
        for name in ["a", "b"] {
            home.clutterPut("Downloads/\(name).zip", clutterBlock(120_000))
            home.clutterPut("Documents/\(name).mov", clutterBlock(2_000_000))
        }
        let found = try await home.clutterScan(smart: true, thumbnail: { _ in previews.update { $0 += 1 }; return nil })
        #expect(found.groups.map(\.id) == ["duplicates", "downloads"])
        #expect(try found.clutterNames("duplicates") == ["a.zip", "b.zip"])
        #expect(previews.value == 0)
        #expect((found.data as? ClutterData)?.smart == true)
    }

    @Test func everyItemOfAFullScanMayGoToTheTrashAndNoneIsPreselected() async throws {
        let home = try TempHome()
        var thumbnails: [String: [UInt8]] = [:]
        for folder in ["Desktop", "Documents", "Downloads", "Pictures", "Public", "Things"] {
            home.clutterPut("\(folder)/copy.bin", clutterBlock(1_100_000))
            home.clutterPut("\(folder)/big-\(folder).iso", clutterBlock(50_000_000, UInt8(folder.count)))
            thumbnails[home.clutterPut("\(folder)/pic.jpg", clutterBlock(70_000) + Data(folder.utf8))] = clutterGrey([folder.count])
        }
        let known = thumbnails
        let found = try await home.clutterScan(now: Date() + 31 * clutterDay, thumbnail: { known[$0] })
        #expect(found.groups.map(\.id) == ["duplicates", "similar", "large", "downloads"])
        for group in found.groups {
            #expect(group.items.count > 1, "\(group.id)")
            for item in group.items {
                #expect(Policy.refusal(try #require(item.path), mode: .trash, home: home.path) == nil)
                #expect(item.mode == .trash && !item.selected)
            }
        }
        let copies = Set(try found.clutterItems("duplicates").map(\.set))
        #expect(try found.clutterItems("similar").allSatisfy { !copies.contains($0.set) })
    }

    @Test(.disabled(if: getuid() == 0)) func aFolderThatCannotBeReadIsNamedWithWhereToAllowIt() async throws {
        let home = try TempHome(), locked = ["Documents/locked", "Downloads/mix/locked"]
        home.clutterPut("Documents/locked/a.bin", clutterBlock(1_100_000))
        for rel in ["mix/locked/b", "mix/open", "c"] { home.put("Downloads/\(rel)") }
        locked.forEach { home.setMode($0, 0) }
        defer { locked.forEach { home.setMode($0, 0o700) } }
        let found = try await home.clutterScan(now: Date() + 31 * clutterDay)
        for folder in locked { #expect(found.limits.filter { $0.contains("“\(folder)”") }.count == 1, "\(folder)") }
        #expect(try #require(found.limits.first).contains(/Files and Folders.*Full Disk Access/))
        #expect(try found.clutterNames("downloads") == ["c"], "a folder that cannot be looked through is not offered")
    }

    @Test(arguments: ["Comparing", "Looking at", "Checking"])
    func aFileDeletedOrChangedOnTheWayIsLeftOutNotFatal(stage: String) async throws {
        let home = try TempHome(), isHit = Box(false)
        var thumbnails: [String: [UInt8]] = [:]
        for name in ["a", "b", "c", "d"] { home.clutterPut("Documents/\(name).bin", clutterBlock(1_100_000)) }
        for name in ["e", "f", "g"] { thumbnails[home.clutterPut("Pictures/\(name).jpg", clutterBlock(70_000) + Data(name.utf8))] = clutterGrey() }
        home.put("Downloads/z")
        let known = thumbnails
        let found = try await home.clutterScan(thumbnail: { access($0, F_OK) == 0 ? known[$0] : nil }, progress: { text in
            guard text.hasPrefix(stage), isHit.update({ let first = !$0; $0 = true; return first }) else { return }
            home.remove("Documents/a.bin")
            home.clutterAppend("Documents/b.bin", "more")
            home.remove("Pictures/e.jpg")
        })
        #expect(isHit.value)
        #expect(try found.clutterNames("duplicates") == ["c.bin", "d.bin"])
        #expect(try found.clutterNames("similar") == ["f.jpg", "g.jpg"])
    }

    @Test(arguments: ["Searching", "Comparing", "Looking at", "Checking"])
    func aCancelledScanThrows(stage: String) async throws {
        let home = try TempHome()
        for name in ["a", "b"] {
            home.clutterPut("Documents/\(name).bin", clutterBlock(1_100_000))
            home.clutterPut("Pictures/\(name).jpg", clutterBlock(70_000) + Data(name.utf8))
            home.put("Downloads/\(name)")
        }
        await #expect(throws: CancellationError.self) {
            try await Task {
                try await home.clutterScan(progress: { text in
                    if text.hasPrefix(stage) { withUnsafeCurrentTask { $0?.cancel() } }
                })
            }.value
        }
    }
}
