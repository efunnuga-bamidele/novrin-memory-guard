import CRemoveFile
import Darwin
import Foundation
import System

enum Reason {
    static let gone = "It is no longer there."
    static let isPrivate = "It can hold bookmarks or saved passwords, so it stays."
    static let changed = "It changed since the scan. Scan again."
    static let isLink = "It is a link, not the item itself."
    static let linkedFolder = "Its folder is a link to somewhere else."
    static let unopened = "Memory Guard is not allowed to open it."
    static let refused = "macOS did not allow it."
    static let failed = "It could not be removed."
    static let onlyPart = "Only part of it was deleted."
    static let appMoved = "Its app is not where it was at the scan, so the data was kept. Scan again."
    static let appKept = "The app was not removed, so its data was kept."
    static let lastCopy = "It is the last copy, so it was kept."
    static let holdsLastCopy = "It is, or holds, the last copy of a duplicate file, so it was kept."
}

/// Which file a path led to at the scan, and what it looked like.
struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let isDirectory: Bool
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init(_ stat: FileStat) {
        device = stat.raw.st_dev
        inode = stat.raw.st_ino
        isDirectory = stat.isDirectory
        size = stat.raw.st_size
        seconds = stat.raw.st_mtimespec.tv_sec
        nanoseconds = stat.raw.st_mtimespec.tv_nsec
    }

    func isSameFile(as other: FileIdentity) -> Bool {
        device == other.device && inode == other.inode && isDirectory == other.isDirectory
    }

    func hasSameContent(as other: FileIdentity) -> Bool {
        size == other.size && seconds == other.seconds && nanoseconds == other.nanoseconds
    }
}

/// A listed item that has a path, with what is needed to check it again.
struct Target: Sendable {
    let path: String
    let mode: RemovalMode
    let identity: FileIdentity?

    /// Why this may not be removed now, or nil.
    func recheck(home: String) -> String? {
        let found = Result { () throws(Errno) in try FileStat(at: path) }
        let stat = try? found.get()
        if let no = Policy.refusal(path, mode: mode, home: home, isDirectory: stat?.isDirectory) { return no }
        guard let stat else {
            if case .failure(.noSuchFileOrDirectory) = found { return Reason.gone }
            return Reason.unopened
        }
        if stat.isLink { return Reason.isLink }
        for folder in path.parentsAndSelf.dropLast() {
            guard let parent = try? FileStat(at: folder) else { return Reason.gone }
            if parent.isLink { return Reason.linkedFolder }
        }
        let now = FileIdentity(stat)
        guard let identity, identity.isSameFile(as: now) else { return Reason.changed }
        // A single file must also have the size and time it had at the scan. The exception is what apps write to all the
        // time, which goes for good on its identity alone: caches, logs and browsing data in the Library, except Developer.
        if mode == .delete, let inside = path.below(home.appendingPath("Library")), !Self.developer.matches(inside) { return nil }
        if !stat.isDirectory { return identity.hasSameContent(as: now) ? nil : Reason.changed }
        if mode == .delete { return nil }
        // A walk that did not finish says nothing about what is inside, so it counts as private.
        if path.below(home.appendingPath("Library")) != nil, (try? FileTree.isVault(path)) ?? true { return Reason.isPrivate }
        return nil
    }

    private static let developer = Pattern("^Developer/")

    /// Whether this is still there, unchanged since the scan.
    var survives: Bool {
        guard let identity, let stat = try? FileStat(at: path) else { return false }
        let now = FileIdentity(stat)
        return identity.isSameFile(as: now) && identity.hasSameContent(as: now)
    }

    /// A permanent delete that stopped part-way: what it freed, and what is left.
    struct Partial: Error {
        let freed: Int
        let left: Int
        let cause: Errno
    }

    /// Deletes for good. When that fails after some of it already went, it throws `Partial` instead of the bare error.
    func deleteTellingPart() throws {
        let before = try FileTree.measure(path)
        do { try delete() } catch {
            let after = try FileTree.measure(path)
            if after.count >= before.count { throw error } // nothing went
            throw Partial(freed: max(0, before.bytes - after.bytes), left: after.bytes, cause: error)
        }
    }

    /// Deletes for good, with everything inside; links inside go as links.
    func delete() throws(Errno) {
        guard removefile(path, nil, removefile_flags_t(REMOVEFILE_RECURSIVE)) == 0 else { throw Errno(rawValue: errno) }
    }
}

extension Error {
    /// What to tell the person when a removal failed with this.
    var removalReason: String {
        if let error = self as? CareError { return error.message }
        return isPermission ? Reason.refused : Reason.failed
    }

    private var isPermission: Bool {
        if let error = self as? Errno { return error == .permissionDenied || error == .notPermitted }
        let error = self as NSError
        switch error.domain {
        case NSPOSIXErrorDomain where [Int(EPERM), Int(EACCES)].contains(error.code): return true
        case NSCocoaErrorDomain where [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code): return true
        default: break
        }
        if error.underlyingErrors.contains(where: \.isPermission) { return true }
        return permissionText.matches(error.localizedDescription)
    }
}

private let permissionText = Pattern("EPERM|EACCES|permission|not allowed", ignoringCase: true)
