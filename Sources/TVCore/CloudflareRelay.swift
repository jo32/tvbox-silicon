import Foundation
import Network

/// The cookies a browser earned on a site's Cloudflare check ("Just a moment…"), and the User-Agent they were issued to.
/// Cloudflare honours `cf_clearance` only with that User-Agent and only from Apple's own network stack: Python's
/// OpenSSL connection is shown the check again with the very same cookie.
public struct CloudflareClearance: Codable, Sendable, Equatable {
    /// The cookie domain without its leading dot: `missav.ws` also covers `www.missav.ws`.
    public var domain: String
    public var cookies: [String: String]
    public var userAgent: String
    public var expires: Date

    public init(domain: String, cookies: [String: String], userAgent: String, expires: Date) {
        self.domain = domain
        self.cookies = cookies
        self.userAgent = userAgent
        self.expires = expires
    }

    public func covers(_ host: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
}

/// Earns a clearance in a web view. The app installs one on iPhone, iPad and Mac; Apple TV has no WebKit.
public protocol CloudflareSolving: Sendable {
    /// Opens `url` with `userAgent`, out of sight first; if the check doesn't pass by itself and `present` is true,
    /// the viewer is asked to finish it. A check a global search asked for is never presented (#8126): it passes
    /// out of sight or not at all. Nil when it didn't pass (closed, or timed out).
    func solve(url: URL, userAgent: String, present: Bool) async -> CloudflareClearance?
}

/// Python sources on iPhone, iPad and Mac fetch through here once a site answers them with Cloudflare's check
/// (Runtime/PythonHost/host.py `relayed`). Each request goes out on URLSession with the site's clearance and the
/// browser's User-Agent; when the answer is still the check, the installed solver earns a clearance first, once
/// for all the sources that wait on the same site. Clearances last as long as Cloudflare says (often a year).
///
/// The relay listens on loopback only, behind a per-launch token that only the app's Python hosts are given.
public actor CloudflareRelay {
    public static let shared = CloudflareRelay()
    /// Desktop Safari's: the web view earns the clearance with it, and sites keep serving their desktop pages,
    /// which is what spiders parse, on iPhone too.
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: (any CloudflareSolving)?

    public static func install(_ solver: (any CloudflareSolving)?) {
        lock.lock(); installed = solver; lock.unlock()
    }

    static var solver: (any CloudflareSolving)? {
        lock.lock(); defer { lock.unlock() }
        return installed
    }

    private let queue = DispatchQueue(label: "com.tvbox.yingxia.cloudflare-relay")
    private let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    /// Whether nothing listens at an address any more.
    private let refuses: @Sendable (URL) async -> Bool
    private var listener: NWListener?
    private var starting: Task<UInt16?, Never>?
    private var port: UInt16?
    private var stored: [CloudflareClearance]?
    private var solving: [String: (id: UUID, task: Task<CloudflareClearance?, Never>, present: Bool)] = [:]
    /// Global searches running now. Their checks stay out of sight (#8126); see `solve`.
    private var searches = 0
    /// The requests waiting on each site's check. When the app stops all of them (the viewer left the page whose search
    /// asked, #7105), the check ends with its window rather than coming forward for a page that is gone.
    private var waiting: [String: Set<UUID>] = [:]
    /// Sites whose check didn't pass lately: the viewer closed it, or it never finished. Not asked again for 10 minutes.
    private var refused: [String: Date] = [:]
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
    private let file: URL

    init(file: URL = CloudflareRelay.defaultFile,
         refuses: @escaping @Sendable (URL) async -> Bool = { await PlaybackFailure.loopbackPortRefuses($0) }) {
        self.file = file; self.refuses = refuses
    }

    static let defaultFile: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.tvbox.yingxia/cloudflare-clearances.json")

    /// `{port, token}` for the Python host, or null where nothing can earn a clearance (Apple TV, or no solver yet).
    public func settings() async -> JSONValue {
        guard Self.solver != nil, let port = await start() else { return .null }
        return .object(["port": .number(Double(port)), "token": .string(token)])
    }

    /// A global search started or ended (`GlobalSearch`). While one runs, the checks its sources trigger are
    /// never presented: the viewer asked for results, not for dozens of sites' human checks in turn (#8126).
    public func searchBegan() { searches += 1 }
    public func searchEnded() { searches = max(0, searches - 1) }

    // MARK: Clearances

    func clearance(for host: String) -> CloudflareClearance? {
        load().filter { $0.covers(host) }.max { $0.domain.count < $1.domain.count }
    }

    private func load() -> [CloudflareClearance] {
        if stored == nil {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
            stored = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([CloudflareClearance].self, from: $0) } ?? []
        }
        stored = stored?.filter { $0.expires > Date() }
        return stored ?? []
    }

