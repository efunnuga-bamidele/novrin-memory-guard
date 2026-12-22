// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MemoryGuard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CareCore", targets: ["CareCore"]),
        .library(name: "CareScanners", targets: ["CareScanners"]),
        .library(name: "MemoryCore", targets: ["MemoryCore"]),
    ],
    targets: [
        // What may be removed, and the only code that removes it.
        .target(name: "CareCore"),
        // One folder per section: Cleanup, Protection, Performance, Apps, Clutter, Lens.
        .target(name: "CareScanners", dependencies: ["CareCore"]),
        // The memory watcher: readings, levels, suggestions, history.
        .target(name: "MemoryCore"),
        .testTarget(name: "CareCoreTests", dependencies: ["CareCore"]),
        .testTarget(name: "CareScannersTests", dependencies: ["CareScanners", "CareCore"]),
        .testTarget(name: "MemoryCoreTests", dependencies: ["MemoryCore"]),
    ],
    swiftLanguageModes: [.v6]
)
