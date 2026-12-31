import Foundation
import Testing
@testable import TVCore

// #3782 follow-up: the sign-ins that were still plain files or user defaults (Bilibili, Douyin, the recommended
// sources' accounts, comic cookies and sign-ins, music channel keys) move into a SecretStore the same way.

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("secret-accounts-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writePlain(_ object: Any, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: object).write(to: file)
}

private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

/// Outside the app nothing is moved, and every vault is in memory.
@Test func signInVaultsMoveNothingOutsideTheApp() throws {
    try #require(!SecretStores.isApp)
    for vault in [BilibiliAccount.vault, DouyinAccount.vault, SourceAccount.vault("quark"), MusicPreferences.keysVault, MangaCookieJar.shared.vault] {
        #expect(vault.store is MemorySecretStore)
        #expect(vault.legacyFile == nil && vault.legacyDefaults == nil && vault.legacyOther == nil)
    }
    #expect(MangaSourceData.shared.accounts == nil)
}

@Test func bilibiliSignInMovesToTheStore() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("Bilibili/account.json")
    try writePlain(["cookie": "SESSDATA=abc; bili_jct=x", "name": "Viewer", "vip": true], to: legacy)
    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "bilibili-account", legacyFile: legacy)
    // Migrate and read.
    let account = BilibiliAccount.load(from: vault)
    #expect(account.signedIn && account.name == "Viewer" && account.vip)
    #expect(!exists(legacy))
    #expect(try store.data("bilibili-account") != nil)
    // A later launch reads the store.
    #expect(BilibiliAccount.load(from: SecretVault(store: store, account: "bilibili-account", legacyFile: legacy)) == account)
    // Save.
    var renamed = account
    renamed.name = "Renamed"
    try renamed.save(to: vault)
    #expect(BilibiliAccount.load(from: SecretVault(store: store, account: "bilibili-account", legacyFile: legacy)).name == "Renamed")
    #expect(!exists(legacy))
    // Delete.
    vault.remove()
    #expect(try store.data("bilibili-account") == nil)
    #expect(!BilibiliAccount.load(from: vault).signedIn)
}

@Test func lockedStoreKeepsThePlainSignInAndRefusesSaves() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MemorySecretStore()
    var saved = DouyinAccount(cookie: "sessionid=1", name: "Saved")
    try saved.save(to: SecretVault(store: store, account: "douyin-account", legacyFile: nil))
    store.failure = -25308  // errSecInteractionNotAllowed: a locked device
    // Nothing plain: reads as signed out, and a save can't replace what the store really holds.
    let locked = SecretVault(store: store, account: "douyin-account", legacyFile: root.appendingPathComponent("Douyin/account.json"))
    #expect(!DouyinAccount.load(from: locked).signedIn)
    #expect(throws: SecretStoreError.self) { try DouyinAccount(cookie: "sessionid=2").save(to: locked) }
    locked.remove()
    store.failure = nil
    #expect(DouyinAccount.load(from: SecretVault(store: store, account: "douyin-account", legacyFile: nil)) == saved)
    // A plain file the store can't take stays, and is used from there.
    let legacy = root.appendingPathComponent("Douyin/account.json")
    try writePlain(["cookie": "sessionid=3", "name": "Plain"], to: legacy)
    store.failure = -25308
    let moving = SecretVault(store: store, account: "douyin-account", legacyFile: legacy)
    #expect(DouyinAccount.load(from: moving).name == "Plain")
    #expect(exists(legacy))
    // Unlocked, the next launch moves it.
    store.failure = nil
    saved = DouyinAccount.load(from: SecretVault(store: store, account: "douyin-account", legacyFile: legacy))
    #expect(saved.name == "Plain" && !exists(legacy))
}

