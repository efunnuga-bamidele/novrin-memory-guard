import CareCore
import Foundation

public struct AppUpdate: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// The app updates itself.
        case app
        case store
        /// Homebrew, with the command to paste into Terminal.
        case homebrew(command: String)
    }
    public let name: String
    /// Nil for something Homebrew installed that is not in the application folders.
    public let appID: String?
    public let from: String
    public let to: String
    public let source: Source

    public init(name: String, appID: String?, from: String, to: String, source: Source) {
        self.name = name
        self.appID = appID
        self.from = from
        self.to = to
        self.source = source
    }
}

public struct AppUpdateReport: Sendable, Equatable {
    public let updates: [AppUpdate]
    public let checked: Int
    /// Apps with no way to check and those whose check failed; neither is called up to date.
    public let unchecked: Int

    public init(updates: [AppUpdate], checked: Int, unchecked: Int) {
        self.updates = updates
        self.checked = checked
        self.unchecked = unchecked
    }
}

/// The argument of the action "checkUpdates": gets the report just before the action answers `.done`.
public struct AppUpdateReceiver: Sendable {
    let receive: @Sendable (AppUpdateReport) async -> Void
    public init(_ receive: @escaping @Sendable (AppUpdateReport) async -> Void) { self.receive = receive }
}

extension AppsScanner {
    /// "checkUpdates" with an `AppUpdateReceiver`, "openApp" with an app's id as a `String`, and "openStore".
    /// `open` opens an app bundle or a web address, and says whether that worked.
    public static func actions(run: ToolRunner, fetch: AppsFetcher = .live, resolve: AppsResolver = .live,
                               open: @escaping @Sendable (URL) async -> Bool) -> [String: CareAction] {
        AppsUpdates(run: run, web: AppsWeb(fetch: fetch, resolve: resolve), open: open).actions
    }
}

/// Looking for newer versions, only when the person asks. Memory Guard never downloads or installs an update: it says
/// what is available, and the app, the App Store or Homebrew does the updating.
struct AppsUpdates: Sendable {
    let run: ToolRunner
    let web: AppsWeb
    let open: @Sendable (URL) async -> Bool
    /// Nil for the usual application folders.
    var folders: [String]?
    var brews = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    var actions: [String: CareAction] {
        [
            "checkUpdates": { argument, context in
                guard let receiver = argument as? AppUpdateReceiver else { return .failed("checkUpdates needs an AppUpdateReceiver.") }
                await receiver.receive(try await check(home: context.home))
                return .done(nil)
            },
            "openApp": { argument, context in try await openApp(argument as? String, home: context.home) },
            "openStore": { _, _ in
                await open(URL(string: "macappstore://showUpdatesPage")!) ? .done(nil) : .failed("The App Store did not open.")
            },
        ]
    }

    private typealias App = AppsInventory.App

    private func installed(_ home: String) async throws -> [App] {
        try await AppsInventory(folders: folders ?? AppsInventory.defaultFolders(home: home)).apps.filter { !$0.isOffLimits }
    }

    /// Opens an installed app, so the person can update it from inside the app.
    private func openApp(_ id: String?, home: String) async throws -> ActionOutcome {
        guard let id, let app = try await installed(home).first(where: { $0.id == id }) else { return .failed("That app is no longer installed.") }
        return await open(URL(fileURLWithPath: app.path, isDirectory: true)) ? .done(nil) : .failed("\(app.name) did not open.")
    }

    /// Throws a `CareError` when nothing could be reached.
    func check(home: String) async throws -> AppUpdateReport {
        let apps = try await installed(home)
        let macOS = AppsText.trimmed(await run("/usr/bin/sw_vers", ["-productVersion"]) ?? "")
        let asked = apps.compactMap { app -> (app: App, isStore: Bool)? in
            let isStore = AppsText.exists(AppsText.path(app.path, "Contents/_MASReceipt/receipt"))
            return isStore || AppsWeb.safeURL(app.feed) != nil ? (app, isStore) : nil
        }
        let answers = try await appsConcurrentMap(asked, limit: 4) { _, one in
            one.isStore ? await fromStore(one.app, macOS) : await fromFeed(one.app, macOS)
        }
        var checked = Set(zip(asked, answers).filter { $0.1 != nil }.map(\.0.app.number)), updates: [AppUpdate] = []
        for case .newer(let update)? in answers { updates.append(update) }

        let casks = if let brew = brews.first(where: AppsText.exists) { await outdatedCasks(brew) } else { [Cask]() }
        try Task.checkCancellation()
        for cask in casks {
            let token = AppsText.parts(cask.token, by: "/").last!
            let app = apps.first { $0.names.contains { $0.split(whereSeparator: \.isWhitespace).joined(separator: "-") == token } }
            if let app {
                // The app's own feed knows better than Homebrew's record, which stays old when an app updates itself.
                if !checked.insert(app.number).inserted || AppsVersion.compare(app.version, cask.to) >= 0 { continue }
            }
            updates.append(AppUpdate(name: app?.name ?? cask.token, appID: app?.id, from: app?.version ?? cask.from, to: cask.to,
                                     source: .homebrew(command: "brew upgrade --cask \(cask.token)")))
        }
        if !asked.isEmpty, answers.allSatisfy({ $0 == nil }), casks.isEmpty {
            throw CareError("No update address could be reached. Check your connection and try again.")
        }
        return AppUpdateReport(updates: updates.sorted { $0.name.localizedCompare($1.name) == .orderedAscending },
                               checked: checked.count, unchecked: apps.count - checked.count)
    }

