import AppKit

/// Questions with a safe answer: Return and Escape both mean Cancel.
@MainActor enum Ask {
    static func alert(_ message: String, _ detail: String, _ button: String, _ style: NSAlert.Style) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message; alert.informativeText = detail; alert.alertStyle = style
        alert.addButton(withTitle: button).keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        return alert
    }
    /// A sheet on `window`, or a panel of its own when there is none.
    static func confirm(_ message: String, _ detail: String, _ button: String, _ style: NSAlert.Style, on window: NSWindow?) async -> Bool {
        let alert = alert(message, detail, button, style)
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window else { return event }
            alert.buttons[1].performClick(nil)
            return nil
        }
        defer { if let escape { NSEvent.removeMonitor(escape) } }
        NSApp.activate()
        guard let window else { return alert.runModal() == .alertFirstButtonReturn }
        window.deminiaturize(nil)
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
