import AppKit
import MemoryCore
import SwiftUI

/// The menu-bar icon and its popover. A click opens the popover, a right click the menu.
@MainActor final class MenuBar: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover(), readings = PopoverReadings()
    private let memory: MemoryModel, show: (SectionID?) -> Void
    private var reading: Task<Void, Never>?
    private var attention: Bool?

    init(_ memory: MemoryModel, show: @escaping (SectionID?) -> Void) {
        self.memory = memory; self.show = show
        super.init()
        popover.behavior = .transient; popover.delegate = self
        item.button?.target = self; item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("Memory Guard")
        update()
    }
    func update() {
        item.button?.toolTip = memory.page?.menuBarTip ?? "Memory Guard"
        let now = memory.page?.menuBarNeedsAttention ?? false
        if now != attention { attention = now; item.button?.image = Self.icon(attention: now) }
    }

    var isOpen: Bool { popover.isShown }
    var popoverWindow: Int { popover.contentViewController?.view.window?.windowNumber ?? 0 }
    @objc private func clicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { return toggle() }
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Memory Guard", action: #selector(openWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Memory Guard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        if let button = item.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button) }
    }
    @objc private func openWindow() { show(nil) }

    func toggle() {
        if popover.isShown { return popover.performClose(nil) }
        guard let button = item.button else { return }
        let host = NSHostingController(rootView: PopoverView(readings: readings) { [weak self] id in self?.popover.performClose(nil); self?.show(id) })
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        reading = Task { [memory, readings] in
            async let tick: Void = memory.tick()
            readings.now = await memory.watcher.popover()
            await tick
            var pause = Duration.milliseconds(700) // the second read gives the first rates
            while (try? await Task.sleep(for: pause)) != nil {
                readings.now = await memory.watcher.popover()
                pause = .seconds(2)
            }
        }
    }
    func popoverDidClose(_ notification: Notification) {
        reading?.cancel(); reading = nil
        popover.contentViewController = nil
    }

    /// A memory chip with a pulse; with an orange dot when something needs a look.
    static func icon(attention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            (attention ? NSColor.labelColor : .black).set()
            let lines = NSBezierPath(roundedRect: NSRect(x: 3.75, y: 3.75, width: 10.5, height: 10.5), xRadius: 2.5, yRadius: 2.5)
            for y in [6.0, 9, 12] {
                lines.move(to: NSPoint(x: 1, y: y)); lines.line(to: NSPoint(x: 3, y: y))
                lines.move(to: NSPoint(x: 15, y: y)); lines.line(to: NSPoint(x: 17, y: y))
            }
            lines.move(to: NSPoint(x: 5.5, y: 9))
            for (x, y) in [(7.2, 9.0), (8.2, 11.4), (9.7, 6.6), (10.8, 9), (12.5, 9)] { lines.line(to: NSPoint(x: x, y: y)) }
            lines.lineWidth = 1.3; lines.lineCapStyle = .round; lines.lineJoinStyle = .round
            lines.stroke()
            if attention { NSColor.systemOrange.setFill(); NSBezierPath(ovalIn: NSRect(x: 11.5, y: 11.5, width: 6.5, height: 6.5)).fill() }
            return true
        }
        image.isTemplate = !attention
        return image
    }
}
