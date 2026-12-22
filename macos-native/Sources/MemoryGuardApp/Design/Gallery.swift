#if DEBUG
import AppKit

/// Shows the window with made-up results, for looking at the design. Debug builds only.
@MainActor public enum Gallery {
    public static func run() { NSApplication.shared.run() }
}
#endif
