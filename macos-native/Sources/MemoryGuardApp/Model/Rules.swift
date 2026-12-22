import CareCore
import Foundation

struct CareGroup: Identifiable, Sendable {
    let id: String
    let title: String
    var note: String?
    var items: [CareItem]
    /// Some of it could not be read, so it is never called empty.
    var isUnread = false
}

/// One section's answer, as the window keeps it.
struct CareResult: Sendable {
    var groups: [CareGroup]
    var limits: [String] = []
    var data: (any Sendable)?
    var time = Date.distantPast

    var hasUnread: Bool { groups.contains(where: \.isUnread) }
    func group(_ id: String) -> CareGroup? { groups.first { $0.id == id } }
    func items(_ ids: [String]? = nil) -> [CareItem] {
        groups.filter { ids?.contains($0.id) ?? true }.flatMap(\.items)
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case size = "Size", name = "Name", date = "Oldest first"
    var id: Self { self }
}

/// The window's rules, without a view.
enum Rules {
    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n.formatted(.number.locale(Locale(identifier: "en_US")))) \(n == 1 ? one : many ?? one + "s")"
    }
    static func isTickable(_ item: CareItem) -> Bool { item.blocked == nil }
    static func bytes(_ items: [CareItem]) -> Int { items.reduce(0) { $0 + $1.bytes } }
    static func size(_ items: [CareItem]) -> String { ByteText.short(bytes(items)) }

    static func defaults(_ result: CareResult) -> Set<ItemID> {
        Set(result.items().filter { isTickable($0) && $0.selected }.map(\.id))
    }

    /// Ticking everything in a list leaves one copy of each duplicate set unticked (the first listed).
    static func tickAll(_ items: [CareItem], _ ticked: Set<ItemID>, on: Bool) -> Set<ItemID> {
        var out = ticked, kept = Set<String>()
        for item in items {
            if !on { out.remove(item.id); continue }
            if !isTickable(item) { if let set = item.set { kept.insert(set) }; continue }
            if let set = item.set, kept.insert(set).inserted { out.remove(item.id); continue }
            out.insert(item.id)
        }
        return out
    }

    /// A set of photos that only look alike, not of copies; `CareService` tells them apart by the same names.
    static func isSimilar(_ set: String) -> Bool { set.count > 1 && set.first == "p" && set.dropFirst().allSatisfy { ("0"..."9").contains($0) } }

    /// What may not be ticked now, because one of each set always stays. Counted as `CareService` does: a copy goes wherever its
    /// path is ticked, also in another group; a similar photo only when it is ticked in its own list.
    static func lastCopies(_ items: [CareItem], _ ticked: Set<ItemID>) -> Set<ItemID> {
        let going = Set(items.filter { ticked.contains($0.id) }.compactMap(\.path))
        var left: [String: [CareItem]] = [:]
        for item in items where !ticked.contains(item.id) {
            if let set = item.set, isSimilar(set) || !going.contains(item.path ?? "") { left[set, default: []].append(item) }
        }
        let last = left.filter { $0.value.count == 1 }
        let paths = Set(last.filter { !isSimilar($0.key) }.compactMap { $0.value[0].path })
        return Set(last.map { $0.value[0].id }).union(items.filter { paths.contains($0.path ?? "") }.map(\.id))
    }
    static func whyLast(_ item: CareItem) -> String {
        item.set.map(isSimilar) == true ? "The last of its set, so it stays" : "The last copy, so it stays"
    }

    /// The line above each set, by the set's first row. It counts the whole set, also when a search shows only some of it.
    static func headings(_ rows: [CareItem], of items: [CareItem]) -> [ItemID: String] {
        func count(_ items: [CareItem]) -> [String: Int] { Dictionary(items.compactMap(\.set).map { ($0, 1) }, uniquingKeysWith: +) }
        let all = count(items), shown = count(rows)
        var seen = Set<String>(), out: [ItemID: String] = [:]
        for row in rows {
            guard let set = row.set, seen.insert(set).inserted, let some = shown[set], let whole = all[set] else { continue }
            out[row.id] = "\(some < whole ? "\(some) of " : "")\(whole) \(isSimilar(set) ? "similar photos" : "copies") · one always stays"
        }
        return out
    }

    /// The manager's list. Duplicate sets stay together whatever the order.
    static func list(_ items: [CareItem], query: String = "", sort: SortOrder = .size, kind: ItemKind? = nil,
                     only: Set<ItemID>? = nil) -> [CareItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let found = items.filter {
            (q.isEmpty || $0.name.lowercased().contains(q) || ($0.path ?? "").lowercased().contains(q))
                && (kind == nil || $0.kind == kind) && (only?.contains($0.id) ?? true)
        }
        var place: [String: Int] = [:], sets: [[CareItem]] = []
        for item in found {
            if let set = item.set, let n = place[set] { sets[n].append(item); continue }
            if let set = item.set { place[set] = sets.count }
            sets.append([item])
        }
        return sets.sorted { comesFirst($0[0], $1[0], sort) }.flatMap(\.self)
    }
    private static func comesFirst(_ a: CareItem, _ b: CareItem, _ sort: SortOrder) -> Bool {
        switch sort {
        case .size: a.bytes > b.bytes
        case .name: a.name.localizedStandardCompare(b.name) == .orderedAscending
        case .date: (a.date ?? .distantPast) < (b.date ?? .distantPast)
        }
    }

    static func kinds(_ items: [CareItem]) -> [ItemKind] {
        Set(items.compactMap(\.kind)).sorted { $0.rawValue < $1.rawValue }
    }

    /// The result after a removal: the gone items leave, and a lone survivor of a duplicate set leaves too.
    static func without(_ result: CareResult, _ removed: Set<ItemID>) -> CareResult {
        var out = result
        for n in out.groups.indices {
            let items = out.groups[n].items.filter { !removed.contains($0.id) }
            let left = Dictionary(items.compactMap(\.set).map { ($0, 1) }, uniquingKeysWith: +)
            out.groups[n].items = items.filter { $0.set.map { left[$0]! > 1 } ?? true }
        }
        return out
    }

    static func place(_ path: String?) -> String {
        guard let path else { return "" }
        let parts = path.split(separator: "/"), folders = parts.dropLast()
        let shown = parts.first == "Users" ? folders.dropFirst(2) : folders
        return shown.isEmpty ? "Home" : shown.joined(separator: " › ")
    }

    /// The items with each path once: a file can be listed in several groups.
    static func once(_ items: [CareItem]) -> [CareItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.path ?? $0.id.description).inserted }
    }

    /// Whether every scan answered in full: none failed or was stopped (nil), and none left something out.
    static func isWhole(_ results: [CareResult?]) -> Bool {
        results.allSatisfy { $0.map { $0.limits.isEmpty && !$0.hasUnread } ?? false }
    }

    /// Smart Care's headline. `ready`: how many ticked items would go. `found`: how many were found, ticked or not.
    static func verdict(_ results: [CareResult?], ready: Int, found: Int) -> Summary {
        let all = isWhole(results)
        if ready > 0 {
            return Summary("Here is what can be tidied up",
                           "Clean removes only the ticked areas, after you confirm.\(all ? "" : " Some areas could not be fully checked.")")
        }
        return Summary(found > 0 ? "Nothing is ticked" : all ? "Your Mac looks tidy" : "Not everything could be checked",
                       "Review any area for more you can remove yourself.")
    }
}