    // MARK: The three places a newer version can be found

    /// What one place said about one app. Nil in its stead when it could not be checked.
    private enum Finding: Sendable, Equatable {
        case current
        case newer(AppUpdate)
    }

    private func fromFeed(_ app: App, _ macOS: String) async -> Finding? {
        guard let build = app.build, AppsVersion(build) != nil, let version = app.version, let xml = await web.text(at: app.feed) else { return nil }
        switch AppsAppcast.newest(xml, macOS: macOS) {
        case nil: return nil
        case .nothing: return .current
        case .release(let newest, let short):
            if AppsVersion.compare(newest, build) <= 0 { return .current }
            let to = short ?? newest, isSame = to == version
            return .newer(AppUpdate(name: app.name, appID: app.id, from: isSame ? "\(version) (\(build))" : version,
                                    to: isSame ? "\(to) (\(newest))" : to, source: .app))
        }
    }

    private struct StoreAnswer: Decodable {
        struct Result: Decodable {
            let bundleId: String?
            let kind: String?
            let version: String?
            let minimumOsVersion: String?
        }
        let results: [Result]
    }

    private func fromStore(_ app: App, _ macOS: String) async -> Finding? {
        let id = app.id.addingPercentEncoding(withAllowedCharacters: Self.queryValue)!
        guard let text = await web.text(at: "https://itunes.apple.com/lookup?bundleId=\(id)&entity=desktopSoftware"),
              let answer = try? JSONDecoder().decode(StoreAnswer.self, from: Data(text.utf8)),
              let found = answer.results.first(where: { $0.bundleId == app.id && $0.kind == "mac-software" }),
              let to = found.version, AppsAppcast.version.matches(to), AppsVersion(to) != nil,
              let from = app.version, AppsVersion(from) != nil else { return nil }
        if AppsVersion.compare(to, from) <= 0 { return .current }
        if let least = found.minimumOsVersion, !least.isEmpty, AppsVersion(macOS) == nil || AppsVersion.compare(least, macOS) > 0 { return .current }
        return .newer(AppUpdate(name: app.name, appID: app.id, from: from, to: to, source: .store))
    }

    private struct Cask: Decodable {
        let token: String
        let from: String
        let to: String

        private enum Key: String, CodingKey { case name, installed_versions, current_version }

        /// Odd parts become empty text, so that one odd cask does not hide the others.
        init(from decoder: any Decoder) throws {
            let cask = try decoder.container(keyedBy: Key.self)
            func text(_ key: Key) -> String { (try? cask.decode(String.self, forKey: key)) ?? "" }
            func version(_ text: String) -> String { AppsText.parts(text, by: ",")[0] } // "1.4,77": its own number, then Homebrew's
            token = text(.name)
            from = version((try? cask.decode([String].self, forKey: .installed_versions))?.last ?? text(.installed_versions))
            to = version(text(.current_version))
        }
    }
    private struct Outdated: Decodable { let casks: [Cask] }

    /// Outdated Homebrew casks; none when Homebrew did not answer.
    private func outdatedCasks(_ brew: String) async -> [Cask] {
        guard let text = await run(brew, ["outdated", "--cask", "--json=v2"], timeout: .seconds(60)),
              let answer = try? JSONDecoder().decode(Outdated.self, from: Data(text.utf8)) else { return [] }
        return answer.casks.filter { Self.token.matches($0.token) && AppsAppcast.version.matches($0.from) && AppsAppcast.version.matches($0.to) }
    }

    private static let token = AppsPattern(#"^[a-z0-9][a-z0-9@+._-]*(/[a-z0-9][a-z0-9@+._-]*){0,2}\z"#)
    private static let queryValue = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
}
