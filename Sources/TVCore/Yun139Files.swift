import CryptoKit
import Foundation

/// China Mobile Cloud (移动云盘) through its web API, as OpenList's `139` driver uses it (personal cloud only), signed in
/// with the `authorization` the web page keeps after signing in (`WebSignIn.yun139`). Requests go to the account's
/// personal-cloud host, asked once from the route service, and carry a sign of their body and the time. Folders and
/// files are known by their ids; the root is "/".
actor Yun139Files {
    static let shared = Yun139Files()
    static let root = "/"
    static let routeURL = "https://user-njs.yun.139.com/user/route/qryRoutePolicy"
    static let refreshURL = "https://aas.caiyun.feixin.10086.cn:443/tellin/authTokenRefresh.do"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    let session: URLSession
    let account: @Sendable () -> String
    let save: @Sendable (String) -> Void
    /// The personal-cloud host the route service named for the account.
    var host: (account: String, url: String)?

    init(session: URLSession? = nil, account: (@Sendable () -> String)? = nil, save: (@Sendable (String) -> Void)? = nil) {
        self.session = session ?? URLSession.ephemeral(requestTimeout: 20, setsCookies: false)
        self.account = account ?? { ((try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()).yun139Authorization ?? "" }
        self.save = save ?? { text in
            do { try CloudDriveAccounts.update { $0.yun139Authorization = text; return true } }
            catch { Diagnostics.shared.record(.error, "cloud.signin", "saved accounts not read; China Mobile Cloud sign-in not saved: \(error)") }
        }
    }

    var name: String { L10n.text("China Mobile Cloud") }

    /// Every file and folder of one folder, following the cursor until it runs out: a fixed page count silently dropped everything past it, as Quark's once did.
    /// A cursor that repeats would page for ever, so it stops the listing and says so in
    /// Diagnostics instead of passing a partial folder off as the whole of it.
    func list(_ folder: String) async throws -> [CloudFile] {
        var files: [CloudFile] = [], cursor = ""
        var seen = Set<String>()
        while true {
            let answer = try await call("/file/list", body: [
                "imageThumbnailStyleList": ["Small", "Large"], "orderBy": "updated_at", "orderDirection": "DESC",
                "pageInfo": ["pageCursor": cursor, "pageSize": 100], "parentFileId": folder,
            ])
            let data = answer["data"] as? [String: Any] ?? [:]
            files += (data["items"] as? [[String: Any]] ?? []).compactMap(Self.file)
            cursor = data["nextPageCursor"] as? String ?? ""
            if cursor.isEmpty { break }
            if !seen.insert(cursor).inserted {
                Diagnostics.shared.record(.warning, "files", "yun139 listing stopped: cursor repeated, folder may be incomplete")
                break
            }
        }
        return files
    }

    /// A listing row: `{"fileId": "…", "name": "…", "type": "folder" or "file", "size": …, "updatedAt": "2024-05-01T20:15:00.123+08:00"}`.
    static func file(_ item: [String: Any]) -> CloudFile? {
        guard let id = item["fileId"] as? String, !id.isEmpty, let name = item["name"] as? String, !name.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let modified = (item["updatedAt"] as? String).flatMap { formatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        if item["type"] as? String == "folder" { return CloudFile(id: id, name: name, isFolder: true, modified: modified) }
        let size = (item["size"] as? NSNumber)?.int64Value ?? 0
        return CloudFile(id: id, name: name, isFolder: false, size: size, modified: modified)
    }

    func stream(_ id: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await link(id, name: name)
        return CloudStreams.register(source) { [self] in try? await link(id, name: name) }
    }

    func link(_ id: String, name: String) async throws -> CloudStreams.Source {
        let answer = try await call("/file/getDownloadUrl", body: ["fileId": id])
        guard let address = Self.download(answer) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", self.name))
        }
        let headers = ["User-Agent": Self.userAgent]
        let (url, length) = try await CloudDriveLink.resolve(address, headers: headers, session: session)
        return CloudStreams.Source(url: url, headers: headers, length: length, name: name)
    }

    /// `data.cdnUrl` when `data.cdnSwitch` is on, else `data.url`.
    static func download(_ answer: [String: Any]) -> URL? {
        let data = answer["data"] as? [String: Any] ?? [:]
        if (data["cdnSwitch"] as? Bool) == true, let text = data["cdnUrl"] as? String, let url = URL(string: text), url.scheme != nil { return url }
        return (data["url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == nil ? nil : $0 }
    }
}
