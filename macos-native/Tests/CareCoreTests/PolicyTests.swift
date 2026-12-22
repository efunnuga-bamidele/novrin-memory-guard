import Testing
@testable import CareCore

private let home = "/Users/x"

private func expect(_ allowed: Bool, _ mode: RemovalMode, _ paths: [String], in folder: String = home + "/") {
    for path in paths { #expect((Policy.refusal(folder + path, mode: mode, home: home) == nil) == allowed, "\(mode) \(path)") }
}

@Suite struct PolicyTests {
    @Test func deletingForGoodIsLimitedToCachesLogsBrowsingDataAndTheTrash() {
        expect(true, .delete, ["Library/Caches/a", "Library/Logs/a.log", ".Trash/x", "Library/Developer/Xcode/DerivedData/App-abc", ".npm/_cacache/tmp",
            "Library/Containers/com.a/Data/Library/Caches/x", "Library/Application Support/Google/Chrome/Default/History",
            "Library/Application Support/BraveSoftware/Brave-Browser/Profile 2/Network/Cookies", "Library/Application Support/Slack/Cache",
            "Library/Application Support/Firefox/Profiles/ab.default/cookies.sqlite"])
        expect(false, .delete, ["Library/Caches", ".Trash", "Library", "Documents/a.txt", "Library/Caches/CloudKit/x",
            "Library/Application Support/Google/Chrome/Default/Login Data", "Library/Application Support/Google/Chrome/Default/Bookmarks",
            "Library/Application Support/Google/Chrome/Default", "Library/Application Support/Firefox/Profiles/ab.default/places.sqlite",
            "Library/Application Support/Firefox/Profiles/ab.default/logins.json", "Library/Application Support/Firefox/Profiles/ab.default/key4.db",
            "Library/Containers/com.a/Data/Documents/x"])
        expect(false, .delete, ["/Applications/A.app", home], in: "")
    }

    @Test func theTrashNeverTakesWhatIsNotThePersonsToRemove() {
        expect(true, .trash, ["Downloads/a.dmg", "Documents/old/b.zip", "Library/Application Support/Foo", "Library/Preferences/com.foo.plist",
            "Library/Containers/com.foo", "Applications/Foo.app", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/a"])
        expect(false, .trash, ["Downloads", "Documents", "Library", "Library/Keychains", "Library/Keychains/login.keychain-db", "Library/Mail/V10", "Library/Messages/chat.db",
            "Library/Mobile Documents/a", "Library/CloudStorage/Dropbox/a", "Pictures/Photos Library.photoslibrary", "Pictures/Photos Library.photoslibrary/originals/1.heic",
            ".ssh/id_ed25519", "code/.git", "Dropbox/a", "OneDrive - Work/a", "Google Drive/a", "Library/Application Support", "Library/Application Support/AddressBook",
            "Library/Application Support/MobileSync", "Library/Preferences/com.apple.finder.plist", "Library/Containers/com.apple.mail", "Library/Application Support/Foo/deep",
            "Downloads/../.ssh/a", "Downloads/a/", "Downloads//a", "Downloads/a\0b"])
        expect(true, .trash, ["/Applications/Foo.app", "/Applications/Utilities2/Foo.app"], in: "")
        expect(false, .trash, ["/Applications", "/System/Applications/Mail.app", "/Applications/Foo.app/Contents/Bar.app", "/Users/y/Downloads/a", "/Library/Caches/a",
            "/Applications/Novrin Memory Guard.app", home + "/Library/Application Support/Novrin Memory Guard", "Downloads/a", ""], in: "")
    }

    @Test func browserProfilesPasswordManagersAndAppleDataStayWhateverIsInFrontOfTheName() {
        expect(false, .trash, ["Application Support/Google", "Application Support/Firefox", "Application Support/BraveSoftware", "Application Support/Microsoft Edge", "Application Support/Arc",
            "Group Containers/2BUA8C4S2C.com.1password", "Containers/com.bitwarden.desktop", "Group Containers/243LU875E5.groups.com.apple.podcasts", "Preferences/ByHost",
            "Application Support/NordPass", "Application Support/Yandex"], in: home + "/Library/")
        expect(false, .trash, ["library/keychains/a", "LIBRARY/Mail", "documents", "Documents/Dropbox/a", "Synology Drive/a", "Proton Drive/a", "Sync/a", "Documents/Dropbox", "OneDrive Personal/a",
            "Dropbox Backup/a", "Box - Work/a", "Acme Dropbox/a", "Creative Cloud Files Personal Account x/a", "Work/Dropbox (Acme Inc.)", "Work/OneDrive - Contoso.com"])
        expect(true, .trash, ["Library/Caches/Google", "Library/Group Containers/ABCDE12345.com.foo"])
        #expect(Policy.refusal("\(home)/Documents/Dropbox (1).pdf", mode: .trash, home: home, isDirectory: false) == nil)
    }

    /// Swift joins a combining accent to the character before it, so these hide a "/" or a space from whole-character code.
    @Test func anAccentAtTheStartOfANameHidesNothing() {
        expect(false, .trash, ["Dropbox/\u{301}a", "Dropbox \u{301}x/a", ".ssh/\u{301}a", "Library/\u{301}a", "Pictures/A.photoslibrary/\u{301}a"])
        expect(true, .delete, ["Library/Caches/\u{301}a"])
    }
}
