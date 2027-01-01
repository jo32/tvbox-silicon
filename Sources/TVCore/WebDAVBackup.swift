import Foundation
import Security

/// The WebDAV server backups go to (#3057, #2918): 坚果云 (Jianguoyun), a NAS, Nextcloud, rclone. Backups are files in
/// a `Yingxia` folder at the address given. The password is kept in the Keychain, on this device only.
public struct WebDAVBackupServer: Codable, Sendable, Equatable {
    /// As typed: `https://dav.jianguoyun.com/dav/`.
    public var address: String
    public var username: String

    public init(address: String, username: String) {
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static let jianguoyun = "https://dav.jianguoyun.com/dav/"
    public static let folderName = "Yingxia"

    /// The address with a slash at its end, so names resolve inside it rather than beside it.
    public var base: URL? {
        guard var parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.host?.isEmpty == false else { return nil }
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        return parts.url
    }

    public var folder: URL? { base?.appending(path: Self.folderName + "/", directoryHint: .isDirectory) }

    /// What the settings row shows: the server's name and the account.
    public var title: String {
        let host = base?.host() ?? address
        return username.isEmpty ? host : username + " · " + host
    }
}

/// A backup on the server.
public struct RemoteBackup: Sendable, Equatable, Identifiable {
    public var name: String
    public var date: Date
    public var device: String
    public var size: Int64
    public var id: String { name }
}

public enum WebDAVBackupError: LocalizedError, Sendable, Equatable {
    case invalidAddress
    case unauthorized
    case unreachable(String)
    case untrusted(String)
    case notFound
    case tooLarge
    case noFolder
    case full
    case server(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: L10n.text("Enter the server's WebDAV address, starting with https:// or http://.")
        case .unauthorized: L10n.text("The server didn't accept the user name and password. For 坚果云, use an app password, not your sign-in password.")
        case .unreachable(let host): L10n.text("Couldn't reach %@. Check the address and your network.", host)
        case .untrusted(let host): L10n.text("%@ uses a certificate this device doesn't trust, for example a self-signed one. Use the server's http:// address, or give the server a trusted certificate.", host)
        case .notFound: L10n.text("That backup is no longer on the server.")
        case .tooLarge: L10n.text("The file is larger than %lld MB.", WebDAVBackupClient.downloadLimit / 1_000_000)
        case .noFolder: L10n.text("The server has no folder at that address. Check the path after the server's name.")
        case .full: L10n.text("The server has no room for the backup.")
        case .server(let status): L10n.text("The server answered with an error (HTTP %lld).", status)
        }
    }
}

