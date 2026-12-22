import CryptoKit
import Foundation

/// Hashes files, one at a time, without holding more than one block of them. A file that is gone, changed or no
/// longer on this Mac gives nil.
final class ClutterReader {
    /// The files that macOS did not allow to be read.
    private(set) var refused = Set<String>()
    private let block = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16)
    private static let edge = 64 * 1024

    deinit { block.deallocate() }

    /// The SHA-256 of the first and last 64 KB.
    func edges(of file: ClutterFile) throws -> String? {
        try digest(file, [0..<min(Self.edge, file.size), max(0, file.size - Self.edge)..<file.size]) { _ in }
    }

    /// The SHA-256 of all of it. `onBytes` is told how much each step read.
    func whole(_ file: ClutterFile, onBytes: (Int) -> Void = { _ in }) throws -> String? {
        try digest(file, [0..<file.size], onBytes)
    }

    private func digest(_ file: ClutterFile, _ parts: [Range<Int>], _ onBytes: (Int) -> Void) throws -> String? {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return failed(file) }
        defer { close(descriptor) }
        // Looked at before the first byte: reading a file that iCloud has taken off this Mac would download it.
        guard isUnchanged(file, descriptor) else { return nil }
        var hash = SHA256()
        for part in parts {
            var at = part.lowerBound
            while at < part.upperBound {
                try Task.checkCancellation()
                let got = pread(descriptor, block.baseAddress, min(block.count, part.upperBound - at), off_t(at))
                guard got > 0 else { return got < 0 ? failed(file) : nil }
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: block[..<got]))
                at += got
                onBytes(got)
            }
        }
        guard isUnchanged(file, descriptor) else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func isUnchanged(_ file: ClutterFile, _ descriptor: Int32) -> Bool {
        var now = stat()
        return fstat(descriptor, &now) == 0 && file.matches(now)
    }

    private func failed(_ file: ClutterFile) -> String? {
        if errno == EACCES || errno == EPERM { refused.insert(file.path) }
        return nil
    }
}
