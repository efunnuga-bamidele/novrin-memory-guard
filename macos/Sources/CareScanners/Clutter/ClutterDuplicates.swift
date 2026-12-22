/// Files with exactly the same contents: same size, then same first and last 64 KB, then the same SHA-256 of all of it.
enum ClutterDuplicates {
    struct Copies {
        let hash: String
        /// The likely original first.
        var files: [ClutterFile]
        /// What keeping only one of them could free.
        fileprivate var spare: Int { (files.count - 1) * files[0].bytes }
    }

    /// The most space first.
    static func find(_ files: [ClutterFile], home: String, reader: ClutterReader, progress: (String, Double) -> Void) throws -> [Copies] {
        let sizes = groups(of: files) { $0.size }
        let total = Double(sizes.reduce(0) { $0 + $1.key * $1.files.count })
        var found: [Copies] = [], done = 0
        for (size, sameSize) in sizes {
            let end = done + size * sameSize.count
            let alike = try groups(of: sameSize) { file in
                progress(file.name, Double(done) / total)
                return try reader.edges(of: file)
            }
            for (_, candidates) in alike {
                let equal = try groups(of: candidates) { file in
                    try reader.whole(file) { done += $0; progress(file.name, Double(done) / total) }
                }
                found += equal.map { Copies(hash: $0.key, files: $0.files.sorted(by: OriginalFirst(home: home).callAsFunction)) }
            }
            done = end
        }
        return found.sorted { $0.spare != $1.spare ? $0.spare > $1.spare : ClutterPath.precedes($0.files[0].path, $1.files[0].path) }
    }

    /// The files that share a key with another one, in the order they came. A file without a key is left out.
    private static func groups<Key: Hashable>(of files: [ClutterFile], by key: (ClutterFile) throws -> Key?) rethrows
        -> [(key: Key, files: [ClutterFile])] {
        var groups: [(key: Key, files: [ClutterFile])] = [], places: [Key: Int] = [:]
        for file in files {
            guard let key = try key(file) else { continue }
            if let place = places[key] { groups[place].files.append(file) }
            else { places[key] = groups.count; groups.append((key, [file])) }
        }
        return groups.filter { $0.files.count > 1 }
    }
}
