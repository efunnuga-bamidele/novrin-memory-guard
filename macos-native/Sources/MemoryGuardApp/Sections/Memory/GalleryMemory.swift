#if DEBUG
import CareCore
import Foundation
import MemoryCore
import os

/// A made-up Mac for the gallery's Memory page: calm, pressure, first (no history yet) or many (long names). `scan` shows it before the first reading.
struct GalleryMemory: SystemReadings {
    let scene: String
    private let reads = OSAllocatedUnfairLock(initialState: 0)
    private static let apps: [(String, Double)] = [("Atelier", 4.1), ("Google Chrome", 3.6), ("Terminal", 2.2), ("Orchard Mail", 1.4), ("Lumen Notes", 0.8), ("Kestrel", 0.4)]
    private var isTight: Bool { scene == "pressure" }

    @MainActor static func model(_ home: String, _ scene: String, say: @escaping @MainActor (String) -> Void) throws -> MemoryModel {
        let folder = home + "/memory"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if scene != "first" {
            let time = ISO8601DateFormatter(), week = stride(from: 167.0, to: 0, by: -0.5).filter { !(60...78).contains($0) } // the Mac was off for a while
            try week.map { hours in
                let used = 0.62 + 0.17 * sin(hours / 4) + 0.12 * sin(hours / 17), isHigh = scene == "pressure" && used > 0.9
                return #"{"time":"\#(time.string(from: Date(timeIntervalSinceNow: -hours * 3600)))","kind":"snapshot","level":"\#(isHigh ? "high" : "ok")","memory":{"total":1000,"available":\#(Int(1000 * (1 - used)))},"groups":[{"name":"Atelier","bytes":4402341478}]}"# + "\n"
            }.joined().write(toFile: folder + "/log.jsonl", atomically: true, encoding: .utf8)
            try #"{"warnLow":true,"muted":["com.example.Kestrel"],"budgets":{"com.example.Atelier":\#((isTight(scene) ? 6 : 10) << 29),"com.example.Away":2147483648}}"#.write(toFile: folder + "/settings.json", atomically: true, encoding: .utf8)
        }
        return MemoryModel(MemoryGuard(folder: folder, home: home, system: GalleryMemory(scene: scene), own: nil), .init(
            warn: { _ in }, say: say, confirmQuit: { _ in try? await Task.sleep(for: .seconds(2)); return true }, askToQuit: { _ in false }, terminate: { _ in EPERM },
            opensAtLogin: { false }, setOpensAtLogin: { _ in throw CareError("Open at login could not be changed.") }))
    }
    private static func isTight(_ scene: String) -> Bool { scene == "pressure" }

    func memory() -> MemoryReading {
        let pages = isTight ? 46 : 420 - 60 * reads.withLock { $0 += 1; return min($0, 2) }
        return MemoryReading(total: 16 << 30, pageSize: 1 << 24, freePages: pages, inactivePages: 0, compressorPages: isTight ? 230 : 70, originalPages: isTight ? 610 : 200)
    }
    func swap() -> SwapReading { SwapReading(total: isTight ? 6 << 30 : 2 << 30, used: isTight ? 5 << 30 : 1 << 28) }
    func pressure() -> MemoryLevel? { isTight ? .high : .ok }
    func processes() -> [ProcessReading] {
        let long = ["Northwind Field Recorder and Transcription Studio 2026", "Paperlane", "Tidewater Accounts for Small Businesses", "Harbour", "Sundial", "Quillworks Professional", "Marble"]
        let apps = Self.apps + (scene == "many" ? long.enumerated().map { ($1, 5.2 - Double($0) * 0.6) } : []), isLater = reads.withLock { $0 > 1 }
        return apps.enumerated().map { n, app in
            let size = isLater && app.0 == "Google Chrome" ? app.1 + 1.3 : app.1, folder = app.0 == "Terminal" ? "/System/Applications/Utilities" : "/Applications"
            return ProcessReading(pid: Int32(9000 + n), parent: 1, user: getuid(), bytes: Int(size * Double(1 << 30)), start: "a", command: "\(folder)/\(app.0).app/Contents/MacOS/A")
        }
    }
    func bundleIdentifier(ofApp path: String) -> String? { "com.example." + ((path as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: " ", with: "-") }
    func processor() -> ProcessorTimes? { nil }
    func network() -> NetworkCounters? { nil }
    func battery() -> BatteryReading? { nil }
    func disk(at path: String) -> DiskReading? { nil }
}
#endif
