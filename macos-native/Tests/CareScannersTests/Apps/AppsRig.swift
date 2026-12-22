@testable import CareCore
import Foundation
import Testing
@testable import CareScanners

let appsNow = Date(timeIntervalSince1970: 1_797_897_600) // 22 December 2026
let appsOld = appsNow.addingTimeInterval(-90 * 86400), appsRecent = appsNow.addingTimeInterval(-5 * 86400)

/// A made-up home with made-up apps, and stand-ins for the tools.
final class AppsRig: Sendable {
    typealias Tool = @Sendable (_ tool: String, _ arguments: [String]) -> String??
    let home: TempHome
    let calls = Box<[[String]]>([])
    let opened = Box<[URL]>([])
    let run: ToolRunner
    var folders: [String] { [home.at("Applications")] }

    /// `extra` answers first; nil leaves the call to the stand-ins.
    init(ps: String? = "", mdfind: @escaping @Sendable (String) -> String? = { _ in "" }, extra: @escaping Tool = { _, _ in nil }) throws {
        let home = try TempHome(), calls = calls
        self.home = home
        run = ToolRunner { tool, arguments, _ in
            calls.update { $0.append([tool] + arguments) }
            if let answer = extra(tool, arguments) { return answer }
            switch tool {
            case "/bin/ps": return ps?.replacingOccurrences(of: "~", with: home.path)
            case "/usr/bin/mdls": return "2026-01-02 10:00:00 +0000"
            case "/usr/bin/sw_vers": return "15.2\n"
            case "/usr/bin/mdfind": return arguments[0].contains("com.apple.finder") ? "/System/Library/CoreServices/Finder.app\n" : mdfind(arguments[0])
            case "/usr/bin/codesign": return "<plist></plist>"
            default: Issue.record("unexpected tool \(tool)"); return nil
            }
        }
    }

    @discardableResult func put(_ rel: String, _ text: String = "x", at date: Date = appsOld) -> String { put(rel, Data(text.utf8), at: date) }

    @discardableResult func put(_ rel: String, _ data: Data, at date: Date = appsOld) -> String {
        let path = home.put(rel)
        try! data.write(to: URL(fileURLWithPath: path))
        var at = rel
        while !at.isEmpty { age(at, date); at = at.contains("/") ? String(at[..<at.lastIndex(of: "/")!]) : "" }
        return path
    }

    func age(_ rel: String, _ date: Date) {
        let time = timeval(tv_sec: Int(date.timeIntervalSince1970), tv_usec: 0)
        #expect(utimes(home.at(rel), [time, time]) == 0)
    }

    func plist(_ rel: String, _ info: [String: Any]) {
        put(rel, try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
    }

    func app(_ name: String, _ id: String, _ info: [String: Any] = [:]) {
        let usual: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": "1.0", "CFBundleVersion": "100"]
        plist("Applications/\(name).app/Contents/Info.plist", usual.merging(info) { $1 })
    }

    func scan() async throws -> AppsFound {
        AppsFound(try await AppsScanner(folders: folders).scan(ScanContext(home: home.path, now: appsNow, run: run)), home)
    }

    func updates(brews: [String] = [], fetch: @escaping @Sendable (String) throws -> String = { _ in throw URLError(.notConnectedToInternet) }) -> AppsUpdates {
        let opened = opened, fetcher = AppsFetcher { .text(try fetch($0.url!.absoluteString)) }
        return AppsUpdates(run: run, web: AppsWeb(fetch: fetcher, resolve: AppsResolver { _ in [] }),
                           open: { url in opened.update { $0.append(url) }; return true }, folders: folders, brews: brews)
    }

    var context: ActionContext { ActionContext(home: home.path, confirm: { _ in true }, item: { _ in nil }) }
}

struct AppsFound {
    let findings: ScanFindings
    let library: String
    init(_ findings: ScanFindings, _ home: TempHome) { self.findings = findings; library = home.at("Library/") }

    func group(_ id: String) -> [FoundItem] { findings.groups.first { $0.id == id }!.items }
    var uninstall: [FoundItem] { group("uninstall") }
    var leftovers: [FoundItem] { group("leftovers") }
    var left: [String] { names(leftovers) }
    var limits: String { findings.limits.joined(separator: "\n") }
    var apps: [AppsData.App] { (findings.data as! AppsData).apps }
    func data(_ id: String) -> [String] { names(uninstall.filter { $0.kind == "App data" && $0.appID == id }) }
    private func names(_ items: [FoundItem]) -> [String] { items.map { String($0.path!.dropFirst(library.count)) }.sorted() }
}

extension AppsFetcher.Answer {
    static func text(_ text: String) -> Self { chunks([Data(text.utf8)]) }
    static func chunks(_ chunks: [Data]) -> Self {
        Self(status: 200, body: AsyncThrowingStream { stream in chunks.forEach { stream.yield($0) }; stream.finish() })
    }
    static func redirect(_ to: String) -> Self { Self(status: 302, location: to, body: AsyncThrowingStream { $0.finish() }) }
}
