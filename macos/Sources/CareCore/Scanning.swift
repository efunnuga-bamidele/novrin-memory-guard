import Foundation

public enum CareSection: String, Sendable, CaseIterable {
    case cleanup, protection, performance, apps, clutter, lens
}

/// What sort of thing an item is, as shown in the list. The named ones change how an item is removed.
public struct ItemKind: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    /// An installed app. With an `appID` it goes before its data, and its data stays when it could not go.
    public static let app: ItemKind = "App"
    public static let cookies: ItemKind = "cookies"
}

/// One thing a scanner found.
public struct FoundItem: Sendable {
    /// Nil for something that is only shown; then `blocked` is "".
    public var path: String?
    public var name: String
    /// 0 when not known: a file's own size is then used.
    public var bytes: Int
    public var detail: String?
    public var mode: RemovalMode
    /// Ticked for the person. Dropped for anything that may never be preselected.
    public var selected: Bool
    /// Why it is shown but cannot be ticked.
    public var blocked: String?
    /// Items with the same `set` are copies of each other; one always survives. Sets of merely similar photos are
    /// called p1, p2, …
    public var set: String?
    public var date: Date?
    public var kind: ItemKind?
    /// The app that must not be open while this goes.
    public var quit: String?
    /// For a cache: the folder whose name tells which app owns it. Asked again at removal, whatever was open at the scan.
    public var cacheFolder: String?
    /// The bundle id of the app that this is, or belongs to.
    public var appID: String?
    /// Anything more that the section's own view or actions need.
    public var meta: (any Sendable)?

    public init(path: String?, name: String, bytes: Int = 0, detail: String? = nil, mode: RemovalMode, selected: Bool = false,
                blocked: String? = nil, set: String? = nil, date: Date? = nil, kind: ItemKind? = nil, quit: String? = nil,
                cacheFolder: String? = nil, appID: String? = nil, meta: (any Sendable)? = nil) {
        self.path = path
        self.name = name
        self.bytes = bytes
        self.detail = detail
        self.mode = mode
        self.selected = selected
        self.blocked = blocked
        self.set = set
        self.date = date
        self.kind = kind
        self.quit = quit
        self.cacheFolder = cacheFolder
        self.appID = appID
        self.meta = meta
    }

    var isApp: Bool { kind == .app && appID != nil }
}

public struct ItemGroup<Item: Sendable>: Sendable {
    public var id: String
    public var title: String
    public var note: String?
    public var items: [Item]

    public init(id: String, title: String, note: String? = nil, items: [Item]) {
        self.id = id
        self.title = title
        self.note = note
        self.items = items
    }
}

/// What a scanner answers.
public struct ScanFindings: Sendable {
    public var groups: [ItemGroup<FoundItem>]
    /// Plain sentences about what could not be checked. A folder that cannot be read is named here, never left out.
    public var limits: [String]
    /// The section's own extra data for its view.
    public var data: (any Sendable)?

    public init(groups: [ItemGroup<FoundItem>], limits: [String] = [], data: (any Sendable)? = nil) {
        self.groups = groups
        self.limits = limits
        self.data = data
    }
}

public struct ScanOptions: Sendable {
    /// The shorter look that Smart Care takes.
    public var smart: Bool
    public init(smart: Bool = false) { self.smart = smart }
}

public struct ScanContext: Sendable {
    /// Canonical: no link in it.
    public let home: String
    public let now: Date
    public let options: ScanOptions
    public let run: ToolRunner
    /// 9x8 greyscale bytes of a picture, for comparing it with others.
    public let thumbnail: @Sendable (String) async -> [UInt8]?
    let report: @Sendable (String, Double?) -> Void

    public init(home: String, now: Date, options: ScanOptions = ScanOptions(), run: ToolRunner,
                thumbnail: @escaping @Sendable (String) async -> [UInt8]? = { _ in nil },
                report: @escaping @Sendable (String, Double?) -> Void = { _, _ in }) {
        self.home = home
        self.now = now
        self.options = options
        self.run = run
        self.thumbnail = thumbnail
        self.report = report
    }

    /// Says what is being looked at. Cheap to call often: most calls in quick succession are dropped.
    public func progress(_ text: String, _ fraction: Double? = nil) { report(text, fraction) }
}

/// Looks for one section's items. It runs off the main actor and only reads. When its task is cancelled it must stop
/// by throwing, as the `FileTree` walks do. The message of a `CareError` is shown to the person.
public protocol SectionScanner: Sendable {
    func scan(_ context: ScanContext) async throws -> ScanFindings
}
