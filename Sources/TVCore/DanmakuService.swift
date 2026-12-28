import Foundation

/// Platform identifiers used by Dandanplay-compatible services and the shared settings UI.
public enum DanmakuProvider: String, CaseIterable, Sendable {
    case automatic = ""
    case iqiyi, tencent, bilibili, youku, imgo, migu, dandan

    public var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .iqiyi: L10n.text("iQIYI")
        case .tencent: L10n.text("Tencent Video")
        case .bilibili: L10n.text("Bilibili")
        case .youku: L10n.text("Youku")
        case .imgo: L10n.text("Mango TV")
        case .migu: L10n.text("Migu")
        case .dandan: L10n.text("Dandanplay")
        }
    }

    /// Recognize service identifiers and display tags without depending on the UI language.
    public init(source: String) {
        let key = CatalogDanmakuMatcher.normalized(source)
        self = Self.allCases.first { $0 != .automatic && $0.aliases.contains(key) } ?? .automatic
    }
    var aliases: [String] {
        switch self {
        case .automatic: []
        case .iqiyi: ["iqiyi", "qiyi", "爱奇艺"]
        case .tencent: ["tencent", "qq", "腾讯", "腾讯视频", "tencentvideo"]
        case .bilibili: ["bilibili", "哔哩哔哩", "b站"]
        case .youku: ["youku", "优酷"]
        case .imgo: ["imgo", "mgtv", "mango", "mangotv", "芒果", "芒果tv"]
        case .migu: ["migu", "咪咕", "咪咕视频"]
        case .dandan: ["dandan", "dandanplay", "弹弹play"]
        }
    }
}

/// Preferences shared by automatic matching and manual selection. No playback credentials belong here.
public enum DanmakuService {
    public static let serverKey = "danmakuServer"
    public static let automaticKey = "danmakuAutoMatch"
    public static let preferredSourceKey = "danmakuPreferredSource"
     public static let titleMatchingModeKey = "danmakuTitleMatchingMode"
    /// With the official server: whether iQIYI and Tencent Video episode pages are looked up and sent to dmku.
    public static let officialLookupKey = "danmakuOfficialLookup"
    public static var officialLookupNote: String {
        L10n.text("Finds the episode on iQIYI and Tencent Video by its title and reads its comments from the platform itself. Only when that has none is the public episode page sent to dmku or danmu.zxz.ee, and the title to Dandanplay last. Stream URLs and playback headers are never sent.")
    }
        public static func titleMatchingMode(defaults: UserDefaults = .standard) -> DanmakuTitleMatchingMode {
            DanmakuTitleMatchingMode(rawValue: defaults.string(forKey: titleMatchingModeKey) ?? "") ?? .smart
        }

        public static let changed = Notification.Name("DanmakuService.changed")

