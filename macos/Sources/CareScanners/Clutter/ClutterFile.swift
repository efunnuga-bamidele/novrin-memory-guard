import CareCore
import Foundation

/// One of the person's own files, as the scan saw it.
struct ClutterFile: Sendable {
    let path: String
    let name: String
    let size: Int
    /// Real disk use.
    let bytes: Int
    let inode: ino_t
    let device: dev_t
    let modified: Date
    let born: Date
    let opened: Date

    /// The closest thing to when a photo was taken without opening it: editing a file moves only its modified time.
    var taken: Date { min(born, modified) }

    /// Whether this is the same file, unchanged, and still on this Mac: opening one that is not would download it.
    func matches(_ stat: stat) -> Bool {
        stat.st_mode & S_IFMT == S_IFREG && stat.st_ino == inode && stat.st_dev == device && Int(stat.st_size) == size
            && Date(stat.st_mtimespec) == modified && (stat.st_blocks > 0 || stat.st_size == 0)
    }

    /// Still the file the scan saw.
    var isFresh: Bool { (try? FileStat(at: path)).map { matches($0.raw) } ?? false }

    func item(home: String, set: String? = nil, date: Date, kind: ItemKind? = nil) -> FoundItem {
        let folders = ClutterPath.components(ClutterPath.relative(path, to: home) ?? "").dropLast()
        return FoundItem(path: path, name: name, bytes: bytes, detail: folders.isEmpty ? "Home" : folders.joined(separator: " › "),
                         mode: .trash, set: set, date: date, kind: kind)
    }
}

extension ClutterFile {
    init(_ entry: FileTree.Entry) {
        let raw = entry.stat.raw, modified = Date(raw.st_mtimespec), born = Date(raw.st_birthtimespec)
        self.init(path: entry.path, name: entry.name, size: Int(raw.st_size), bytes: entry.stat.used, inode: raw.st_ino, device: raw.st_dev,
                  modified: modified, born: born.timeIntervalSince1970 > 0 ? born : modified, opened: Date(raw.st_atimespec))
    }
}

extension Date {
    fileprivate init(_ time: timespec) { self.init(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9) }

    /// When something was last saved, renamed or moved here, even if it keeps an old modified date.
    init(lastTouched stat: FileStat) {
        self = max(Date(stat.raw.st_mtimespec), Date(stat.raw.st_ctimespec), Date(stat.raw.st_birthtimespec))
    }
}

/// Sorts the copy most likely to be the original first: not in Downloads, not named as a copy, then the oldest.
struct OriginalFirst {
    let home: String
    private static let copyName = try! NSRegularExpression(pattern: #"( copy( [0-9]+)?| \([0-9]+\))(\.[^ ]*)?\z"#, options: .caseInsensitive)

    func callAsFunction(_ a: ClutterFile, _ b: ClutterFile) -> Bool {
        let (rankA, rankB) = (rank(a), rank(b))
        if rankA != rankB { return rankA < rankB }
        if a.modified != b.modified { return a.modified < b.modified }
        return a.born != b.born ? a.born < b.born : ClutterPath.precedes(a.path, b.path)
    }

    private func rank(_ file: ClutterFile) -> Int {
        let isCopy = Self.copyName.firstMatch(in: file.name, range: NSRange(location: 0, length: file.name.utf16.count)) != nil
        return (ClutterPath.relative(file.path, to: home + "/Downloads") != nil ? 2 : 0) + (isCopy ? 1 : 0)
    }
}

/// Which of the person's own files My Clutter looks at.
enum ClutterFiles {
    /// Folders that macOS or an app shows as one document. What is inside them is not a personal file.
    private static let packages: Set = [
        "app", "xcodeproj", "xcworkspace", "xcarchive", "xcassets", "playground", "dsym", "bundle", "framework", "plugin", "kext",
        "rtfd", "pages", "key", "numbers", "logicx", "band", "scptd", "screenflow", "lrdata", "lrlibrary", "utm", "pvm", "vmwarevm",
    ]

    static func isProject(_ folder: String) -> Bool { (try? FileStat(at: folder + "/.git")) != nil }

    /// A folder whose contents are never looked at.
    static func isClosed(_ folder: FileTree.Entry) -> Bool {
        let name = folder.name
        return ClutterPath.isHidden(name) || name == "node_modules" || packages.contains(ClutterPath.fileExtension(name))
            || Policy.isLibraryPackage(name) || Policy.isCloudFolder(name) || isProject(folder.path)
    }

    /// The files below `roots` that `wanted` asks for and the policy lets go to the Trash. A file with several names is listed once.
    static func collect(_ roots: [FileTree.Entry], home: String, onError: (String) -> Void, progress: (String, Double) -> Void,
                        wanted: (FileTree.Entry) -> Bool) throws -> [ClutterFile] {
        var found: [ClutterFile] = [], linked: [ino_t: Int] = [:], seen = 0
        let isLikelierOriginal = OriginalFirst(home: home)
        for (n, root) in roots.enumerated() {
            var place = root.name
            try FileTree.walk(root.path, onError: { path, _ in onError(path) }) { entry in
                if entry.stat.isDirectory {
                    if isClosed(entry) { return .skip }
                    place = ClutterPath.relative(entry.path, to: home) ?? entry.name
                }
                if seen % 200 == 0 { progress(place, Double(n) / Double(roots.count)) }
                seen += 1
                guard entry.stat.isFile, entry.stat.raw.st_size > 0, !entry.stat.isDataless, wanted(entry),
                      Policy.refusal(entry.path, mode: .trash, home: home, isDirectory: false) == nil else { return .enter }
                let file = ClutterFile(entry)
                if entry.stat.raw.st_nlink > 1 {
                    if let known = linked[file.inode] {
                        if isLikelierOriginal(file, found[known]) { found[known] = file }
                        return .enter
                    }
                    linked[file.inode] = found.count
                }
                found.append(file)
                return .enter
            }
        }
        return found
    }
}
