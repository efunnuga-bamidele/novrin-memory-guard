import AppKit
import CareCore
import SwiftUI

/// What the views say and how they lay tiles out, without a view.
enum Look {
    /// The row an arrow key goes to: the first or last one when none in the list is chosen, and no further than the ends.
    static func next<ID: Equatable>(_ rows: [ID], after picked: ID?, by step: Int) -> ID? {
        guard let at = rows.firstIndex(where: { $0 == picked }) else { return step > 0 ? rows.first : rows.last }
        return rows[min(max(at + step, 0), rows.count - 1)]
    }

    /// Equal rows that are always full: 5 in 3 columns is 3 and 2, never 3 and 2 with a hole. A wide tile has its own row.
    static func rows(_ tiles: [Tile], columns: Int) -> [[Tile]] {
        var out: [[Tile]] = [], run: [Tile] = []
        func flush() {
            let lines = (run.count + columns - 1) / max(columns, 1)
            for line in 0..<lines {
                let count = run.count / (lines - line) + (run.count % (lines - line) > 0 ? 1 : 0)
                out.append(Array(run.prefix(count))); run.removeFirst(count)
            }
        }
        for tile in tiles { if tile.isWide { flush(); out.append([tile]) } else { run.append(tile) } }
        flush()
        return out
    }
    /// A tile over groups that could not be read in full is marked, whatever its text says.
    static func isUnread(_ tile: Tile, _ result: CareResult) -> Bool {
        tile.buttons.contains { if case .review(let ids) = $0.action { ids.contains { result.group($0)?.isUnread == true } } else { false } }
    }
    /// The heading over what could not be checked; nil when everything was.
    static func unchecked(_ result: CareResult) -> String? {
        if !result.limits.isEmpty { return "\(Rules.plural(result.limits.count, "area")) could not be fully checked" }
        return result.hasUnread ? "Some folders could not be read" : nil
    }
    static func needsPrivacy(_ result: CareResult) -> Bool { result.hasUnread || result.limits.contains { $0.contains("Full Disk Access") } }
    static func emptyList(_ group: CareGroup?, query: String) -> String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return "Nothing matches." }
        return group?.isUnread == true ? "This could not be read, so it may not be empty." : "Nothing here."
    }
}

/// What the shell asks of macOS itself. The gallery puts harmless ones in place.
struct ShellActions: Sendable {
    var reveal: @MainActor @Sendable (String) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) }
    var openPrivacy: @MainActor @Sendable (PrivacyPane) -> Void = {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\($0.rawValue)") { NSWorkspace.shared.open(url) }
    }
}
extension EnvironmentValues { @Entry var shellActions = ShellActions() }
