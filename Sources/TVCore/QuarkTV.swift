import CryptoKit
import Foundation

/// A drive signed in as its TV app (`QuarkTV`): the device the sign-in belongs to, and its tokens.
public struct QuarkTVAccount: Codable, Sendable, Equatable {
    /// The device id the code was asked for with; the tokens work only with it.
    public var deviceID: String
    public var refreshToken: String
    public var accessToken: String
    /// When `accessToken` runs out; nil when the drive didn't say.
    public var expires: Date?
    /// When the tokens were issued, and for how long, as the drive's OAuth answer gave them. Older sign-ins omit
    /// these; they stay decodable and are derived from `expires` when exported to a plugin.
    public var startTime: Date?
    public var expiresIn: TimeInterval?

    public init(deviceID: String, refreshToken: String, accessToken: String, expires: Date? = nil,
                startTime: Date? = nil, expiresIn: TimeInterval? = nil) {
        self.deviceID = deviceID; self.refreshToken = refreshToken; self.accessToken = accessToken; self.expires = expires
        self.startTime = startTime; self.expiresIn = expiresIn
    }

    /// The sign-in's identity is its device and its tokens; the issuance timestamps are bookkeeping for sharing.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.deviceID == rhs.deviceID && lhs.refreshToken == rhs.refreshToken &&
        lhs.accessToken == rhs.accessToken && lhs.expires == rhs.expires
    }
}

