import Foundation
import Security

/// Small secrets kept by name: the Keychain in the app, memory in tests and command-line tools (#3782).
public protocol SecretStore: Sendable {
    /// Nil when nothing is saved; throws when it can't be read (a locked device, say), which is not the same.
    func data(_ account: String) throws -> Data?
    /// Nil removes it.
    func set(_ data: Data?, _ account: String) throws
}

public struct SecretStoreError: LocalizedError, Sendable {
    public let status: OSStatus
    public var errorDescription: String? { L10n.text("The Keychain couldn't be used (%@).", String(status)) }
}

/// The Keychain: generic passwords under `service`, never synced, readable after the first unlock (so downloads
/// and background playback still reach them), restored only from encrypted backups.
public struct KeychainSecretStore: SecretStore {
public let service: String; public let deviceOnly: Bool
    public init(service: String, deviceOnly: Bool = false) { self.service = service; self.deviceOnly = deviceOnly }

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
        let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: deviceOnly ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlock]
        var status = Keychain.update(base(account) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(account)
            item.merge(changes) { $1 }
            status = Keychain.add(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
    }

    private func base(_ account: String) -> [String: Any] {
        // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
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
}

public enum SecretStores {
    /// The app's own secrets. Only an app bundle uses the Keychain: `swift test` and TVBoxProbe run as the person at
    /// the Mac, and must neither read their Keychain nor move their saved files (see `SecretVault`).
    public static let app: any SecretStore = isApp ? KeychainSecretStore(service: "com.tvbox.yingxia.secrets") : MemorySecretStore()
    public static var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }
}

/// One secret document (a JSON list of accounts, say) kept in a `SecretStore`, with what it takes to get there from a
/// plain file: the first read moves an old plaintext copy in and deletes it (#3782). Reads are kept in memory, so the
/// Keychain is asked once per launch.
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
            _ = try loaded()
            let data = data.flatMap { $0.isEmpty ? nil : $0 }
            try store.set(data, account)
            cached = .some(data)
            writeCopy(data)
        }
    }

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
        if let cached { return cached }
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
