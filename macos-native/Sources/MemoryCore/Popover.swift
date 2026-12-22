import Foundation

/// Everything the menu-bar popover shows. Read every 2 seconds while it is open.
public struct Popover: Sendable, Equatable {
    public struct Gauge: Sendable, Equatable {
        /// Length of the ring, 0 to 1; nil when unknown.
        public var share: Double?
        public var value, sub: String
        public var warn = false
    }
    public struct Row: Sendable, Equatable { public var name, value: String }
    public var line = "Reading…"
    public var memory: Gauge?
    public var processor: Gauge
    public var disk: Gauge?
    public var battery: Gauge
    public var down, up: String
    public var top: [Row] = []

    init(_ now: Activity, page: MemoryPage?) {
        if let page {
            memory = Gauge(share: page.usedShare, value: "\(page.usedPercent)%", sub: "\(Words.size(page.memory.available)) free", warn: page.level != .ok)
            line = switch page.level { case .ok: "Memory pressure is low"; case .mild: "Memory pressure is rising"; case .high: "Memory is nearly full" }
            top = page.groups.prefix(3).map { Row(name: $0.name, value: Words.size($0.bytes)) }
        }
        processor = Gauge(share: now.processor.map { Double($0) / 100 }, value: now.processor.map { "\($0)%" } ?? "–", sub: "in use now", warn: now.processor ?? 0 >= 90)
        disk = now.disk.map { d in
            let free = d.total > 0 ? Double(d.free) / Double(d.total) : 0
            return Gauge(share: 1 - free, value: Words.diskSize(d.free), sub: "free of \(Words.diskSize(d.total))", warn: free < 0.1)
        }
        battery = now.battery.map { b in
            Gauge(share: Double(b.percent) / 100, value: "\(b.percent)%",
                  sub: b.charging ? "charging" : b.onPower ? "on power" : b.left.map { "\($0) left" } ?? "on battery", warn: !b.onPower && b.percent <= 15)
        } ?? Gauge(share: nil, value: "–", sub: "no battery")
        down = Words.rate(now.down)
        up = Words.rate(now.up)
    }
}

/// Processor, disk, battery and network. Rates come from the difference between two reads.
struct Activity: Sendable, Equatable {
    var processor: Int?
    var disk: DiskReading?
    var battery: BatteryReading?
    var down, up: Double?

    struct Counters: Sendable { var time: Date, processor: ProcessorTimes?, network: NetworkCounters? }

    init(_ system: any SystemReadings, home: String, now: Date, last: inout Counters?) {
        let current = Counters(time: now, processor: system.processor(), network: system.network())
        let seconds = last.map { now.timeIntervalSince($0.time) } ?? 0
        func rate(_ key: KeyPath<NetworkCounters, Int>, _ before: NetworkCounters?) -> Double? {
            guard seconds > 0, let a = before?[keyPath: key], let b = current.network?[keyPath: key], b >= a else { return nil }
            return Double(b - a) / seconds
        }
        processor = current.processor?.use(since: last?.processor)
        disk = system.disk(at: home)
        battery = system.battery()
        down = rate(\.received, last?.network)
        up = rate(\.sent, last?.network)
        last = current
    }
}
