import AppKit

/// Starts the app: the window, the menu bar item and the live system calls.
@MainActor public enum Host {
    public static func run() { NSApplication.shared.run() }
}