    func remember(_ clearance: CloudflareClearance) {
        stored = load().filter { $0.domain != clearance.domain } + [clearance]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(stored ?? []).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func forget(_ host: String) {
        guard let old = clearance(for: host) else { return }
        stored = load().filter { $0.domain != old.domain }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        try? encoder.encode(stored ?? []).write(to: file, options: .atomic)
    }

    func solve(host: String, url: URL) async -> CloudflareClearance? {
        let present = searches == 0
        while let current = solving[host] {
            let result = await wait(for: current.task, host: host)
            // A request the viewer opened by hand that joined a search's out-of-sight check and got nothing
            // still gets its window: ask again, this time in sight. If another check has already replaced the
            // search's, join that one instead of starting a second window for the same site.
            guard result == nil, present, !current.present, !current.task.isCancelled, !Task.isCancelled else { return result }
            if solving[host]?.id == current.id { break }
        }
        if let last = refused[host], Date().timeIntervalSince(last) < 600 { return nil }
        guard let solver = Self.solver, !Task.isCancelled else { return nil }
        forget(host)
        Diagnostics.shared.record(.info, "cloudflare", "check host=\(host) begin")
        let id = UUID()
        let task = Task { await solver.solve(url: url, userAgent: Self.userAgent, present: present) }
        solving[host] = (id, task, present)
        let result = await wait(for: task, host: host)
        if solving[host]?.id == id { solving[host] = nil }
        if let result {
            remember(result)
            refused[host] = nil
        } else if present, !task.isCancelled {
            // Stopped because nothing waits for it any more: the viewer didn't refuse it, so the site may be asked
            // again. A search's out-of-sight failure refuses nothing either: opening the source by hand afterwards
            // must still bring the window forward.
            refused[host] = Date()
        }
        // A check stopped because every request waiting for it was cancelled is no failure (like URLError -999).
        Diagnostics.shared.record(result == nil && !task.isCancelled ? .error : .info, "cloudflare",
                                  "check host=\(host) \(result != nil ? "passed" : task.isCancelled ? "stopped" : "failed")")
        return result
    }

    /// Waits for `host`'s check as one of the requests that need it; the last of them to be stopped stops the check.
    private func wait(for task: Task<CloudflareClearance?, Never>, host: String) async -> CloudflareClearance? {
        let id = UUID()
        waiting[host, default: []].insert(id)
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leave(host, id) }
        }
        waiting[host]?.remove(id)
        if waiting[host]?.isEmpty == true { waiting[host] = nil }
        return result
    }

    private func leave(_ host: String, _ id: UUID) {
        guard waiting[host]?.remove(id) != nil else { return }
        if waiting[host]?.isEmpty == true {
            waiting[host] = nil
            solving[host]?.task.cancel()
        }
    }

    // MARK: Fetching

    struct Relayed: Decodable {
        var method: String
        var url: String
        var headers: [[String]]
        var body: String?
        var redirect: Bool?
        var timeout: Double?
    }

    struct Answer: Encodable {
        var status: Int
        var url: String
        var headers: [[String]]
        var cookies: [[String: String]]
        var body: String
    }

    /// A Cloudflare check page, by its header or, from older setups, by the page's own script.
    static func isChallenge(status: Int, headers: [String: String], body: Data) -> Bool {
        guard [403, 429, 503].contains(status) else { return false }
        let value = { (name: String) in headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value.lowercased() ?? "" }
        if value("cf-mitigated") == "challenge" { return true }
        guard value("server").contains("cloudflare") else { return false }
        let head = body.prefix(64 << 10)
        return head.range(of: Data("challenge-platform".utf8)) != nil || head.range(of: Data("_cf_chl_opt".utf8)) != nil
    }

    func fetch(_ relayed: Relayed) async throws -> Answer {
        guard let url = URL(string: relayed.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { throw URLError(.badURL) }
        var (response, data) = try await load(relayed, url: url, clearance: clearance(for: host))
        var fields = response.allHeaderFields as? [String: String] ?? [:]
        if Self.isChallenge(status: response.statusCode, headers: fields, body: data) {
            // The page itself when it is one, else the site's front page: a POST can't be opened in a browser.
            let page = relayed.method.uppercased() == "GET" ? url : URL(string: scheme + "://" + (url.host ?? host) + "/") ?? url
            if let solved = await solve(host: host, url: page) {
                (response, data) = try await load(relayed, url: url, clearance: solved)
                fields = response.allHeaderFields as? [String: String] ?? [:]
            }
        }
        Diagnostics.shared.record(.info, "cloudflare", "relay host=\(host) status=\(response.statusCode) bytes=\(data.count)")
        let final = response.url ?? url
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: final).map {
            ["name": $0.name, "value": $0.value, "domain": $0.domain, "path": $0.path]
        }
        // URLSession has already decoded the body.
        let dropped: Set<String> = ["content-encoding", "content-length", "transfer-encoding"]
        let headers = fields.filter { !dropped.contains($0.key.lowercased()) }.map { [$0.key, $0.value] }
        return Answer(status: response.statusCode, url: final.absoluteString, headers: headers, cookies: cookies, body: data.base64EncodedString())
    }

    private func load(_ relayed: Relayed, url: URL, clearance: CloudflareClearance?) async throws -> (HTTPURLResponse, Data) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: min(max(relayed.timeout ?? 20, 5), 60))
        request.httpMethod = relayed.method.uppercased()
        var cookies: [(String, String)] = []
        for pair in relayed.headers where pair.count == 2 {
            switch pair[0].lowercased() {
            case "host", "content-length", "connection", "transfer-encoding", "accept-encoding", "user-agent": continue
            case "cookie":
                cookies += pair[1].split(separator: ";").compactMap { part in
                    let pieces = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    return pieces.count == 2 && !pieces[0].isEmpty ? (pieces[0], pieces[1]) : nil
                }
            default: request.addValue(pair[1], forHTTPHeaderField: pair[0])
            }
        }
        if let clearance {
            cookies.removeAll { clearance.cookies[$0.0] != nil }
            cookies += clearance.cookies.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        if !cookies.isEmpty { request.setValue(cookies.map { $0.0 + "=" + $0.1 }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        request.setValue(clearance?.userAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let body = relayed.body, let data = Data(base64Encoded: body) { request.httpBody = data }
        let (data, response) = try await session.data(for: request, delegate: relayed.redirect == false ? NoRedirects() : nil)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (http, data)
    }

    // MARK: Loopback server

    private func start() async -> UInt16? {
        // iOS takes back a suspended app's listening sockets, and the listener may still say it is ready while its port
        // refuses: Python was given the dead address after a pause in the background (#9470).
        if let port, let current = listener, current.state == .ready {
            guard await refuses(URL(string: "http://127.0.0.1:\(port)/")!) else { return port }
            // Another caller may have replaced it meanwhile.
            guard listener === current else { return await start() }
        }
        if let starting { return await starting.value }
        let task = Task { await self.listen() }
        starting = task
        let port = await task.value
        starting = nil
        return port
    }

    private func listen() async -> UInt16? {
        listener?.cancel(); listener = nil; port = nil
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            Task { await self.serve(connection) }
        }
        let ready: UInt16? = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: once.resume(listener?.port?.rawValue)
                case .failed, .cancelled: once.resume(nil)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = ready
        if let ready { Diagnostics.shared.record(.info, "cloudflare", "relay listening port=\(ready)") }
        return ready
    }

    private func serve(_ connection: NWConnection) async {
        var buffer = Data()
        var bodyStart: Int?
        var length = 0
        while true {
            guard let chunk = await Self.receive(connection) else { connection.cancel(); return }
            buffer.append(chunk)
            if bodyStart == nil, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                guard lines.first?.hasPrefix("POST /\(token)/fetch ") == true else { return Self.reply(connection, status: "404 Not Found", body: Data()) }
                length = lines.dropFirst().compactMap { line -> Int? in
                    let parts = line.split(separator: ":", maxSplits: 1)
                    return parts.count == 2 && parts[0].lowercased() == "content-length" ? Int(parts[1].trimmingCharacters(in: .whitespaces)) : nil
                }.first ?? 0
                bodyStart = end.upperBound
            }
            if buffer.count > 48 << 20 || length > 48 << 20 { return Self.reply(connection, status: "413 Payload Too Large", body: Data()) }
            if let start = bodyStart, buffer.count - start >= length {
                let body = buffer.subdata(in: start..<(start + length))
                guard let relayed = try? JSONDecoder().decode(Relayed.self, from: body) else {
                    return Self.reply(connection, status: "200 OK", body: Data(#"{"error":"bad request"}"#.utf8))
                }
                // Python closes its end when the app stops the call it belongs to (PythonHost/cancellation.py): the
                // fetch stops too, and with it its share of the site's check (#7105).
                let work = Task { try await self.fetch(relayed) }
                let watch = Task { if await Self.closed(connection) { work.cancel() } }
                let answer: Data
                do {
                    answer = try JSONEncoder().encode(await work.value)
                } catch {
                    answer = (try? JSONEncoder().encode(["error": error.localizedDescription])) ?? Data()
                }
                watch.cancel()
                return Self.reply(connection, status: "200 OK", body: answer)
            }
        }
    }

    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in
                continuation.resume(returning: data.flatMap { $0.isEmpty ? nil : $0 })
            }
        }
    }

    /// True once the client closes the connection or it fails; it sends nothing after its request.
    private static func closed(_ connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, complete, error in
                continuation.resume(returning: error != nil || (complete && (data?.isEmpty ?? true)))
            }
        }
    }

    private static func reply(_ connection: NWConnection, status: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Resumes the listener's start once: its state handler may report again later.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16?, Never>?
    init(_ continuation: CheckedContinuation<UInt16?, Never>) { self.continuation = continuation }
    func resume(_ value: UInt16?) {
        lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
        pending?.resume(returning: value)
    }
}
