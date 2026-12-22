import Foundation
import System

/// A failure whose message is written for the person, and is shown to them as it is.
public struct CareError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Moving things to the Trash. An app that belongs to the system (every App Store app does), or an app's protected
/// data folder, can be refused to Memory Guard; Finder may move it, after asking for an administrator's password in
/// its own window.
public struct TrashCan: Sendable {
    /// The tool that `script` must run.
    public static let scriptTool = "/usr/bin/osascript"

    private let home: String
    private let move: @Sendable (String) async throws -> Void
    private let script: @Sendable ([String]) async -> String?
    private let isGone: @Sendable (String) -> Bool

    /// - Parameters:
    ///   - move: the system call.
    ///   - script: runs `scriptTool` with these arguments; gives back its error text, or nil when it worked. It must
    ///     wait more than 10 minutes, since Finder may be waiting for a password.
    public init(home: String, move: @escaping @Sendable (String) async throws -> Void,
                script: @escaping @Sendable ([String]) async -> String?,
                isGone: @escaping @Sendable (String) -> Bool = { TrashCan.isMissing($0) }) {
        self.home = home
        self.move = move
        self.script = script
        self.isGone = isGone
    }

    public func trash(_ path: String) async throws {
        do { return try await move(path) } catch { if !mayAskFinder(path) { throw error } }
        if isGone(path) { return }
        // The path goes in as an argument, never as part of the script.
        let error = await script(Self.askFinder.flatMap { ["-e", $0] } + [path]) ?? ""
        if isGone(path) { return }
        if Self.cancelled.matches(error) { throw CareError("You cancelled it, so it was kept.") }
        if Self.notAllowed.matches(error) {
            throw CareError("Allow Memory Guard to control Finder in Privacy & Security, under Automation, then try again.")
        }
        throw CareError("macOS did not allow it. You can drag it to the Trash in Finder.")
    }

    /// True only when macOS says that nothing is there; any other error leaves it in doubt.
    public static func isMissing(_ path: String) -> Bool {
        do { _ = try FileStat(at: path); return false } catch { return error == .noSuchFileOrDirectory }
    }

    private func mayAskFinder(_ path: String) -> Bool {
        if Policy.installedApp.matches(path) { return true }
        return path.below(home).map(Self.sandboxData.matches) ?? false
    }

    private static let askFinder = ["on run argv", "with timeout of 600 seconds",
                                    "tell application \"Finder\" to delete (POSIX file (item 1 of argv) as alias)", "end timeout", "end run"]
    private static let sandboxData = Pattern(#"^Library/(Containers|Group Containers|Application Scripts)/[^/]+\z"#)
    private static let cancelled = Pattern(#"-128\b"#)
    private static let notAllowed = Pattern(#"-1743\b"#)
}
