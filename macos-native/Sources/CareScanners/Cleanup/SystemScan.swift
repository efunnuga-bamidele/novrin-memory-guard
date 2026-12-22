import CareCore
import Darwin
import Foundation
import System

/// What the Cleanup, Protection and Performance scans share.
enum SystemScan {
    /// Splits at every `byte`. A "/" or "." followed by a combining accent still separates, unlike with Characters.
    static func split(_ text: String, at byte: Character) -> [String] {
        text.utf8.split(separator: byte.asciiValue!, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    static func join(_ folder: String, _ name: String) -> String { "\(folder)/\(name)" }

    static func starts(_ text: String, with prefix: String) -> Bool { text.utf8.starts(with: prefix.utf8) }

    /// The name without ".app"; nil when it is not an app's. `anyCase` also takes ".APP".
    static func appName(_ name: String, anyCase: Bool = false) -> String? {
        let tail = String(decoding: name.utf8.suffix(4), as: UTF8.self)
        guard name.utf8.count > 4, (anyCase ? tail.lowercased() : tail) == ".app" else { return nil }
        return String(decoding: name.utf8.dropLast(4), as: UTF8.self)
    }

    static func isApple(_ id: String) -> Bool { starts(id.lowercased(), with: "com.apple.") }
}

extension SystemScan {
    /// The groups of one scan while they are filled, and the sentences about what could not be read.
    struct Draft {
        private(set) var groups: [ItemGroup<FoundItem>]
        private(set) var limits: [String] = []
        /// The groups that are not whole, so that an empty one is never called empty.
        private(set) var unread: Set<String> = []

        init(_ groups: [ItemGroup<FoundItem>]) { self.groups = groups }

        mutating func add(_ item: FoundItem, to id: String) { groups[index(id)].items.append(item) }

        mutating func limit(_ text: String) { if !limits.contains(text) { limits.append(text) } }

        /// `what` names the area; `many` picks "them" over "it".
        mutating func failed(_ ids: [String], _ what: String, many: Bool, _ error: Errno) {
            let denied = error == .notPermitted || error == .permissionDenied
            let text = "\(what) could not be read." + (denied ? " Give Memory Guard Full Disk Access to include \(many ? "them" : "it")." : "")
            limit(text)
            for id in ids {
                unread.insert(id)
                let note = groups[index(id)].note ?? ""
                if !note.contains(text) { groups[index(id)].note = note.isEmpty ? text : "\(note) \(text)" }
            }
        }

        /// The children of `folder`, or none when it is missing, unreadable or reached through a link (the service
        /// would refuse those).
        mutating func list(_ ids: [String], _ folder: String, _ what: String, many: Bool = false) -> [FileTree.Entry] {
            do {
                if try Self.isLinked(folder) {
                    limit("\(what) \(many ? "are" : "is") kept somewhere else through a link, so \(many ? "they were" : "it was") left alone.")
                    unread.formUnion(ids)
                    return []
                }
            } catch {
                if error != .noSuchFileOrDirectory { failed(ids, what, many: many, error) }
                return []
            }
            return FileTree.children(of: folder, onError: { failed(ids, what, many: many, $1) }).filter { !Self.isFinderFile($0.name) }
        }

        static func isFinderFile(_ name: String) -> Bool { name == ".DS_Store" || name == ".localized" }

        /// Whether the folder or one around it is a link. Throws when there is nothing at its end.
        private static func isLinked(_ folder: String) throws(Errno) -> Bool {
            var path = ""
            for part in SystemScan.split(folder, at: "/").dropFirst() {
                path = SystemScan.join(path, part)
                guard try FileStat(at: path).isLink else { continue }
                var target = stat()
                guard stat(folder, &target) == 0 else { throw Errno(rawValue: errno) }
                return true
            }
            return false
        }

        private func index(_ id: String) -> Int { groups.firstIndex { $0.id == id }! }
    }

    struct BrowserProfile {
        let path: String
        let browser: String
        let label: String
    }
}

extension SystemScan.Draft {
    /// The Chromium profiles on this Mac. What cannot be read counts for all of `ids`.
    mutating func profiles(home: String, for ids: [String]) -> [SystemScan.BrowserProfile] {
        let names = ["Google/Chrome": "Google Chrome", "BraveSoftware/Brave-Browser": "Brave Browser", "Arc/User Data": "Arc"]
        var found: [SystemScan.BrowserProfile] = []
        for folder in Policy.chromiumBrowsers {
            let browser = names[folder] ?? folder
            for entry in list(ids, "\(home)/Library/Application Support/\(folder)", "The \(browser) folder")
            where entry.stat.isDirectory && Self.isProfile(entry.name) {
                let label = entry.name == "Default" ? browser : "\(browser) (\(entry.name))"
                found.append(SystemScan.BrowserProfile(path: entry.path, browser: browser, label: label))
            }
        }
        return found
    }

    private static func isProfile(_ name: String) -> Bool {
        if name == "Default" || name == "Guest Profile" { return true }
        let number = name.utf8.dropFirst("Profile ".utf8.count)
        return SystemScan.starts(name, with: "Profile ") && !number.isEmpty && number.allSatisfy { (48...57).contains($0) }
    }
}
