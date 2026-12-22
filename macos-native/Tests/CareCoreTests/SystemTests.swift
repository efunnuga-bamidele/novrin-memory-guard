import Foundation
import Testing
@testable import CareCore

private let home = "/Users/x"

@Suite struct CloudFoldersTests {
    private func synced(_ home: String = home, _ answer: @escaping @Sendable (String, [String]) -> String?) async -> [String] {
        await CloudFolders.synced(home: home, run: ToolRunner { tool, arguments, _ in answer(tool, arguments) })
    }

    @Test func theSettingOrTheMarkIsEnoughAndNeitherMeansNotSynced() async throws {
        #expect(await synced { $0.contains("defaults") && $1[2] == "FXICloudDriveDesktop" ? "1\n" : nil } == ["\(home)/Desktop"])
        #expect(await synced { tool, _ in tool.contains("xattr") ? "com.apple.icloud.desktop\n" : "0\n" } == ["\(home)/Desktop", "\(home)/Documents"])
        #expect(await synced { _, _ in "" } == [])
        let real = try TempHome()
        #expect(await synced(real.path) { _, _ in nil } == [], "no such folder there, so nothing to be careful about")
        real.put("Desktop/a")
        #expect(await synced(real.path) { _, _ in nil } == [real.at("Desktop")], "nobody could say, so it is left alone")
    }
}

@Suite struct TrashCanTests {
    private func go(_ path: String, refuse: Bool = true, error: String? = nil, moved: Bool = false) async -> (ran: [[String]], why: String?) {
        let ran = Box<[[String]]>([])
        let can = TrashCan(home: home, move: { _ in if refuse { throw CocoaError(.fileWriteUnknown) } },
                           script: { arguments in ran.update { $0.append(arguments) }; return error }, isGone: { _ in moved && !ran.value.isEmpty })
        do { try await can.trash(path); return (ran.value, nil) } catch { return (ran.value, (error as? CareError)?.message ?? "raw") }
    }

    @Test func onlyARefusedAppGoesToFinderByArgumentAndCountsAsGoneOnlyWhenItIs() async throws {
        let app = "/Applications/A \"x\".app"
        let easy = await go(app, refuse: false)
        #expect(easy.ran.isEmpty && easy.why == nil)
        let asked = await go(app, moved: true)
        #expect(asked.why == nil)
        let arguments = try #require(asked.ran.first)
        #expect(arguments.last == app)
        #expect(!arguments.dropLast().joined().contains("A \"x\""))
        #expect(await go(app, error: "User canceled. (-128)").why?.contains("cancelled") == true)
        #expect(await go(app, error: "Not authorized (-1743)").why?.contains("Automation") == true)
        #expect(await go(app).why?.contains("did not allow") == true, "Finder said nothing, but the app is still there")
        #expect(await go("\(home)/Library/Containers/com.foo", moved: true).why == nil)
        for path in ["\(home)/Downloads/a", "\(home)/Library/Containers/com.foo/Data", "\(home)/Library/Preferences/a.plist", "/Users/y/Library/Containers/com.foo",
                     "/Applications/A.app/Contents/B.app", "/System/Applications/Mail.app"] {
            let out = await go(path)
            #expect(out.ran.isEmpty && out.why == "raw", "\(path)")
        }
    }
}

@Suite struct FileTreeTests {
    @Test(.disabled(if: getuid() == 0)) func walkDoesNotFollowLinksAndReportsWhatItCannotRead() throws {
        let home = try TempHome()
        home.put("a/f"); home.link("link", to: "/usr"); home.put("locked/x")
        home.setMode("locked", 0)
        defer { home.setMode("locked", 0o700) }
        var seen: [String] = [], bad: [String] = []
        try FileTree.walk(home.path, onError: { path, _ in bad.append(path) }) { seen.append($0.path); return .enter }
        #expect(seen.sorted() == ["a", "a/f", "link", "locked"].map(home.at))
        #expect(bad == [home.at("locked")])
    }

    @Test func aCancelledWalkGivesNoAnswer() async throws {
        let home = try TempHome()
        home.put("a")
        await #expect(throws: CancellationError.self) {
            try await Task { withUnsafeCurrentTask { $0?.cancel() }; return try FileTree.isVault(home.path) }.value
        }
    }
}

@Test func byteCountsReadAsTheyAlwaysDid() {
    let same = [0: "0 KB", 1: "1 KB", 1_500: "2 KB", 999_999: "1000 KB", 2_500_000: "3 MB", 1_250_000_000: "1.3 GB", 1_450_000_000: "1.4 GB"]
    for (bytes, text) in same { #expect(ByteText.short(bytes) == text) }
}
