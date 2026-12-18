import Foundation
import CryptoKit

/// 迅雷云盘 (Xunlei) through the API its Android app uses, signed in with the tokens saved under Cloud Drive Accounts
/// (`XunleiSignIn`). Requests carry the access token and a captcha token, which the account service hands out for a
/// signed request (no picture to solve), as AList's `thunder` driver gets them. The refresh token is spent on each
/// refresh, so the new tokens are saved in place of the old ones, in the shape the plugins read.
/// A file or folder is known by its id; the drive's top folder has none.
actor XunleiFiles {
    static let shared = XunleiFiles()
    static let files = "https://api-pan.xunlei.com/drive/v1/files"
    static let user = "https://xluser-ssl.xunlei.com/v1"
    /// The app version the captcha signature below is made for (AList's `thunder` driver).
    static let clientVersion = "8.31.0.9726"
    static let algorithms = [
        "9uJNVj/wLmdwKrJaVj/omlQ", "Oz64Lp0GigmChHMf/6TNfxx7O9PyopcczMsnf", "Eb+L7Ce+Ej48u", "jKY0",
        "ASr0zCl6v8W4aidjPK5KHd1Lq3t+vBFf41dqv5+fnOd", "wQlozdg6r1qxh0eRmt3QgNXOvSZO6q/GXK", "gmirk+ciAvIgA/cxUUCema47jr/YToixTT+Q6O",
        "5IiCoM9B1/788ntB", "P07JH0h6qoM6TSUAK2aL9T5s2QBVeY9JWvalf", "+oK0AN",
    ]
    static let userAgent = "ANDROID-com.xunlei.downloadprovider/8.31.0.9726 netWorkType/WIFI appid/40 deviceName/Xiaomi_M2004j7ac "
        + "deviceModel/M2004J7AC OSVersion/12 protocolVersion/301 platformVersion/10 sdkVersion/512000 Oauth2Client/0.9 "
        + "(Linux 4_14_186-perf-gddfs8vbb238b) (JAVA 0)"
    /// Download links serve the app's player.
    static let downloadAgent = "Dalvik/2.1.0 (Linux; U; Android 12; M2004J7AC Build/SP1A.210812.016)"
    static let listAction = "GET:/drive/v1/files"
    static let fileAction = "GET:/drive/v1/files/{fileID}"
    static let pageSize = 100
    static let maxPages = 100

    private let session: URLSession
    private let load: @Sendable () -> XunleiAccount?
    /// Saves refreshed tokens in place of the sign-in whose refresh token is given.
    private let store: @Sendable (_ replacing: String, _ account: XunleiAccount) -> Void
    /// Captcha tokens by the action they were made for, and the account they were made for:
    /// a token minted for one account must not ride on another's requests after a switch.
    private var captchas: [String: String] = [:]
    private var captchaOwner: String?
    /// The refresh under way and the refresh token it spends.
    private var refreshing: (token: String, task: Task<XunleiAccount, Error>)?

    init(session: URLSession? = nil, load: (@Sendable () -> XunleiAccount?)? = nil,
         store: (@Sendable (_ replacing: String, _ account: XunleiAccount) -> Void)? = nil) {
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 20
            return URLSession(configuration: configuration)
        }()
        self.load = load ?? { ((try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()).xunlei }
        self.store = store ?? { replacing, account in
            var accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
            // A sign-out or a new sign-in since the refresh began wins.
            guard accounts.xunlei?.refreshToken == replacing else { return }
            accounts.xunlei = account
            try? accounts.save()
        }
    }

    private var name: String { L10n.text("Xunlei") }

    func list(_ folder: String) async throws -> [CloudFile] {
        var files: [CloudFile] = [], page = ""
        for _ in 0..<Self.maxPages {
            let answer = try await call(Self.files, action: Self.listAction, query: [
                "parent_id": folder == "0" ? "" : folder, "page_token": page, "limit": "\(Self.pageSize)",
                "filters": #"{"phase":{"eq":"PHASE_TYPE_COMPLETE"},"trashed":{"eq":false}}"#, "with_audit": "true",
                "__type": "drive", "refresh": "true", "__sync": "true", "space": "",
            ])
            files += (answer["files"] as? [[String: Any]] ?? []).compactMap(Self.file)
            page = answer["next_page_token"] as? String ?? ""
            if page.isEmpty { break }
        }
        return files
    }

    /// A listing row: `id`, `name`, `kind` ("drive#folder" or "drive#file"), `size` (text) and `modified_time`.
    static func file(_ item: [String: Any]) -> CloudFile? {
        guard let id = Pan115Files.text(item["id"]), let name = item["name"] as? String, !name.isEmpty,
              item["trashed"] as? Bool != true else { return nil }
        let folder = item["kind"] as? String == "drive#folder"
        let modified = ((item["modified_time"] ?? item["created_time"]) as? String).flatMap(AliyunFiles.date)
        return CloudFile(id: id, name: name, isFolder: folder, size: folder ? 0 : Pan115Files.number(item["size"]) ?? 0, modified: modified)
    }

    func stream(_ id: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await link(id, name: name)
        return CloudStreams.register(source) { [self] in try? await link(id, name: name) }
    }

    /// The file's download link.
    func link(_ id: String, name: String) async throws -> CloudStreams.Source {
        let answer = try await call(Self.files + "/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id),
                                    action: Self.fileAction, query: ["space": ""])
        guard let address = answer["web_content_link"] as? String, !address.isEmpty, let url = URL(string: address) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", self.name))
        }
        let headers = ["User-Agent": Self.downloadAgent]
        let size = Pan115Files.number(answer["size"]).map(Int.init) ?? 0
        return CloudStreams.Source(url: url, headers: headers, length: size > 0 ? size : try await length(url, headers: headers), name: name)
    }

    private func length(_ url: URL, headers: [String: String]) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: 20)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TVError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        if let total = GuangyaFiles.total(http.value(forHTTPHeaderField: "Content-Range")) { return total }
        guard http.statusCode == 200, http.expectedContentLength > 0 else { throw TVError.http(http.statusCode) }
        return Int(http.expectedContentLength)
    }

    // MARK: Requests

    /// One API request. An expired access token is refreshed once and a missing or stale captcha token fetched once;
    /// either way the request goes again.
    private func call(_ address: String, action: String, query: [String: String]) async throws -> [String: Any] {
        var account = try await signedIn()
        var refreshed = false, captchaFetched = false
        if captchaOwner != Self.owner(account) { captchas = [:]; captchaOwner = Self.owner(account) }
        if captchas[action] == nil { try await fetchCaptcha(action, account); captchaFetched = true }
        while true {
            var components = URLComponents(string: address)!
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            var request = URLRequest(url: components.url!, timeoutInterval: 20)
            Self.headers(account).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            request.setValue((account.tokenType ?? "Bearer") + " " + (account.accessToken ?? ""), forHTTPHeaderField: "Authorization")
            request.setValue(captchas[action] ?? "", forHTTPHeaderField: "X-Captcha-Token")
            let (data, response) = try await session.data(for: request)
            let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let code = Pan115Files.number(answer["error_code"]) ?? 0
            let error = answer["error"] as? String ?? ""
            if (200..<300).contains(status), code == 0, error.isEmpty || error == "success" { return answer }
            if Self.captchaStale(code, error: error), !captchaFetched {
                captchaFetched = true
                try await fetchCaptcha(action, account)
                continue
            }
            if Self.expired(code, status: status), !refreshed {
                refreshed = true
                account = try await refresh(account)
                continue
            }
            Diagnostics.shared.record(.warning, "files", "xunlei \(action) status=\(status) code=\(code) \(error)")
            if Self.expired(code, status: status) { throw CloudFilesError.signInRequired(name) }
            let message = answer["error_description"] as? String ?? error
            if !message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, message)) }
            throw TVError.http(status)
        }
    }

    /// 4122 and 4121 (token expired), 16 and 10 (unauthenticated), as the driver reads them.
    static func expired(_ code: Int64, status: Int) -> Bool { code != 9 && (status == 401 || [4122, 4121, 16, 10].contains(code)) }
    /// 9 is a captcha token that's missing, spent or for another action.
    static func captchaStale(_ code: Int64, error: String) -> Bool { code == 9 || error == "captcha_invalid" }

    static func headers(_ account: XunleiAccount) -> [String: String] {
        ["User-Agent": userAgent, "Accept": "application/json;charset=UTF-8", "X-Device-Id": account.deviceId,
         "X-Client-Id": XunleiSignIn.clientID, "X-Client-Version": clientVersion]
    }

    /// The saved sign-in, its access token refreshed first when it has run out.
    private func signedIn() async throws -> XunleiAccount {
        guard let account = load(), account.refreshToken?.isEmpty == false else { throw CloudFilesError.signInRequired(name) }
        let expiry = (account.expireTime ?? 0) / 1000
        if account.accessToken?.isEmpty == false, expiry > Date().timeIntervalSince1970 + 60 { return account }
        return try await refresh(account)
    }

    /// New tokens for the saved refresh token, saved for the next request. One refresh runs at a time: each spends
    /// the refresh token it was given.
    private func refresh(_ account: XunleiAccount) async throws -> XunleiAccount {
        if let refreshing {
            // Another sign-in's refresh (the account was switched while it ran) must not hand
            // this request the old account's tokens; wait for it, then refresh this account.
            if refreshing.token == (account.refreshToken ?? "") { return try await refreshing.task.value }
            _ = try? await refreshing.task.value
            return try await refresh(account)
        }
        let task = Task { [session, store, name] in try await Self.refresh(account, session: session, store: store, name: name) }
        refreshing = (account.refreshToken ?? "", task)
        defer { if refreshing?.token == (account.refreshToken ?? "") { refreshing = nil } }
        return try await task.value
    }

    /// Who captcha tokens belong to: the account and its device.
    private static func owner(_ account: XunleiAccount) -> String { (account.userId ?? "") + "|" + account.deviceId }

    static func refresh(_ account: XunleiAccount, session: URLSession, store: @Sendable (String, XunleiAccount) -> Void,
                        name: String) async throws -> XunleiAccount {
        let old = account.refreshToken ?? ""
        var request = URLRequest(url: URL(string: user + "/auth/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        headers(account).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token", "refresh_token": old, "client_id": XunleiSignIn.clientID, "client_secret": XunleiSignIn.clientSecret,
        ])
        let (data, response) = try await session.data(for: request)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let access = answer["access_token"] as? String, !access.isEmpty else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Diagnostics.shared.record(.warning, "files", "xunlei refresh failed status=\(status) \(answer["error"] as? String ?? "")")
            throw CloudFilesError.signInRequired(name)
        }
        var fresh = account
        fresh.accessToken = access
        fresh.refreshToken = (answer["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? old
        fresh.tokenType = (answer["token_type"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? account.tokenType
        fresh.userId = Pan115Files.text(answer["user_id"]) ?? Pan115Files.text(answer["sub"]) ?? account.userId
        let lifetime = (answer["expires_in"] as? NSNumber)?.doubleValue ?? 7200
        fresh.expireTime = (Date().timeIntervalSince1970 + lifetime) * 1000
        store(old, fresh)
        return fresh
    }

    /// A captcha token for `action`, from the account service for a signed request.
    private func fetchCaptcha(_ action: String, _ account: XunleiAccount) async throws {
        let (timestamp, sign) = Self.captchaSign(device: account.deviceId, time: Date())
        var request = URLRequest(url: URL(string: Self.user + "/shield/captcha/init")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        Self.headers(account).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "action": action, "captcha_token": captchaOwner == Self.owner(account) ? captchas[action] ?? "" : "",
            "client_id": XunleiSignIn.clientID, "device_id": account.deviceId,
            "redirect_uri": "xlaccsdk01://xunlei.com/callback?state=harbor",
            "meta": ["client_version": Self.clientVersion, "package_name": XunleiSignIn.packageName, "user_id": account.userId ?? "",
                     "timestamp": timestamp, "captcha_sign": sign],
        ] as [String: Any])
        let (data, response) = try await session.data(for: request)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let token = answer["captcha_token"] as? String, !token.isEmpty, (answer["url"] as? String ?? "").isEmpty {
            captchas[action] = token
            captchaOwner = Self.owner(account)
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        Diagnostics.shared.record(.warning, "files", "xunlei captcha status=\(status) verify=\((answer["url"] as? String)?.isEmpty == false) \(answer["error"] as? String ?? "")")
        // A device the account service wants a person to verify: a new sign-in (texted code) does that.
        if (answer["url"] as? String)?.isEmpty == false { throw CloudFilesError.signInRequired(name) }
        let message = answer["error_description"] as? String ?? answer["error"] as? String ?? ""
        if !message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, message)) }
        throw TVError.http(status)
    }

    /// "1." and the MD5 chain over the client, version, package, device and time in milliseconds, one link per salt.
    static func captchaSign(device: String, time: Date) -> (timestamp: String, sign: String) {
        let timestamp = String(Int64(time.timeIntervalSince1970 * 1000))
        var text = XunleiSignIn.clientID + clientVersion + XunleiSignIn.packageName + device + timestamp
        for salt in algorithms {
            text = Insecure.MD5.hash(data: Data((text + salt).utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return (timestamp, "1." + text)
    }
}
