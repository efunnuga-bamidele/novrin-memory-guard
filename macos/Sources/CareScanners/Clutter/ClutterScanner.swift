import CareCore
import Foundation

public struct ClutterData: Sendable {
    /// Only Downloads was looked at, for Smart Care, so there are no similar photos and no large files.
    public let smart: Bool
}

/// My Clutter: large files, exact copies, near-identical photos and old downloads in the person's own folders.
/// Everything here is theirs, so nothing is preselected and everything goes to the Trash.
public struct ClutterScanner: SectionScanner {
    public init() {}

    private static let large = 50_000_000
    private static let smallestCopy = 1_000_000, smallestSmartCopy = 100_000
    /// How many unreadable places are named; the rest are counted.
    private static let named = 8
    private static let allow = "If macOS is blocking it, allow Memory Guard in Privacy & Security, under Files and Folders or Full Disk Access."

    public func scan(_ context: ScanContext) async throws -> ScanFindings {
        let home = context.home, smart = context.options.smart, reader = ClutterReader()
        var limits: [String] = [], unreadable = Set<String>()
        func note(_ path: String) { unreadable.insert(path) }
        func part(_ from: Double, _ to: Double, _ doing: String) -> (String, Double) -> Void {
            { context.progress("\(doing) \($0)", from + (to - from) * min(1, $1)) }
        }
        let smallest = smart ? Self.smallestSmartCopy : Self.smallestCopy

        let synced = await CloudFolders.synced(home: home, run: context.run)
        let roots = try Self.roots(home, smart: smart, onError: note, limits: &limits).filter { root in
            guard synced.contains(root.path) else { return true }
            limits.append("\(root.name) was not searched, because iCloud keeps it in step: removing a file there removes it from your other devices.")
            return false
        }
        let found = try ClutterFiles.collect(roots, home: home, onError: note, progress: part(0, 0.3, "Searching")) { entry in
            let size = Int(entry.stat.raw.st_size)
            return size >= smallest || !smart && (entry.stat.used >= Self.large || SimilarPhotos.isWanted(entry.name, size: size))
        }
        var copies = try ClutterDuplicates.find(found.filter { $0.size >= smallest }, home: home, reader: reader,
                                                progress: part(0.3, smart ? 0.9 : 0.6, "Comparing"))

        var photos: [[ClutterFile]] = [], large: [ClutterFile] = [], opened: [ino_t: Date] = [:]
        if !smart {
            let known = Dictionary(copies.flatMap { set in set.files.map { ($0.inode, set.hash) } }) { first, _ in first }
            let looked = try await SimilarPhotos.find(found.filter { SimilarPhotos.isWanted($0.name, size: $0.size) }, known: known,
                                                      reader: reader, thumbnail: context.thumbnail, progress: part(0.6, 0.9, "Looking at"))
            photos = looked.sets
            if looked.skipped > 0 {
                limits.append("Only the newest \(Self.count(SimilarPhotos.limit)) pictures were compared for similar photos. \(Self.count(looked.skipped)) older ones were not.")
            }
            if looked.failed > 0 {
                limits.append("\(Self.count(looked.failed)) \(looked.failed == 1 ? "picture" : "pictures") could not be previewed, so similar photos may be missing.")
            }
            large = found.filter { $0.bytes >= Self.large }
                .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : ClutterPath.precedes($0.path, $1.path) }
            opened = try await Self.lastOpened(large, context.run)
        }
        let old = roots.contains { $0.name == "Downloads" }
            ? try OldDownloads.find(home: home, now: context.now, onError: note, progress: part(0.9, 1, "Checking")) : []

        // The service records each file as it is after this returns, so one that changed since it was compared must not be offered.
        copies = copies.map { .init(hash: $0.hash, files: $0.files.filter(\.isFresh)) }.filter { $0.files.count > 1 }
        photos = photos.map { $0.filter(\.isFresh) }.filter { $0.count > 1 }

        let places = unreadable.sorted(by: ClutterPath.precedes)
        limits += places.prefix(Self.named).map { "“\(ClutterPath.relative($0, to: home) ?? "Your home folder")” could not be read. \(Self.allow)" }
        if places.count > Self.named { limits.append("\(places.count - Self.named) more places could not be read. \(Self.allow)") }
        if !reader.refused.isEmpty {
            limits.append("\(Self.count(reader.refused.count)) \(reader.refused.count == 1 ? "file" : "files") could not be opened to look for copies. \(Self.allow)")
        }