@Test func sourceSignInsMoveToTheStore() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("Quark/account.json")
    try writePlain(["cookie": "__puus=1", "name": "Q"], to: legacy)
    try writePlain(["cookie": "SESSDATA=1", "name": "B", "vip": false], to: root.appendingPathComponent("Bilibili/account.json"))
    try FileManager.default.createDirectory(at: root.appendingPathComponent("CloudDrive"), withIntermediateDirectories: true)
    // tvOS kept a copy in user defaults, `<id>Account`.
    let suite = "secret-accounts-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(try JSONEncoder().encode(SourceAccount(cookie: "a=1", name: "TV")), forKey: "pan115Account")
    defaults.set(Data("not an account".utf8), forKey: "otherAccount")
    #expect(SourceAccount.legacyIDs(root: root, defaults: defaults) == ["pan115", "quark"])
    #expect(SourceAccount.legacyIDs(root: root) == ["quark"])
    // Both spellings of an id are one sign-in; Bilibili and Douyin are the app's own.
    #expect(SourceAccount.vault("quark") === SourceAccount.vault("Quark"))
    #expect(SourceAccount.vault("bilibili") === BilibiliAccount.vault)
    #expect(SourceAccount.vault("douyin") === DouyinAccount.vault)

    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "source-account-Quark", legacyFile: legacy)
    #expect(SourceAccount.load(from: vault) == SourceAccount(cookie: "__puus=1", name: "Q"))
    #expect(!exists(legacy))
    try SourceAccount(cookie: "__puus=2", name: "Q").save(to: vault)
    #expect(SourceAccount.load(from: SecretVault(store: store, account: "source-account-Quark", legacyFile: legacy)).cookie == "__puus=2")
    let tv = SecretVault(store: store, account: "source-account-Pan115", legacyFile: nil, legacyDefaults: (defaults, "pan115Account"))
    #expect(SourceAccount.load(from: tv).name == "TV")
    #expect(defaults.object(forKey: "pan115Account") == nil)
    vault.remove()
    #expect(try store.data("source-account-Quark") == nil)
    #expect(!SourceAccount.load(from: vault).signedIn)
}

