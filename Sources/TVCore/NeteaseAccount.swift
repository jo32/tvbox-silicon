import Foundation

public struct NeteaseAccount: Codable, Sendable, Equatable {
    public let userId: Int64
    public let nickname: String
    public let avatarURL: String?
    public let cookie: String
    public init(userId: Int64, nickname: String, avatarURL: String?, cookie: String) {
        self.userId = userId; self.nickname = nickname; self.avatarURL = avatarURL; self.cookie = cookie
    }
}

public struct NeteaseAccountKey: Sendable, Equatable {
    public let userId: Int64?
    public let generation: Int
    public init(userId: Int64?, generation: Int) { self.userId = userId; self.generation = generation }
}

public enum NeteaseError: Error, Sendable {
    case unauthorized, invalidResponse, staleSession
    case http(Int)
}

extension Notification.Name {
    public static let neteaseAccountDidChange = Notification.Name("neteaseAccountDidChange")
}

/// NetEase credential store. The cookie lives only in a device-only Keychain
/// item (never in backups, sync, logs or the shared cookie jar).
public final class NeteaseAccountStore: @unchecked Sendable {
    public static let shared = NeteaseAccountStore()
    private let lock = NSLock()
    private let vault: SecretVault
    private var cached: NeteaseAccount?
    private var loaded = false
    private var generation = 0
    private var attemptToken = 0

    init(vault: SecretVault? = nil) {
        self.vault = vault ?? SecretVault(
            store: SecretStores.isApp
                ? KeychainSecretStore(service: "com.tvbox.yingxia.secrets", deviceOnly: true)
                : MemorySecretStore(),
            account: "netease-account")
    }

    private func loadLocked() -> NeteaseAccount? {
        if !loaded { cached = vault.decoded(NeteaseAccount.self); loaded = true }
        return cached
    }

    public var current: NeteaseAccount? { lock.lock(); defer { lock.unlock() }; return loadLocked() }

    public var accountKey: NeteaseAccountKey {
        lock.lock(); defer { lock.unlock() }
        return NeteaseAccountKey(userId: loadLocked()?.userId, generation: generation)
    }

    /// One locked snapshot so cookie and key can never come from two accounts.
    public func snapshot() -> (account: NeteaseAccount, key: NeteaseAccountKey)? {
        lock.lock(); defer { lock.unlock() }
        guard let account = loadLocked() else { return nil }
        return (account, NeteaseAccountKey(userId: account.userId, generation: generation))
    }

    public func beginAttempt() -> Int {
        lock.lock(); defer { lock.unlock() }
        attemptToken += 1
        return attemptToken
    }

    public func invalidateAttempt() {
        lock.lock(); attemptToken += 1; lock.unlock()
    }

    @discardableResult
    public func commit(attempt: Int, account: NeteaseAccount) -> Bool {
        lock.lock()
        guard attempt == attemptToken else { lock.unlock(); return false }
        vault.encode(account)
        cached = account; loaded = true; generation += 1; attemptToken += 1
        lock.unlock()
        NotificationCenter.default.post(name: .neteaseAccountDidChange, object: nil)
        return true
    }

    public func signOut() {
        lock.lock()
        attemptToken += 1
        vault.remove()
        cached = nil; loaded = true; generation += 1
        lock.unlock()
        NotificationCenter.default.post(name: .neteaseAccountDidChange, object: nil)
    }

    /// Clear only if the session that failed is still the current one.
    @discardableResult
    public func clear(ifKey key: NeteaseAccountKey) -> Bool {
        lock.lock()
        guard loadLocked()?.userId == key.userId, generation == key.generation else {
            lock.unlock(); return false
        }
        attemptToken += 1
        vault.remove()
        cached = nil; loaded = true; generation += 1
        lock.unlock()
        NotificationCenter.default.post(name: .neteaseAccountDidChange, object: nil)
        return true
    }

    /// Compare the publish key and run `body` under the same lock, so an
    /// account change cannot slip between the check and the write.
    /// `body` must only assign model fields; it must not call back into the store.
    @discardableResult
    public func publish(ifKey key: NeteaseAccountKey, day: String, _ body: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard loadLocked()?.userId == key.userId, generation == key.generation,
              NeteaseDaily.dayString() == day else { return false }
        body()
        return true
    }

    public func isCurrent(_ key: NeteaseAccountKey, day: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()?.userId == key.userId && generation == key.generation
            && NeteaseDaily.dayString() == day
    }
}

/// Cookieless NetEase transport: cookies are only ever sent explicitly and
/// never stored in HTTPCookieStorage or on disk.
enum NeteaseHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    static func raw(_ url: String, cookie: String? = nil) async throws -> (json: JSONValue, headers: [String: String]) {
        guard let url = URL(string: url) else { throw NeteaseError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NeteaseError.invalidResponse }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        guard let json = String(data: data, encoding: .utf8).flatMap(JSONValue.parse) else { throw NeteaseError.invalidResponse }; return (json, headers)
    }

    /// Business JSON: code 301/401 is a typed error, never a credential clear.
    static func json(_ url: String, cookie: String? = nil) async throws -> JSONValue {
        let (json, _) = try await raw(url, cookie: cookie)
        let code = json["code"]?.int ?? 0
        if code == 301 || code == 401 { throw NeteaseError.unauthorized }
        guard code == 200 else { throw NeteaseError.http(code) }
        return json
    }
}

public enum NeteaseQRLogin {
    public enum Status: Sendable, Equatable {
        case expired, waiting, scanned, authorized(cookie: String)
    }

    public static func status(code: Int, cookie: String?) -> Status? {
        switch code {
        case 800: return .expired
        case 801: return .waiting
        case 802: return .scanned
        case 803: return cookie.map { .authorized(cookie: $0) }
        default: return nil
        }
    }

