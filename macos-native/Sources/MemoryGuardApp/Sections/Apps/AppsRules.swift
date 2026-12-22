import CareCore
import CareScanners
import Foundation

/// An installed app with what it keeps in the Library. Two copies of one app list the same data.
struct AppEntry: Identifiable {
    let app: CareItem
    let data: [CareItem]
    let info: AppsData.App?
    var id: ItemID { app.id }
    var all: [CareItem] { [app] + data }
    var bytes: Int { Rules.bytes(all) }
}
/// One row of the list: an app, or a data item under it.
struct AppLine: Identifiable {
    let entry: AppEntry, item: CareItem
    var isApp: Bool { item.id == entry.id }
    var id: [ItemID] { [entry.id, item.id] }
}
enum AppSort: String, CaseIterable, Identifiable {
    case size = "Size", name = "Name", used = "Longest unused"
    var id: Self { self }
}

/// The app manager's rules and words, without a view.
enum AppsRules {
    static func entries(_ result: CareResult) -> [AppEntry] {
        let items = result.items([AppsScanner.uninstallGroup]), data = Dictionary(grouping: items.filter { $0.kind != .app }, by: \.appID)
        let info = Dictionary(((result.data as? AppsData)?.apps ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return items.filter { $0.kind == .app }.map { app in
            AppEntry(app: app, data: app.appID == nil ? [] : data[app.appID] ?? [], info: app.path.flatMap { info[$0] })
        }
    }
    static func shown(_ entries: [AppEntry], query: String, sort: AppSort) -> [AppEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.filter { q.isEmpty || $0.app.name.lowercased().contains(q) }.sorted { a, b in
            switch sort {
            case .size: a.bytes > b.bytes
            case .name: a.app.name.localizedStandardCompare(b.app.name) == .orderedAscending
            case .used: (a.info?.lastUsed ?? .distantPast) < (b.info?.lastUsed ?? .distantPast)
            }
        }
    }
    static func lines(_ entries: [AppEntry], open: Set<ItemID>) -> [AppLine] {
        entries.flatMap { entry in (open.contains(entry.id) ? entry.all : [entry.app]).map { AppLine(entry: entry, item: $0) } }
    }
    /// An app takes its data with it, except what is blocked; a data item goes or stays alone.
    static func tick(_ line: AppLine, _ on: Bool, _ ticked: Set<ItemID>) -> Set<ItemID> {
        let items = line.isApp ? line.entry.all : [line.item]
        return on ? ticked.union(items.filter(Rules.isTickable).map(\.id)) : ticked.subtracting(items.map(\.id))
    }
    /// What Uninstall would remove: never what is ticked in another list.
    static func picked(_ result: CareResult, _ ticked: Set<ItemID>) -> [CareItem] {
        result.items([AppsScanner.uninstallGroup]).filter { ticked.contains($0.id) }
    }
    static func total(_ picked: [CareItem]) -> String {
        if picked.isEmpty { return "No apps selected" }
        let apps = picked.filter { $0.kind == .app }.count, items = Rules.plural(picked.count, "item")
        return "\(apps > 0 ? "\(Rules.plural(apps, "app")), \(items) in all" : items) · \(Rules.size(picked))"
    }
    static func note(_ line: AppLine) -> String {
        guard line.isApp else { return line.item.blocked ?? line.item.detail ?? "" }
        let info = line.entry.info
        let used = info?.lastUsed.map { "last opened \($0.formatted(.dateTime.day().month(.abbreviated).year()))" } ?? "no record of when it was last opened"
        return [line.item.blocked, info?.version.map { "Version \($0)" }, used].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: Updates

    static func updates(_ report: AppUpdateReport) -> String {
        if report.checked == 0, report.updates.isEmpty { return "None of your apps could be checked" }
        return (report.updates.isEmpty ? "No newer versions found" : "\(Rules.plural(report.updates.count, "app")) can be updated")
            + (report.unchecked > 0 ? " · \(report.unchecked.formatted()) could not be checked" : "")
    }
    static func noUpdates(_ report: AppUpdateReport) -> String {
        report.checked > 0 ? "No newer version of the \(Rules.plural(report.checked, "app")) that could be checked." : "None of your apps could be checked."
    }
    static func button(_ source: AppUpdate.Source) -> (title: String, does: String) {
        switch source {
        case .app: ("Open app", "Opens the app, where you can update it")
        case .store: ("App Store", "Opens the updates page of the App Store")
        case .homebrew: ("Copy command", "Copies the Homebrew command to paste into Terminal")
        }
    }
}
