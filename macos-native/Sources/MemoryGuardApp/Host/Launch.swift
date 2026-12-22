import AppKit
import CareCore

/// Which home folder the app looks after, and where its own files go.
struct Launch: Sendable {
    /// Canonical, or nothing in it could be removed.
    let home: String
    let support: String
    /// A test copy on a made-up home: it changes nothing outside that folder. Debug builds only.
    let isTrial: Bool
    /// What a test copy answers to anything it must not do. `build-app.sh` also looks for this text: a release build has none of it.
    static let refusal: String? = {
        #if DEBUG
        "This is a test copy on a made-up home, so it does not do that."
        #else
        nil
        #endif
    }()

    init(environment: [String: String] = ProcessInfo.processInfo.environment, userHome: String = NSHomeDirectory()) {
        var home = userHome, support: String?, isTrial = false
        #if DEBUG
        if let made = environment["MG_HOME"], !made.isEmpty { home = made; isTrial = true }
        if let folder = environment["MG_SUPPORT"], !folder.isEmpty { support = folder }
        #endif
        if let real = realpath(home, nil) { home = String(cString: real); free(real) }
        self.home = home
        self.support = support ?? home + "/Library/Application Support/Novrin Memory Guard"
        self.isTrial = isTrial
    }

    /// Whether macOS opened the app at login rather than a person. Ask while the app is starting.
    static func wasAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// One copy of the app per support folder. The lock goes when the process does, however it ends.
struct InstanceLock {
    static let show = Notification.Name("org.novrin.memoryguard.show")
    private let file: Int32
    /// Nil when another copy has it.
    init?(folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        file = open(folder + "/instance.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        // A folder that cannot be written must not keep the app from opening.
        if file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { close(file); return nil }
    }
}