    /// Keep only MUSIC_U and __csrf from a cookie string or Set-Cookie header.
    public static func filteredCookie(_ raw: String?) -> String? { guard let raw else { return nil };
        var kept: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces)
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let name = String(pair[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eq)...])
            if name == "MUSIC_U" || name == "__csrf" { kept[name] = value }
        }
        guard let musicU = kept["MUSIC_U"], !musicU.isEmpty else { return nil }
        var parts = ["MUSIC_U=\(musicU)"]
        if let csrf = kept["__csrf"] { parts.append("__csrf=\(csrf)") }
        return parts.joined(separator: "; ")
    }

    public static func begin() async throws -> String {
        let (json, _) = try await NeteaseHTTP.raw("https://music.163.com/api/login/qrcode/unikey?type=1")
        guard let unikey = json["unikey"]?.string, !unikey.isEmpty else {
            throw NeteaseError.invalidResponse
        }
        return unikey
    }

    public static func qrContent(unikey: String) -> String {
        "https://music.163.com/login?codekey=\(unikey)"
    }

    public static func poll(unikey: String) async throws -> Status {
        let url = "https://music.163.com/api/login/qrcode/client/login?type=1&key=\(unikey)"
        let (json, headers) = try await NeteaseHTTP.raw(url)
        var cookie: String?
        if let body = json["cookie"]?.string { cookie = filteredCookie(body) }
        if cookie == nil, let setCookie = headers["set-cookie"] {
            let cookies = HTTPCookie.cookies(
                withResponseHeaderFields: ["Set-Cookie": setCookie],
                for: URL(string: "https://music.163.com")!)
            cookie = filteredCookie(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
                ?? filteredCookie(setCookie)
        }
        guard let status = status(code: json["code"]?.int ?? 0, cookie: cookie) else {
            throw NeteaseError.invalidResponse
        }
        return status
    }

    /// Verify a candidate cookie before anything is persisted.
    public static func profile(cookie: String) async throws -> NeteaseAccount? {
        let (json, _) = try await NeteaseHTTP.raw(
            "https://music.163.com/api/nuser/account/get", cookie: cookie)
        let profile = json["profile"] ?? .null
        let userId = profile["userId"]?.int.map(Int64.init)
            ?? profile["userId"]?.string.flatMap(Int64.init)
        guard let userId else { return nil }
        return NeteaseAccount(
            userId: userId,
            nickname: profile["nickname"]?.string ?? "",
            avatarURL: profile["avatarUrl"]?.string,
            cookie: cookie)
    }
}

public enum NeteaseDaily {
    public static let shelfID = "neteaseDaily"

    public static func dayString(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    public static func collectionID(userId: Int64, day: String) -> String {
        "daily:\(userId):\(day)"
    }

    public static func parseCollectionID(_ id: String) -> (userId: Int64, day: String)? {
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "daily", let userId = Int64(parts[1]) else { return nil }
        return (userId, String(parts[2]))
    }

    static func songs(cookie: String) async throws -> [JSONValue] {
        let json = try await NeteaseHTTP.json(
            "https://music.163.com/api/v1/discovery/recommend/songs", cookie: cookie)
        return json["data"]?["dailySongs"]?.array ?? []
    }

    /// Daily shelf for the signed-in account, or nil when signed out, empty
    /// or failing. An expired session is confirmed via account/get before
    /// credentials are cleared; network or risk-control failures keep them.
    public static func section() async -> MusicBrowseSection? {
        guard let (account, key) = NeteaseAccountStore.shared.snapshot() else { return nil }
        let day = dayString()
        do {
            let songs = try await songs(cookie: account.cookie)
            guard !songs.isEmpty else {
                await confirmExpiry(account: account, key: key)
                return nil
            }
            guard NeteaseAccountStore.shared.isCurrent(key, day: day) else { return nil }
            let card = MusicCollection(
                kind: .playlist, platform: .netease,
                collectionID: collectionID(userId: account.userId, day: day),
                title: L10n.text("Daily Picks"),
                subtitle: day,
                artwork: songs.first?["al"]?["picUrl"]?.string.flatMap { URL(string: $0) },
                trackCount: songs.count, year: nil)
            return MusicBrowseSection(id: shelfID, title: L10n.text("Daily Picks"), collections: [card])
        } catch NeteaseError.unauthorized {
            await confirmExpiry(account: account, key: key)
            return nil
        } catch {
            return nil
        }
    }

    public static func stripDaily(_ answers: [Int: [MusicBrowseSection]]) -> [Int: [MusicBrowseSection]] { answers.mapValues { $0.filter { $0.id != shelfID } } } public static func dailySongs(collectionID: String) async throws -> [JSONValue] { guard let parsed = parseCollectionID(collectionID), let (account, key) = NeteaseAccountStore.shared.snapshot(), account.userId == parsed.userId, parsed.day == dayString() else { throw NeteaseError.staleSession }; do { let songs = try await songs(cookie: account.cookie); if songs.isEmpty { await confirmExpiry(account: account, key: key) }; guard NeteaseAccountStore.shared.isCurrent(key, day: parsed.day) else { throw NeteaseError.staleSession }; return songs } catch NeteaseError.unauthorized { await confirmExpiry(account: account, key: key); throw NeteaseError.unauthorized } } private static func confirmExpiry(account: NeteaseAccount, key: NeteaseAccountKey) async {
        // Only a confirmed missing profile clears credentials; a network
        // failure here must not sign the user out.
        if let verified = try? await NeteaseQRLogin.profile(cookie: account.cookie),
           verified == nil {
            NeteaseAccountStore.shared.clear(ifKey: key)
        }
    }
}
