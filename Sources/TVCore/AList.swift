import Foundation

/// An AList (or OpenList) server, a WebDAV or SMB share or an Emby or Jellyfin server in Cloud Files: where
/// its API lives, the folder browsing starts in, and the account and folder password it may need.
/// Kept beside the cloud-drive accounts.
public struct AListServer: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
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
    /// Another address of the same server (#2552), its LAN address beside a public one, say, asked when the first doesn't
    /// answer (`ServerAddresses`). Nil in servers saved before it existed; an SMB share has none.
    public var backupAddress: String?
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
                username: String = "", password: String = "", folderPassword: String = "", kind: Kind? = nil) {
        self.id = id; self.name = name; self.address = address; self.root = root
        self.username = username; self.password = password; self.folderPassword = folderPassword; self.kind = kind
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
            // An address may carry its account (`https://user:pass@host`): it belongs in the account
            // fields, which stay on this device, never in `address`, which iCloud sync carries
            // (`SyncedAListServer`) — WebDAV and Emby imports already strip it the same way.
            let embeddedUser = parts.user, embeddedPassword = parts.password
            parts.path = ""; parts.query = nil; parts.fragment = nil; parts.user = nil; parts.password = nil
            guard let address = parts.string else { return nil }
            let login = entry["login"] as? [String: Any]
            func given(_ field: String) -> String? { (login?[field] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            return AListServer(name: (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url.host() ?? text, address: address,
                               root: Self.folder(path), username: given("username") ?? embeddedUser ?? "",
                               password: given("password") ?? embeddedPassword ?? "",
                               folderPassword: entry["password"] as? String ?? "")
        }
        return servers.isEmpty ? nil : servers
    }

    /// "/" or "/a/b", without a trailing slash.
    /// The address typed was this AList server's own WebDAV share (`http://host:5244/dav`), not a folder of its web
    /// page. It is added as WebDAV: an account with two-step sign-in can use only that, and AList's own sign-in turned
    /// the right password away (#8884).
    public var isOwnWebDAV: Bool { (kind == nil || kind == .alist) && (root == "/dav" || root.hasPrefix("/dav/")) }

    /// Why the server turned this account away. iCloud sync never carries a password (`AListServers.adopt`), so on another
    /// device the user name arrives without one: that asks to sign in, rather than calling the password wrong (#10083).
    var signInRefused: Error {
        username.isEmpty || password.isEmpty ? CloudFilesError.signInRequired(name)
            : TVError.unsupported(L10n.text("%@ didn't accept the user name and password.", name))
    }

    /// `address` with any embedded account (`user:pass@`) removed; unchanged when it has none.
    static func withoutUserinfo(_ address: String) -> String {
        guard var parts = URLComponents(string: address), parts.user != nil || parts.password != nil else { return address }
        parts.user = nil; parts.password = nil
        return parts.string ?? address
    }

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

    /// The saved servers, to change and save back. Throws when the Keychain can't be read: that is not an empty list,
    /// and writing back from one would drop every saved server (and its password). A copy that reads but is damaged is
    /// set aside and starts empty, or no server could be added or removed again.
    public static func loadOrThrow() throws -> [AListServer] {
        guard let data = try vault.read() else { return [] }
        do { return try JSONDecoder().decode([AListServer].self, from: data) } catch {
            Diagnostics.shared.record(.error, "files", "saved servers damaged, set aside: \(error)")
            vault.setAside(data)
            return []
        }
    }

    /// For readers only; anything that writes the list back uses `loadOrThrow`.
    public static func load() -> [AListServer] {
        do { return try vault.read().map { try JSONDecoder().decode([AListServer].self, from: $0) } ?? [] } catch {
            Diagnostics.shared.record(.warning, "files", "servers not read: \(error)")
            return []
        }
    }

    public static func save(_ servers: [AListServer]) throws {
        try vault.write(servers.isEmpty ? nil : JSONEncoder().encode(servers))
        NotificationCenter.default.post(name: CloudFiles.drivesChanged, object: nil)
    }

    /// The same saved server, to update rather than add beside: same address and folder, same account,
    /// and same kind (nil is AList, from before kinds were saved). Two accounts on one server, or an
    /// AList entry and a WebDAV share at one address, are two servers.
    static func isSame(_ saved: AListServer, _ server: AListServer) -> Bool {
        saved.address == server.address && saved.root == server.root
            && saved.username == server.username && (saved.kind ?? .alist) == (server.kind ?? .alist)
    }

    /// Adds servers, or updates the saved one that is the same server (`isSame`). Returns the servers as saved.
    @discardableResult
    public static func add(_ servers: [AListServer]) throws -> [AListServer] {
        var saved = try loadOrThrow(), result: [AListServer] = []
        for var server in servers {
            if let index = saved.firstIndex(where: { isSame($0, server) }) {
                server.id = saved[index].id
                // A list that is added again doesn't know the other address the viewer gave (#2552).
                if server.backupAddress == nil { server.backupAddress = saved[index].backupAddress }
                saved[index] = server
            } else { saved.append(server) }
            result.append(server)
        }
        try save(saved)
        NotificationCenter.default.post(name: changed, object: nil)
        return result
    }

    public static func update(_ server: AListServer) throws {
        var saved = try loadOrThrow()
        guard let index = saved.firstIndex(where: { $0.id == server.id }) else { return }
        saved[index] = server
        try save(saved)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    public static func remove(_ id: String) throws {
        try save(try loadOrThrow().filter { $0.id != id })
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
            id = server.id; name = server.name; root = server.root; kind = server.kind
            // Never carry an account embedded in the address either (a server saved before imports
            // stripped it): sync is for where the server lives, not its password. The user name
            // alone may travel, as it does in its own field.
            address = AListServer.withoutUserinfo(server.address)
            username = server.username.isEmpty ? URLComponents(string: server.address)?.user ?? "" : server.username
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
        guard let local = try? loadOrThrow() else {
            Diagnostics.shared.record(.error, "files", "servers not read; synced servers not adopted")
            return
        }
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
        self.session = session ?? URLSession.ephemeral(requestTimeout: 20)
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
            let modified = (item["modified"] as? String).flatMap { ServerDate.iso8601($0) }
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
            address = download.url.map { ServerAddresses.live($0, server) }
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
              let first = URL(string: server.address), let host = ServerAddresses.live(first, server).host(),
              let base = URLComponents(url: ServerAddresses.live(first, server), resolvingAgainstBaseURL: false),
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
        let (data, response) = try await ServerAddresses.data(for: request, of: server, session: session)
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
        // The address is the viewer's (or a subscription's) text: one that makes no URL is a
        // sign-in that can't happen, not a crash. `call` already answers the same way.
        guard let url = URL(string: server.address + "/api/auth/login") else { throw TVError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": server.username, "password": server.password])
        let (data, _) = try await ServerAddresses.data(for: request, of: server, session: session)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard answer?["code"] as? Int == 200, let token = (answer?["data"] as? [String: Any])?["token"] as? String, !token.isEmpty else {
            Diagnostics.shared.record(.warning, "files", "alist login code=\(answer?["code"] ?? "-") \(answer?["message"] ?? "")")
            throw server.signInRefused
        }
        return token
    }
}
