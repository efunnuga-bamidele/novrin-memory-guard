import Foundation

/// Photos that look nearly the same and were taken close together, by a 64-bit difference hash of a 9 x 8 grey thumbnail.
enum SimilarPhotos {
    struct Photo: Sendable {
        let hash: UInt64
        let file: ClutterFile
    }

    struct Result {
        /// The largest file first in each.
        var sets: [[ClutterFile]]
        /// How many pictures gave no thumbnail.
        var failed: Int
        /// How many older pictures were over the limit.
        var skipped: Int
    }

    static let limit = 4000
    static let atOnce = 8
    private static let sizes = 50_000...80_000_000
    private static let pictures: Set = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]
    private static let greatestDistance = 6
    private static let hour: TimeInterval = 3600
    // A thumbnail needs this many sideways steps of this size; with fewer, its hash is only noise.
    private static let step = 3, fewestSteps = 16

    static func isWanted(_ name: String, size: Int) -> Bool {
        sizes.contains(size) && pictures.contains(ClutterPath.fileExtension(name))
    }

    /// Nil for a thumbnail too plain to compare.
    static func hash(_ grey: [UInt8]) -> UInt64? {
        var hash: UInt64 = 0, steps = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let drop = Int(grey[y * 9 + x]) - Int(grey[y * 9 + x + 1])
                if abs(drop) >= step { steps += 1 }
                if drop > 0 { hash |= 1 << UInt64(y * 8 + x) }
            }
        }
        return steps >= fewestSteps ? hash : nil
    }

    /// Every photo in a set is alike and close in time to every other, so sets cannot chain.
    static func group(_ photos: [Photo]) -> [[Photo]] {
        var sets: [[Photo]] = [], open = 0
        let inOrder = photos.sorted {
            $0.file.taken != $1.file.taken ? $0.file.taken < $1.file.taken : ClutterPath.precedes($0.file.path, $1.file.path)
        }
        for photo in inOrder {
            while open < sets.count, photo.file.taken.timeIntervalSince(sets[open][0].file.taken) > hour { open += 1 }
            let match = sets[open...].firstIndex { $0.allSatisfy { ($0.hash ^ photo.hash).nonzeroBitCount <= greatestDistance } }
            if let match { sets[match].append(photo) } else { sets.append([photo]) }
        }
        return sets.filter { $0.count > 1 }
    }

    /// `known`: the hashes already worked out for exact copies, by inode.
    static func find(_ files: [ClutterFile], known: [ino_t: String], reader: ClutterReader,
                     thumbnail: @escaping @Sendable (String) async -> [UInt8]?,
                     isFresh: @escaping @Sendable (ClutterFile) -> Bool = { $0.isFresh },
                     progress: (String, Double) -> Void) async throws -> Result {
        let newest = files.sorted { $0.taken != $1.taken ? $0.taken > $1.taken : ClutterPath.precedes($0.path, $1.path) }.prefix(limit)
        var photos: [Photo] = [], failed = 0
        try await withThrowingTaskGroup(of: Look.self) { group in
            func note(_ look: Look?) {
                switch look {
                case .photo(let photo): photos.append(photo)
                case .failed: failed += 1
                case .nothing, nil: break
                }
            }
            for (n, file) in newest.enumerated() {
                if n >= atOnce { note(try await group.next()) }
                try Task.checkCancellation()
                progress(file.name, Double(n + 1) / Double(newest.count))
                group.addTask { await look(at: file, thumbnail, isFresh) }
            }
            for try await look in group { note(look) }
        }
        try Task.checkCancellation() // pictures that a cancelled preview gave up on must not count as failed
        let sets = try self.group(photos).map { set in
            let files = set.map(\.file).sorted {
                if $0.size != $1.size { return $0.size > $1.size }
                return $0.taken != $1.taken ? $0.taken < $1.taken : ClutterPath.precedes($0.path, $1.path)
            }
            return try distinct(files, known, reader)
        }
        return Result(sets: sets.filter { $0.count > 1 }, failed: failed, skipped: files.count - newest.count)
    }

    private enum Look { case photo(Photo), failed, nothing }

    private static func look(at file: ClutterFile, _ thumbnail: @Sendable (String) async -> [UInt8]?,
                             _ isFresh: @Sendable (ClutterFile) -> Bool) async -> Look {
        guard isFresh(file) else { return .nothing }
        guard let grey = await thumbnail(file.path), grey.count == 72 else { return isFresh(file) ? .failed : .nothing }
        return hash(grey).map { .photo(Photo(hash: $0, file: file)) } ?? .nothing
    }

    /// One of each group of byte-identical files; those belong to the duplicates.
    private static func distinct(_ files: [ClutterFile], _ known: [ino_t: String], _ reader: ClutterReader) throws -> [ClutterFile] {
        var seen = Set<String>()
        return try files.filter { file in
            guard files.contains(where: { $0.inode != file.inode && $0.size == file.size }) else { return true }
            guard let hash = try known[file.inode] ?? reader.whole(file) else { return false }
            return seen.insert(hash).inserted
        }
    }
}
