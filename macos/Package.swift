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
        .target(name: "CareCore", dependencies: ["CRemoveFile"]),
        .target(name: "CRemoveFile"),
        // One folder per section: Cleanup, Protection, Performance, Apps, Clutter, Lens.
        .target(name: "CareScanners", dependencies: ["CareCore"]),
        // The memory watcher: readings, levels, suggestions, history.
        .target(name: "MemoryCore"),
        // The window's model and section descriptions. It becomes an executableTarget once the app host is added.
        .target(name: "MemoryGuardApp", dependencies: ["CareCore", "CareScanners", "MemoryCore"]),
        .testTarget(name: "MemoryGuardAppTests", dependencies: ["MemoryGuardApp", "CareCore", "CareScanners", "MemoryCore"]),
        // The whole app is the library above; these two only start it.
        .executableTarget(name: "NovrinMemoryGuard", dependencies: ["MemoryGuardApp"]),
        // Shows the design with made-up results, for looking at it and taking pictures. Never shipped.
        .executableTarget(name: "DesignGallery", dependencies: ["MemoryGuardApp", "CareCore", "CareScanners"]),
        .testTarget(name: "CareCoreTests", dependencies: ["CareCore"]),
        .testTarget(name: "CareScannersTests", dependencies: ["CareScanners", "CareCore"]),
        .testTarget(name: "MemoryCoreTests", dependencies: ["MemoryCore"]),
    ],
    swiftLanguageModes: [.v6]
)
