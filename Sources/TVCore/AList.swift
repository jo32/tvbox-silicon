import Foundation

/// An AList (or OpenList) server, a WebDAV or SMB share or an Emby or Jellyfin server in Cloud Files: where
/// its API lives, the folder browsing starts in, and the account and folder password it may need.
/// Kept beside the cloud-drive accounts.
public struct AListServer: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// A local note for the server, shown only on this device and never synced to iCloud.
    public var remark = ""
    /// Where the API lives: the server's address, with the path it is served under, if any.
    public var address: String
    /// The folder browsing starts in.
    public var root: String
    public var username: String
    public var password: String
    /// Sent with every request, as TVBox AList configurations do, for servers whose files sit
    /// behind one folder password.
    public var folderPassword: String
    /// What answers at `address`. Nil in servers saved before WebDAV shares could be added, which are all AList.
    public var kind: Kind?
    public enum Kind: String, Codable, Sendable { case alist, webdav, emby, fnos, plex, smb }
    public var isWebDAV: Bool { kind == .webdav }
    /// An SMB share (`smb://host`): its folders are paths under the share, which is the first folder.
    public var isSMB: Bool { kind == .smb }
    /// An Emby or Jellyfin server: its folders are libraries and items, named by their ids.
    public var isEmby: Bool { kind == .emby }
    /// A 飞牛 fnOS NAS's 飞牛影视: its folders are libraries, folders, series and seasons, named `<type>:<guid>`.
    public var isFnOS: Bool { kind == .fnos }
    /// A Plex server: its folders are libraries and items, named by their rating keys. Its password
    /// field holds the access token Plex asks for instead of a password.
    public var isPlex: Bool { kind == .plex }
    /// A media library (Emby or Jellyfin, Plex, fnOS) rather than a file server (AList, WebDAV, SMB).
    public var isMediaLibrary: Bool { isEmby || isFnOS || isPlex }

    public init(id: String = UUID().uuidString, name: String, address: String, root: String = "/",
                username: String = "", password: String = "", folderPassword: String = "", kind: Kind? = nil,
                remark: String = "") {
        self.id = id; self.name = name; self.address = address; self.root = root
        self.username = username; self.password = password; self.folderPassword = folderPassword; self.kind = kind
        self.remark = remark
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, remark, address, root, username, password, folderPassword, kind
    }

    /// `remark` was added after servers were already on disk: old saves have no key, so decode it
    /// optionally instead of failing the whole list (#6399).
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        remark = try values.decodeIfPresent(String.self, forKey: .remark) ?? ""
        address = try values.decode(String.self, forKey: .address)
        root = try values.decode(String.self, forKey: .root)
        username = try values.decode(String.self, forKey: .username)
        password = try values.decode(String.self, forKey: .password)
        folderPassword = try values.decode(String.self, forKey: .folderPassword)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(remark, forKey: .remark)
        try values.encode(address, forKey: .address)
        try values.encode(root, forKey: .root)
        try values.encode(username, forKey: .username)
        try values.encode(password, forKey: .password)
        try values.encode(folderPassword, forKey: .folderPassword)
        try values.encodeIfPresent(kind, forKey: .kind)
    }

    /// The servers a TVBox AList configuration lists (`[{name, server, password, path, login}]`,
    /// also wrapped as `{"drives": [...]}`), as FongMi's AList spider reads it: the API is at the
    /// server's host, and `path`, else the server address's own path, is where browsing starts.
    public static func list(from data: Data) -> [AListServer]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        // A subscription that also lists drives stays a subscription.
        let wrapper = (json as? [String: Any]).flatMap { $0["sites"] == nil && $0["lives"] == nil ? $0 : nil }
        let entries = json as? [[String: Any]] ?? wrapper?["drives"] as? [[String: Any]]
        let servers = (entries ?? []).compactMap { entry -> AListServer? in
            guard let text = entry["server"] as? String, let url = try? WebAddress.resolve(text),
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let path = (entry["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? parts.path
            parts.path = ""; parts.query = nil; parts.fragment = nil
            guard let address = parts.string else { return nil }
            let login = entry["login"] as? [String: Any]
            return AListServer(name: (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url.host() ?? text, address: address,
                               root: Self.folder(path), username: login?["username"] as? String ?? "", password: login?["password"] as? String ?? "",
                               folderPassword: entry["password"] as? String ?? "")
        }
        return servers.isEmpty ? nil : servers
    }

    /// "/" or "/a/b", without a trailing slash.
    static func folder(_ path: String) -> String {
        let parts = path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        return "/" + parts.joined(separator: "/")
    }
}

/// The saved AList servers (and WebDAV, SMB, Emby, fnOS and Plex ones), which can hold passwords and tokens: in the
/// Keychain (#3782). They were a plain file beside the cloud-drive accounts (also user defaults on tvOS), which the
/// first launch moves in.
public enum AListServers {
    static let vault = SecretVault(store: SecretStores.app, account: "cloud-files-servers",
                                   legacyFile: SecretStores.isApp ? CloudDriveAccounts.folder.appendingPathComponent("alist.json") : nil,
                                   legacyDefaults: legacyDefaults)
    private static var legacyDefaults: (defaults: UserDefaults, key: String)? {
        #if os(tvOS)
        SecretStores.isApp ? (.standard, "alistServers") : nil
        #else
        nil
        #endif
    }

    public static func load() -> [AListServer] {
        do {
            guard let data = try vault.read() else { return [] }
            return (try? JSONDecoder().decode([AListServer].self, from: data)) ?? []
        } catch {
            Diagnostics.shared.record(.warning, "files", "servers not read: \(error)")
            return []
        }
    }

    public static func save(_ servers: [AListServer]) throws {
        try vault.write(servers.isEmpty ? nil : JSONEncoder().encode(servers))
        NotificationCenter.default.post(name: CloudFiles.drivesChanged, object: nil)
    }

    /// Adds servers, or updates the saved one at the same address and folder. Returns the servers as saved.
    @discardableResult
    public static func add(_ servers: [AListServer]) throws -> [AListServer] {
        var saved = load(), result: [AListServer] = []
        for var server in servers {
            if let index = saved.firstIndex(where: { $0.address == server.address && $0.root == server.root }) {
                server.id = saved[index].id
                saved[index] = server
            } else { saved.append(server) }
            result.append(server)
        }
        try save(saved)
        NotificationCenter.default.post(name: changed, object: nil)
        return result
    }

    public static func update(_ server: AListServer) throws {
        var saved = load()
        guard let index = saved.firstIndex(where: { $0.id == server.id }) else { return }
        saved[index] = server
        try save(saved)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    public static func remove(_ id: String) throws {
        try save(load().filter { $0.id != id })
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// What iCloud sync carries for a server: where it lives and how browsing starts — never the passwords
    /// (#2884). A server adopted from another device needs its password entered again there; the local file
    /// stays the only place passwords live.
    public struct SyncedAListServer: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var address: String
        public var root: String
        public var username: String
        public var kind: AListServer.Kind?
        public init(_ server: AListServer) {
            id = server.id; name = server.name; address = server.address; root = server.root
            username = server.username; kind = server.kind
        }
    }

    /// Posted when the viewer adds, edits or removes a server, so iCloud sync uploads the change.
    public static let changed = Notification.Name("AListServersChanged")

    /// Every server by its id, as iCloud sync compares them.
    public static var syncValues: [String: SyncedAListServer] {
        Dictionary(load().map { ($0.id, SyncedAListServer($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The list merged with other devices': servers they added arrive with empty passwords, servers they
    /// removed go away, and a server edited there keeps this device's password.
    public static func adopt(_ synced: [CloudSyncItem<SyncedAListServer>]) {
        let local = load()
        var next = local
        for item in synced {
            let value = item.value
            if let index = next.firstIndex(where: { $0.id == value.id }) {
                next[index].name = value.name; next[index].address = value.address; next[index].root = value.root
                next[index].username = value.username; next[index].kind = value.kind
            } else {
                next.append(AListServer(id: value.id, name: value.name, address: value.address, root: value.root,
                                        username: value.username, kind: value.kind))
            }
        }
        let kept = Set(synced.map(\.id))
        next = next.filter { kept.contains($0.id) }
        guard next != local else { return }
        try? save(next)
    }
}

/// The AList v3 API (OpenList keeps it): `/api/fs/list` and `/api/fs/get`, as a guest or with the
/// token `/api/auth/login` gives. Tokens and folder passwords last as long as the app runs.
public actor AList {
    public static let shared = AList()
    private let session: URLSession
    private var tokens: [String: String] = [:]
    /// Folder passwords entered while browsing, by server and folder; subfolders use them too.
    private var passwords: [String: [String: String]] = [:]

    init(session: URLSession? = nil) {
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            return URLSession(configuration: configuration)
        }()
    }

    /// The AList server at `url`, or nil when nothing there answers like one. The API may be served
    /// under a path (`https://host/alist`); what follows it is the folder to start in.
    public static func probe(_ url: URL, session: URLSession = .shared) async -> AListServer? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), url.host() != nil else { return nil }
        let segments = parts.path.split(separator: "/").map(String.init)
        parts.query = nil; parts.fragment = nil
        for depth in 0...min(segments.count, 2) {
            parts.path = segments.prefix(depth).map { "/" + $0 }.joined()
            guard let base = parts.string, let endpoint = URL(string: base + "/api/public/settings") else { continue }
            var request = URLRequest(url: endpoint, timeoutInterval: 8)
            request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await session.data(for: request),
                  let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  answer["code"] as? Int == 200, let settings = answer["data"] as? [String: Any] else { continue }
            let title = (settings["site_title"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            return AListServer(name: title.isEmpty || ["AList", "OpenList"].contains(title) ? url.host() ?? title : title,
                               address: base, root: AListServer.folder(segments.dropFirst(depth).joined(separator: "/")))
        }
        return nil
    }

    /// Checks a server before it is saved: its root lists with the account given.
    public func check(_ server: AListServer) async throws {
        tokens[server.id] = server.username.isEmpty ? nil : try await login(server)
        _ = try await list(server, path: server.root, password: nil)
    }

    func list(_ server: AListServer, path: String, password: String?) async throws -> [CloudFile] {
        if let password { passwords[server.id, default: [:]][path] = password }
        let data = try await call(server, "/api/fs/list", ["path": path, "password": folderPassword(server, path), "page": 1, "per_page": 0, "refresh": false])
        let items = data["content"] as? [[String: Any]] ?? []
        return items.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let modified = (item["modified"] as? String).flatMap(Self.date)
            return CloudFile(id: (path == "/" ? "" : path) + "/" + name, name: name, isFolder: item["is_dir"] as? Bool ?? false,
                             size: (item["size"] as? NSNumber)?.int64Value ?? 0, modified: modified)
        }
    }

    /// Files and folders under the server's root whose names hold `keywords`, from its search index.
    func search(_ server: AListServer, _ keywords: String, page: Int, size: Int) async throws -> (files: [CloudFile], total: Int) {
        let data: [String: Any]
        do {
            data = try await call(server, "/api/fs/search", ["parent": server.root, "keywords": keywords, "scope": 0, "page": page,
                                                             "per_page": size, "password": folderPassword(server, server.root)])
        } catch TVError.unsupported(let message) where message.lowercased().contains("search not available") {
            throw TVError.unsupported(L10n.text("%@ hasn't turned on search. Its administrator can build the search index in AList's settings.", server.name))
        }
        let files = (data["content"] as? [[String: Any]] ?? []).compactMap { item -> CloudFile? in
            guard let name = item["name"] as? String, var parent = item["parent"] as? String else { return nil }
            while parent.hasSuffix("/") { parent.removeLast() }
            return CloudFile(id: parent + "/" + name, name: name, isFolder: item["is_dir"] as? Bool ?? false,
                             size: (item["size"] as? NSNumber)?.int64Value ?? 0)
        }
        return (files, (data["total"] as? NSNumber)?.intValue ?? files.count)
    }

    func stream(_ server: AListServer, path: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await link(server, path: path, name: name)
        // A playlist, or a file whose size the server doesn't know, plays from its link as it is.
        if (name as NSString).pathExtension.lowercased() == "m3u8" || source.length <= 0 { return source.url }
        return CloudStreams.register(source) { [self] in try? await link(server, path: path, name: name) }
    }

    /// The file's link: the storage's own (`raw_url`), else the server's download address.
    func link(_ server: AListServer, path: String, name: String) async throws -> CloudStreams.Source {
        let folder = (path as NSString).deletingLastPathComponent
        let data = try await call(server, "/api/fs/get", ["path": path, "password": folderPassword(server, folder)])
        let size = (data["size"] as? NSNumber)?.intValue ?? 0
        var address = (data["raw_url"] as? String).flatMap(URL.init(string:))
        if address?.scheme?.hasPrefix("http") != true {
            var download = URLComponents(string: server.address)!
            download.path += "/d" + path
            if let sign = data["sign"] as? String, !sign.isEmpty { download.queryItems = [URLQueryItem(name: "sign", value: sign)] }
            address = download.url
        }
        guard let url = address.map({ Self.reachable($0, server: server) }) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", server.name))
        }
        // Baidu's servers only answer its own client; FongMi's AList spider sends the same.
        let headers = url.host()?.contains("baidupcs.com") == true ? ["User-Agent": "pan.baidu.com"] : [:]
        return CloudStreams.Source(url: url, headers: headers, length: size, name: name)
    }

    /// A server that doesn't know its public address names itself `localhost` in links; those go
    /// to the address the server was added with.
    static func reachable(_ link: URL, server: AListServer) -> URL {
        guard ["localhost", "127.0.0.1", "0.0.0.0", "::1"].contains(link.host() ?? ""),
              let base = URLComponents(string: server.address), let host = base.host,
              !["localhost", "127.0.0.1"].contains(host),
              var parts = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return link }
        parts.scheme = base.scheme; parts.host = host; parts.port = base.port
        return parts.url ?? link
    }

    private func folderPassword(_ server: AListServer, _ path: String) -> String {
        let saved = passwords[server.id] ?? [:]
        var folder = path
        while true {
            if let password = saved[folder] { return password }
            if folder == "/" || folder.isEmpty { return server.folderPassword }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    private func call(_ server: AListServer, _ endpoint: String, _ body: [String: Any], retry: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: server.address + endpoint) else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HTTPClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let token = tokens[server.id] { request.setValue(token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw TVError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let code = answer["code"] as? Int ?? 0, message = answer["message"] as? String ?? ""
        if code == 200 { return answer["data"] as? [String: Any] ?? [:] }
        Diagnostics.shared.record(.warning, "files", "alist \(endpoint) code=\(code) \(message)")
        // A guest that may not browse, or a token that has expired: sign in, once.
        if code == 401 {
            guard retry, !server.username.isEmpty else { throw CloudFilesError.signInRequired(server.name) }
            tokens[server.id] = try await login(server)
            return try await call(server, endpoint, body, retry: false)
        }
        if code == 403, message.lowercased().contains("password") { throw CloudFilesError.passwordRequired }
        throw TVError.unsupported(message.isEmpty ? L10n.text("The server returned HTTP %lld.", code) : L10n.text("%@ says: %@", server.name, message))
    }

    private func login(_ server: AListServer) async throws -> String {
        var request = URLRequest(url: URL(string: server.address + "/api/auth/login")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": server.username, "password": server.password])
        let (data, _) = try await session.data(for: request)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard answer?["code"] as? Int == 200, let token = (answer?["data"] as? [String: Any])?["token"] as? String, !token.isEmpty else {
            Diagnostics.shared.record(.warning, "files", "alist login code=\(answer?["code"] ?? "-") \(answer?["message"] ?? "")")
            throw TVError.unsupported(L10n.text("%@ didn't accept the user name and password.", server.name))
        }
        return token
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