/// Quark and UC Drive through the interface their TV apps use (`open-api-drive.quark.cn`, `open-api-drive.uc.cn`).
/// The web API won't hand a free account the original of a video past a size (`/file/download` answers code 23018,
/// "download file size limit", even for a 117 MB file), only a compressed copy without the file's HDR, sound tracks or
/// subtitles. The TV interface hands the same account the original file (`/file?method=download`), by the same file ids.
///
/// It signs in apart from the web: the drive's phone app approves a code (`/oauth/authorize`, then `/oauth/code` until
/// approved), and the TV app's partner service, which holds the app's secret, swaps the approved code, and later the
/// refresh token, for tokens. The tokens are bound to the device id the code was asked for with. Every request carries
/// the time in milliseconds (`x-pan-tm`), the SHA-256 of "<method>&<path>&<time>&<the app's key>" (`x-pan-token`), and a
/// request id, the MD5 of the device id and the time. A rejected access token (errno 10001 or 11001) is refreshed once.
public actor QuarkTV {
    public enum Service: String, Codable, Sendable, CaseIterable { case quark, uc }

    /// What tells one drive's TV app from the other's.
    struct Client: Sendable {
        let api: String
        let clientID: String
        let signKey: String
        let appVersion: String
        let channel: String
        /// The partner service that swaps codes and refresh tokens for tokens (`<tokenAPI>/token`).
        let tokenAPI: String
    }

    static func client(_ service: Service) -> Client {
        switch service {
        case .quark:
            Client(api: "https://open-api-drive.quark.cn", clientID: "d3194e61504e493eb6222857bccfed94",
                   signKey: "kw2dvtd7p4t3pjl2d9ed9yc8yej8kw2d", appVersion: "1.8.2.2", channel: "GENERAL",
                   tokenAPI: "https://api.extscreen.com/quarkdrive")
        case .uc:
            Client(api: "https://open-api-drive.uc.cn", clientID: "5acf882d27b74502b7040b0c65519aa7",
                   signKey: "l3srvtd7p42l0d0x1u8d7yc8ye9kki4d", appVersion: "1.7.2.2", channel: "UCTVOFFICIALWEB",
                   tokenAPI: "https://api.extscreen.com/ucdrive")
        }
    }

    /// The TV the requests come from, as the TV app describes itself.
    static let userAgent = "Mozilla/5.0 (Linux; U; Android 13; zh-cn; M2004J7AC Build/UKQ1.231108.001) AppleWebKit/533.1 (KHTML, like Gecko) Mobile Safari/533.1"
    static let device: [(String, String)] = [
        ("device_brand", "Xiaomi"), ("platform", "tv"), ("device_name", "M2004J7AC"), ("device_model", "M2004J7AC"),
        ("build_device", "M2004J7AC"), ("build_product", "M2004J7AC"), ("device_gpu", "Adreno (TM) 550"), ("activity_rect", "{}"),
    ]
    /// The drive's error numbers for an access token it no longer takes.
    static let rejectedToken: Set<Int> = [10001, 11001]
    /// `/oauth/code` before the code is approved: "用户未确认授权".
    static let notApproved = 11003
    /// How long a code is offered before a new one is asked for: the drive doesn't say when one runs out.
    static let codeLifetime: TimeInterval = 300

    public static let quark = QuarkTV(.quark)
    public static let uc = QuarkTV(.uc)
    public static func shared(_ service: Service) -> QuarkTV { service == .quark ? quark : uc }

    let service: Service
    let client: Client
    private let session: URLSession
    private let load: @Sendable () -> QuarkTVAccount?
    /// Saves a sign-in (nil: signs out) in place of the one whose refresh token is given; nil replaces any.
    private let store: @Sendable (_ replacing: String?, _ account: QuarkTVAccount?) -> Void
    private let now: @Sendable () -> Date
    /// The refresh under way, which every request that finds the token stale waits for: the partner rotates the refresh
    /// token, so a second refresh with the old one would sign the device out.
    private var refreshing: Task<QuarkTVAccount, Error>?

    init(_ service: Service, session: URLSession? = nil, load: (@Sendable () -> QuarkTVAccount?)? = nil,
         store: (@Sendable (_ replacing: String?, _ account: QuarkTVAccount?) -> Void)? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.service = service
        client = Self.client(service)
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 20
            return URLSession(configuration: configuration)
        }()
        self.load = load ?? { Self.account(service) }
        self.store = store ?? { replacing, account in
            // A sign-out or a new sign-in since the refresh began wins.
            if let replacing, Self.account(service)?.refreshToken != replacing { return }
            do { try Self.save(account, for: service) }
            catch { Diagnostics.shared.record(.warning, "files", "\(service) tv sign-in not saved: \(Self.describe(error))") }
        }
        self.now = now
    }

    private var name: String { service == .quark ? L10n.text("Quark") : "UC" }

    // MARK: - The saved sign-ins

    /// Kept in the Keychain apart from Cloud Drive Accounts: the plugin hosts get a file copy of those, and this one
    /// is shared only with subscriptions the viewer explicitly granted a TV drive (`DriveAccess`).
    static let vault = SecretVault(store: SecretStores.app, account: "drive-tv-sign-ins", legacyFile: nil)
    /// Posted when a TV sign-in is saved, refreshed or adopted from a plugin, so granted plugin sessions can pick it up.
    public static let tokensChanged = Notification.Name("QuarkTVTokensChanged")

    public static func account(_ service: Service) -> QuarkTVAccount? {
        vault.decoded([String: QuarkTVAccount].self)?[service.rawValue]
    }

    public static func isSignedIn(_ service: Service) -> Bool { !(account(service)?.refreshToken.isEmpty ?? true) }

    public static func signOut(_ service: Service) throws {
        try save(nil, for: service)
        Diagnostics.shared.record(.info, "cloud.signin", "\(service) tv signed out")
    }

    static func save(_ account: QuarkTVAccount?, for service: Service) throws {
        var all = vault.decoded([String: QuarkTVAccount].self) ?? [:]
        all[service.rawValue] = account
        try vault.encode(all.isEmpty ? nil : all)
        NotificationCenter.default.post(name: CloudFiles.drivesChanged, object: nil)
        NotificationCenter.default.post(name: tokensChanged, object: nil)
    }

    /// The OAuth JSON the plugins' config centers write to `external/TVBox/uc_token.txt` (and the Quark equivalent).
    /// Nil when this drive has no TV sign-in. Sent only to subscriptions the viewer explicitly allowed.
    public static func exportOAuthJSON(_ service: Service, at date: Date = Date()) -> String? {
        guard let account = account(service) else { return nil }
        return exportOAuthJSON(account, at: date)
    }

    static func exportOAuthJSON(_ account: QuarkTVAccount, at date: Date = Date()) -> String? {
        guard !account.deviceID.isEmpty, !account.refreshToken.isEmpty, !account.accessToken.isEmpty else { return nil }
        let lifetime = account.expiresIn ?? 604_800
        let start = account.startTime ?? account.expires.map { $0.addingTimeInterval(-lifetime) } ?? date
        let object: [String: Any] = [
            "req_id": requestID(deviceID: account.deviceID, time: milliseconds(date)),
            "access_token": account.accessToken,
            "refresh_token": account.refreshToken,
            "start_time": Int(start.timeIntervalSince1970.rounded(.down)),
            "errno": 0,
            "error_info": "",
            "device_id": account.deviceID,
            "scope": "netdisk",
            "expires_in": Int(lifetime.rounded(.down)),
            "status": 0,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Adopts the OAuth JSON a granted plugin refreshed itself, when it names the same device and a newer issue time.
    /// The partner rotates `refresh_token` on every refresh, so two stale copies would sign the device out.
    @discardableResult
    public static func adoptOAuthJSON(_ service: Service, _ json: String) -> Bool {
        adoptOAuthJSON(json, current: account(service)) { try? save($0, for: service) }
    }

    @discardableResult
    static func adoptOAuthJSON(_ json: String, current: QuarkTVAccount?,
                               save: (QuarkTVAccount?) -> Void) -> Bool {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deviceID = object["device_id"] as? String, !deviceID.isEmpty,
              let access = object["access_token"] as? String, !access.isEmpty,
              let refresh = object["refresh_token"] as? String, !refresh.isEmpty,
              let current, current.deviceID == deviceID,
              let started = (object["start_time"] as? NSNumber)?.doubleValue else { return false }
        let start = Date(timeIntervalSince1970: started)
        let previous = current.startTime ?? current.expires.map { $0.addingTimeInterval(-(current.expiresIn ?? 604_800)) } ?? .distantPast
        guard start > previous else { return false }
        let lifetime = (object["expires_in"] as? NSNumber)?.doubleValue
        let adopted = QuarkTVAccount(deviceID: deviceID, refreshToken: refresh, accessToken: access,
                                     expires: lifetime.map { start.addingTimeInterval($0) } ?? current.expires,
                                     startTime: start, expiresIn: lifetime)
        save(adopted)
        return true
    }

    var signedIn: Bool { !(load()?.refreshToken.isEmpty ?? true) }

    // MARK: - Files

    /// The file as it is stored, from the TV interface: its link and size, read with the TV app's agent.
    func original(_ id: String, name: String) async throws -> CloudStreams.Source {
        let answer = try await call("/file", [("method", "download"), ("group_by", "source"), ("fid", id),
                                              ("resolution", "low,normal,high,super,2k,4k"), ("support", "dolby_vision")])
        guard let link = Self.downloadLink(answer) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", self.name))
        }
        let length = link.size > 0 ? link.size : try await probeLength(link.url)
        return CloudStreams.Source(url: link.url, headers: Self.cdnHeaders, length: length, name: name)
    }

    static let cdnHeaders = ["User-Agent": userAgent]

    /// `data.download_url` and `data.size` of a download answer.
    static func downloadLink(_ answer: [String: Any]) -> (url: URL, size: Int)? {
        let data = (answer["data"] as? [String: Any]) ?? (answer["data"] as? [[String: Any]])?.first
        guard let address = data?["download_url"] as? String, let url = URL(string: address),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return (url, (data?["size"] as? NSNumber)?.intValue ?? 0)
    }

    /// The file's size from its first byte's `Content-Range`, for an answer that didn't give it. Only the headers are
    /// read: a server that ignores the range would send the whole file.
    private func probeLength(_ url: URL) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (field, value) in Self.cdnHeaders { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let response: URLResponse
        do {
            let (bytes, answer) = try await session.httpBytes(for: request)
            bytes.task.cancel()
            response = answer
        } catch let failure as URLError { throw URLError(failure.code) }
        let http = response as? HTTPURLResponse
        if let total = Self.total(http?.value(forHTTPHeaderField: "Content-Range")) { return total }
        if http?.statusCode == 200, response.expectedContentLength > 0 { return Int(response.expectedContentLength) }
        throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", name))
    }

    /// The total of a `Content-Range` such as "bytes 0-0/1234567".
    static func total(_ range: String?) -> Int? {
        guard let range, let slash = range.lastIndex(of: "/") else { return nil }
        return Int(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    // MARK: - Signing in

    public enum SignInState: Sendable, Equatable { case waiting, expired, approved }

    /// A new code: the page the phone app opens to approve it (what the QR code holds), the token that asks whether
    /// it was approved, and the device id the sign-in will belong to.
    func startSignIn() async throws -> (page: String, token: String, deviceID: String) {
        let deviceID = Self.newDeviceID()
        let request = Self.request(client, path: "/oauth/authorize", query: [
            ("auth_type", "code"), ("client_id", client.clientID), ("scope", "netdisk"), ("qrcode", "0"),
        ], accessToken: "", deviceID: deviceID, time: now())
        let (answer, status) = try await send(request)
        guard Self.failure(answer, status: status) == nil, let page = answer["login_url"] as? String, page.hasPrefix("https://"),
              let token = answer["query_token"] as? String, !token.isEmpty else {
            Diagnostics.shared.record(.warning, "cloud.signin", "\(service) tv code refused status=\(status) errno=\(answer["errno"] ?? "-")")
            throw TVError.unsupported(L10n.text("Couldn't get a sign-in code. Try again."))
        }
        return (page, token, deviceID)
    }

    /// Whether the code was approved; once it is, its tokens are fetched and saved as this drive's TV sign-in.
    func signInState(token: String, deviceID: String) async throws -> SignInState {
        let request = Self.request(client, path: "/oauth/code", query: [
            ("client_id", client.clientID), ("scope", "netdisk"), ("query_token", token),
        ], accessToken: "", deviceID: deviceID, time: now())
        let (answer, status) = try await send(request)
        if let failure = Self.failure(answer, status: status) {
            if failure.errno == Self.notApproved { return .waiting }
            Diagnostics.shared.record(.warning, "cloud.signin", "\(service) tv code ended errno=\(failure.errno) \(failure.message)")
            return .expired
        }
        guard let code = answer["code"] as? String, !code.isEmpty else { return .waiting }
        let account: QuarkTVAccount
        do { account = try await exchange(grant: ("code", code), deviceID: deviceID, keeping: nil) }
        catch is QuarkTVRefusal { throw TVError.unsupported(L10n.text("Sign-in was approved, but the drive didn't return a login. Try again.")) }
        store(nil, account)
        Diagnostics.shared.record(.info, "cloud.signin", "\(service) tv signed in")
        return .approved
    }

    // MARK: - Requests

    /// A signed GET to the TV interface. `query` follows the device's description.
    static func request(_ client: Client, method: String = "GET", path: String, query: [(String, String)], accessToken: String,
                        deviceID: String, time: Date) -> URLRequest {
        let stamp = milliseconds(time)
        let items = [("req_id", requestID(deviceID: deviceID, time: stamp)), ("access_token", accessToken),
                     ("app_ver", client.appVersion), ("device_id", deviceID)] + device + [("channel", client.channel)] + query
        var components = URLComponents(string: client.api + path)!
        components.percentEncodedQuery = form(items)
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(stamp, forHTTPHeaderField: "x-pan-tm")
        request.setValue(signature(method: method, path: path, time: stamp, key: client.signKey), forHTTPHeaderField: "x-pan-token")
        request.setValue(client.clientID, forHTTPHeaderField: "x-pan-client-id")
        return request
    }

    /// The partner's token swap: an approved code (`code`) or a refresh token (`refresh_token`), with the device.
    static func tokenRequest(_ client: Client, deviceID: String, grant: (name: String, value: String), time: Date) -> URLRequest {
        let stamp = milliseconds(time)
        var body = ["req_id": requestID(deviceID: deviceID, time: stamp), "app_ver": client.appVersion, "device_id": deviceID,
                    "channel": client.channel]
        for (key, value) in device { body[key] = value }
        body[grant.name] = grant.value
        var request = URLRequest(url: URL(string: client.tokenAPI + "/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// `x-pan-token`: SHA-256 of "<method>&<path>&<time>&<key>", in hex.
    static func signature(method: String, path: String, time: String, key: String) -> String {
        hex(SHA256.hash(data: Data("\(method)&\(path)&\(time)&\(key)".utf8)))
    }

    /// `req_id`: MD5 of the device id and the time, in hex.
    static func requestID(deviceID: String, time: String) -> String {
        hex(Insecure.MD5.hash(data: Data((deviceID + time).utf8)))
    }

    /// 32 hex digits, as the TV app's own device ids are.
    static func newDeviceID() -> String { hex(Insecure.MD5.hash(data: Data(UUID().uuidString.utf8))) }

    static func milliseconds(_ time: Date) -> String { String(Int64((time.timeIntervalSince1970 * 1000).rounded(.down))) }

    private static func hex<Digest: Sequence>(_ digest: Digest) -> String where Digest.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Query pairs with every value percent-encoded ("{}" and spaces too).
    static func form(_ pairs: [(String, String)]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }.joined(separator: "&")
    }

    /// The error of an answer: nil when it worked (`status` 0 or 200 and no `errno`), else its `errno` (or `status`)
    /// and `error_info`. Errors also come as HTTP 400.
    static func failure(_ answer: [String: Any], status: Int) -> (errno: Int, message: String)? {
        let errno = (answer["errno"] as? NSNumber)?.intValue ?? 0
        let code = (answer["status"] as? NSNumber)?.intValue ?? 0
        if errno == 0, code >= 0, code < 400, (200..<300).contains(status) { return nil }
        return (errno != 0 ? errno : (code != 0 ? code : status), (answer["error_info"] as? String) ?? "")
    }

    /// The drive no longer takes the access token: refresh it.
    static func tokenRejected(_ answer: [String: Any]) -> Bool {
        if let errno = (answer["errno"] as? NSNumber)?.intValue, rejectedToken.contains(errno) { return true }
        let message = ((answer["error_info"] as? String) ?? "").lowercased()
        return message.contains("access token") || message.contains("access_token") || message.contains("token无效")
    }

    /// The sign-in a token answer gives: `{"code": 200, "data": {"access_token", "refresh_token", "expires_in"}}`. A
    /// refresh that brings no new refresh token keeps `keeping`.
    static func account(fromTokens data: Data, deviceID: String, keeping: String?, now: Date) -> QuarkTVAccount? {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let fields = answer["data"] as? [String: Any] ?? [:]
        guard (answer["code"] as? NSNumber)?.intValue == 200, (fields["errno"] as? NSNumber)?.intValue ?? 0 == 0,
              let access = fields["access_token"] as? String, !access.isEmpty else { return nil }
        let refresh = (fields["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? keeping ?? ""
        guard !refresh.isEmpty else { return nil }
        let lifetime = (fields["expires_in"] as? NSNumber)?.doubleValue ?? 0
        return QuarkTVAccount(deviceID: deviceID, refreshToken: refresh, accessToken: access,
                              expires: lifetime > 0 ? now.addingTimeInterval(lifetime) : nil,
                              startTime: now, expiresIn: lifetime > 0 ? lifetime : nil)
    }

    /// Why a token answer gave no sign-in, for the log: its `errno` and `error_info`, or the partner's `code`.
    static func refusal(_ data: Data) -> String {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let fields = answer["data"] as? [String: Any] ?? [:]
        return "code=\(answer["code"] ?? "-") errno=\(fields["errno"] ?? "-") \(fields["error_info"] ?? answer["message"] ?? "")"
    }

    /// Swaps a code or refresh token for tokens. Throws `QuarkTVRefusal` when the partner answered but gave none (the
    /// grant is no good), and other errors when it couldn't be asked.
    private func exchange(grant: (String, String), deviceID: String, keeping: String?) async throws -> QuarkTVAccount {
        let request = Self.tokenRequest(client, deviceID: deviceID, grant: grant, time: now())
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch let failure as URLError { throw URLError(failure.code) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let account = Self.account(fromTokens: data, deviceID: deviceID, keeping: keeping, now: now()) { return account }
        Diagnostics.shared.record(.warning, "files", "\(service) tv token refused status=\(status) \(Self.refusal(data))")
        guard (200..<300).contains(status) else { throw TVError.http(status) }
        throw QuarkTVRefusal()
    }

    /// Fresh tokens for `account`, once however many requests ask at the same time. A refresh token the partner turns
    /// down ends the sign-in: it is removed, and the viewer is asked to sign in again.
    private func refreshed(_ account: QuarkTVAccount) async throws -> QuarkTVAccount {
        if let refreshing {
            do { return try await refreshing.value } catch is QuarkTVRefusal { throw CloudFilesError.signInRequired(name) }
        }
        // Another request refreshed since this one read the sign-in: its tokens are the ones to use, and the refresh
        // token this one holds is spent.
        if let current = load(), !current.accessToken.isEmpty,
           current.refreshToken != account.refreshToken || current.accessToken != account.accessToken { return current }
        let task = Task { try await self.exchange(grant: ("refresh_token", account.refreshToken), deviceID: account.deviceID,
                                                  keeping: account.refreshToken) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            store(account.refreshToken, fresh)
            Diagnostics.shared.record(.info, "files", "\(service) tv token refreshed")
            return fresh
        } catch is QuarkTVRefusal {
            store(account.refreshToken, nil)
            Diagnostics.shared.record(.warning, "files", "\(service) tv sign-in ended: the refresh was refused")
            throw CloudFilesError.signInRequired(name)
        }
    }

    /// A signed GET with the saved sign-in, refreshing its access token when it ran out or the drive turns it down.
    private func call(_ path: String, _ query: [(String, String)]) async throws -> [String: Any] {
        guard var account = load(), !account.refreshToken.isEmpty else { throw CloudFilesError.signInRequired(name) }
        if account.accessToken.isEmpty || (account.expires.map { $0 < now().addingTimeInterval(300) } ?? false) {
            account = try await refreshed(account)
        }
        var (answer, status) = try await send(Self.request(client, path: path, query: query, accessToken: account.accessToken,
                                                           deviceID: account.deviceID, time: now()))
        if Self.tokenRejected(answer) {
            account = try await refreshed(account)
            (answer, status) = try await send(Self.request(client, path: path, query: query, accessToken: account.accessToken,
                                                           deviceID: account.deviceID, time: now()))
        }
        guard let failure = Self.failure(answer, status: status) else { return answer }
        Diagnostics.shared.record(.warning, "files", "\(service) tv \(path) status=\(status) errno=\(failure.errno) \(failure.message)")
        if Self.tokenRejected(answer) { throw CloudFilesError.signInRequired(name) }
        if !failure.message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, failure.message)) }
        throw TVError.http(status)
    }

    /// The JSON answer and HTTP status. A failed request's error loses its address, which holds the access token.
    private func send(_ request: URLRequest) async throws -> ([String: Any], Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let failure as URLError {
            throw URLError(failure.code)
        }
    }

    /// An error for the log, without the address or anything else a request held.
    static func describe(_ error: Error) -> String {
        switch error {
        case let failure as URLError: "URLError \(failure.code.rawValue)"
        case let failure as TVError: failure.localizedDescription
        case let failure as CloudFilesError: failure.localizedDescription
        default: String(describing: type(of: error))
        }
    }
}

/// The partner answered a token swap without tokens: the code or refresh token is no good.
struct QuarkTVRefusal: Error {}
