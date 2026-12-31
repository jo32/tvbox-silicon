import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The Trakt account on this device (#2957): signing in with a device code, the tokens, refreshing them, signing out.
/// One actor, and one refresh at a time: Trakt takes each refresh token once, so a second refresh with the same one
/// would fail and sign the account out.
public actor TraktAccount {
    public static let shared: TraktAccount = {
        #if DEBUG
        // Never the real account's Keychain item: with `-qaTrakt`, signed in as `-qaTraktUser <name>`, or signed out.
        if UserDefaults.standard.string(forKey: "qaTrakt") != nil {
            let name = UserDefaults.standard.string(forKey: "qaTraktUser")
            return TraktAccount(store: MemoryTraktTokenStore(name.map {
                TraktTokens(accessToken: "qa", refreshToken: "qa", expiresAt: .distantFuture, username: $0)
            }))
        }
        #endif
        return TraktAccount()
    }()
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public enum Failure: LocalizedError, Equatable {
        /// This build has no Trakt app ID.
        case unavailable
        case signedOut
        /// Trakt answered with this HTTP status.
        case server(Int)

        public var errorDescription: String? {
            switch self {
            case .unavailable, .signedOut: L10n.text("Not signed in to Trakt.")
            case .server(let status): L10n.text("Trakt didn't answer (%lld). Try again later.", status)
            }
        }
    }

    private let credentials: Trakt.Credentials?
    private let store: TraktTokenStore
    private let transport: Transport
    private let base: (@Sendable () -> URL)?
    private let now: @Sendable () -> Date
    /// Read from the store once; nil inside means signed out.
    private var cached: TraktTokens??
    private var refreshing: Task<TraktTokens?, Error>?

    public init(credentials: Trakt.Credentials? = Trakt.credentials, store: TraktTokenStore = KeychainTraktTokenStore(),
                transport: @escaping Transport = { try await BoundedHTTPData.load($0, session: URLSession.shared, maximumBytes: 8_000_000) },
                base: (@Sendable () -> URL)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.credentials = credentials
        self.store = store
        self.transport = transport
        self.base = base
        self.now = now
    }

    /// The signed-in account's tokens; nil when signed out or when this build has no Trakt.
    public var tokens: TraktTokens? {
        guard credentials != nil else { return nil }
        if let cached { return cached }
        let loaded = store.load()
        cached = .some(loaded)
        return loaded
    }

    public var isSignedIn: Bool { tokens != nil }

    private func keep(_ tokens: TraktTokens?) {
        cached = .some(tokens)
        store.save(tokens)
    }

    // MARK: Signing in

    /// Asks Trakt for a code to show.
    public func startSignIn() async throws -> TraktDeviceFlow {
        guard let credentials else { throw Failure.unavailable }
        let body = try JSONSerialization.data(withJSONObject: ["client_id": credentials.clientID])
        let (data, status) = try await call("oauth/device/code", json: body, token: nil)
        guard status == 200 else { throw Failure.server(status) }
        let code = try JSONDecoder().decode(TraktDeviceCode.self, from: data)
        return TraktDeviceFlow(code: code, started: now())
    }

    /// One poll, at the flow's interval. Approved: the tokens are saved, with the account's name for Settings.
    /// A failed request counts as "not yet", so a moment offline doesn't end the sign-in.
    public func poll(_ flow: TraktDeviceFlow) async -> TraktDeviceFlow {
        guard let credentials, flow.state == .waiting else { return flow }
        var flow = flow
        let body = try? JSONSerialization.data(withJSONObject: ["code": flow.code.deviceCode, "client_id": credentials.clientID])
        let answer = try? await call("oauth/device/token", json: body, token: nil)
        var status = answer?.status ?? 0
        let response = answer.flatMap { $0.status == 200 ? TraktTokenResponse.decode($0.data) : nil }
        // A 200 without tokens in it is no approval.
        if status == 200, response == nil { status = 0 }
        flow.handle(status: status, now: now())
        if flow.state == .approved, let response {
            var tokens = response.tokens(now: now(), username: nil)
            tokens.username = await username(token: tokens.accessToken)
            keep(tokens)
            Diagnostics.shared.record(.info, "trakt", "signed in")
        }
        return flow
    }

    /// The account's name (`/users/settings`), or nil.
    private func username(token: String) async -> String? {
        guard let (data, status) = try? await call("users/settings", method: "GET", json: nil, token: token), status == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = object["user"] as? [String: Any] else { return nil }
        let name = (user["username"] as? String) ?? (user["name"] as? String)
        return name?.isEmpty == false ? name : nil
    }

    /// Forgets the tokens here, and asks Trakt to revoke them (best effort: signed out here either way).
    public func signOut() async {
        let old = tokens
        keep(nil)
        Diagnostics.shared.record(.info, "trakt", "signed out")
        guard let old, let credentials else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["token": old.accessToken, "client_id": credentials.clientID])
        _ = try? await call("oauth/revoke", json: body, token: nil)
    }

    // MARK: Signed-in calls

    /// A call as the signed-in account: the token is refreshed first when it is about to run out, and once more when
    /// Trakt says 401. Throws `signedOut` when there is no account, or its refresh token stopped working.
    func send(_ path: String, query: [URLQueryItem] = [], method: String = "POST", json: Data?) async throws -> (data: Data, status: Int) {
        guard var tokens else { throw Failure.signedOut }
        if tokens.isExpiring(at: now()) {
            guard let fresh = try await refresh(tokens) else { throw Failure.signedOut }
            tokens = fresh
        }
        let answer = try await call(path, query: query, method: method, json: json, token: tokens.accessToken)
        guard answer.status == 401 else { return answer }
        guard let fresh = try await refresh(tokens) else { throw Failure.signedOut }
        return try await call(path, query: query, method: method, json: json, token: fresh.accessToken)
    }

    /// New tokens for the refresh token. Nil, and signed out, when Trakt refuses it (revoked on trakt.tv, or too old);
    /// a request that fails keeps the account and throws.
    func refresh(_ old: TraktTokens) async throws -> TraktTokens? {
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.performRefresh(old) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func performRefresh(_ old: TraktTokens) async throws -> TraktTokens? {
        guard let credentials else { return nil }
        let body = try JSONSerialization.data(withJSONObject: [
            "refresh_token": old.refreshToken, "client_id": credentials.clientID, "grant_type": "refresh_token",
        ])
        let (data, status) = try await call("oauth/token", json: body, token: nil)
        if status == 400 || status == 401 {
            Diagnostics.shared.record(.warning, "trakt", "refresh refused status=\(status); signed out")
            keep(nil)
            return nil
        }
        guard status == 200, let response = TraktTokenResponse.decode(data) else { throw Failure.server(status) }
        let fresh = response.tokens(now: now(), username: old.username)
        // The account may have been signed out while the request was out.
        guard self.tokens?.refreshToken == old.refreshToken else { return self.tokens }
        keep(fresh)
        return fresh
    }

    private func call(_ path: String, query: [URLQueryItem] = [], method: String = "POST", json: Data?, token: String?) async throws -> (data: Data, status: Int) {
        let endpoint = base?() ?? Trakt.base(for: path)
        let url = endpoint.appending(path: path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        if let credentials { request.setValue(credentials.clientID, forHTTPHeaderField: "trakt-api-key") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = json
        let (data, response) = try await transport(request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
