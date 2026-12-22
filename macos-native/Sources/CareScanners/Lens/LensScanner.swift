import CareCore
import Foundation
import System

public struct LensData: Sendable {
    public struct Disk: Sendable {
        public let total: Int
        public let free: Int
    }
    /// The home folder.
    public let tree: LensNode
    public let disk: Disk
}

/// Space Lens: how much of the disk each folder in the home folder uses.
public struct LensScanner: SectionScanner {
    public init() {}

    private static let unread = "Memory Guard could not look inside, so it stays where it is."
    private static let partial = "Memory Guard could not look inside all of it, so it stays where it is."
    private static let holdsLibrary = "There is a photo or media library, or a cloud folder, inside."
    private static let inLibrary = "Apps keep their data here. Use Junk Cleanup or Applications for this folder."
    private static let anApp = "Use Applications to uninstall this."

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        let home = context.home
        var areas: [(name: String, isWhole: Bool)] = [] // the top-level folders where something could not be read
        let tree = try LensTree().grow(home, onError: { path in
            let parts = ClutterPath.components(ClutterPath.relative(path, to: home) ?? ""), name = parts.first ?? "", isWhole = parts.count <= 1
            if let known = areas.firstIndex(where: { $0.name == name }) { areas[known].isWhole = areas[known].isWhole || isWhole }
            else { areas.append((name, isWhole)) }
        }, progress: { context.progress($0) })
        let items = tree.descendants.map { node in
            FoundItem(path: node.path, name: node.name, bytes: node.bytes, mode: .trash, blocked: Self.reason(node, home))
        }
        var limits = areas.map { area in
            let what = area.name.isEmpty ? "Your home folder" : area.isWhole ? area.name : "Some of \(area.name)"
            return "\(what) could not be read, so its size is not fully counted. Full Disk Access may let Memory Guard read it."
        }
        for folder in await CloudFolders.synced(home: home, run: context.run) {
            limits.append("\(ClutterPath.components(folder).last!) is only shown, because iCloud keeps it in step with your other devices.")
        }
        return ScanFindings(groups: [ItemGroup(id: "tree", title: "Files and folders", items: items)], limits: limits,
                            data: LensData(tree: tree, disk: try Self.disk(of: home)))
    }

    /// Why a node cannot be ticked, or nil.
    private static func reason(_ node: LensNode, _ home: String) -> String? {
        let parts = ClutterPath.components(ClutterPath.relative(node.path, to: home) ?? "")
        if parts.count > 1 {
            switch parts[0].lowercased() {
            case "library": return inLibrary
            case "applications": return anApp
            default: break
            }
        }
        return Policy.refusal(node.path, mode: .trash, home: home, isDirectory: node.isDirectory)
            ?? (node.isUnread ? unread : node.isPartial ? partial : node.holdsLibrary ? holdsLibrary : nil)
    }

    private static func disk(of path: String) throws -> LensData.Disk {
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw Errno(rawValue: errno) }
        let block = Int(info.f_bsize)
        return LensData.Disk(total: Int(info.f_blocks) * block, free: Int(info.f_bavail) * block)
    }
}
