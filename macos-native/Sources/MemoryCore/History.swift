import Foundation

/// What the app reads back from a line of the log.
struct LogEntry: Sendable, Decodable {
    struct Memory: Sendable, Decodable { var total: Int?, available: Int? }
    struct Group: Sendable, Decodable { var name: String?, bytes: Int? }
    var time: String
    var date: Date
    var kind, action, what: String?
    var level: MemoryLevel?
    var memory: Memory?
    var groups: [Group] = []

    private enum Key: String, CodingKey { case time, kind, action, what, level, memory, groups }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        time = try c.decode(String.self, forKey: .time)
        guard let read = LogTime.date(time) else { throw CocoaError(.formatting) }
        date = read
        kind = try? c.decode(String.self, forKey: .kind)
        action = try? c.decode(String.self, forKey: .action)
        what = try? c.decode(String.self, forKey: .what)
        level = (try? c.decode(String.self, forKey: .level)).flatMap(MemoryLevel.init)
        memory = try? c.decode(Memory.self, forKey: .memory)
        // Only a slowdown's apps are ever shown; a week holds ten thousand other readings.
        if level == .high { groups = Array(((try? c.decode([Group].self, forKey: .groups)) ?? []).prefix(3)) }
    }
}

/// log.jsonl, moved to log.1.jsonl at 10 MB. Lines once read are kept, so a tick reads only what is new.
struct LogFile {
    let folder: String
    var limit = 10 << 20
    private var kept: [LogEntry] = [], inode: UInt64 = 0, offset = 0

    init(folder: String) { self.folder = folder }
    private var path: String { folder + "/log.jsonl" }

    func append(_ fields: [JSON.Field], sync: Bool) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var s = stat()
        if stat(path, &s) == 0, s.st_size >= limit { rename(path, folder + "/log.1.jsonl") }
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        try handle.write(contentsOf: Data((JSON.object(fields).text() + "\n").utf8))
        if sync { try handle.synchronize() }
    }

    /// The last `days` days, newest first.
    mutating func entries(days: Double, now: Date) -> [LogEntry] {
        var s = stat()
        let there = stat(path, &s) == 0
        if !there || s.st_ino != inode || s.st_size < offset {
            kept = Self.parse(FileManager.default.contents(atPath: folder + "/log.1.jsonl") ?? Data()).entries
            offset = 0; inode = there ? s.st_ino : 0
        }
        if there, s.st_size > offset, let file = FileHandle(forReadingAtPath: path) {
            try? file.seek(toOffset: UInt64(offset))
            let new = Self.parse((try? file.readToEnd()) ?? Data())
            kept += new.entries; offset += new.used
        }
        let cutoff = now.addingTimeInterval(-days * 86400)
        kept.removeAll { $0.date < cutoff }
        return kept.enumerated().sorted { $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset > $1.offset }.map(\.element)
    }

    /// Reads whole lines only: one still being written is read next time.
    private static func parse(_ data: Data) -> (entries: [LogEntry], used: Int) {
        guard let end = data.lastIndex(of: 10) else { return ([], 0) }
        let decoder = JSONDecoder()
        return (data[..<end].split(separator: 10).compactMap { try? decoder.decode(LogEntry.self, from: $0) }, end + 1 - data.startIndex)
    }
}

public struct HistoryCounts: Sendable, Equatable {
    public var warnings = 0, slowdowns = 0, quits = 0

    /// A slowdown is each time the logged level became high.
    init(_ newestFirst: [LogEntry]) {
        var previous: MemoryLevel?
        for e in newestFirst.reversed() {
            if e.kind == "action", e.action == "notify" { warnings += 1 }
            if e.kind == "action", e.action == "close" { quits += 1 }
            guard e.kind == "snapshot", let level = e.level else { continue }
            if level == .high, previous != .high { slowdowns += 1 }
            previous = level
        }
    }
    init() {}
}

enum History {
    /// "Explain a slowdown": the slowdowns and actions, oldest first, as plain lines.
    static func explain(_ newestFirst: [LogEntry]) -> [String] {
        var lines: [String] = [], previous: MemoryLevel?
        for e in newestFirst.reversed() {
            if e.kind == "snapshot" {
                if e.level == .high, previous != .high {
                    let top = e.groups.map { "\($0.name ?? "") \(Words.size($0.bytes ?? 0))" }.joined(separator: ", ")
                    lines.append("\(e.time): memory nearly full (\(Words.size(e.memory?.available ?? 0)) free). Biggest: \(top.isEmpty ? "nothing large" : top).")
                }
                previous = e.level
            } else if e.kind == "action" { lines.append("\(e.time): \(e.what ?? "")") }
        }
        return lines.isEmpty ? ["No slowdowns or actions in the log."] : lines
    }

    /// The highest used share of memory in each of 42 slices of the last 7 days; nil where nothing was logged.
    static func trend(_ entries: [LogEntry], now: Date) -> [Double?] {
        let span = 7 * 86400.0, start = now.addingTimeInterval(-span)
        var out = [Double?](repeating: nil, count: 42)
        for e in entries where e.kind == "snapshot" && e.date >= start && e.date <= now {
            guard let total = e.memory?.total, total > 0, let available = e.memory?.available else { continue }
            let i = min(41, Int(e.date.timeIntervalSince(start) / span * 42))
            out[i] = max(out[i] ?? 0, min(1, max(0, Double(total - available) / Double(total))))
        }
        return out
    }
}
