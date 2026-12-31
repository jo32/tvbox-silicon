import Foundation
import Security

/// Small secrets kept by name: the Keychain in the app, memory in tests and command-line tools (#3782).
public protocol SecretStore: Sendable {
    /// Nil when nothing is saved; throws when it can't be read (a locked device, say), which is not the same.
    func data(_ account: String) throws -> Data?
    /// Nil removes it.
    func set(_ data: Data?, _ account: String) throws
    /// Every account saved.
    func accounts() throws -> [String]
    /// Changes when what is saved may have changed under a reader (another device signed in, say), so a copy kept in
    /// memory is read again.
    var generation: Int { get }
    /// Other devices save here too, so a save applies only its own change to what is saved now.
    var isShared: Bool { get }
}

extension SecretStore {
    public var generation: Int { 0 }
    public var isShared: Bool { false }
}

public struct SecretStoreError: LocalizedError, Sendable {
    public let status: OSStatus
    public var errorDescription: String? { L10n.text("The Keychain couldn't be used (%@).", String(status)) }
    /// This build may not use the item's access group (Debug builds, other teams' signing).
    var isMissingEntitlement: Bool { status == errSecMissingEntitlement }
}

/// The Keychain: generic passwords under `service`, readable after the first unlock (so downloads and background
/// playback still reach them). Without a `syncGroup` they never leave this device and are restored only from encrypted
/// backups. With one they are iCloud Keychain items in that access group, which every Yingxia app shares (on the Mac in
/// the data-protection keychain), and reach the person's other devices end-to-end encrypted.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public let syncGroup: String?
    public init(service: String, syncGroup: String? = nil) { self.service = service; self.syncGroup = syncGroup }

    public func data(_ account: String) throws -> Data? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        return result as? Data
    }

    public func set(_ data: Data?, _ account: String) throws {
        guard let data else {
            let status = Keychain.delete(base(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError(status: status) }
            return
        }
        // Updated in place, so a crash between a delete and an add can't lose the saved value.
        let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = Keychain.update(base(account) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(account)
            item.merge(changes) { $1 }
            status = Keychain.add(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
    }

    public func accounts() throws -> [String] {
        var query = base(nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        return (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private func base(_ account: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let account { query[kSecAttrAccount as String] = account }
        if let syncGroup {
            query[kSecAttrSynchronizable as String] = true
            query[kSecAttrAccessGroup as String] = syncGroup
            #if os(macOS)
            query[kSecUseDataProtectionKeychain as String] = true
            #endif
        } else {
            // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
            query[kSecAttrSynchronizable as String] = false
        }
        return query
    }
}

/// Secrets held in memory, for tests and command-line tools.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Data] = [:]
    /// Set to make reads and writes fail, as a locked device's Keychain does.
    public var failure: OSStatus? {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    private var failing: OSStatus?
    public init() {}
    public func data(_ account: String) throws -> Data? {
        try lock.withLock {
            if let failing { throw SecretStoreError(status: failing) }
            return stored[account]
        }
    }
    public func set(_ data: Data?, _ account: String) throws {
        try lock.withLock {
            if let failing { throw SecretStoreError(status: failing) }
            stored[account] = data
        }
    }
    public func accounts() throws -> [String] {
        try lock.withLock {
            if let failing { throw SecretStoreError(status: failing) }
            return stored.keys.sorted()
        }
    }
}

/// Sign-ins that follow iCloud Sync: while it is on they are iCloud Keychain items, so signing in to a drive on the
/// iPhone signs in the Apple TV and the Mac too; while it is off, or where this build may not use the shared group, they
/// stay on this device. Turning it on moves this device's up, joined with what the other devices saved; turning it off
/// leaves this device a copy of each, and the other devices theirs.
public final class SyncingSecretStore: SecretStore, @unchecked Sendable {
    let local: any SecretStore
    let synced: any SecretStore
    private let isOn: @Sendable () -> Bool
    private let defaults: UserDefaults
    /// Which of the two holds the secrets (true: `synced`), so a change of the switch is noticed on the next use.
    static let syncedKey = "secrets.synced"
    private let lock = NSLock()
    /// `synced` was refused for want of an entitlement: this launch keeps to `local`.
    private var unavailable = false
    private var changes = 0

    public init(local: any SecretStore, synced: any SecretStore, defaults: UserDefaults = .standard,
                isOn: @escaping @Sendable () -> Bool) {
        self.local = local; self.synced = synced; self.defaults = defaults; self.isOn = isOn
    }

    public func data(_ account: String) throws -> Data? {
        try lock.withLock {
            guard try syncing() else { return try local.data(account) }
            do {
                let shared = try synced.data(account)
                // A copy left on this device (a move cut short, a save by an older build) joins the synced one.
                guard let mine = try local.data(account) else { return shared }
                let joined = shared.map { SecretMerge.union($0, mine) } ?? mine
                try synced.set(joined, account)
                try local.set(nil, account)
                return joined
            } catch let error as SecretStoreError where error.isMissingEntitlement {
                giveUp(error)
                return try local.data(account)
            }
        }
    }

    public func set(_ data: Data?, _ account: String) throws {
        try lock.withLock {
            guard try syncing() else { return try local.set(data, account) }
            do {
                // Removed first: a copy left here would join the synced one again on the next read.
                try local.set(nil, account)
                try synced.set(data, account)
            } catch let error as SecretStoreError where error.isMissingEntitlement {
                giveUp(error)
                try local.set(data, account)
            }
        }
    }

    public func accounts() throws -> [String] {
        try lock.withLock { try syncing() ? synced.accounts() : local.accounts() }
    }

    public var generation: Int {
        lock.withLock {
            _ = try? syncing()
            return changes
        }
    }

    public var isShared: Bool { lock.withLock { (try? syncing()) ?? false } }

    /// Back on screen: another device may have signed in or out meanwhile, so copies kept in memory are read again.
    public func refresh() {
        lock.withLock { if (try? syncing()) == true { changes += 1 } }
    }

    /// Whether the secrets are synced now, after moving them when the switch changed since they were last used.
    private func syncing() throws -> Bool {
        let wanted = isOn() && !unavailable
        guard wanted != defaults.bool(forKey: Self.syncedKey) else { return wanted }
        do {
            try move(toSynced: wanted)
        } catch let error as SecretStoreError where error.isMissingEntitlement {
            giveUp(error)
            return false
        }
        defaults.set(wanted, forKey: Self.syncedKey)
        changes += 1
        Diagnostics.shared.record(.info, "secrets", wanted ? "sign-ins now sync through iCloud Keychain" : "sign-ins now stay on this device")
        return wanted
    }

    private func move(toSynced: Bool) throws {
        if toSynced {
            for account in try local.accounts() {
                guard let mine = try local.data(account) else { continue }
                let shared = try synced.data(account)
                try synced.set(shared.map { SecretMerge.union($0, mine) } ?? mine, account)
                try local.set(nil, account)
            }
        } else {
            // The synced ones stay, for the other devices.
            for account in try synced.accounts() {
                try local.set(try synced.data(account), account)
            }
        }
    }

    private func giveUp(_ error: SecretStoreError) {
        guard !unavailable else { return }
        unavailable = true
        defaults.set(false, forKey: Self.syncedKey)
        changes += 1
        Diagnostics.shared.record(.warning, "secrets", "sign-ins can't sync through iCloud Keychain in this build: \(error.status)")
    }
}

/// Joins copies of one secret document saved on different devices when both are JSON objects (Cloud Drive Accounts
/// keeps each drive under its own key, say); other documents are taken whole.
enum SecretMerge {
    /// `mine` joined to `theirs`: `theirs` wins wherever it has a value, `mine` fills the keys it lacks or left empty.
    static func union(_ theirs: Data, _ mine: Data) -> Data {
        guard var joined = object(theirs), let mine = object(mine) else { return theirs }
        for (key, value) in mine where isEmpty(joined[key]) && !isEmpty(value) { joined[key] = value }
        return encoded(joined) ?? theirs
    }

    /// What `ours` changed from `base` (keys added, changed or removed) applied to `current`, which another device
    /// saved since `base` was read. `ours` whole when any of them isn't a JSON object.
    static func rebase(_ ours: Data?, from base: Data?, onto current: Data?) -> Data? {
        guard let current, var result = object(current) else { return ours }
        guard let old = base.map(object) ?? [:], let new = ours.map(object) ?? [:] else { return ours }
        for key in Set(old.keys).union(new.keys) where !same(old[key], new[key]) { result[key] = new[key] }
        return result.isEmpty ? nil : encoded(result) ?? ours
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func encoded(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b)
        default: false
        }
    }

    private static func isEmpty(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: true
        case let text as String: text.isEmpty
        case let list as [Any]: list.isEmpty
        case let object as [String: Any]: object.isEmpty
        default: false
        }
    }
}

public enum SecretStores {
    /// The app's own secrets. Only an app bundle uses the Keychain: `swift test` and TVBoxProbe run as the person at
    /// the Mac, and must neither read their Keychain nor move their saved files (see `SecretVault`). They sync while
    /// iCloud Sync is on (`SyncingSecretStore`).
    public static let app: any SecretStore = isApp
        ? SyncingSecretStore(local: KeychainSecretStore(service: service), synced: KeychainSecretStore(service: service, syncGroup: syncGroup),
                             isOn: { UserDefaults.standard.object(forKey: CloudSync.enabledKey) as? Bool ?? true })
        : MemorySecretStore()
    public static var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static let service = "com.tvbox.yingxia.secrets"
    /// The Keychain access group every Yingxia app has (`keychain-access-groups` in Config/*iCloud*.entitlements and
    /// Scripts/package-mac-release.sh). Builds without it keep sign-ins on the device.
    static let syncGroup = "WWNM49L69R.com.jo32.yingxia.shared"

    /// Back on screen: sign-ins another device saved meanwhile are read again.
    public static func refresh() { (app as? SyncingSecretStore)?.refresh() }
}

/// One secret document (a JSON list of accounts, say) kept in a `SecretStore`, with what it takes to get there from a
/// plain file: the first read moves an old plaintext copy in and deletes it (#3782). Reads are kept in memory, so the
/// Keychain is asked once per launch, and again only when the store says it may have changed (sign-ins synced in).
final class SecretVault: @unchecked Sendable {
    let store: any SecretStore
    let account: String
    /// Where the document used to be saved in plain text; read, moved and deleted once. Nil outside the app.
    let legacyFile: URL?
    /// tvOS also kept a copy in user defaults, under this key.
    let legacyDefaults: (defaults: UserDefaults, key: String)?
    /// Any other old plain place (a value inside user defaults, say): how to read it as the document, and remove it.
    let legacyOther: LegacySecret?
    /// A copy for code that can only read a file (plugin hosts); in Caches, so no backup takes it.
    let copyFile: URL?
    private let lock = NSLock()
    /// The document as last read or saved: `.some(nil)` when nothing is saved, nil before the first read.
    private var cached: Data??
    /// The store's `generation` when `cached` was read: another value means it may have changed since.
    private var cachedGeneration = 0

    init(store: any SecretStore, account: String, legacyFile: URL?, legacyDefaults: (defaults: UserDefaults, key: String)? = nil,
         legacyOther: LegacySecret? = nil, copyFile: URL? = nil) {
        self.store = store; self.account = account; self.legacyFile = legacyFile; self.legacyDefaults = legacyDefaults
        self.legacyOther = legacyOther; self.copyFile = copyFile
    }

    /// The saved document, nil when there is none. Throws when the store can't be read, so a caller never takes a
    /// locked Keychain for an empty one.
    func read() throws -> Data? {
        try lock.withLock { try loaded() }
    }

    /// Saves the document (nil or empty removes it). Throws without saving when the old one couldn't be read first:
    /// a save built on an empty stand-in would wipe what is really there.
    func write(_ data: Data?) throws {
        try lock.withLock {
            let base = try loaded()
            var data = data.flatMap { $0.isEmpty ? nil : $0 }
            // Another device may have saved since `base` was read: only what this save changes goes over theirs.
            if store.isShared {
                let current = try store.data(account)
                if current != base { data = SecretMerge.rebase(data, from: base, onto: current) }
            }
            try store.set(data, account)
            cached = .some(data)
            writeCopy(data)
        }
    }

    /// Keeps a document that no longer decodes beside the real one, before the next save replaces it.
    /// False when these very bytes were kept already: readers ask often, and each time would write the Keychain again.
    @discardableResult func setAside(_ data: Data) -> Bool {
        guard lock.withLock({ defer { keptAside = data }; return keptAside != data }) else { return false }
        try? store.set(data, account + ".damaged")
        return true
    }
    private var keptAside: Data?

    /// Moves an old plain copy in now, if there is one; the Keychain isn't asked otherwise (a Mac may ask the person
    /// before an app signed differently reads an item).
    func moveLegacy() {
        lock.withLock {
            guard legacyData() != nil else { return }
            cached = nil
            _ = try? loaded()
        }
    }

    /// The file copy's address, written again first if the system purged it.
    func copyURL() -> URL? {
        guard let copyFile else { return nil }
        lock.withLock {
            guard let data = try? loaded(), !FileManager.default.fileExists(atPath: copyFile.path) else { return }
            writeCopy(data)
        }
        return copyFile
    }

    private func loaded() throws -> Data? {
        let generation = store.generation
        if let cached, generation == cachedGeneration { return cached }
        cachedGeneration = generation
        // An old plain copy wins over the store: it is only there before the move, or when an older build of the app
        // saved it since (a downgrade, then this build again).
        if let legacy = legacyData() {
            do {
                try store.set(legacy, account)
            } catch {
                // Kept where it was, so nothing is lost; the next launch tries again.
                Diagnostics.shared.record(.warning, "secrets", "\(account) not moved to the keychain: \(error)")
                cached = .some(legacy)
                writeCopy(legacy)
                return legacy
            }
            removeLegacy()
            Diagnostics.shared.record(.info, "secrets", "\(account) moved to the keychain bytes=\(legacy.count)")
            cached = .some(legacy)
            writeCopy(legacy)
            return legacy
        }
        let stored = try store.data(account)
        cached = .some(stored)
        writeCopy(stored)
        return stored
    }

    private func legacyData() -> Data? {
        if let legacyFile, let data = try? Data(contentsOf: legacyFile), !data.isEmpty { return data }
        if let legacyDefaults, let data = legacyDefaults.defaults.data(forKey: legacyDefaults.key), !data.isEmpty { return data }
        if let legacyOther, let data = legacyOther.read(), !data.isEmpty { return data }
        return nil
    }

    private func removeLegacy() {
        if let legacyFile, FileManager.default.fileExists(atPath: legacyFile.path) {
            do { try FileManager.default.removeItem(at: legacyFile) }
            catch { Diagnostics.shared.record(.warning, "secrets", "\(account) plain copy not removed: \(error)") }
        }
        if let legacyDefaults { legacyDefaults.defaults.removeObject(forKey: legacyDefaults.key) }
        legacyOther?.remove()
    }

    private func writeCopy(_ data: Data?) {
        guard let copyFile else { return }
        let manager = FileManager.default
        guard let data else {
            try? manager.removeItem(at: copyFile)
            return
        }
        if (try? Data(contentsOf: copyFile)) == data { return }
        do {
            try manager.createDirectory(at: copyFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            #if os(macOS)
            try data.write(to: copyFile, options: .atomic)
            #else
            try data.write(to: copyFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #endif
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copyFile.path)
        } catch {
            Diagnostics.shared.record(.warning, "secrets", "\(account) copy not written: \(error)")
        }
    }
}

/// An old plain place a secret was kept that is not a whole file or one defaults value (#3782).
struct LegacySecret {
    let read: () -> Data?
    let remove: () -> Void
}

extension SecretVault {
    /// The saved document decoded; nil when nothing is saved, when the store can't be read, or when it doesn't decode
    /// (both noted in the log).
    func decoded<Value: Decodable>(_ type: Value.Type) -> Value? {
        do {
            guard let data = try read() else { return nil }
            return try JSONDecoder().decode(type, from: data)
        } catch {
            Diagnostics.shared.record(.warning, "secrets", "\(account) not read: \(error)")
            return nil
        }
    }

    /// Saves `value` as JSON; nil removes it.
    func encode<Value: Encodable>(_ value: Value?) throws {
        try write(value.map { try JSONEncoder().encode($0) })
    }

    /// Removes the document, noting in the log when the store refused (a locked device, say).
    func remove() {
        do { try write(nil) } catch { Diagnostics.shared.record(.warning, "secrets", "\(account) not removed: \(error)") }
    }

    /// A sign-in that was a plain `account.json` in `com.tvbox.yingxia/<folder>` (Application Support; Caches on tvOS,
    /// with a copy in user defaults under `defaultsKey`). Outside the app nothing old is moved.
    static func signIn(_ account: String, folder: String, defaultsKey: String, store: any SecretStore = SecretStores.app) -> SecretVault {
        let isApp = SecretStores.isApp
        #if os(tvOS)
        let defaults: (defaults: UserDefaults, key: String)? = isApp ? (.standard, defaultsKey) : nil
        #else
        let defaults: (defaults: UserDefaults, key: String)? = nil
        #endif
        return SecretVault(store: store, account: account, legacyFile: isApp ? legacySignInFile(folder) : nil, legacyDefaults: defaults)
    }

    /// Where a sign-in's plain `account.json` was kept up to #3782.
    static func legacySignInFile(_ folder: String) -> URL {
        legacySignInRoot.appendingPathComponent("\(folder)/account.json")
    }
    static var legacySignInRoot: URL {
        #if os(tvOS)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return base.appendingPathComponent("com.tvbox.yingxia", isDirectory: true)
    }
}
