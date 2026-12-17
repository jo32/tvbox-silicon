import Foundation

/// Whether an imported music extension (Listenify / XPTV, `MusicExtensions.swift`) may read the viewer's own Source
/// Variables and cookies for all subscriptions (Source Variables, `SourceVariables`, `SourceCookies`).
///
/// An extension belongs to no subscription, so `DriveAccess`'s answers don't cover it: it gets nothing until the viewer
/// allows that extension, either when it first reads one of those values or requests a site they kept cookies for
/// (the question `DriveAccessPrompt` shows), or on the extension's page. The answer is kept per extension (its ID,
/// which an update from the same address keeps) and can be changed or revoked there. Once allowed, `ENV` gives it the
/// values for all subscriptions, never one subscription's own, never the `yingxia_*` keys, and never a drive sign-in
/// (those are answered for per subscription); the cookies are added by the app to requests to their own site and its
/// subdomains (`MusicExtensionHost`), so the script never reads them. Answers travel with the extension in backups and
/// iCloud sync (`BackupScript.access`, `MusicExtensionLibrary.accessSyncValues`), keyed like the extension itself there,
/// so a restored or new device keeps them; Apple TV, which never asks, takes none.
public actor MusicExtensionAccess {
    public static let shared = MusicExtensionAccess()
    /// Posted after an answer changes.
    public static let changed = Notification.Name("MusicExtensionAccessChanged")

    /// Thread-safe itself: sync and backups read and write the answers from the main thread (`answers()`, `adopt`).
    private nonisolated(unsafe) let defaults: UserDefaults
    private let storageKey: String
    private let ask: @Sendable (DriveAccessRequest) async -> Bool?
    private let loadVariables: @Sendable () -> [SourceVariable]
    private let loadCookies: @Sendable () -> [SourceCookie]
    private var asking: [String: Task<Bool?, Never>] = [:]

    init(defaults: UserDefaults = .standard, storageKey: String = "musicExtensionAccess",
         ask: @escaping @Sendable (DriveAccessRequest) async -> Bool? = { await DriveAccessPrompt.ask($0) },
         loadVariables: @escaping @Sendable () -> [SourceVariable] = { (try? SourceVariables.load()) ?? [] },
         loadCookies: @escaping @Sendable () -> [SourceCookie] = { (try? SourceCookies.load()) ?? [] }) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.ask = ask
        self.loadVariables = loadVariables
        self.loadCookies = loadCookies
    }

    /// The viewer's answer for the extension `id`: `.asks` until they answer.
    public func answer(for id: String) -> DriveAnswer {
        switch stored()[id] {
        case true?: .allowed
        case false?: .denied
        case nil: .asks
        }
    }

    /// Sets the answer from the extension's page; `.asks` forgets it, so the extension asks again.
    public func set(_ id: String, to answer: DriveAnswer) {
        var all = stored()
        switch answer {
        case .allowed: all[id] = true
        case .denied: all[id] = false
        case .asks: all.removeValue(forKey: id)
        }
        store(all)
    }

    /// Forgets a removed extension's answer.
    public func forget(_ id: String) {
        var all = stored()
        guard all.removeValue(forKey: id) != nil else { return }
        store(all)
    }

    /// What one call of the extension gets: everything when allowed, else nothing.
    func grant(for id: String) -> MusicExtensionGrant {
        guard stored()[id] == true else { return MusicExtensionGrant() }
        return MusicExtensionGrant(values: sharedValues(), cookies: sharedCookies())
    }

    /// After a call the viewer hasn't answered for: whether the extension asked for something only an answer gives (an
    /// `ENV` key the viewer has a value for, a request to a site they kept cookies for). Then asks, once at a time per
    /// extension, and keeps the answer. True when allowed: the call should run again.
    func askIfNeeded(id: String, name: String, keys: Set<String>, hosts: Set<String>) async -> Bool {
        guard stored()[id] == nil, !keys.isEmpty || !hosts.isEmpty else { return false }
        let values = sharedValues(), cookies = sharedCookies()
        let needs = keys.contains { values[$0] != nil } || hosts.contains { host in cookies.contains { $0.covers(host) } }
        guard needs else { return false }
        #if os(tvOS)
        // Apple TV has no extension page to change the answer on afterwards: it isn't asked there.
        return false
        #else
        let task: Task<Bool?, Never>
        if let pending = asking[id] { task = pending }
        else {
            let request = DriveAccessRequest(id: UUID().uuidString, config: id, name: name, source: name, drives: [], isMusicExtension: true)
            let ask = self.ask
            task = Task { await ask(request) }
            asking[id] = task
        }
        let answer = await task.value
        if asking[id] == task { asking[id] = nil }
        // Closed without an answer: asked again next time.
        guard let answer else { return false }
        if stored()[id] == nil { set(id, to: answer ? .allowed : .denied) }
        return answer
        #endif
    }

    // MARK: Backups and iCloud sync

    /// Every answer, by extension ID. Read straight from the defaults, so iCloud sync and backups can read them on the
    /// main thread (`MusicExtensionLibrary.accessSyncValues`).
    public nonisolated func answers() -> [String: Bool] {
        (defaults.dictionary(forKey: storageKey) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// Answers that came from another device (iCloud sync) for an extension this one doesn't have yet, by the
    /// extension's sync key; one is taken when the extension arrives.
    nonisolated func pendingAnswers() -> [String: Bool] {
        (defaults.dictionary(forKey: pendingKey) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// Takes answers from iCloud sync: `changes` by extension ID (nil forgets one, so it asks again), and the answers
    /// kept for extensions not here yet.
    nonisolated func adopt(_ changes: [String: Bool?], pending: [String: Bool]) {
        var all = answers()
        for (id, answer) in changes { all[id] = answer }
        if pending != pendingAnswers() {
            if pending.isEmpty { defaults.removeObject(forKey: pendingKey) } else { defaults.set(pending, forKey: pendingKey) }
        }
        guard all != answers() else { return }
        if all.isEmpty { defaults.removeObject(forKey: storageKey) } else { defaults.set(all, forKey: storageKey) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private nonisolated var pendingKey: String { storageKey + "Pending" }

    /// The viewer's values for all subscriptions, without the Yingxia account's keys (only the app sets those).
    private func sharedValues() -> [String: String] {
        loadVariables().reduce(into: [:]) { values, variable in
            if variable.config == nil, !variable.value.isEmpty, !DriveAccess.isAccountKey(variable.key) { values[variable.key] = variable.value }
        }
    }

    /// The viewer's cookies for all subscriptions, a site before its subdomains (a subdomain's cookie wins).
    private func sharedCookies() -> [SiteCookie] {
        loadCookies().filter { $0.config == nil && !$0.value.isEmpty }
            .sorted { ($0.domain.count, $0.domain, $0.name) < ($1.domain.count, $1.domain, $1.name) }
            .map { SiteCookie(domain: $0.domain.lowercased(), name: $0.name, value: $0.value) }
    }

    private func stored() -> [String: Bool] {
        (defaults.dictionary(forKey: storageKey) ?? [:]).compactMapValues { $0 as? Bool }
    }

    private func store(_ all: [String: Bool]) {
        if all.isEmpty { defaults.removeObject(forKey: storageKey) } else { defaults.set(all, forKey: storageKey) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// A cookie the app adds to a script's requests to its site and the site's subdomains.
struct SiteCookie: Equatable, Sendable {
    let domain: String
    let name: String
    let value: String

    func covers(_ host: String) -> Bool {
        let host = host.lowercased()
        return !host.isEmpty && (host == domain || host.hasSuffix("." + domain))
    }
}

/// What an extension's call may read: the viewer's values for `ENV` and the cookies for its requests. Empty when the
/// viewer hasn't allowed the extension.
struct MusicExtensionGrant: Equatable, Sendable {
    var values: [String: String] = [:]
    var cookies: [SiteCookie] = []
    var isEmpty: Bool { values.isEmpty && cookies.isEmpty }

    /// `values` as the JSON the music prelude takes.
    var payload: String {
        let data = (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The music extension's host operations beside the TVBox ones: adds the allowed cookies to its requests (`req`,
/// `$fetch`) and notes the hosts it asked, so the app knows when an answer would matter.
final class MusicExtensionHost: ScriptHostExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var cookies: [SiteCookie] = []
    private var hosts = Set<String>()

    func answer(_ operation: String, _ argument: String) throws -> String?? { nil }
    var addsCookies: Bool { true }

    /// The cookies the next requests get; forgets the hosts asked so far.
    func begin(_ cookies: [SiteCookie]) {
        lock.withLock { self.cookies = cookies; hosts = [] }
    }

    /// The hosts asked since `begin`.
    func askedHosts() -> Set<String> { lock.withLock { hosts } }

    func cookies(for url: URL) -> [(name: String, value: String)] {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return [] }
        return lock.withLock {
            hosts.insert(host)
            return cookies.filter { $0.covers(host) }.map { ($0.name, $0.value) }
        }
    }
}
