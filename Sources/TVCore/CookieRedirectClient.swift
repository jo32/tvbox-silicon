import Foundation

/// HTTP for cloud drives that keep their own cookie jar (`httpShouldSetCookies = false`). A share
/// page's `Set-Cookie` has to reach the very next request, but URLSession follows a 302 before the
/// caller can read that header, so a `/s/<code>` ↔ `/share/init` loop surfaces as `NSURLErrorDomain
/// -1007`. This client follows one hop at a time, updating the jar and rebuilding each request with
/// the cookies the previous hop just set. Shared by Baidu Netdisk, 115, Quark and UC; token-driven
/// drives (Tianyi, Guangya, 123pan, AList) use it too because URLSession drops `Authorization` and
/// custom headers on an automatic redirect, while this client re-applies them on every hop.
struct CookieRedirectClient {
    /// Share pages need one hop; eight leaves room for a login/CDN chain without hiding a loop.
    static let maxHops = 8

    let session: URLSession
    private var jar: CookieJar

    init(session: URLSession, cookie: String = "") {
        self.session = session
        self.jar = CookieJar(cookie)
    }

    /// A session that hands redirects to us instead of following them itself.
    static func makeSession(timeout: TimeInterval = 20) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration, delegate: NoRedirectDelegate.shared, delegateQueue: nil)
    }

    var cookieHeader: String { jar.header }
    subscript(name: String) -> String? { jar[name] }

    /// Signing in again replaces the saved cookie, and with it every cookie the old session collected.
    mutating func reset(cookie: String) { jar = CookieJar(cookie) }
    mutating func update(_ response: HTTPURLResponse) { jar.update(response) }

    /// A signed or authorised request built by the caller, e.g. Tianyi's HMAC headers.
    mutating func send(_ request: URLRequest, label: String = "cloud") async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw CookieRedirectError.invalidResponse }
        var fields: [String: String] = [:]
        for (field, value) in request.allHTTPHeaderFields ?? [] { fields[field] = value }
        return try await send(url, method: request.httpMethod ?? "GET", body: request.httpBody, headers: fields, label: label)
    }

    /// Sends a request and returns the final response, whose `url` is the address after redirects.
    /// A caller-supplied `Cookie` header is ignored: the jar is authoritative for every hop.
    mutating func send(_ url: URL, method: String = "GET", body: Data? = nil,
                       headers: [String: String] = [:], contentType: String? = nil,
                       label: String = "cloud") async throws -> (Data, HTTPURLResponse) {
        var current = url
        var currentMethod = method
        var currentBody = body
        var seen: Set<String> = []
        for _ in 0..<Self.maxHops {
            guard seen.insert(current.absoluteString).inserted else {
                Diagnostics.shared.record(.warning, "files", "\(label) redirect loop at \(current.absoluteString)")
                throw CookieRedirectError.loop(current)
            }
            var request = URLRequest(url: current)
            request.httpMethod = currentMethod
            request.httpBody = currentBody
            for (field, value) in headers where field.caseInsensitiveCompare("Cookie") != .orderedSame {
                request.setValue(value, forHTTPHeaderField: field)
            }
            if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            let cookies = jar.header
            if !cookies.isEmpty { request.setValue(cookies, forHTTPHeaderField: "Cookie") }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CookieRedirectError.invalidResponse }
            jar.update(http)
            guard (300..<400).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                return (data, http)
            }
            // A 302/303 replaces POST with GET; 307/308 keep the method and body.
            if (http.statusCode == 302 || http.statusCode == 303), currentMethod != "GET" {
                currentMethod = "GET"
                currentBody = nil
            }
            current = next
        }
        Diagnostics.shared.record(.warning, "files", "\(label) redirected more than \(Self.maxHops) times, starting at \(url.absoluteString)")
        throw CookieRedirectError.tooManyHops(url)
    }
}

enum CookieRedirectError: Error {
    case loop(URL)
    case tooManyHops(URL)
    case invalidResponse
}

extension CookieRedirectError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .loop(let url): return "The cloud drive kept redirecting back to \(url.host() ?? "the same page"). Try the link again."
        case .tooManyHops: return "The cloud drive took too many redirects to open this share."
        case .invalidResponse: return "The cloud drive returned an invalid response."
        }
    }
}

/// URLSession must leave the hop to us: following it itself loses the cookie the next request needs.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirectDelegate()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Cookies as one `Cookie` header, kept up to date with what responses set.
struct CookieJar: Sendable {
    private var names: [String] = []
    private var values: [String: String] = [:]
    init(_ header: String = "") {
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[0].isEmpty { set(pair[0], pair[1]) }
        }
    }
    var header: String { names.map { "\($0)=\(values[$0]!)" }.joined(separator: "; ") }
    subscript(name: String) -> String? { values[name] }
    mutating func set(_ name: String, _ value: String) {
        if values[name] == nil { names.append(name) }
        values[name] = value
    }
    mutating func update(_ response: HTTPURLResponse) {
        guard let url = response.url else { return }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields { if let key = key as? String, let value = value as? String { fields[key] = value } }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) { set(cookie.name, cookie.value) }
    }
}
