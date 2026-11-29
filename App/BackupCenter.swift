import Foundation
import TVCore
#if canImport(UIKit)
import UIKit
#endif

/// Backups to a WebDAV server (#3057, #2918): the server this device uses, Back Up Now, the list to restore from, and the
/// daily automatic backup. The server and its state are this device's, not a profile's; the password is in the Keychain.
@MainActor @Observable final class BackupCenter {
    static let shared = BackupCenter()

    private(set) var server: WebDAVBackupServer?
    /// Back up once a day by itself, when the app opens or goes to the background.
    var automatic: Bool {
        didSet { defaults.set(automatic, forKey: Self.automaticKey) }
    }
    private(set) var lastSuccess: Date?
    private(set) var lastFailure: Date?
    /// Why the last backup failed, until one succeeds.
    private(set) var lastError: String?
    private(set) var backingUp = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let passwords: BackupPasswordStore
    /// The password saved this session, for when the Keychain can't be read (before the first unlock, or a build
    /// without its entitlement).
    @ObservationIgnored private var savedPassword: String?
    static let serverKey = "backup.webdav"
    static let automaticKey = "backup.automatic"
    static let successKey = "backup.lastSuccess"
    static let failureKey = "backup.lastFailure"
    static let errorKey = "backup.lastError"

    init(defaults: UserDefaults = .standard, passwords: BackupPasswordStore = BackupPasswordStore()) {
        self.defaults = defaults; self.passwords = passwords
        server = defaults.data(forKey: Self.serverKey).flatMap { try? JSONDecoder().decode(WebDAVBackupServer.self, from: $0) }
        automatic = defaults.bool(forKey: Self.automaticKey)
        lastSuccess = defaults.object(forKey: Self.successKey) as? Date
        lastFailure = defaults.object(forKey: Self.failureKey) as? Date
        lastError = defaults.string(forKey: Self.errorKey)
    }

    var password: String { passwords.password ?? savedPassword ?? "" }

    /// Checks the server with the account, then keeps both. Throws what the page shows when the check fails.
    func save(_ server: WebDAVBackupServer, password: String) async throws {
        try await WebDAVBackupClient(server: server, password: password).check()
        defaults.set(try? JSONEncoder().encode(server), forKey: Self.serverKey)
        passwords.setPassword(password)
        savedPassword = password
        if server != self.server { forgetState() }
        self.server = server
        Diagnostics.shared.record(.info, "backup", "webdav server saved host=\(server.base?.host() ?? "-")")
    }

    func removeServer() {
        defaults.removeObject(forKey: Self.serverKey)
        passwords.setPassword(nil)
        savedPassword = nil
        server = nil
        automatic = false
        forgetState()
    }

    private func forgetState() {
        lastSuccess = nil; lastFailure = nil; lastError = nil
        for key in [Self.successKey, Self.failureKey, Self.errorKey] { defaults.removeObject(forKey: key) }
    }

    private var client: WebDAVBackupClient? {
        server.map { WebDAVBackupClient(server: $0, password: password) }
    }

    /// Makes a backup and puts it on the server; the server keeps the newest ten. False when it failed (`lastError` says why).
    @discardableResult func backUp(_ store: Store, automatic: Bool = false) async -> Bool {
        guard let client, !backingUp else { return false }
        backingUp = true
        defer { backingUp = false }
        let device = Self.deviceName
        let document = await store.makeBackup(device: device)
        do {
            let data = try await Task.detached(priority: .utility) { try document.encoded() }.value
            try await client.upload(data, name: BackupFileName.remote(date: document.created, device: device))
            lastSuccess = Date(); lastError = nil
            defaults.set(lastSuccess, forKey: Self.successKey)
            defaults.removeObject(forKey: Self.errorKey)
            Diagnostics.shared.record(.info, "backup", "webdav backup bytes=\(data.count) automatic=\(automatic)")
            return true
        } catch {
            lastFailure = Date(); lastError = error.localizedDescription
            defaults.set(lastFailure, forKey: Self.failureKey)
            defaults.set(lastError, forKey: Self.errorKey)
            Diagnostics.shared.failure("backup", "webdav backup automatic=\(automatic)", error)
            return false
        }
    }

    /// Backs up when automatic backup is on and the last one is a day old. Called when the app opens and when it goes to
    /// the background: there is no timer. On iPhone and iPad the system gives the upload time to finish in the background.
    func backUpIfDue(_ store: Store) {
        guard server != nil, !backingUp,
              AutomaticBackup.isDue(enabled: automatic, lastSuccess: lastSuccess, lastFailure: lastFailure) else { return }
        #if os(iOS)
        let lease = BackgroundLease()
        lease.begin()
        Task { await backUp(store, automatic: true); lease.end() }
        #else
        Task { await backUp(store, automatic: true) }
        #endif
    }

    func list() async throws -> [RemoteBackup] {
        guard let client else { return [] }
        return try await client.list()
    }

    func download(_ backup: RemoteBackup) async throws -> BackupDocument {
        guard let client else { throw WebDAVBackupError.invalidAddress }
        let data = try await client.download(backup.name)
        return try await Task.detached(priority: .userInitiated) { try BackupDocument.decode(data) }.value
    }

    func delete(_ backup: RemoteBackup) async throws {
        try await client?.delete(backup.name)
    }

    /// The name the list of backups shows for this device.
    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    #if os(iOS)
    /// Time to finish an upload after the app leaves the screen.
    @MainActor private final class BackgroundLease {
        private var identifier = UIBackgroundTaskIdentifier.invalid
        func begin() {
            identifier = UIApplication.shared.beginBackgroundTask(withName: "Backup") { [weak self] in
                Task { @MainActor [weak self] in self?.end() }
            }
        }
        func end() {
            guard identifier != .invalid else { return }
            let finished = identifier
            identifier = .invalid
            UIApplication.shared.endBackgroundTask(finished)
        }
    }
    #endif
}
