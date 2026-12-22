import CareCore
import Foundation

/// A file or folder of the measured tree. `bytes` is real disk use, with everything inside.
public struct LensNode: Sendable, Identifiable {
    public let path: String
    public let name: String
    public internal(set) var bytes: Int
    public let isDirectory: Bool
    /// The largest entries first. Smaller ones are only counted, in `rest` and `restCount`.
    public internal(set) var children: [LensNode] = []
    /// What this holds besides its listed children.
    public internal(set) var rest = 0
    public internal(set) var restCount = 0
    /// The folder could not be opened.
    public internal(set) var isUnread = false
    /// Something below it could not be read, so it may be larger.
    public internal(set) var isPartial = false
    /// A photo or media library, or a cloud folder, is somewhere inside.
    var holdsLibrary = false

    public var id: String { path }

    /// Every node below this one, a folder before what is in it.
    public var descendants: [LensNode] { children.flatMap { [$0] + $0.descendants } }
}

/// How much of the disk each folder uses, as a tree small enough to draw.
struct LensTree {
    /// Per folder the `wide` largest entries of at least `smallest` bytes are kept, `deep` levels down, `nodes` in all.
    struct Limits: Equatable {
        var wide = 40, deep = 5, smallest = 1_000_000, nodes = 6000
    }

    var limits = Limits()

    /// A folder whose entries are being added up.
    private struct Open {
        var node: LensNode
        var entries: ArraySlice<FileTree.Entry>
        var kept: [LensNode] = []
    }

    /// `onError` is told about each path that could not be read. No recursion: folders can be nested deeper than a
    /// task's stack allows.
    func grow(_ home: String, onError: (String) -> Void = { _ in }, progress: (String) -> Void = { _ in }) throws -> LensNode {
        let top = try FileStat(at: home)
        var linked = Set<ino_t>()
        func open(_ path: String, _ name: String, _ stat: FileStat) -> Open {
            progress(path)
            var node = LensNode(path: path, name: name, bytes: stat.used, isDirectory: true)
            let entries = FileTree.children(of: path) { failed, _ in
                if failed == path { node.isUnread = true } else { node.isPartial = true }
                onError(failed)
            }
            return Open(node: node, entries: entries[...])
        }

        var stack = [open(home, "Home", top)]
        while true {
            try Task.checkCancellation()
            let last = stack.count - 1
            if let entry = stack[last].entries.popFirst() {
                guard entry.stat.raw.st_dev == top.raw.st_dev else { continue }
                if entry.stat.isDirectory {
                    stack.append(open(entry.path, entry.name, entry.stat))
                } else {
                    let isCounted = entry.stat.isFile && entry.stat.raw.st_nlink > 1 && !linked.insert(entry.stat.raw.st_ino).inserted
                    add(LensNode(path: entry.path, name: entry.name, bytes: isCounted ? 0 : entry.stat.used, isDirectory: false),
                        to: &stack[last], depth: last)
                }
            } else {
                let done = close(stack.removeLast())
                if stack.isEmpty { return Self.cap(done, to: limits.nodes) }
                add(done, to: &stack[last - 1], depth: last - 1)
            }
        }
    }

    private func add(_ child: LensNode, to folder: inout Open, depth: Int) {
        if child.isUnread || child.isPartial { folder.node.isPartial = true }
        if child.isDirectory, child.holdsLibrary || Policy.isLibraryPackage(child.name) || Policy.isCloudFolder(child.name) {
            folder.node.holdsLibrary = true
        }
        folder.node.bytes += child.bytes
        if depth < limits.deep, child.bytes >= limits.smallest || child.isUnread { folder.kept.append(child) } else { folder.node.restCount += 1 }
    }

    private func close(_ folder: Open) -> LensNode {
        var node = folder.node
        let kept = folder.kept.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : ClutterPath.precedes($0.name, $1.name) }
        node.children = Array(kept.prefix(limits.wide))
        node.restCount += kept.count - node.children.count
        node.rest = node.bytes - node.children.reduce(0) { $0 + $1.bytes }
        return node
    }

    /// Keeps the `most` largest nodes; the others join their folder's remainder. A folder is never smaller than what
    /// is in it, so with the higher one first on a tie no kept node loses its folder.
    static func cap(_ tree: LensNode, to most: Int) -> LensNode {
        // Nodes are known by their place in this list, which `prune` counts through in the same order.
        var all: [(place: Int, bytes: Int, depth: Int)] = []
        func list(_ node: LensNode, depth: Int) {
            for child in node.children {
                all.append((all.count, child.bytes, depth))
                list(child, depth: depth + 1)
            }
        }
        list(tree, depth: 1)
        if all.count + 1 <= most { return tree }
        all.sort { ($1.bytes, $0.depth, $0.place) < ($0.bytes, $1.depth, $1.place) }
        let keep = Set(all.prefix(most - 1).map(\.place))
        var place = 0
        func prune(_ node: LensNode) -> LensNode {
            var out = node
            out.children = []
            for child in node.children {
                let isKept = keep.contains(place)
                place += 1
                let pruned = prune(child)
                if isKept { out.children.append(pruned) } else { out.rest += child.bytes; out.restCount += 1 }
            }
            return out
        }
        return prune(tree)
    }
}