        var groups = [ItemGroup(id: "duplicates", title: "Duplicates",
            note: "Files with exactly the same contents, with the likely original first. Copies made by macOS can share space, so removing one may free less than its size.",
            items: copies.flatMap { set in set.files.map { $0.item(home: home, set: set.hash, date: $0.modified) } })]
        if !smart {
            groups.append(ItemGroup(id: "similar", title: "Similar photos",
                note: "Pictures that look alike and were made within an hour of each other, with the largest file first. Photos inside the Photos library are not looked at.",
                items: photos.enumerated().flatMap { n, set in set.map { $0.item(home: home, set: "p\(n + 1)", date: $0.taken) } }))
            groups.append(ItemGroup(id: "large", title: "Large and old files",
                note: "Files of 50 MB or more. The date is when macOS last recorded the file being opened, read or changed, and it can be out of date.",
                items: large.filter(\.isFresh).map {
                    $0.item(home: home, date: opened[$0.inode] ?? max($0.opened, $0.modified), kind: ClutterKind.of($0.name))
                }))
        }
        groups.append(ItemGroup(id: "downloads", title: "Old downloads",
            note: "Items that arrived in Downloads, and last changed, 30 days ago or more. Folders that hold a code project or a photo library are left out.",
            items: old))
        context.progress("Finishing", 1)
        return ScanFindings(groups: groups, limits: limits, data: ClutterData(smart: smart))
    }

    private static let standard: Set = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"]

    /// The folders to look in. A folder that is left out for a reason the person may not expect is named in `limits`.
    private static func roots(_ home: String, smart: Bool, onError: (String) -> Void, limits: inout [String]) throws -> [FileTree.Entry] {
        let disk = try FileStat(at: home).raw.st_dev
        return FileTree.children(of: home) { path, _ in onError(path) }.filter { child in
            let name = child.name
            if ClutterPath.isHidden(name) || ["library", "applications"].contains(name.lowercased()) || smart && name != "Downloads" { return false }
            if child.stat.isLink, standard.contains(name) { limits.append("\(name) is a link to another place, so it was not searched.") }
            guard child.stat.isDirectory, child.stat.raw.st_dev == disk else { return false }
            if Policy.isCloudFolder(name) {
                limits.append("\(name) was not searched, because removing a file there can remove it from your other devices.")
                return false
            }
            if ClutterFiles.isProject(child.path) {
                limits.append("\(name) was not searched, because it is a code project.")
                return false
            }
            return !ClutterFiles.isClosed(child)
        }
    }

    /// When each file was last opened, by inode, where Spotlight knows it.
    private static func lastOpened(_ files: [ClutterFile], _ run: ToolRunner) async throws -> [ino_t: Date] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var out: [ino_t: Date] = [:]
        for start in stride(from: 0, to: files.count, by: 200) {
            try Task.checkCancellation()
            let some = files[start..<min(start + 200, files.count)]
            let answer = await run("/usr/bin/mdls", ["-raw", "-name", "kMDItemLastUsedDate"] + some.map(\.path)) ?? ""
            let said = answer.utf8.split(separator: 0, omittingEmptySubsequences: false).map { String(Substring($0)) }
            guard said.count == some.count else { continue } // a file left meanwhile, so the answers no longer line up
            for (file, text) in zip(some, said) { out[file.inode] = format.date(from: text) }
        }
        return out
    }

    private static func count(_ number: Int) -> String { number.formatted(.number.locale(Locale(identifier: "en_US"))) }
}

/// What sort of file a name suggests.
enum ClutterKind {
    private static let kinds: [(kind: ItemKind, extensions: Set<String>)] = [
        ("Movies", ["mp4", "m4v", "mov", "avi", "mkv", "webm", "wmv", "flv", "mpg", "mpeg", "mts", "m2ts", "3gp", "vob"]),
        ("Pictures", ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp", "psd", "psb", "ai", "svg", "dng", "cr2", "cr3",
                      "nef", "arw", "raf", "orf", "rw2"]),
        ("Music", ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "caf", "wma"]),
        ("Archives", ["zip", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "tar", "jar", "xip", "pkg"]),
        ("Disk images", ["dmg", "iso", "img", "sparseimage", "cdr", "vmdk", "vdi", "qcow2"]),
        ("Documents", ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "csv", "epub", "md", "odt",
                       "ods", "odp", "indd"]),
    ]

    static func of(_ name: String) -> ItemKind {
        let ending = ClutterPath.fileExtension(name)
        return kinds.first { $0.extensions.contains(ending) }?.kind ?? "Other"
    }
}