@Test func comicCookiesMoveToTheStore() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("cookies.json")
    let expires = Date().addingTimeInterval(3600).timeIntervalSince1970
    try writePlain([["name": "token", "value": "t1", "domain": "example.com", "path": "/", "secure": false, "expires": expires]], to: legacy)
    let store = MemorySecretStore()
    let jar = MangaCookieJar(vault: SecretVault(store: store, account: "comic-cookies", legacyFile: legacy))
    let site = try #require(URL(string: "https://example.com/a"))
    #expect(jar.cookies(for: site).map(\.value) == ["t1"])
    #expect(!exists(legacy))
    #expect(try store.data("comic-cookies") != nil)
    // Save.
    jar.add([try #require(HTTPCookie(properties: [.name: "token", .value: "t2", .domain: "example.com", .path: "/"]))])
    let next = MangaCookieJar(vault: SecretVault(store: store, account: "comic-cookies", legacyFile: legacy))
    #expect(next.cookies(for: site).map(\.value) == ["t2"])
    #expect(!exists(legacy))
    // Delete.
    next.remove(for: site)
    #expect(try store.data("comic-cookies") == nil)
    // Locked: cookies work in memory, nothing is saved over the store's, and they join the saved ones once it opens.
    try store.set(Data("[{\"name\":\"kept\",\"value\":\"k\",\"domain\":\"example.com\",\"path\":\"/\"}]".utf8), "comic-cookies")
    store.failure = -25308
    let locked = MangaCookieJar(vault: SecretVault(store: store, account: "comic-cookies", legacyFile: nil))
    locked.add([try #require(HTTPCookie(properties: [.name: "fresh", .value: "f", .domain: "example.com", .path: "/"]))])
    #expect(locked.cookies(for: site).map(\.value) == ["f"])
    store.failure = nil
    #expect(String(decoding: try #require(try store.data("comic-cookies")), as: UTF8.self).contains("kept"))
    #expect(Set(locked.cookies(for: site).map(\.value)) == ["k", "f"])
}

@Test func comicSourceSignInsMoveToTheStore() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("copy.json")
    try writePlain(["account": ["reader", "secret"], "settings": ["quality": "high"], "token": "script-own"], to: file)
    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "comic-source-accounts", legacyFile: nil)
    let data = MangaSourceData(folder: root, accounts: vault)
    // Migrate and read: the sign-in leaves the file; the source's own keys stay.
    #expect(data.value("copy", "account") as? [String] == ["reader", "secret"])
    let plain = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(plain["account"] == nil && plain["token"] as? String == "script-own" && plain["settings"] != nil)
    #expect(String(decoding: try #require(try store.data("comic-source-accounts")), as: UTF8.self).contains("secret"))
    #expect(data.isSignedIn("copy") && data.setting("copy", "quality") as? String == "high")
    // Save, by the app or by the source's script.
    data.set("copy", "account", "ok")
    #expect(MangaSourceData(folder: root, accounts: vault).value("copy", "account") as? String == "ok")
    _ = try data.handle(["key": "copy", "set": "account", "value": ["reader", "new"]], fallbackKey: "copy")
    #expect(MangaSourceData(folder: root, accounts: vault).value("copy", "account") as? [String] == ["reader", "new"])
    #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("new"))
    // Delete.
    data.set("copy", "account", nil)
    #expect(!data.isSignedIn("copy"))
    #expect(try store.data("comic-source-accounts") == nil)
    // Locked: a plain sign-in stays in the file and is used; a change that can't be saved doesn't remove it.
    try writePlain(["account": "ok"], to: root.appendingPathComponent("pica.json"))
    store.failure = -25308
    let lockedVault = SecretVault(store: store, account: "comic-source-accounts", legacyFile: nil)
    let locked = MangaSourceData(folder: root, accounts: lockedVault)
    #expect(locked.isSignedIn("pica"))
    locked.set("pica", "account", nil)
    #expect(String(decoding: try Data(contentsOf: root.appendingPathComponent("pica.json")), as: UTF8.self).contains("account"))
    store.failure = nil
    let opened = MangaSourceData(folder: root, accounts: lockedVault)
    opened.moveSignIns()
    #expect(!String(decoding: try Data(contentsOf: root.appendingPathComponent("pica.json")), as: UTF8.self).contains("account"))
    #expect(opened.isSignedIn("pica"))
    // Removing the source removes its sign-in.
    opened.remove("pica")
    #expect(try store.data("comic-source-accounts") == nil)
}

@Test func musicChannelKeysMoveToTheStore() throws {
    let suite = "secret-accounts-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["other": "k2"], forKey: "musicChannelKeys")
    defaults.set("k1", forKey: "musicHYWKey")
    defaults.set("lossless", forKey: "musicQuality")
    let store = MemorySecretStore()
    let vault = SecretVault(store: store, account: "music-channel-keys", legacyFile: nil, legacyOther: MusicPreferences.legacyKeys(defaults))
    var preferences = MusicPreferences.load(defaults, keys: vault)
    #expect(preferences.keys == ["hyw": "k1", "other": "k2"])
    #expect(defaults.object(forKey: "musicChannelKeys") == nil && defaults.object(forKey: "musicHYWKey") == nil)
    #expect(defaults.string(forKey: "musicQuality") == "lossless")
    // Save: keys to the store, the rest to defaults.
    preferences.keys["other"] = "k3"
    preferences.save(defaults, keys: vault)
    #expect(MusicPreferences.load(defaults, keys: SecretVault(store: store, account: "music-channel-keys", legacyFile: nil)).keys["other"] == "k3")
    #expect(defaults.object(forKey: "musicChannelKeys") == nil)
    // Delete.
    preferences.keys = [:]
    preferences.save(defaults, keys: vault)
    #expect(try store.data("music-channel-keys") == nil)
    // Locked: nothing saved over the store, the plain keys stay.
    defaults.set(["hyw": "plain"], forKey: "musicChannelKeys")
    store.failure = -25308
    let locked = SecretVault(store: store, account: "music-channel-keys", legacyFile: nil, legacyOther: MusicPreferences.legacyKeys(defaults))
    #expect(MusicPreferences.load(defaults, keys: locked).keys == ["hyw": "plain"])
    #expect(defaults.object(forKey: "musicChannelKeys") != nil)
}

@Test func nativeTelegramLeftoversAreRemoved() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appendingPathComponent("Support/Telegram"), files = root.appendingPathComponent("Caches/Telegram")
    try writePlain(["db": 1], to: session.appendingPathComponent("database/td.binlog"))
    try writePlain(["f": 1], to: files.appendingPathComponent("videos/1.json"))
    #expect(SecretMigration.removeTelegramSession(folders: [session, files]))
    #expect(!exists(session) && !exists(files))
    #expect(!SecretMigration.removeTelegramSession(folders: [session, files]))
}

