import Foundation
import System
import Testing
@testable import CareCore

/// A made-up home folder in the temporary directory, removed when the test ends.
final class TempHome: Sendable {
    let path: String

    init() throws {
        let made = NSTemporaryDirectory() + "mg-care-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        let real = try #require(realpath(made, nil))
        defer { free(real) }
        path = String(cString: real)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func at(_ rel: String) -> String { path + "/" + rel }
    func exists(_ rel: String) -> Bool { (try? FileStat(at: at(rel))) != nil }
    func remove(_ rel: String) { try! FileManager.default.removeItem(atPath: at(rel)) }
    func move(_ from: String, _ to: String) { try! FileManager.default.moveItem(atPath: at(from), toPath: at(to)) }
    func link(_ rel: String, to target: String) { try! FileManager.default.createSymbolicLink(atPath: at(rel), withDestinationPath: target) }
    func setMode(_ rel: String, _ mode: mode_t) { #expect(chmod(at(rel), mode) == 0) }

    @discardableResult func put(_ rel: String, _ text: String = "x") -> String {
        let file = URL(fileURLWithPath: at(rel))
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: file)
        return file.path
    }
}

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func update<T>(_ change: (inout Value) -> T) -> T { lock.withLock { change(&stored) } }
}

struct FakeScanner: SectionScanner {
    let body: @Sendable (ScanContext) async throws -> ScanFindings
    func scan(_ context: ScanContext) async throws -> ScanFindings { try await body(context) }
}

/// A service over a made-up home, whose Trash only records what it was given.
final class Rig: Sendable {
    let home: TempHome
    let trashed = Box<[String]>([])
    let asked = Box<[ConfirmPrompt]>([])
    let logged = Box<[String]>([])
    let answer: Box<@Sendable () async -> Bool>
    let service: CareService

    init(answer: @escaping @Sendable () async -> Bool = { true }, openApps: @escaping @Sendable () async -> Set<String>? = { nil },
         openOwners: @escaping @Sendable () async -> (@Sendable (String) -> Bool)? = { nil },
         synced: @escaping @Sendable (TempHome) -> [String] = { _ in [] }, refuse: @escaping @Sendable (String) -> Bool = { _ in false },
         scan: @escaping @Sendable (TempHome, CareSection) async throws -> [ItemGroup<FoundItem>]) throws {
        let home = try TempHome(), trashed = trashed, asked = asked, logged = logged, answer = Box(answer)
        self.home = home
        self.answer = answer
        let deps = CareDependencies(home: home.path, run: ToolRunner { _, _, _ in nil }, trash: { path in
            if refuse(path) { throw Errno.notPermitted }
            trashed.update { $0.append(path) }
            try FileManager.default.removeItem(atPath: path)
        }, confirm: { question in
            asked.update { $0.append(question) }
            return await answer.value()
        }, openApps: openApps, syncedFolders: { synced(home) }, openOwners: openOwners, log: { text, bytes in logged.update { $0.append("\(text) \(bytes)") } })
        let scanners = CareSection.allCases.map { section in
            (section, FakeScanner { _ in ScanFindings(groups: try await scan(home, section), limits: ["Desktop could not be read."]) })
        }
        service = CareService(deps, scanners: Dictionary(uniqueKeysWithValues: scanners))
    }

    func groups(_ section: CareSection = .clutter) async throws -> [ItemGroup<CareItem>] {
        guard case .found(let listing) = await service.scan(section) else { throw CareError("The scan found nothing.") }
        return listing.groups
    }

    func items(_ section: CareSection = .clutter) async throws -> [CareItem] { try await groups(section).flatMap(\.items) }

    func remove(_ items: [CareItem]) async throws -> RemovalReport {
        guard case .finished(let report) = await service.remove(items.map(\.id)) else { throw CareError("Nothing was removed.") }
        return report
    }
}

func one(_ items: [FoundItem]) -> [ItemGroup<FoundItem>] { [ItemGroup(id: "g", title: "G", items: items)] }

func row(_ path: String, _ bytes: Int = 1, _ mode: RemovalMode = .trash, selected: Bool = false, set: String? = nil,
         kind: ItemKind? = nil, quit: String? = nil, app: String? = nil) -> FoundItem {
    FoundItem(path: path, name: path.pathComponents.last!, bytes: bytes, mode: mode, selected: selected, set: set, kind: kind, quit: quit, appID: app)
}
