import CareCore
import Foundation

/// What has been sitting in Downloads: its direct children that nothing has touched for 30 days.
enum OldDownloads {
    private static let age: TimeInterval = 30 * 86_400

    /// The largest first.
    static func find(home: String, now: Date, onError: (String) -> Void, progress: (String, Double) -> Void) throws -> [FoundItem] {
        var found: [FoundItem] = []
        let children = FileTree.children(of: home + "/Downloads") { path, _ in onError(path) }
        for (n, child) in children.enumerated() {
            try Task.checkCancellation()
            progress(child.name, Double(n) / Double(children.count))
            let stat = child.stat, touched = Date(lastTouched: stat)
            guard stat.isDirectory || stat.isFile, !stat.isDataless, now.timeIntervalSince(touched) >= age,
                  Policy.refusal(child.path, mode: .trash, home: home, isDirectory: stat.isDirectory) == nil,
                  let last = stat.isDirectory ? try newestChange(in: child, onError) : touched, now.timeIntervalSince(last) >= age else { continue }
            let bytes = try FileTree.size(of: child.path)
            if bytes > 0 { found.append(FoundItem(path: child.path, name: child.name, bytes: bytes, detail: "Downloads", mode: .trash, date: last)) }
        }
        return found.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : ClutterPath.precedes($0.name, $1.name) }
    }

    /// Nil when the folder must stay: it holds a code project or a library, or part of it is unreadable.
    private static func newestChange(in folder: FileTree.Entry, _ onError: (String) -> Void) throws -> Date? {
        var last = Date(lastTouched: folder.stat), mustStay = ClutterFiles.isProject(folder.path) || folder.name == "node_modules"
        try FileTree.walk(folder.path, onError: { path, _ in mustStay = true; onError(path) }) { entry in
            if mustStay { return .skip }
            if entry.name == ".git" || entry.stat.isDirectory && (Policy.isLibraryPackage(entry.name) || Policy.isCloudFolder(entry.name)) {
                mustStay = true
            }
            last = max(last, Date(lastTouched: entry.stat))
            return mustStay ? .skip : .enter
        }
        return mustStay ? nil : last
    }
}
