import Foundation
import Testing
@testable import TVCore

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("secret-vault-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Tests and TVBoxProbe run as the person at the Mac: they must never reach the Keychain or move the app's files.
@Test func secretsStayInMemoryOutsideTheApp() throws {
    try #require(!SecretStores.isApp)
    #expect(SecretStores.app is MemorySecretStore)
    #expect(CloudDriveAccounts.vault.legacyFile == nil && CloudDriveAccounts.vault.legacyDefaults == nil)
    #expect(AListServers.vault.legacyFile == nil && AListServers.vault.legacyDefaults == nil)
    #expect(!CloudDriveAccounts.pluginFileURL.path.contains("/Library/Caches/com.tvbox.yingxia"))
}

/// #3782: the first read moves the old plain file into the store, deletes it, and gives plugin hosts a copy.
@Test func plainAccountsFileMovesToTheStore() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("CloudDrive/accounts.json"), copy = root.appendingPathComponent("Caches/accounts.json")
    try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
    let saved = Data(#"{"quarkCookie":"__pus=1","ucCookie":"","ucToken":"","token":""}"#.utf8)
    try saved.write(to: legacy)
    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "accounts", legacyFile: legacy, copyFile: copy)
    #expect(try vault.read() == saved)
    #expect(try store.data("accounts") == saved)
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
    #expect(try Data(contentsOf: copy) == saved)
    #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
    // A later launch reads the store.
    let next = SecretVault(store: store, account: "accounts", legacyFile: legacy, copyFile: copy)
    #expect(try next.read() == saved)
    // Saving goes to the store and the copy; nothing is written where the plain file was.
    let changed = Data(#"{"quarkCookie":"__pus=2","ucCookie":"","ucToken":"","token":""}"#.utf8)
    try next.write(changed)
    #expect(try store.data("accounts") == changed)
    #expect(try Data(contentsOf: copy) == changed)
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
    // A purged copy comes back when a host asks for it; signing out of everything removes both.
    try FileManager.default.removeItem(at: copy)
    #expect(next.copyURL() == copy)
    #expect(try Data(contentsOf: copy) == changed)
    try next.write(nil)
    #expect(try store.data("accounts") == nil)
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(next.copyURL() == copy && !FileManager.default.fileExists(atPath: copy.path))
}

/// tvOS kept a second copy in user defaults; it moves too, and the key goes away.
@Test func plainDefaultsCopyMovesToTheStore() throws {
    let suite = "secret-vault-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let saved = Data("[{\"id\":\"1\"}]".utf8)
    defaults.set(saved, forKey: "alistServers")
    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "servers", legacyFile: nil, legacyDefaults: (defaults, "alistServers"))
    #expect(try vault.read() == saved)
    #expect(try store.data("servers") == saved)
    #expect(defaults.data(forKey: "alistServers") == nil)
}

/// A plain file an older build saved after the move (a downgrade, then this build again) is newer than the store's.
@Test func plainFileSavedByAnOlderBuildWins() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("alist.json")
    let store = MemorySecretStore()
    try store.set(Data("old".utf8), "servers")
    try Data("new".utf8).write(to: legacy)
    let vault = SecretVault(store: store, account: "servers", legacyFile: legacy)
    #expect(try vault.read() == Data("new".utf8))
    #expect(try store.data("servers") == Data("new".utf8))
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
}

/// A Keychain that can't be used (a locked device) is never taken for an empty one: reads throw, a save built on an
/// empty stand-in is refused, and a plain file that couldn't be moved stays where it is and is still used.
@Test func unusableStoreLosesNothing() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MemorySecretStore()
    try store.set(Data("kept".utf8), "accounts")
    store.failure = -25308 // errSecInteractionNotAllowed
    let vault = SecretVault(store: store, account: "accounts", legacyFile: root.appendingPathComponent("missing.json"))
    #expect(throws: SecretStoreError.self) { try vault.read() }
    #expect(throws: SecretStoreError.self) { try vault.write(Data("wiped".utf8)) }
    store.failure = nil
    #expect(try vault.read() == Data("kept".utf8))

    let legacy = root.appendingPathComponent("accounts.json")
    try Data("plain".utf8).write(to: legacy)
    store.failure = -25308
    let moving = SecretVault(store: store, account: "accounts", legacyFile: legacy)
    #expect(try moving.read() == Data("plain".utf8))
    #expect(FileManager.default.fileExists(atPath: legacy.path))
    store.failure = nil
    #expect(try SecretVault(store: store, account: "accounts", legacyFile: legacy).read() == Data("plain".utf8))
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
}

/// The app's own calls keep working on the vault: accounts and servers round-trip, and the revision follows the save.
@Test func accountsAndServersRoundTripThroughTheVault() throws {
    let before = try CloudDriveAccounts.load(), servers = AListServers.load()
    defer { try? before.save(); try? AListServers.save(servers) }
    var accounts = CloudDriveAccounts()
    accounts.baiduCookie = "BDUSS=vault"
    try accounts.save()
    #expect(try CloudDriveAccounts.load().baiduCookie == "BDUSS=vault")
    let revision = CloudDriveAccounts.revision
    #expect(!revision.isEmpty)
    let copy = try JSONDecoder().decode(CloudDriveAccounts.self, from: Data(contentsOf: CloudDriveAccounts.pluginFileURL))
    #expect(copy.baiduCookie == "BDUSS=vault")
    accounts.baiduCookie = "BDUSS=other"
    try accounts.save()
    #expect(CloudDriveAccounts.revision != revision)
    let server = AListServer(name: "NAS", address: "http://192.0.2.1:5244", password: "secret")
    try AListServers.save([server])
    #expect(AListServers.load() == [server])
}
