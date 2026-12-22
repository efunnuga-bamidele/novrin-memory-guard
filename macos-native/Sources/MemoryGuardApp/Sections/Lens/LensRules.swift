import CareCore
import CareScanners
import Foundation

/// What a folder shows: one of its children, or everything smaller together.
struct LensEntry: Identifiable {
    enum Kind { case folder, file, hidden, smaller, unread }
    let id: String
    let name: String
    let bytes: Int
    let kind: Kind
    var node: LensNode?
    var item: CareItem?

    var isPartial: Bool { node?.isPartial == true }
    var canOpen: Bool { node?.children.isEmpty == false }
    var size: String { kind == .unread ? "Not read" : ByteText.short(bytes) + (isPartial ? "+" : "") }
    /// For VoiceOver, which cannot see the colours.
    var spoken: String {
        let what = switch kind {
        case .folder: "folder"
        case .file: "file"
        case .hidden: node?.isDirectory == true ? "hidden folder" : "hidden file"
        case .smaller, .unread: ""
        }
        return [name, what, size].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The items of the result by id and by path. Made once: there can be 6000 of them.
struct LensIndex {
    let byID: [ItemID: CareItem]
    let byPath: [String: CareItem]
    init(_ items: [CareItem]) {
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        byPath = Dictionary(items.compactMap { item in item.path.map { ($0, item) } }, uniquingKeysWith: { a, _ in a })
    }
}

/// Space Lens without a view: where the bubbles go, how the map zooms, and what a tick covers.
enum Lens {
    struct Circle: Equatable { var x, y, r: Double }

    static func summary(_ data: LensData?) -> Summary {
        guard let data else { return Summary("Nothing was measured") }
        let tree = data.tree, disk = data.disk
        return Summary(tree.isUnread || tree.isPartial && tree.bytes == 0 ? "Your home folder could not be read" : "Your home folder uses \(tree.isPartial ? "at least " : "")\(ByteText.short(tree.bytes))",
                       "\(ByteText.short(disk.free)) free of \(ByteText.short(disk.total)) on this disk")
    }

    static func entries(of folder: LensNode, _ index: LensIndex) -> [LensEntry] {
        var out = folder.children.map { node in
            LensEntry(id: node.path, name: node.name, bytes: node.bytes,
                      kind: node.isUnread ? .unread : node.name.hasPrefix(".") ? .hidden : node.isDirectory ? .folder : .file, node: node, item: index.byPath[node.path])
        }
        if folder.rest > 0, folder.restCount > 0 { out.append(LensEntry(id: "smaller", name: "Smaller items", bytes: folder.rest, kind: .smaller)) }
        return out
    }
    /// Said under the list; nil when there is nothing to add.
    static func note(_ folder: LensNode) -> String? {
        if folder.isUnread { return "Memory Guard could not read this folder." }
        if folder.isPartial { return "Some of this could not be read, so the real size may be larger." }
        return folder.children.isEmpty && folder.rest == 0 ? "There is nothing here." : nil
    }

    // MARK: Bubbles

    /// The length of (x, y), rounded as JavaScript rounds it. Equal bubbles have equally good places, and the last digit
    /// decides between them: with `hypot` some folders would look mirrored next to the old window.
    private static func length(_ x: Double, _ y: Double) -> Double {
        let most = max(abs(x), abs(y))
        guard most > 0 else { return 0 }
        let a = (x / most) * (x / most), b = (y / most) * (y / most)
        return (a + b).squareRoot() * most
    }
    /// The two places where a circle of radius `r` touches both `a` and `b`.
    private static func touching(_ a: Circle, _ b: Circle, _ r: Double) -> [Circle] {
        let dx = b.x - a.x, dy = b.y - a.y, d = length(dx, dy), ra = a.r + r, rb = b.r + r
        guard d > 0, d <= ra + rb else { return [] }
        let along = (d * d + ra * ra - rb * rb) / (2 * d), up = max(0, ra * ra - along * along).squareRoot()
        let ux = dx / d, uy = dy / d
        return [1, -1].map { Circle(x: a.x + ux * along - uy * up * $0, y: a.y + uy * along + ux * up * $0, r: r) }
    }
    /// Circles for `sizes` inside a box, in the same order. The area follows the size, except that the smallest keep a
    /// radius of 5% of the largest, so that they can be seen and clicked. Largest first, each goes to the free place
    /// touching two others that is nearest the middle, measured in the box's proportions.
    static func layout(_ sizes: [Int], in box: CGSize) -> [Circle] {
        let w = Double(box.width), h = Double(box.height)
        guard let most = sizes.max(), w > 0, h > 0 else { return sizes.map { _ in Circle(x: 0, y: 0, r: 0) } }
        let top = most > 0 ? Double(most).squareRoot() : 1, gap = 0.02
        let want = sizes.enumerated().map { (at: $0, r: max(0.05, Double(max(0, $1)).squareRoot() / top) + gap) }
            .sorted { ($1.r, $0.at) < ($0.r, $1.at) }
        var put: [Circle] = []
        for (_, r) in want {
            if put.count < 2 {
                let d = put.first.map { $0.r + r } ?? 0
                put.append(w >= h ? Circle(x: d, y: 0, r: r) : Circle(x: 0, y: d, r: r))
                continue
            }
            var best: Circle?, score = Double.infinity
            for i in put.indices {
                for j in put.indices.dropFirst(i + 1) {
                    for c in touching(put[i], put[j], r) {
                        let s = (c.x / w) * (c.x / w) + (c.y / h) * (c.y / h)
                        if s < score, put.allSatisfy({ length($0.x - c.x, $0.y - c.y) >= $0.r + r - 1e-7 }) { best = c; score = s }
                    }
                }
            }
            put.append(best!) // two that touch on the outside always leave a place
        }
        let x0 = put.map { $0.x - $0.r }.min()!, x1 = put.map { $0.x + $0.r }.max()!
        let y0 = put.map { $0.y - $0.r }.min()!, y1 = put.map { $0.y + $0.r }.max()!
        let k = min(w / (x1 - x0), h / (y1 - y0), 0.4 * min(w, h) / put[0].r)
        var out = Array(repeating: Circle(x: 0, y: 0, r: 0), count: sizes.count)
        for (c, to) in zip(put, want) {
            out[to.at] = Circle(x: w / 2 + (c.x - (x0 + x1) / 2) * k, y: h / 2 + (c.y - (y0 + y1) / 2) * k, r: (c.r - gap) * k)
        }
        return out
    }

    /// How a folder's bubbles stand in the map: scaled about its middle, then moved.
    struct Pose: Equatable {
        var scale = 1.0, x = 0.0, y = 0.0, opacity = 1.0
        static let rest = Pose(), faded = Pose(opacity: 0)
        /// So near that the bubble at `spot` fills the map.
        static func near(_ spot: Circle, in box: CGSize) -> Pose {
            let k = min(box.width, box.height) / (2 * spot.r)
            return Pose(scale: k, x: (box.width / 2 - spot.x) * k, y: (box.height / 2 - spot.y) * k, opacity: 0)
        }
        /// So far that the whole map fits in the bubble at `spot`.
        static func far(_ spot: Circle, in box: CGSize) -> Pose {
            Pose(scale: 2 * spot.r / min(box.width, box.height), x: spot.x - box.width / 2, y: spot.y - box.height / 2, opacity: 0)
        }
    }

    // MARK: Ticks: a folder covers everything inside it

    /// The ticked folder that `path` sits in.
    static func cover(_ path: String, _ paths: Set<String>) -> String? {
        var rest = path[...]
        while let cut = rest.lastIndex(of: "/"), cut > path.startIndex {
            rest = path[..<cut]
            if paths.contains(String(rest)) { return String(rest) }
        }
        return nil
    }
    static func paths(_ ids: Set<ItemID>, _ index: LensIndex) -> Set<String> { Set(ids.compactMap { index.byID[$0]?.path }) }
    /// What to remove: never both a folder and something inside it.
    static func topmost(_ ids: Set<ItemID>, _ index: LensIndex) -> Set<ItemID> {
        let paths = paths(ids, index)
        return ids.filter { index.byID[$0]?.path.map { cover($0, paths) == nil } ?? false }
    }
    /// The ticks after one more or one fewer; ticking a folder absorbs the ticks inside it.
    static func tick(_ ticked: Set<ItemID>, _ id: ItemID, on: Bool, _ index: LensIndex) -> Set<ItemID> {
        var out = ticked
        if on { out.insert(id) } else { out.remove(id) }
        return topmost(out, index)
    }

    /// How an entry's tick box looks.
    struct Mark: Equatable {
        var isOn = false, isMixed = false, isFixed = true
        var why: String?
    }
    static func mark(_ entry: LensEntry, _ ticked: Set<ItemID>, _ paths: Set<String>) -> Mark {
        guard let item = entry.item, let path = item.path else { return Mark() }
        let folder = cover(path, paths), isOn = folder != nil || ticked.contains(item.id)
        return Mark(isOn: isOn, isMixed: !isOn && paths.contains { $0.hasPrefix(path + "/") }, isFixed: folder != nil || !Rules.isTickable(item),
                    why: folder.map { "Included with \(($0 as NSString).lastPathComponent)" } ?? item.blocked)
    }
}
