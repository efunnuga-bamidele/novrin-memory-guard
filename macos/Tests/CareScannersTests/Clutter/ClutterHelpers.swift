@testable import CareCore
import Foundation
import Testing
@testable import CareScanners

let clutterDay: TimeInterval = 86_400

func clutterBlock(_ size: Int, _ fill: UInt8 = 1) -> Data { Data(repeating: fill, count: size) }
func clutterDate(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

/// Says that no folder is kept in step by iCloud, and nothing else.
let clutterTools = ToolRunner { tool, _, _ in tool.contains("defaults") || tool.contains("xattr") ? "" : nil }

extension TempHome {
    @discardableResult func clutterPut(_ rel: String, _ data: Data, _ when: Date? = nil) -> String {
        let path = put(rel, "")
        try! data.write(to: URL(fileURLWithPath: path))
        if let when { clutterTouch(rel, when) }
        return path
    }

    func clutterTouch(_ rel: String, _ when: Date) {
        let time = timeval(tv_sec: Int(when.timeIntervalSince1970), tv_usec: 0)
        #expect(utimes(at(rel), [time, time]) == 0)
    }

    func clutterAppend(_ rel: String, _ text: String) {
        let file = FileHandle(forWritingAtPath: at(rel))!
        file.seekToEndOfFile()
        file.write(Data(text.utf8))
        try! file.close()
    }

    /// A file with a size but nothing on the disk, as iCloud leaves one it has taken off this Mac.
    @discardableResult func clutterPutAway(_ rel: String, _ size: off_t) -> String {
        let path = put(rel, "")
        #expect(truncate(path, size) == 0)
        #expect(try! FileStat(at: path).isDataless, "this disk must keep empty files sparse")
        return path
    }

    func clutterFile(_ rel: String) throws -> ClutterFile {
        ClutterFile(FileTree.Entry(path: at(rel), name: ClutterPath.components(rel).last!, stat: try FileStat(at: at(rel))))
    }

    func clutterScan(now: Date = Date(), smart: Bool = false, run: ToolRunner = clutterTools,
                     thumbnail: @escaping @Sendable (String) async -> [UInt8]? = { _ in nil },
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ScanFindings {
        try await ClutterScanner().scan(ScanContext(home: path, now: now, options: ScanOptions(smart: smart), run: run,
                                                    thumbnail: thumbnail, report: { text, _ in progress(text) }))
    }
}

extension ScanFindings {
    func clutterItems(_ group: String) throws -> [FoundItem] { try #require(groups.first { $0.id == group }).items }
    func clutterNames(_ group: String) throws -> [String] { try clutterItems(group).map(\.name).sorted() }
}

/// A 9 x 8 thumbnail from 64 bits. `flip` lists the bits to turn over.
func clutterGrey(_ flip: Set<Int> = []) -> [UInt8] {
    (0..<8).flatMap { y in
        var value = 120, row = [UInt8(120)]
        for x in 0..<8 {
            value += ((x + y) % 2 == 1) != flip.contains(y * 8 + x) ? -10 : 10
            row.append(UInt8(value))
        }
        return row
    }
}
