import Foundation

/// HTTP for comic sources and their page images: one connection pool, a desktop browser's user agent
/// (as Venera's), and a persistent cookie jar, since sources sign in and pass checks with cookies.
enum MangaHTTP {
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36"

    /// Whether two addresses share an origin: scheme, host and port, with the scheme's
    /// default port filled in.
    static func sameOrigin(_ one: URL, _ other: URL) -> Bool {
        func origin(_ url: URL) -> String? {
            guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
            let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
            return "\(scheme)://\(host):\(port)"
        }
        guard let first = origin(one), let second = origin(other) else { return false }
        return first == second
    }

    /// A redirect's request as it may go: on another origin it goes without the
    /// account headers the first address was given — a Komga cover's or page's, say:
    /// Foundation drops `Authorization` itself when the host changes, but not a
    /// custom header like `X-API-Key`, and not on an HTTPS-to-HTTP step down to the
    /// same host. A source may name its credential any of the ways a backup's
    /// scrubber already knows (`X-Auth-Token`, `X-Access-Key`, a session cookie),
    /// so every header that names a secret goes, not only the two spellings a
    /// Komga account uses. An isolated request (`Request.isolatedCookies`) goes
    /// without cookies on any hop.
    static func redirected(_ request: URLRequest, from original: URL?, isolated: Bool) -> URLRequest {
        var next = request
        if isolated { next.setValue(nil, forHTTPHeaderField: "Cookie") }
        if let original, let target = request.url, !sameOrigin(target, original) {
            for name in (next.allHTTPHeaderFields ?? [:]).keys where BackupScrubber.isSecretHeader(name) {
                next.setValue(nil, forHTTPHeaderField: name)
            }
        }
        return next
    }

