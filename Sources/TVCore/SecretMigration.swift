import Foundation
import Security

/// At launch, moves every sign-in still saved in plain text into the Keychain (#3782), so one that is never used again
/// doesn't stay readable in a device backup, and removes what the removed native Telegram left. Each store also
/// moves its own on first read; this only makes it happen now. The Keychain is asked only where an old copy is there.
public enum SecretMigration {
    public static func run() {
        guard SecretStores.isApp else { return }
        BilibiliAccount.vault.moveLegacy()
        DouyinAccount.vault.moveLegacy()
        #if os(tvOS)
        let defaults: UserDefaults? = .standard
        #else
        let defaults: UserDefaults? = nil
        #endif
        for id in SourceAccount.legacyIDs(defaults: defaults) { SourceAccount.vault(id).moveLegacy() }
        MusicPreferences.keysVault.moveLegacy()
        MangaCookieJar.shared.vault.moveLegacy()
        MangaSourceData.shared.moveSignIns()
        removeTelegramSession()
    }

    /// Native Telegram (TDLib) was removed in #3378. Builds before it kept the signed-in session's database under
    /// Application Support (encrypted, its key in the Keychain) and its file cache under Caches; both are of no use now.
    @discardableResult static func removeTelegramSession(folders: [URL] = telegramFolders()) -> Bool {
        let manager = FileManager.default
        var removed = false
        for folder in folders {
            guard manager.fileExists(atPath: folder.path) else { continue }
            do {
                try manager.removeItem(at: folder)
                removed = true
            } catch {
                Diagnostics.shared.record(.warning, "secrets", "old Telegram folder not removed: \(error)")
            }
        }
        guard removed else { return false }
        #if !os(macOS)
        // The database key. Not on the Mac, where an item another build made may make the system ask first.
        Keychain.delete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Yingxia.Telegram.Database",
                       kSecAttrAccount as String: "key"] as CFDictionary)
        #endif
        Diagnostics.shared.record(.info, "secrets", "removed the native Telegram session an older build left")
        return true
    }

    /// TDLib's folders: `<bundle id>/Telegram` in Application Support (the session) and in Caches (its files).
    static func telegramFolders(bundle: Bundle = .main) -> [URL] {
        let name = bundle.bundleIdentifier ?? "Yingxia"
        return [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory].map { directory in
            FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(name)
                .appendingPathComponent("Telegram", isDirectory: true)
        }
    }
}
