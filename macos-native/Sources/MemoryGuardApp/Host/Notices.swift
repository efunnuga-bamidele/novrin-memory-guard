import MemoryCore
import UserNotifications

/// The warnings as notifications. Clicking one opens the Memory page; its button mutes the app.
@MainActor final class Notices: NSObject, UNUserNotificationCenterDelegate {
    private let open: () -> Void, mute: (AppGroup.ID) -> Void
    init(open: @escaping () -> Void, mute: @escaping (AppGroup.ID) -> Void) {
        self.open = open; self.mute = mute
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// macOS asks for permission at the first one.
    func show(_ warning: MemoryWarning) {
        let content = UNMutableNotificationContent()
        content.title = warning.title; content.body = warning.body; content.sound = .default
        let group = warning.group?.id
        if let group { content.userInfo = ["group": group] }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            if let group, let button = warning.muteButton {
                content.categoryIdentifier = "mute.\(group)"
                let action = UNNotificationAction(identifier: "mute", title: button)
                let known = await center.notificationCategories().filter { $0.identifier != content.categoryIdentifier }
                center.setNotificationCategories(known.union([UNNotificationCategory(identifier: content.categoryIdentifier, actions: [action], intentIdentifiers: [])]))
            }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let action = response.actionIdentifier, group = response.notification.request.content.userInfo["group"] as? String
        Task { @MainActor in
            if action == "mute", let group { mute(group) } else if action == UNNotificationDefaultActionIdentifier { open() }
        }
        done()
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}