    /// Keeps cookies set by redirect responses, and sends the jar's cookies to the next address.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let url = response.url { MangaCookieJar.shared.store(response, for: url) }
            var next = MangaHTTP.redirected(request, from: task.originalRequest?.url, isolated: false)
            if let url = request.url, let cookie = MangaCookieJar.shared.header(for: url, merging: nil) { next.setValue(cookie, forHTTPHeaderField: "Cookie") }
            completionHandler(next)
        }
    }

    /// Redirects for isolated requests: the jar is neither read nor written, so a
    /// credentialed server's images neither receive the sources' cookies nor leave
    /// their own behind for a script to read back.
    private final class IsolatedRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(MangaHTTP.redirected(request, from: task.originalRequest?.url, isolated: true))
        }
    }
    static let isolatedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: IsolatedRedirects(), delegateQueue: nil)
    }()
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
    }()

    struct Request: Sendable {
        var url: URL
        var method = "GET"
        var headers: [String: String] = [:]
        var body: Data?
        /// No cookies either way: the shared jar's are not sent, a `Cookie` header
        /// of its own is dropped, and what the answer sets is not kept. For images
        /// loaded with a server account of their own (a Komga cover or page), which
        /// must not mix with the cookies comic source scripts sign in with.
        var isolatedCookies = false

        func urlRequest() -> URLRequest {
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.httpMethod = method
            request.httpShouldHandleCookies = false
            var fields = headers
            if !fields.keys.contains(where: { $0.lowercased() == "user-agent" }) { fields["User-Agent"] = MangaHTTP.userAgent }
            let given = fields.first { $0.key.lowercased() == "cookie" }
            if let given { fields.removeValue(forKey: given.key) }
            if !isolatedCookies, let cookie = MangaCookieJar.shared.header(for: url, merging: given?.value) { fields["Cookie"] = cookie }
            for (field, value) in fields where !(field + value).contains(where: \.isNewline) {
                // Dio sends headers as given; URLSession manages these itself.
                if ["content-length", "host", "connection"].contains(field.lowercased()) { continue }
                request.setValue(value, forHTTPHeaderField: field)
            }
            if method != "GET", method != "HEAD" { request.httpBody = body }
            return request
        }
    }

    /// Hosts that send a browser user agent to a bot challenge (MangaDex's API does) but serve plain clients.
    private static let plainHosts = PlainHosts()
    private final class PlainHosts: @unchecked Sendable {
        let lock = NSLock(); var hosts = Set<String>()
        func contains(_ host: String) -> Bool { lock.withLock { hosts.contains(host) } }
        func insert(_ host: String) { lock.withLock { _ = hosts.insert(host) } }
    }
    static let plainUserAgent = "Dart/3.5 (dart:io)"

    /// One request with the jar's cookies; the jar keeps what the answer sets.
    static func data(_ request: Request, notes: Bool = false, maximumBytes: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, http) = try await answer(request, maximumBytes: maximumBytes)
            if notes, let kind = MangaSiteProblem.kind(http, data) {
                MangaSiteProblem.note(MangaSiteProblem(kind: kind, host: request.url.host ?? "", status: http.statusCode))
                #if DEBUG
                if ProcessInfo.processInfo.environment["MANGA_HTTP_LOG"] != nil || UserDefaults.standard.bool(forKey: "qaMangaHTTPLog") { NSLog("[mangahttp] problem %@", "\(kind)") }
                #endif
            }
            return (data, http)
        } catch let error as URLError where notes && error.code != .cancelled {
            MangaSiteProblem.note(MangaSiteProblem(kind: .unreachable, host: request.url.host ?? "", status: 0))
            throw error
        }
    }

    /// Image callers supply a bound; source API calls keep their existing transport policy. A bounded read stays on
    /// this session, so redirects still update the source cookie jar.
    private static func read(_ request: URLRequest, maximumBytes: Int?, isolated: Bool = false) async throws -> (Data, URLResponse) {
        #if DEBUG
        // `-qaMangaOffline 1`: no comic site or page answers, as in airplane mode, to check cached chapters read offline.
        if UserDefaults.standard.bool(forKey: "qaMangaOffline") {
            NSLog("[mangaoffline] blocked %@", request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        }
        #endif
        do {
            return try await readOnce(request, maximumBytes: maximumBytes, isolated: isolated)
        } catch let error as URLError where error.code == .networkConnectionLost && ["GET", "HEAD"].contains(request.httpMethod ?? "GET") {
            // A connection the site closed while the app sat idle or in the background can still be handed out, and the
            // first requests on it fail with "The network connection was lost" (-1005): every page of a chapter opened
            // then could fail at once (#5308). The same request goes through on a new connection; asked once more, as
            // Apple advises for this error. Only requests that change nothing are repeated.
            try Task.checkCancellation()
            return try await readOnce(request, maximumBytes: maximumBytes, isolated: isolated)
        }
    }

    private static func readOnce(_ request: URLRequest, maximumBytes: Int?, isolated: Bool = false) async throws -> (Data, URLResponse) {
        let session = isolated ? isolatedSession : session
        guard let maximumBytes else { return try await session.data(for: request) }
        try Task.checkCancellation()
        return try await BoundedRead(limit: max(0, maximumBytes)).run(request, in: session)
    }

    /// One answer read in the pieces the network delivers: refused at once when its declared length is over the
    /// limit, and stopped as soon as what arrived passes it.
    private final class BoundedRead: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var data = Data()
        private var response: URLResponse?
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        init(limit: Int) { self.limit = limit }

        func run(_ request: URLRequest, in session: URLSession) async throws -> (Data, URLResponse) {
            let task = session.dataTask(with: request)
            task.delegate = self
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { self.continuation = continuation }
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard response.expectedContentLength <= Int64(limit) else {
                finish(.failure(URLError(.dataLengthExceedsMaximum)))
                completionHandler(.cancel)
                return
            }
            lock.withLock {
                self.response = response
                if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let over = lock.withLock { () -> Bool in
                guard data.count + chunk.count <= limit else { return true }
                data.append(chunk)
                return false
            }
            if over { finish(.failure(URLError(.dataLengthExceedsMaximum))); dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (data, response) = lock.withLock { (self.data, self.response) }
            if let error { finish(.failure(error)) }
            else if let response { finish(.success((data, response))) }
            else { finish(.failure(URLError(.badServerResponse))) }
        }

        private func finish(_ result: Result<(Data, URLResponse), Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<(Data, URLResponse), Error>? in
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(with: result)
        }
    }

    /// A Cloudflare check page, as the relay recognises it for Python sources, or a redirect onto one.
    /// The relay's statuses gate every sign here too: a page that loaded (200) whose own path
    /// merely holds the word "challenge" is not the check, and must not send the viewer through
    /// one — solving forgets the clearance already earned for the site first.
    static func isChallenge(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        // A redirect onto Cloudflare's own check address is one whatever its status.
        if http.url?.path.contains("/cdn-cgi/challenge") == true { return true }
        guard [403, 429, 503].contains(http.statusCode) else { return false }
        if http.url?.path.contains("challenge") == true || http.value(forHTTPHeaderField: "cf-mitigated") == "challenge" { return true }
        var fields: [String: String] = [:]
        for (field, value) in http.allHeaderFields { fields[String(describing: field)] = String(describing: value) }
        return CloudflareRelay.isChallenge(status: http.statusCode, headers: fields, body: data)
    }

    /// A browser check of the site's own that a request was sent on to, answered 200: MangaDex moves whoever names a
    /// browser to `/edge/challenge`, and its page then failed to read as JSON ("unexpected token: '<'"). Only worth
    /// asking again as a plain client; it is no Cloudflare check to solve.
    static func movedToCheck(_ asked: URL, _ http: HTTPURLResponse) -> Bool {
        guard let landed = http.url, landed != asked else { return false }
        return landed.lastPathComponent == "challenge" && asked.lastPathComponent != "challenge"
    }

    /// Puts a clearance on a request: its cookies go in the jar, and the request names the User-Agent they were
    /// issued to, since Cloudflare honours `cf_clearance` only with that agent. A ticket the source named itself
    /// in its Cookie header gives way to the earned one.
    static func applyClearance(_ clearance: CloudflareClearance, to request: inout Request, jar: MangaCookieJar = .shared) {
        for key in request.headers.keys where key.lowercased() == "user-agent" { request.headers.removeValue(forKey: key) }
        request.headers["User-Agent"] = clearance.userAgent
        for key in request.headers.keys where key.lowercased() == "cookie" {
            let kept = (request.headers[key] ?? "").split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { part in
                    guard let name = part.split(separator: "=", maxSplits: 1).first else { return false }
                    return clearance.cookies[String(name)] == nil
                }
            if kept.isEmpty { request.headers.removeValue(forKey: key) } else { request.headers[key] = kept.joined(separator: "; ") }
        }
        jar.add(clearance.cookies.compactMap { name, value in
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: clearance.domain,
                                                            .path: "/", .expires: clearance.expires]
            if request.url.scheme == "https" { properties[.secure] = "TRUE" }
            return HTTPCookie(properties: properties)
        })
    }

    private static func answer(_ request: Request, maximumBytes: Int?) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let answer = signedOutFavorite(request) { return answer }
        // Isolated: no clearance cookies, no jar read or written, no challenge
        // solving — the account headers it carries are its whole sign-in.
        if request.isolatedCookies {
            let (data, response) = try await read(request.urlRequest(), maximumBytes: maximumBytes, isolated: true)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
        let chosenAgent = request.headers.keys.contains { $0.lowercased() == "user-agent" }
        let host = request.url.host?.lowercased() ?? ""
        // A clearance earned earlier (for a Python source, or a comic page before) only works with its own
        // User-Agent, so a request to that site carries both from the start (#7926).
        var cleared = false
        if !host.isEmpty, let clearance = await CloudflareRelay.shared.clearance(for: host) {
            applyClearance(clearance, to: &request)
            cleared = true
        }
        if !cleared, !chosenAgent, plainHosts.contains(host) { request.headers["User-Agent"] = plainUserAgent }
        var (data, response) = try await read(request.urlRequest(), maximumBytes: maximumBytes)
        guard var http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        MangaCookieJar.shared.store(http, for: http.url ?? request.url)
        if isChallenge(http, data) || movedToCheck(request.url, http), !cleared, !chosenAgent, request.headers["User-Agent"] != plainUserAgent {
            plainHosts.insert(host)
            request.headers["User-Agent"] = plainUserAgent
            (data, response) = try await read(request.urlRequest(), maximumBytes: maximumBytes)
            guard let retried = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            http = retried
            MangaCookieJar.shared.store(http, for: http.url ?? request.url)
        }
        // Still the check: earn a clearance the way Python sources do — out of sight first, brought forward when
        // the viewer must tap — and ask once more with it. No solver (Apple TV) or a refused check keeps the
        // answer as it was; the relay itself holds off re-asking a site that refused (#7926).
        if isChallenge(http, data), !host.isEmpty {
            let page = request.method == "GET" ? request.url
                : URL(string: (request.url.scheme ?? "https") + "://" + host + "/") ?? request.url
            if let clearance = await CloudflareRelay.shared.solve(host: host, url: page) {
                applyClearance(clearance, to: &request)
                (data, response) = try await read(request.urlRequest(), maximumBytes: maximumBytes)
                guard let retried = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                http = retried
                MangaCookieJar.shared.store(http, for: http.url ?? request.url)
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MANGA_HTTP_LOG"] != nil || UserDefaults.standard.bool(forKey: "qaMangaHTTPLog") {
            NSLog("[mangahttp] %d %@ dev=%@ %@", http.statusCode, request.url.absoluteString, request.headers["device"] ?? "-", http.statusCode == 210 || http.statusCode >= 400 ? String(decoding: data.prefix(300), as: UTF8.self) : "")
        }
        #endif
        // 拷贝漫画 allows about 15 API requests a minute from one address, whatever made-up device each names, and
        // answers the rest 210: "Expected available in N seconds", or with no wait "update to the official
        // app…a cracked version". Asking again at once only adds to the count, so the wait it names (else 5, 10,
        // 20 s) is sat out, up to a minute in all, while the pages say how long is left
        // (MangaRuntime.throttleNotification), and then asked as a new device, as Venera's script does.
        var waited = 0.0, tries = 0
        while http.statusCode == 210, request.method == "GET" {
            let pause = retryDelay(data) ?? [5.0, 10, 20][min(tries, 2)]
            guard waited + pause <= 60 else { break }
            NotificationCenter.default.post(name: MangaRuntime.throttleNotification, object: nil, userInfo: ["host": host, "seconds": pause])
            try await Task.sleep(for: .seconds(pause))
            waited += pause
            tries += 1
            _ = MangaDevice.renew(&request.headers)
            (data, response) = try await read(request.urlRequest(), maximumBytes: maximumBytes)
            guard let again = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            http = again
            #if DEBUG
            if ProcessInfo.processInfo.environment["MANGA_HTTP_LOG"] != nil || UserDefaults.standard.bool(forKey: "qaMangaHTTPLog") {
                NSLog("[mangahttp] retry %d %@ dev=%@", http.statusCode, request.url.absoluteString, request.headers["device"] ?? "-")
            }
            #endif
            MangaCookieJar.shared.store(http, for: http.url ?? request.url)
        }
        return (data, http)
    }

    /// copy_manga.js asks whether a comic is in the account's favourites on every comic page, signed out too
    /// (authorization "Token" with none after it), where the answer is always no; that request would only
    /// spend one of the site's 15 a minute.
    static func signedOutFavorite(_ request: Request) -> (Data, HTTPURLResponse)? {
        let path = request.url.path
        guard request.method == "GET", path.hasPrefix("/api/v3/comic2/"), path.hasSuffix("/query"),
              let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value,
              token.trimmingCharacters(in: .whitespaces) == "Token",
              let response = HTTPURLResponse(url: request.url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])
        else { return nil }
        return (Data(#"{"code":200,"message":"","results":{"collect":null}}"#.utf8), response)
    }

    /// Seconds a 210 answer asks to wait ("Expected available in 8 seconds"); nil when it names none.
    static func retryDelay(_ body: Data) -> Double? {
        let text = String(decoding: body.prefix(4096), as: UTF8.self)
        guard let range = text.range(of: #"\d+(?=\s*seconds?)"#, options: .regularExpression), let seconds = Double(text[range]) else { return nil }
        return max(1, seconds + 1)
    }

    /// `sendMessage({method: 'http'})` for the prelude: starts the request and hands `finish` the JSON answer
    /// {status, headers, text | base64} or {error}. Returns how to cancel it.
    static func start(_ options: [String: Any], finish: @escaping @Sendable (String) -> Void) -> () -> Void {
        guard let address = options["url"] as? String, let url = URL(string: address) ?? address.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              url.scheme == "http" || url.scheme == "https" else {
            finish(MangaHost.json(["error": "Invalid URL: \(options["url"] ?? "")"]) ?? "{}")
            return {}
        }
        var request = Request(url: url, method: (options["method"] as? String ?? "GET").uppercased())
        request.headers = (options["headers"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        if let body = options["body"] as? String { request.body = Data(base64Encoded: body) }
        let bytes = options["bytes"] as? Bool ?? false
        let task = Task {
            do {
                let (data, response) = try await Self.data(request, notes: true)
                var headers: [String: String] = [:]
                for (field, value) in response.allHeaderFields { headers[String(describing: field).lowercased()] = String(describing: value) }
                var answer: [String: Any] = ["status": response.statusCode, "headers": headers]
                if bytes { answer["base64"] = data.base64EncodedString() } else { answer["text"] = text(data, contentType: headers["content-type"]) }
                finish(MangaHost.json(answer) ?? "{}")
            } catch {
                finish(MangaHost.json(["error": (error as? URLError)?.code == .cancelled ? "cancelled" : error.localizedDescription]) ?? "{}")
            }
        }
        return { task.cancel() }
    }

    /// The body as text in its declared charset (GBK and Big5 included), UTF-8 otherwise.
    static func text(_ data: Data, contentType: String?) -> String {
        if let contentType, let range = contentType.range(of: "charset=", options: .caseInsensitive) {
            let name = contentType[range.upperBound...].split(separator: ";").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
            if !name.isEmpty, name.lowercased() != "utf-8" { return ScriptHTTP.text(data, encoding: name) }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Cookies of every comic source, kept across launches (Network.setCookies/getCookies/deleteCookies too).
public final class MangaCookieJar: @unchecked Sendable {
    public static let shared = MangaCookieJar(vault: SecretVault(store: SecretStores.app, account: "comic-cookies",
                                                                 legacyFile: SecretStores.isApp ? legacyFile : nil))
    /// The jar is in the Keychain (#3782); it used to be this plain file, which the first read moves in and deletes.
    static var legacyFile: URL { MangaLibrary.root.appendingPathComponent("cookies.json") }
    private let lock = NSLock()
    private var cookies: [HTTPCookie] = []
    private var loaded = false
    /// What was last read or saved, so a reply that changes no cookie doesn't write the Keychain again.
    private var saved: Data?
    let vault: SecretVault

    init(vault: SecretVault) { self.vault = vault }

    private func ensureLoaded() {
        guard !loaded else { return }
        let data: Data?
        do { data = try vault.read() } catch {
            // A locked Keychain: cookies stay in memory, unsaved, and the next use tries again.
            return
        }
        loaded = true
        saved = data
        guard let data, let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        let stored = list.compactMap { item in
            var properties: [HTTPCookiePropertyKey: Any] = [.name: item["name"] ?? "", .value: item["value"] ?? "", .domain: item["domain"] ?? "", .path: item["path"] ?? "/"]
            if let expires = item["expires"] as? Double { properties[.expires] = Date(timeIntervalSince1970: expires) }
            if item["secure"] as? Bool == true { properties[.secure] = "TRUE" }
            return HTTPCookie(properties: properties)
        }.filter { $0.expiresDate.map { $0 > Date() } ?? true }
        // Cookies received while the Keychain couldn't be read are newer than the saved ones.
        cookies = stored.filter { old in !cookies.contains { Self.same($0, old) } } + cookies
    }
    private static func same(_ a: HTTPCookie, _ b: HTTPCookie) -> Bool {
        a.name == b.name && a.domain.lowercased() == b.domain.lowercased() && a.path == b.path
    }
    private func save() {
        guard loaded else { return }
        let list: [[String: Any]] = cookies.map { cookie in
            var item: [String: Any] = ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path, "secure": cookie.isSecure]
            if let expires = cookie.expiresDate { item["expires"] = expires.timeIntervalSince1970 }
            return item
        }
        let data = list.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: list, options: .sortedKeys)
        guard data != saved else { return }
        do {
            try vault.write(data)
            saved = data
        } catch {
            Diagnostics.shared.record(.warning, "secrets", "comic cookies not saved: \(error)")
        }
    }

    private static func matches(_ cookie: HTTPCookie, _ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if let expires = cookie.expiresDate, expires < Date() { return false }
        if cookie.isSecure, url.scheme != "https" { return false }
        var domain = cookie.domain.lowercased()
        let hostOnly = !domain.hasPrefix(".")
        if domain.hasPrefix(".") { domain.removeFirst() }
        // A cookie set without Domain is host-only: it goes to that host alone, never its subdomains
        // (#11363). Only a Domain cookie (leading dot) covers subdomains.
        guard host == domain || (!hostOnly && host.hasSuffix("." + domain)) else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        // Path-match (RFC 6265 5.1.4): equal, or a prefix ending at a "/" boundary, so a cookie for
        // "/foo" is not sent to "/foobar".
        let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
        return path == cookiePath || (path.hasPrefix(cookiePath)
            && (cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).first == "/"))
    }

    public func cookies(for url: URL) -> [HTTPCookie] { lock.withLock { ensureLoaded(); return cookies.filter { Self.matches($0, url) } } }

    /// The Cookie header for `url`: the jar's cookies after those the request named itself.
    func header(for url: URL, merging given: String?) -> String? {
        var parts = given.map { $0.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } ?? []
        let named = Set(parts.compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        for cookie in cookies(for: url) where !named.contains(cookie.name) { parts.append("\(cookie.name)=\(cookie.value)") }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    func store(_ response: HTTPURLResponse, for url: URL) {
        var fields: [String: String] = [:]
        for (field, value) in response.allHeaderFields { fields[String(describing: field)] = String(describing: value) }
        let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if !received.isEmpty { add(received) }
    }

    public func add(_ received: [HTTPCookie]) {
        lock.withLock {
            ensureLoaded()
            for cookie in received {
                cookies.removeAll { $0.name == cookie.name && $0.domain.lowercased() == cookie.domain.lowercased() && $0.path == cookie.path }
                if cookie.expiresDate.map({ $0 > Date() }) ?? true { cookies.append(cookie) }
            }
            save()
        }
    }

    public func remove(for url: URL) {
        lock.withLock {
            ensureLoaded()
            cookies.removeAll { Self.matches($0, url) }
            save()
        }
    }

    func handle(_ request: [String: Any]) throws -> String? {
        guard let address = request["url"] as? String, let url = URL(string: address) else { return nil }
        switch request["function"] as? String {
        case "set":
            let list = (request["cookies"] as? [[String: Any]] ?? []).compactMap { item -> HTTPCookie? in
                HTTPCookie(properties: [.name: item["name"] as? String ?? "", .value: item["value"] as? String ?? "",
                                        .domain: item["domain"] as? String ?? url.host ?? "", .path: "/"])
            }
            add(list)
            return nil
        case "get":
            return MangaHost.json(cookies(for: url).map { cookie -> [String: Any] in
                ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path, "secure": cookie.isSecure,
                 "httpOnly": cookie.isHTTPOnly, "session": cookie.expiresDate == nil, "expires": cookie.expiresDate.map { $0.timeIntervalSince1970 * 1000 } ?? NSNull()]
            })
        case "delete":
            remove(for: url)
            return nil
        default: return nil
        }
    }
}

/// The made-up phone 拷贝漫画's app headers name (device, deviceinfo, pseudoid), in the shapes Venera's
/// copy_manga.js invents them: "AB1C.123456.789", "1234567V-1234", 16 letters and digits.
enum MangaDevice {
    /// Replaces those headers with a new phone; false when the request names none.
    static func renew(_ headers: inout [String: String]) -> Bool {
        var changed = false
        for key in headers.keys {
            switch key.lowercased() {
            case "device": headers[key] = device(); changed = true
            case "deviceinfo": headers[key] = "\(Int.random(in: 1_000_000...9_999_999))V-\(Int.random(in: 1000...9999))"; changed = true
            case "pseudoid": headers[key] = String((0..<16).map { _ in alphanumerics.randomElement()! }); changed = true
            default: break
            }
        }
        return changed
    }

    private static let alphanumerics = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static func device() -> String {
        let letter = { String(UnicodeScalar(UInt8(65 + Int.random(in: 0...25)))) }
        let digits = { (count: Int) in String((0..<count).map { _ in Character(String(Int.random(in: 0...9))) }) }
        return letter() + letter() + digits(1) + letter() + "." + digits(6) + "." + digits(3)
    }
}

/// Why a comic source's site refused, read from its answer (status, headers, body), so a failed page can say
/// "blocks your region" or "asks for a browser check" rather than the script's own "status code 403".
public struct MangaSiteProblem: Error, Sendable {
    public enum Kind: Sendable { case regionBlocked, browserCheck, rateLimited, signInNeeded, notFound, serverError, refused, unreachable }
    public let kind: Kind
    public let host: String
    public let status: Int
    /// What the source itself said, shown under the explanation.
    public var detail = ""
    let date = Date()

    static func kind(_ http: HTTPURLResponse, _ body: Data) -> Kind? {
        let status = http.statusCode
        guard status >= 400 || status == 210 else { return nil }
        let text = String(decoding: body.prefix(8192), as: UTF8.self).lowercased()
        // Sites word this in the page's language, which follows the app's Accept-Language:
        // "The region has been denied.", 「当前区域禁止访问」, 「該地區無法訪問」.
        let region = ["region", "country", "区域", "區域", "地区", "地區", "地域", "国家", "國家"].contains { text.contains($0) }
        let refused = ["denied", "blocked", "not available", "禁止", "拒绝", "拒絕", "无法访问", "無法訪問", "不可用", "利用できません"].contains { text.contains($0) }
        if status == 451 || (status == 403 && region && refused) {
            return .regionBlocked
        }
        if http.value(forHTTPHeaderField: "cf-mitigated") == "challenge" || text.contains("challenge_required")
            || text.contains("just a moment") || text.contains("cf-chl") || text.contains("cf_chl") { return .browserCheck }
        switch status {
        case 210, 429: return .rateLimited
        case 401: return .signInNeeded
        case 404, 410: return .notFound
        case 500...: return .serverError
        default: return .refused
        }
    }

    private final class Log: @unchecked Sendable {
        let lock = NSLock()
        var latest: [MangaSiteProblem] = []
    }
    private static let log = Log()

    static func note(_ problem: MangaSiteProblem) {
        log.lock.withLock { log.latest = (log.latest + [problem]).suffix(20) }
    }

    /// The last refusal since `date`, i.e. during one call of a source.
    public static func latest(since date: Date) -> MangaSiteProblem? {
        log.lock.withLock { log.latest.last { $0.date >= date } }
    }
}
