import CareScanners
import Foundation
import Testing
@testable import CareCore

private let support = "Library/Application Support"
private let chrome = "\(support)/Google/Chrome", fox = "\(support)/Firefox/Profiles/a1.default-release"
private let keep = ["Login Data", "Bookmarks", "places.sqlite", "logins.json", "key4.db"]
private let offered = ["Default", "Profile 1"].flatMap { profile in Policy.chromiumFiles.map { "\(chrome)/\(profile)/\($0)" } }
    + Policy.chromiumBrowsers.dropFirst().map { "\(support)/\($0)/Default/History" } + Policy.safariFiles + Policy.firefoxFiles.map { "\(fox)/\($0)" }
private let full = offered + keep.flatMap { ["\(chrome)/Default/\($0)", "\(fox)/\($0)"] } + ["\(chrome)/System Profile/History", "Library/Safari/Bookmarks.plist"]

struct ProtectionRig {
    let home: TempHome

    init(_ files: [String] = []) throws {
        home = try TempHome()
        for file in files { home.put(file, String(repeating: "x", count: 5000)) }
    }

    var shield: String { home.at("Shield.app") }

    func scan(ps: String? = "") async throws -> ScanFindings {
        try await ProtectionScanner(shield: shield).scan(ScanContext(home: home.path, now: Date(), run: ToolRunner { _, _, _ in ps }))
    }
}

private extension ScanFindings {
    var all: [FoundItem] { groups.flatMap(\.items) }
    func items(_ id: String) -> [FoundItem] { groups.first { $0.id == id }!.items }
    var protection: ProtectionData { data as! ProtectionData }
}

@Suite struct ProtectionScannerTests {
    @Test func offersExactlyThePolicysFilesNoneTicked() async throws {
        let rig = try ProtectionRig(full), found = try await rig.scan()
        #expect(found.all.map { $0.path!.below(rig.home.path)! }.sorted() == offered.sorted())
        for item in found.all {
            #expect(Policy.refusal(item.path!, mode: item.mode, home: rig.home.path) == nil, "\(item.path!)")
            #expect(!item.selected && item.blocked == nil && item.mode == .delete && item.bytes > 0, "\(item.path!)")
        }
        #expect(found.items("cookies").allSatisfy { $0.kind == .cookies && $0.path!.pathComponents.last!.lowercased().contains("cookies") })
        #expect(found.items("history").allSatisfy { $0.kind == nil && $0.path!.pathComponents.last!.contains("History") })
        let names = found.items("history").map(\.name)
        for name in ["Google Chrome history", "Google Chrome (Profile 1) history (unfinished changes)", "Safari history (latest changes)",
                     "Safari history (helper file)"] { #expect(names.contains(name), "\(name)") }
        #expect(found.protection.permissions.map(\.id) == ["camera", "microphone", "screen", "location", "accessibility", "automation", "disk"])
    }

    @Test func savedPasswordsBookmarksAndFirefoxHistoryAreNeverOffered() async throws {
        let found = try await ProtectionRig(full).scan()
        for name in keep { #expect(!found.all.contains { $0.path!.pathComponents.last == name }, "\(name)") }
        #expect(!found.items("history").contains { $0.path!.contains("Firefox") })
    }

    @Test func anOpenBrowsersFilesWaitAndAnUnknownStateBlocksAll() async throws {
        let rig = try ProtectionRig(full)
        let found = try await rig.scan(ps: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n/Applications/Firefox.app/Contents/MacOS/firefox\n")
        for item in found.all {
            let path = item.path!
            #expect(item.blocked == (path.contains("Google/Chrome") ? "Quit Google Chrome first." : path.contains("Firefox") ? "Quit Firefox first." : nil), "\(path)")
        }
        #expect(try await rig.scan(ps: nil).all.allSatisfy { $0.blocked?.contains("could not check") == true })
    }

    @Test(.disabled(if: getuid() == 0)) func foldersThatCannotBeReadAreNamed() async throws {
        let rig = try ProtectionRig(full), shut = ["Library/Safari", "\(chrome)/Default", "\(support)/Vivaldi"]
        for path in shut { rig.home.setMode(path, 0) }
        defer { for path in shut { rig.home.setMode(path, 0o700) } }
        let found = try await rig.scan()
        for name in ["Safari", "Google Chrome", "Vivaldi"] {
            #expect(found.limits.contains { $0.hasPrefix("The \(name) ") && $0.contains("Full Disk Access") }, "\(name)")
        }
        #expect(found.protection.unread == ["history", "cookies"])
        let bare = try ProtectionRig(["Library/Safari/History.db"])
        bare.home.setMode("Library/Safari", 0)
        defer { bare.home.setMode("Library/Safari", 0o700) }
        let none = try await bare.scan()
        #expect(none.limits.count == 1 && none.all.isEmpty && none.protection.unread == ["history"])
    }

    @Test func opensShieldOrItsDownloadPageWhenItIsMissing() async throws {
        let rig = try ProtectionRig(), ran = Box<[[String]]>([]), opened = Box<[String]>([]), answer = Box<String?>("")
        let actions = ProtectionScanner.actions(run: ToolRunner { tool, arguments, _ in ran.update { $0.append([tool] + arguments) }; return answer.value },
                                                openURL: { url in opened.update { $0.append(url.absoluteString) } }, shield: rig.shield)
        let open = try #require(actions["openShield"]), context = ActionContext(home: rig.home.path, confirm: { _ in false }, item: { _ in nil })
        #expect(try await open(nil, context) == .done("Novrin Shield is not installed. Its download page is open in your browser."))
        #expect(ran.value.isEmpty && opened.value == ["https://github.com/efunnuga-bamidele/novrin-shield/releases/latest"])
        #expect(try await rig.scan().protection.shield .isInstalled == false)
        rig.home.put("Shield.app/x")
        #expect(try await open(nil, context) == .done("Novrin Shield is open. Start the malware scan there."))
        #expect(ran.value == [["/usr/bin/open", "-a", rig.shield]] && opened.value.count == 1)
        answer.value = nil
        #expect(try await open(nil, context) == .failed("Novrin Shield did not open."))
        #expect(try await rig.scan().protection.shield.isInstalled)
    }
}
