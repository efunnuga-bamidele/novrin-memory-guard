import Foundation

/// Runs a tool and gives back what it printed, or nil when it failed or took too long.
public struct ToolRunner: Sendable {
    private let body: @Sendable (_ tool: String, _ arguments: [String], _ timeout: Duration) async -> String?

    public init(_ body: @escaping @Sendable (_ tool: String, _ arguments: [String], _ timeout: Duration) async -> String?) {
        self.body = body
    }

    public func callAsFunction(_ tool: String, _ arguments: [String], timeout: Duration = .seconds(20)) async -> String? {
        await body(tool, arguments, timeout)
    }
}

/// Whether iCloud keeps this Mac's Desktop and Documents in step with other devices.
public enum CloudFolders {
    static let reason = "iCloud keeps this folder in step, so removing it here removes it from your other devices."
    private static let mark = Pattern(#"com\.apple\.icloud\.desktop"#, ignoringCase: true)

    /// The synced ones of ~/Desktop and ~/Documents. Finder's setting and the mark macOS puts on the folder are both asked.
    public static func synced(home: String, run: ToolRunner) async -> [String] {
        async let desktop = isSynced(home.appendingPath("Desktop"), setting: "FXICloudDriveDesktop", run)
        async let documents = isSynced(home.appendingPath("Documents"), setting: "FXICloudDriveDocuments", run)
        return [await desktop, await documents].compactMap { $0 }
    }

    private static func isSynced(_ folder: String, setting: String, _ run: ToolRunner) async -> String? {
        async let asked = run("/usr/bin/defaults", ["read", "com.apple.finder", setting])
        async let listed = run("/usr/bin/xattr", [folder])
        let (set, marks) = (await asked, await listed)
        // When neither could be asked, the folder is treated as synced: leaving it alone is the safe mistake.
        if set == nil, marks == nil { return access(folder, F_OK) == 0 ? folder : nil }
        let on = set?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
        return on || mark.matches(marks ?? "") ? folder : nil
    }

    static func contain(_ path: String, _ folders: [String]) -> Bool {
        folders.contains { path.sameBytes(as: $0) || path.below($0) != nil }
    }
}
