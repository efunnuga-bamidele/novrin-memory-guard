import AppKit

/// The app, Edit and Window menus. Copy and paste in the window's search field need the Edit menu.
@MainActor enum MainMenu {
    static func make(_ app: String) -> NSMenu {
        let main = NSMenu(), services = NSMenu(title: "Services")
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ also: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if !key.isEmpty { item.keyEquivalentModifierMask = also.union(.command) }
            return item
        }
        @discardableResult func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title), holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menu.items = items; holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        let servicesItem = item("Services", nil)
        servicesItem.submenu = services
        menu(app, [item("About \(app)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(), servicesItem, .separator(),
                   item("Hide \(app)", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", .option),
                   item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                   item("Quit \(app)", #selector(NSApplication.terminate(_:)), "q")])
        menu("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", .shift), .separator(),
                      item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
                      item("Delete", #selector(NSText.delete(_:))), item("Select All", #selector(NSText.selectAll(_:)), "a")])
        let window = menu("Window", [item("Close", #selector(NSWindow.performClose(_:)), "w"), item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                                     item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
                                     item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))])
        NSApp.servicesMenu = services; NSApp.windowsMenu = window
        return main
    }
}
