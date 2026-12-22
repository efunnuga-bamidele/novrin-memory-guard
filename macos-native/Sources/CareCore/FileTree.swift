import Darwin
import System

/// What `lstat` says about a path: about a link itself, never about what it points to.
public struct FileStat: Sendable {
    public let raw: stat

    public init(at path: String) throws(Errno) {
        // A C string ends at a zero byte, so such a path would silently name something else.
        guard !path.utf8.contains(0) else { throw .invalidArgument }
        var raw = stat()
        guard lstat(path, &raw) == 0 else { throw Errno(rawValue: errno) }
        self.raw = raw
    }

    public var isDirectory: Bool { raw.st_mode & S_IFMT == S_IFDIR }
    public var isFile: Bool { raw.st_mode & S_IFMT == S_IFREG }
    public var isLink: Bool { raw.st_mode & S_IFMT == S_IFLNK }
    /// Real disk use in bytes.
    public var used: Int { Int(raw.st_blocks) * 512 }
    /// An iCloud or cloud-storage file whose contents are not on this Mac: opening it would download it.
    public var isDataless: Bool { isFile && raw.st_size > 0 && raw.st_blocks == 0 }
}

/// Reading folders: never follows symlinks, never leaves the starting disk, counts real disk use.
/// The long walks stop by throwing when their task is cancelled, so a partial answer is never taken for a whole one.
public enum FileTree {
    public struct Entry: Sendable {
        public let path: String
        public let name: String
        public let stat: FileStat
    }

    public enum Step: Sendable {
        /// Go on, into this entry too when it is a folder.
        case enter
        /// Go on, but not into this folder.
        case skip
        /// End the walk.
        case stop
    }

    /// Visits everything below `root`. `onError` is told about each path that could not be read.
    public static func walk(_ root: String, onError: (String, Errno) -> Void = { _, _ in },
                            visit: (Entry) -> Step) throws(CancellationError) {
        let top: FileStat
        do { top = try FileStat(at: root) } catch { report(root, error, onError); return }
        guard top.isDirectory else { return }
        var stack = [root]
        while let folder = stack.popLast() {
            let names: [String]
            do { names = try self.names(in: folder) } catch { report(folder, error, onError); continue }
            for name in names {
                if Task.isCancelled { throw CancellationError() }
                guard let entry = entry(name, in: folder, onError), entry.stat.raw.st_dev == top.raw.st_dev else { continue }
                switch visit(entry) {
                case .enter: if entry.stat.isDirectory { stack.append(entry.path) }
                case .skip: break
                case .stop: return
                }
            }
        }
    }

    /// Disk use of a file or folder in bytes; a hard-linked file counts once.
    public static func size(of path: String, onError: (String, Errno) -> Void = { _, _ in }) throws(CancellationError) -> Int {
        try measure(path, onError: onError).bytes
    }

    /// Disk use in bytes, and how many files and folders there are, itself included.
    static func measure(_ path: String, onError: (String, Errno) -> Void = { _, _ in }) throws(CancellationError) -> (bytes: Int, count: Int) {
        guard let top = try? FileStat(at: path) else { return (0, 0) }
        var total = top.used, count = 1, seen = Set<ino_t>()
        try walk(path, onError: onError) { entry in
            count += 1
            if entry.stat.isFile, entry.stat.raw.st_nlink > 1, !seen.insert(entry.stat.raw.st_ino).inserted { return .enter }
            total += entry.stat.used
            return .enter
        }
        return (total, count)
    }

    /// The direct children of a folder, by name. `onError` is told when the folder, or one of them, cannot be read.
    public static func children(of folder: String, onError: (String, Errno) -> Void = { _, _ in }) -> [Entry] {
        do { return try names(in: folder).compactMap { entry($0, in: folder, onError) } }
        catch { report(folder, error, onError); return [] }
    }

    /// Whether a folder of app data holds a browser's bookmarks or saved passwords somewhere inside, or cannot be
    /// fully read.
    public static func isVault(_ path: String) throws(CancellationError) -> Bool {
        var found = false
        try walk(path, onError: { _, _ in found = true }) { entry in
            if entry.stat.isFile, keepsakes.contains(entry.name) { found = true }
            return found ? .stop : .enter
        }
        return found
    }

    private static let keepsakes: Set = ["Login Data", "Bookmarks", "logins.json", "key4.db", "places.sqlite"]

    private static func entry(_ name: String, in folder: String, _ onError: (String, Errno) -> Void) -> Entry? {
        let path = folder.appendingPath(name)
        do { return Entry(path: path, name: name, stat: try FileStat(at: path)) }
        catch { report(path, error, onError); return nil }
    }

    /// Something that is simply gone is not a failure to read.
    private static func report(_ path: String, _ error: Errno, _ onError: (String, Errno) -> Void) {
        if error != .noSuchFileOrDirectory { onError(path, error) }
    }

    private static func names(in folder: String) throws(Errno) -> [String] {
        guard let dir = opendir(folder) else { throw Errno(rawValue: errno) }
        defer { closedir(dir) }
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        var names: [String] = []
        while true {
            errno = 0
            guard let next = readdir(dir) else {
                if errno != 0 { throw Errno(rawValue: errno) } // half a list must not pass for the whole folder
                return names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            }
            let name = String(cString: (UnsafeRawPointer(next) + nameOffset).assumingMemoryBound(to: CChar.self))
            if name != ".", name != ".." { names.append(name) }
        }
    }
}