    public static func server(defaults: UserDefaults = .standard) -> String {
        let address = defaults.string(forKey: serverKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return address.isEmpty ? CatalogDanmakuClient.defaultServer : address
    }
    /// The danmaku servers automatic matching asks in order, until one has comments (#1408). The official address
    /// stands for the built-in services (Dandanplay, then official episode pages through dmku). Before the list there
    /// was one address (`serverKey`): it is the list's only entry until another is added, so nothing changes by itself.
    public static let serversKey = "danmakuServers"
    public static func servers(defaults: UserDefaults = .standard) -> [String] {
        var seen = Set<String>()
        let saved = (defaults.stringArray(forKey: serversKey) ?? []).compactMap(canonical).filter { seen.insert($0).inserted }
        return saved.isEmpty ? [canonical(server(defaults: defaults)) ?? CatalogDanmakuClient.defaultServer] : saved
    }
    /// Saves the list in order. `serverKey` keeps its first entry, for what reads one address. A name given to a server
    /// that is no longer listed goes with it (#5546).
    public static func save(servers list: [String], defaults: UserDefaults = .standard) throws {
        var seen = Set<String>()
        let addresses = try list.map { try CatalogDanmakuClient(address: $0.trimmingCharacters(in: .whitespacesAndNewlines)).server.absoluteString }
            .filter { seen.insert($0).inserted }
        let saved = addresses.isEmpty ? [CatalogDanmakuClient.defaultServer] : addresses
        defaults.set(saved, forKey: serversKey)
        defaults.set(saved[0], forKey: serverKey)
        keepNames(of: saved, defaults: defaults)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    public static func move(_ address: String, to index: Int, defaults: UserDefaults = .standard) throws {
        var list = servers(defaults: defaults)
        guard let from = list.firstIndex(of: address) else { return }
        list.remove(at: from); list.insert(address, at: min(max(index, 0), list.count))
        try save(servers: list, defaults: defaults)
    }
    /// A drag in the list (#5546): the rows at `source` land before the row that was at `destination`, as a list's move
    /// reports it, so one drag does what several Move Up taps did. Offsets outside the list are ignored.
    public static func move(fromOffsets source: IndexSet, toOffset destination: Int, defaults: UserDefaults = .standard) throws {
        let list = servers(defaults: defaults), next = RowOrder.move(list, fromOffsets: source, toOffset: destination)
        guard next != list else { return }
        try save(servers: next, defaults: defaults)
    }

    /// Names the viewer gave servers (#5546), by saved address: a name to tell two servers on one host apart, or one
    /// whose address is only a token. Saved only on this device, beside the addresses.
    public static let namesKey = "danmakuServerNames"
    /// The longest name kept, in characters: a server's row shows it on one line.
    public static let nameLimit = 40
    public static func names(defaults: UserDefaults = .standard) -> [String: String] {
        let saved = defaults.dictionary(forKey: namesKey) ?? [:]
        var given: [String: String] = [:]
        for (address, value) in saved {
            guard let key = canonical(address), let cleaned = (value as? String).map(cleanName), !cleaned.isEmpty else { continue }
            given[key] = cleaned
        }
        return given
    }
    /// The name given to a server, or nil when it has none.
    public static func name(for address: String, defaults: UserDefaults = .standard) -> String? {
        canonical(address).flatMap { names(defaults: defaults)[$0] }
    }
    /// Names a listed server; an empty name, or only spaces, takes its name away so the row shows its host again.
    /// Line breaks become spaces and the name is cut to `nameLimit` characters. An address not in the list is left alone.
    public static func rename(_ address: String, to name: String, defaults: UserDefaults = .standard) {
        guard let key = canonical(address), servers(defaults: defaults).contains(key) else { return }
        var given = names(defaults: defaults)
        let cleaned = cleanName(name)
        guard given[key] != (cleaned.isEmpty ? nil : cleaned) else { return }
        given[key] = cleaned.isEmpty ? nil : cleaned
        write(given, defaults: defaults)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    /// Names as they are kept: one line, no spaces around it, at most `nameLimit` characters.
    static func cleanName(_ name: String) -> String {
        let line = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(line.prefix(nameLimit)).trimmingCharacters(in: .whitespaces)
    }
    /// Keeps the names of the servers still listed.
    static func keepNames(of list: [String], defaults: UserDefaults) {
        guard defaults.object(forKey: namesKey) != nil else { return }
        let listed = Set(list), given = names(defaults: defaults)
        let kept = given.filter { listed.contains($0.key) }
        if kept != given || (defaults.dictionary(forKey: namesKey)?.count ?? 0) != kept.count { write(kept, defaults: defaults) }
    }
    private static func write(_ given: [String: String], defaults: UserDefaults) {
        if given.isEmpty { defaults.removeObject(forKey: namesKey) } else { defaults.set(given, forKey: namesKey) }
    }
    /// Removing the last one leaves the built-in services.
    public static func remove(_ address: String, defaults: UserDefaults = .standard) throws {
        try save(servers: servers(defaults: defaults).filter { $0 != address }, defaults: defaults)
    }
    public static var serversNote: String {
        L10n.text("Servers are asked in order until one has comments. Add a Dandanplay-compatible server, such as a self-hosted danmu_api, by its root or an API prefix ending in /api/v2; a token in the path is supported. A server is saved without a forced test; use Test on it whenever you like. Official episode pages from the source are sent to servers you add, to fetch their comments. Addresses are saved only on this device.")
    }
    /// Validates and normalizes an address locally, without contacting the server (#4492). A self-hosted server may
    /// need a cold start or answer several platforms slowly on its first request, so adding it must not hang on a
    /// probe that would time out. Returns the address as it is saved; callers can `check` it later, on demand.
    public static func normalized(_ address: String) throws -> String {
        try CatalogDanmakuClient(address: address.trimmingCharacters(in: .whitespacesAndNewlines)).server.absoluteString
    }
    /// Asks a server to answer a title search as Dandanplay does. The official one isn't asked (its requests are few
    /// and shared by every install). Called only by the manual Test action, never while adding (#4492).
    public static func check(_ address: String, transport: DanmakuHTTP? = nil) async throws -> String {
        let client = try CatalogDanmakuClient(address: address.trimmingCharacters(in: .whitespacesAndNewlines), transport: transport)
        if client.server.absoluteString != CatalogDanmakuClient.defaultServer { try await client.check() }
        return client.server.absoluteString
    }
    /// A server's name on screen: the name the viewer gave it (#5546), else the built-in services by name, another by its
    /// host. A token in its path isn't shown.
    public static func title(for address: String, defaults: UserDefaults = .standard) -> String {
        name(for: address, defaults: defaults) ?? host(for: address)
    }
    /// What a server's row shows without a name: the built-in services by name, another by its host (`host/…` when its
    /// path holds more). The row of a named server shows it under the name, so two on one host can still be told apart.
    public static func host(for address: String) -> String {
        guard let url = canonical(address).flatMap({ URL(string: $0) }) else { return address }
        if url.absoluteString == CatalogDanmakuClient.defaultServer { return L10n.text("Built-in Danmaku Services") }
        let host = (url.host() ?? address) + (url.port.map { ":\($0)" } ?? "")
        return url.path.isEmpty || url.path == "/" ? host : host + "/…"
    }
    static func canonical(_ address: String) -> String? { try? CatalogDanmakuClient(address: address).server.absoluteString }

    /// Whether an address carries a private token in its path. The built-in server has no path; a self-hosted danmu_api
    /// keeps its token there (e.g. `https://host/<token>`), so a backup holding it should be kept private. A path that
    /// is only `/api/v2` is not a token: it is the API suffix a viewer may paste and the client drops.
    public static func carriesToken(_ address: String) -> Bool {
        guard let path = canonical(address).flatMap({ URLComponents(string: $0)?.percentEncodedPath.removingPercentEncoding })
        else { return false }
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return !trimmed.isEmpty && trimmed != "api/v2"
    }
    public static func preferredSource(defaults: UserDefaults = .standard) -> DanmakuProvider {
        DanmakuProvider(rawValue: defaults.string(forKey: preferredSourceKey) ?? "") ?? .automatic
    }
    public static func save(server: String, preferredSource: DanmakuProvider, automatic: Bool,
                            defaults: UserDefaults = .standard) throws {
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = try CatalogDanmakuClient(address: address.isEmpty ? CatalogDanmakuClient.defaultServer : address).server.absoluteString
        // With a list, the address given replaces its first entry, as it replaced the one address before the list.
        if let list = defaults.stringArray(forKey: serversKey), !list.isEmpty, Self.canonical(list[0]) != canonical {
            let next = [canonical] + list.dropFirst().filter { Self.canonical($0) != canonical }
            defaults.set(next, forKey: serversKey)
            keepNames(of: next.compactMap(Self.canonical), defaults: defaults)
        }
        defaults.set(canonical, forKey: serverKey)
        defaults.set(preferredSource.rawValue, forKey: preferredSourceKey)
        defaults.set(automatic, forKey: automaticKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    /// Invalid settings are treated as custom so a bad address cannot activate the default service cascade.
    public static func isCustomServer(_ address: String) -> Bool {
        guard let canonical = try? CatalogDanmakuClient(address: address).server.absoluteString else { return true }
        return canonical != CatalogDanmakuClient.defaultServer
    }
    public static func cacheIdentity(server: String, preferredSource: DanmakuProvider = .automatic) -> String {
        let canonical = (try? CatalogDanmakuClient(address: server).server.absoluteString) ?? server.trimmingCharacters(in: .whitespacesAndNewlines)
        // The address comes from a plugin's configuration; encoding falls back like MediaCache's key id does
        // (#3780) instead of crashing on input the app does not control.
        return String(decoding: (try? JSONEncoder().encode([canonical, preferredSource.rawValue])) ?? Data(), as: UTF8.self)
    }
}