/// Backs up to, lists and restores from a WebDAV server: PROPFIND, MKCOL, PUT, GET and DELETE, with Basic or Digest
/// authentication as the server asks (URLSession answers its challenge with the account).
public actor WebDAVBackupClient {
    /// How many backups the folder keeps: the newest.
    public static let kept = 10
    /// The most a DELETE or MKCOL answer may carry: its body is discarded, only the status is read.
    private static let answerLimit = 1024 * 1024
    /// Far more than a backup weighs. Uploads have no limit, so this must never refuse one that was sent.
    static let downloadLimit = 256 * 1024 * 1024
    let server: WebDAVBackupServer
    private let credentials: Credentials
    private let session: URLSession

    public init(server: WebDAVBackupServer, password: String, session: URLSession? = nil) {
        self.server = server
        credentials = Credentials(user: server.username, password: password, base: server.base)
        self.session = session ?? URLSession.ephemeral(requestTimeout: 30, resourceTimeout: 300)
    }

    /// Checks the address and account before they are saved: the address must list as a folder.
    public func check() async throws {
        guard let base = server.base else { throw WebDAVBackupError.invalidAddress }
        let status = try await propfind(base, depth: 0).status
        if status == 404 { throw WebDAVBackupError.noFolder }
        guard status == 207 else { throw failure(status, step: "check") }
    }

    /// The backups in the folder, newest first. None when the folder isn't there yet.
    public func list() async throws -> [RemoteBackup] {
        guard let folder = server.folder else { throw WebDAVBackupError.invalidAddress }
        let (status, data) = try await propfind(folder, depth: 1)
        if status == 404 { return [] }
        guard status == 207 else { throw failure(status, step: "list") }
        return WebDAV.entries(data).compactMap { entry -> RemoteBackup? in
            guard !entry.isFolder, let last = entry.path.split(separator: "/").last,
                  let name = String(last).removingPercentEncoding, let parsed = BackupFileName.parse(name) else { return nil }
            return RemoteBackup(name: name, date: parsed.date, device: parsed.device, size: entry.size)
        }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
    }

    /// Puts a backup in the folder (making it the first time), then removes all but the newest `kept`.
    public func upload(_ data: Data, name: String) async throws {
        guard let folder = server.folder else { throw WebDAVBackupError.invalidAddress }
        try await makeFolder(folder)
        var put = request(folder.appending(path: name), method: "PUT")
        put.setValue("application/json", forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        let request = put
        // The backup is already whole in memory; the answer's body is discarded, so it is bounded too.
        let (_, response) = try await perform {
            try await BoundedHTTPData.load(request, session: self.session, maximumBytes: Self.answerLimit,
                                           delegate: self.credentials)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw failure(status, step: "put") }
        try await prune()
    }

    public func download(_ name: String) async throws -> Data {
        guard let folder = server.folder else { throw WebDAVBackupError.invalidAddress }
        let request = request(folder.appending(path: name), method: "GET")
        let (data, response) = try await perform {
            try await BoundedHTTPData.load(request, session: self.session, maximumBytes: Self.downloadLimit,
                                           delegate: self.credentials)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw WebDAVBackupError.notFound }
        guard (200..<300).contains(status) else { throw failure(status, step: "get") }
        return data
    }

    public func delete(_ name: String) async throws {
        guard let folder = server.folder else { throw WebDAVBackupError.invalidAddress }
        let request = request(folder.appending(path: name), method: "DELETE")
        let (_, response) = try await perform {
            try await BoundedHTTPData.load(request, session: self.session, maximumBytes: Self.answerLimit,
                                           delegate: self.credentials)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) || status == 404 else { throw failure(status, step: "delete") }
    }

    /// Removes the oldest of this app's backups past `kept`. Other files in the folder are left alone.
    func prune() async throws {
        for backup in try await list().dropFirst(Self.kept) { try await delete(backup.name) }
    }

    private func makeFolder(_ folder: URL) async throws {
        let (status, _) = try await propfind(folder, depth: 0)
        if status == 207 { return }
        guard status == 404 || status == 409 else { throw failure(status, step: "find folder") }
        // 409 means a parent collection is missing (RFC 4918): 坚果云 answers this when the
        // address carries a sub-path whose parent was never made, and MKCOL creates one level
        // only. Make the missing ancestors first, then this folder.
        let parent = folder.deletingLastPathComponent()
        guard parent != folder else { throw failure(status, step: "find folder") }
        if status == 409 { try await makeFolder(parent) }
        var made = try await mkcol(folder)
        if made == 409 {
            // The parent went away between the PROPFIND and the MKCOL: make it and try once more.
            try await makeFolder(parent)
            made = try await mkcol(folder)
        }
        // 405: another device made it in between.
        guard made == 201 || made == 405 || (200..<300).contains(made) else { throw failure(made, step: "make folder") }
    }

    private func mkcol(_ folder: URL) async throws -> Int {
        let request = request(folder, method: "MKCOL")
        let (_, response) = try await perform {
            try await BoundedHTTPData.load(request, session: self.session, maximumBytes: Self.answerLimit,
                                           delegate: self.credentials)
        }
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func propfind(_ url: URL, depth: Int) async throws -> (status: Int, data: Data) {
        var find = request(url, method: "PROPFIND")
        find.setValue(String(depth), forHTTPHeaderField: "Depth")
        find.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        find.httpBody = Data(#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>"#.utf8)
        let request = find
        // A listing of the backup folder (the newest `kept` are this app's); far more than that is not a listing.
        let (data, response) = try await perform {
            try await BoundedHTTPData.load(request, session: self.session, maximumBytes: 8 * 1024 * 1024,
                                           delegate: self.credentials)
        }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func request(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Runs a request, naming the failure the way the page says it.
    private func perform(_ send: @Sendable () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        let host = server.base?.host() ?? server.address
        do {
            return try await send()
        } catch let error as URLError {
            Diagnostics.shared.record(.warning, "backup", "webdav request failed code=\(error.code.rawValue)")
            switch error.code {
            case .dataLengthExceedsMaximum: throw WebDAVBackupError.tooLarge
            case .userAuthenticationRequired, .userCancelledAuthentication: throw WebDAVBackupError.unauthorized
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                throw WebDAVBackupError.untrusted(host)
            case .cancelled: throw CancellationError()
            default: throw WebDAVBackupError.unreachable(host)
            }
        }
    }

    /// `step` names the request that was refused, so a report says which one a server turned down (#5204).
    private func failure(_ status: Int, step: String) -> WebDAVBackupError {
        Diagnostics.shared.record(.warning, "backup", "webdav \(step) status=\(status)")
        switch status {
        case 401, 403: return .unauthorized
        case 404: return .notFound
        case 507: return .full
        default: return .server(status)
        }
    }

    /// Whether the account may answer a challenge from `host` over `scheme`: only the server's own
    /// host, and never in the clear when the address given was https — a redirect to another host
    /// (or down to http) must not be handed the password, as `WebDAV.KeepAccount` already requires.
    static func answersChallenge(base: URL?, host: String, scheme: String?) -> Bool {
        guard let base, let baseHost = base.host()?.lowercased(), host.lowercased() == baseHost else { return false }
        return base.scheme?.lowercased() != "https" || scheme?.lowercased() == "https"
    }

    /// Whether a redirect may be followed at all: the same test, since a 307/308 to another host
    /// would carry a PUT's body — the backup itself — with it.
    static func followsRedirect(base: URL?, to url: URL) -> Bool {
        answersChallenge(base: base, host: url.host() ?? "", scheme: url.scheme)
    }

    /// Answers a Basic or Digest challenge with the account, once: a second challenge means it was refused, and the 401
    /// comes back as the answer. Only the server's own host is answered, and no redirect leaves it.
    private final class Credentials: NSObject, URLSessionTaskDelegate, Sendable {
        let user: String, password: String, base: URL?
        init(user: String, password: String, base: URL?) { self.user = user; self.password = password; self.base = base }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            switch challenge.protectionSpace.authenticationMethod {
            case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault:
                guard challenge.previousFailureCount == 0, !user.isEmpty,
                      WebDAVBackupClient.answersChallenge(base: base, host: challenge.protectionSpace.host,
                                                          scheme: task.currentRequest?.url?.scheme)
                else { return (.rejectProtectionSpace, nil) }
                return (.useCredential, URLCredential(user: user, password: password, persistence: .none))
            default:
                return (.performDefaultHandling, nil)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, WebDAVBackupClient.followsRedirect(base: base, to: url) else { return nil }
            return request
        }
    }
}

/// The WebDAV password in the Keychain: this device only, never synced or backed up.
public struct BackupPasswordStore: Sendable {
    let service: String
    public init(service: String = "com.jo32.yingxia.backup") { self.service = service }

    public var password: String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        if status != errSecSuccess, status != errSecItemNotFound { Diagnostics.shared.record(.warning, "backup", "keychain read failed status=\(status)") }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setPassword(_ password: String?) {
        Keychain.delete(base as CFDictionary)
        guard let password, !password.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = Keychain.add(item as CFDictionary, nil)
        if status != errSecSuccess { Diagnostics.shared.record(.warning, "backup", "keychain save failed status=\(status)") }
    }

    private var base: [String: Any] {
        // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "webdav",
         kSecAttrSynchronizable as String: false]
    }
}

/// When an automatic backup is due: once a day, checked when the app opens or goes to the background, never by a timer.
public enum AutomaticBackup {
    /// A little under a day, so a habit of opening the app at the same time each day still backs up daily.
    public static let interval: TimeInterval = 22 * 3600
    /// After a failed try, the next waits this long, so a server that is down isn't asked at every app switch.
    public static let retryDelay: TimeInterval = 3600

    public static func isDue(enabled: Bool, lastSuccess: Date?, lastFailure: Date?, now: Date = Date()) -> Bool {
        guard enabled else { return false }
        if let lastFailure, lastFailure <= now, now.timeIntervalSince(lastFailure) < retryDelay,
           lastSuccess.map({ lastFailure > $0 }) ?? true { return false }
        // A date in the future (a clock set back) counts as none.
        guard let lastSuccess, lastSuccess <= now else { return true }
        return now.timeIntervalSince(lastSuccess) >= interval
    }
}
