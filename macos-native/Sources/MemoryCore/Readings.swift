import Foundation

public struct MemoryReading: Sendable, Equatable {
    public var total, available, used, compressed, compressedOriginal: Int

    /// Available is free (which holds the speculative pages) and inactive: what the system can hand a new
    /// app without squeezing anything. Compressed is what the compressor holds, original what went into it.
    public init(total: Int, pageSize: Int, freePages: Int, inactivePages: Int, compressorPages: Int, originalPages: Int) {
        self.total = total
        available = min(total, (freePages + inactivePages) * pageSize)
        used = max(0, total - available)
        compressed = compressorPages * pageSize
        compressedOriginal = originalPages * pageSize
    }
}

public struct SwapReading: Sendable, Equatable {
    public var total, used: Int
    public init(total: Int, used: Int) { self.total = total; self.used = used }
}

public enum MemoryLevel: String, Sendable, Comparable, CaseIterable {
    case ok, mild, high

    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical.
    public init?(pressure: Int) {
        switch pressure { case 1: self = .ok; case 2: self = .mild; case 4: self = .high; default: return nil }
    }

    /// macOS's own pressure, raised to high under 5% available and mild under 10%.
    public init(total: Int, available: Int, pressure: MemoryLevel?) {
        let share = total > 0 ? Double(available) / Double(total) : 1
        self = max(share < 0.05 ? .high : share < 0.10 ? .mild : .ok, pressure ?? .ok)
    }

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

public struct ProcessReading: Sendable, Equatable {
    public var pid, parent: Int32
    public var user: uid_t
    public var bytes: Int
    /// Only compared, to tell a process from a later one with the same pid.
    public var start: String
    /// What it was started as (its first argument), which `ps` calls comm.
    public var command: String

    public init(pid: Int32, parent: Int32, user: uid_t, bytes: Int, start: String, command: String) {
        self.pid = pid; self.parent = parent; self.user = user
        self.bytes = bytes; self.start = start; self.command = command
    }
}

public struct ProcessorTimes: Sendable, Equatable {
    public var idle, total: Int
    public init(idle: Int, total: Int) { self.idle = idle; self.total = total }

    /// Share of processor time in use since `earlier`, 0 to 100.
    func use(since earlier: ProcessorTimes?) -> Int? {
        guard let earlier, total > earlier.total else { return nil }
        let share = 1 - Double(idle - earlier.idle) / Double(total - earlier.total)
        return max(0, min(100, Words.percent(share)))
    }
}

public struct NetworkCounters: Sendable, Equatable {
    public var received, sent: Int
    public init(received: Int, sent: Int) { self.received = received; self.sent = sent }

    /// Adds up the real links (en0, en1…). A VPN tunnel's traffic also passes through one and would count twice.
    init?(links: [(name: String, received: Int, sent: Int)]) {
        let real = links.filter { $0.name.hasPrefix("en") && $0.name.count > 2 && $0.name.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) } }
        if real.isEmpty { return nil }
        self.init(received: real.reduce(0) { $0 + $1.received }, sent: real.reduce(0) { $0 + $1.sent })
    }
}

public struct BatteryReading: Sendable, Equatable {
    public var percent: Int
    public var charging, onPower: Bool
    /// "4:52", when macOS has an estimate.
    public var left: String?

    init(percent: Int, charging: Bool, onPower: Bool, minutes: Int) {
        self.percent = percent; self.charging = charging; self.onPower = onPower
        left = minutes > 0 ? "\(minutes / 60):" + String(format: "%02d", minutes % 60) : nil
    }
}

public struct DiskReading: Sendable, Equatable {
    public var total, free: Int
    public init(total: Int, free: Int) { self.total = total; self.free = free }
}

/// Everything read from the Mac. Nothing here changes anything.
public protocol SystemReadings: Sendable {
    func memory() -> MemoryReading
    func swap() -> SwapReading
    func pressure() -> MemoryLevel?
    func processes() -> [ProcessReading]
    func bundleIdentifier(ofApp path: String) -> String?
    func processor() -> ProcessorTimes?
    func network() -> NetworkCounters?
    func battery() -> BatteryReading?
    func disk(at path: String) -> DiskReading?
}