/// A plugin's Baidu sign-in without the drive's STOKEN is not taken over a complete saved one (#9082).
@Test func halfASignInIsTakenOnlyWhenNothingCompleteIsSaved() {
    var empty = CloudDriveAccounts()
    let took1 = empty.take(["baiduCookie": "BDUSS=b"])
    #expect(took1)
    #expect(empty.baiduCookie == "BDUSS=b")
    let took2 = empty.take(["quarkCookie": "__pus=a", "quarkServiceTicket": "t"])
    #expect(took2)
    #expect(empty.quarkCookie == "__pus=a")
    var complete = CloudDriveAccounts()
    complete.quarkCookie = "__pus=a; __puus=p"
    let took3 = complete.take(["quarkCookie": "__pus=b", "quarkServiceTicket": "t"])
    #expect(!took3)
    #expect(complete.quarkCookie == "__pus=a; __puus=p")
    let took4 = complete.take(["quarkCookie": "__pus=b; __puus=q", "quarkServiceTicket": "t"])
    #expect(took4)
}

@Test func halfABaiduSignInIsNotAdopted() {
    var accounts = CloudDriveAccounts()
    accounts.baiduCookie = "BDUSS=b; STOKEN=s"
    let took5 = accounts.take(["baiduCookie": "BDUSS=b2"])
    #expect(!took5)
    #expect(accounts.baiduCookie == "BDUSS=b; STOKEN=s")
    let took6 = accounts.take(["baiduCookie": "BDUSS=b2; STOKEN=s2"])
    #expect(took6)
    #expect(accounts.baiduCookie == "BDUSS=b2; STOKEN=s2")
}

/// A cookie set without `Domain` stays on its own host: the jar must not hand a comic
/// site's sign-in to every subdomain its pages or images point at. One set with
/// `Domain` (Foundation writes it with a leading dot) still reaches subdomains, and a
/// cookie's path ends at a "/" boundary.
@Test func comicCookiesStayInTheScopeTheyWereSetWith() throws {
    let jar = MangaCookieJar(vault: SecretVault(store: MemorySecretStore(), account: "comic-cookies", legacyFile: nil))
    jar.add([
        try #require(HTTPCookie(properties: [.name: "session", .value: "host", .domain: "example.com", .path: "/"])),
        try #require(HTTPCookie(properties: [.name: "wide", .value: "domain", .domain: ".example.com", .path: "/"])),
        try #require(HTTPCookie(properties: [.name: "scoped", .value: "path", .domain: "example.com", .path: "/admin"])),
    ])
    func names(_ address: String) throws -> Set<String> {
        Set(jar.cookies(for: try #require(URL(string: address))).map(\.name))
    }
    #expect(try names("https://example.com/") == ["session", "wide"])
    #expect(try names("https://images.example.com/") == ["wide"])
    #expect(try names("https://example.com/admin") == ["session", "wide", "scoped"])
    #expect(try names("https://example.com/admin/page") == ["session", "wide", "scoped"])
    #expect(try names("https://example.com/administrator") == ["session", "wide"])
}
