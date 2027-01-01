import Foundation
import Observation

/// What fills the Music page's shelves, as one source fills Watch Now: one music catalog, one source marked music, or one
/// music extension. The listener switches it as Watch Now's source is switched; search still asks every music source.
public enum MusicHomeSource: Hashable, Sendable, Identifiable {
    case catalog(MusicPlatform)
    /// A source marked music, by `SourceMediaKinds.id`.
    case spider(String)
    /// A music extension, by its ID.
    case ext(String)

    /// The choice, in standard defaults. No dot in it: iOS 17 redraws on a change (`StoredSetting`).
    public static let key = "musicHomeSource"
    /// QQ Music's charts, playlists and new albums until the listener chooses another.
    public static let standard = MusicHomeSource.catalog(.qq)
    /// The catalogs with charts and playlists of their own to browse.
    public static let catalogs: [MusicPlatform] = [.qq, .netease]

    public var id: String {
        switch self {
        case .catalog(let platform): "catalog:" + platform.rawValue
        case .spider(let id): "spider:" + id
        case .ext(let id): "ext:" + id
        }
    }

    public init?(id: String) {
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let rest = String(id[id.index(after: colon)...])
        switch id[..<colon] {
        case "catalog":
            guard let platform = MusicPlatform(rawValue: rest), Self.catalogs.contains(platform) else { return nil }
            self = .catalog(platform)
        case "spider": self = .spider(rest)
        case "ext": self = .ext(rest)
        default: return nil
        }
    }

    /// The source behind a TVBox site the listener marked music.
    public static func spider(_ site: Site, origin: URL) -> MusicHomeSource { .spider(SourceMediaKinds.id(site, origin: origin)) }

    public var platform: MusicPlatform {
        switch self {
        case .catalog(let platform): platform
        case .spider: .spider
        case .ext: .ext
        }
    }

    public var name: String {
        switch self {
        case .catalog(let platform): platform.name
        case .spider(let id): MusicSpiders.shared.item(id)?.name ?? L10n.text("Spider Sources")
        case .ext(let id): MusicExtensionLibrary.shared.item(id)?.name ?? L10n.text("Music Extensions")
        }
    }

    /// Still there to show: a source unmarked or an extension removed or turned off is not.
    public var isAvailable: Bool {
        switch self {
        case .catalog(let platform): Self.catalogs.contains(platform)
        case .spider(let id): MusicSpiders.shared.item(id) != nil
        case .ext(let id): MusicExtensionLibrary.shared.item(id).map { $0.enabled && $0.has("getConfig") } ?? false
        }
    }

    /// The stored choice, or QQ Music's when it is gone.
    public static func chosen(_ id: String) -> MusicHomeSource {
        MusicHomeSource(id: id).flatMap { $0.isAvailable ? $0 : nil } ?? standard
    }

    /// The sources whose lists follow the chosen one's on the Music page (#7816), one ID a line. None until picked.
    public static let extraKey = "musicHomeExtraSources"
    /// Each one asks its source and adds a page of shelves, so a few at most.
    public static let extraLimit = 3

    /// The saved ones there are, in the order they were picked, without the chosen source.
    public static func extras(_ saved: String, besides chosen: MusicHomeSource) -> [MusicHomeSource] {
        var seen: Set<MusicHomeSource> = [chosen]
        return Array(saved.split(separator: "\n").compactMap { MusicHomeSource(id: String($0)) }
            .filter { $0.isAvailable && seen.insert($0).inserted }.prefix(extraLimit))
    }

    /// `saved` with `source` added at the end, or taken out. At the limit nothing more is added.
    public static func togglingExtra(_ source: MusicHomeSource, in saved: String, besides chosen: MusicHomeSource) -> String {
        var extras = extras(saved, besides: chosen)
        if let index = extras.firstIndex(of: source) {
            extras.remove(at: index)
        } else if source != chosen, extras.count < extraLimit {
            extras.append(source)
        }
        return extras.map(\.id).joined(separator: "\n")
    }

    /// Every source with a home to show: the catalogs, the sources marked music in Play Order's order (#6891), then the
    /// enabled extensions with charts or playlists.
    public static var available: [MusicHomeSource] {
        catalogs.map { .catalog($0) } + MusicSearchOrder.providers(in: .current).compactMap(\.spiderID).map { .spider($0) }
            + MusicExtensionLibrary.shared.enabled.filter { $0.has("getConfig") }.map { .ext($0.id) }
    }
}

/// One home source's shelves, and its own search for its page.
public struct MusicHomeFeed: MusicBrowseSource {
    public let source: MusicHomeSource
    let transport: MusicTransport

    public init(_ source: MusicHomeSource, transport: MusicTransport = URLSessionMusicTransport()) {
        self.source = source; self.transport = transport
    }

    public var platform: MusicPlatform { source.platform }

    public func browseSections() async throws -> [MusicBrowseSection] {
        let sections: [MusicBrowseSection]
        switch source {
        case .catalog(.netease): sections = try await NeteaseMusicCatalog(transport: transport).browseSections()
        case .catalog: sections = try await QQMusicCatalog(transport: transport).browseSections()
        case .spider(let id):
            guard let spider = MusicSpiders.shared.item(id) else { throw MusicProviderError.noResource }
            sections = try await MusicSpiderCatalog().sections(spider, named: false)
        case .ext(let id):
            guard let item = MusicExtensionLibrary.shared.item(id) else { throw MusicProviderError.noResource }
            sections = try await MusicExtensionCatalog().sections(item, named: false)
        }
        if sections.isEmpty { throw MusicProviderError.noResource }
        return sections
    }

    /// The source's songs for `query`, first page.
    public func search(_ query: String) async throws -> [MusicTrack] {
        switch source {
        case .catalog(.netease): return try await NeteaseMusicCatalog(transport: transport).search(query, page: 1)
        case .catalog: return try await QQMusicCatalog(transport: transport).search(query, page: 1)
        case .spider(let id):
            guard let spider = MusicSpiders.shared.item(id) else { throw MusicProviderError.noResource }
            return try await MusicSpiderCatalog.songs(spider, query: query)
        case .ext(let id):
            guard let item = MusicExtensionLibrary.shared.item(id) else { throw MusicProviderError.noResource }
            return try await MusicExtensionCatalog().songs(item, query: query)
        }
    }
}

/// The Music page's homes, a model for each source, kept for the session: switching back shows the shelves at once. What
/// they show is kept on the device too, for the next launch (#2121).
@MainActor @Observable public final class MusicHomes {
    /// Changes when the sources a home can come from change: a source marked or unmarked, an extension added or turned off.
    public private(set) var revision = 0
    @ObservationIgnored private var models: [String: MusicBrowseModel] = [:]

    /// When each kind of source last changed. On the device, as the kept shelves are: the app can quit before a changed
    /// source's new shelves were fetched, and the old ones must not pass for fresh at the next launch.
    nonisolated static let changedKey = "musicHomeSourcesChanged"
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func changedAt(_ platform: MusicPlatform) -> Date? {
        (defaults.dictionary(forKey: Self.changedKey)?[platform.rawValue] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// By profile, as extensions and marked sources are its own, and by language, as the shelves' names are. A marked
    /// source's ID holds its subscription's address, so it goes in hashed.
    static func key(_ source: MusicHomeSource) -> String {
        AnswerCache.key("musicHome", Profiles.shared.currentID, PluginChecksum.sha256(Data(source.id.utf8)), TMDBMatch.language)
    }

    public func model(_ source: MusicHomeSource) -> MusicBrowseModel {
        if let model = models[source.id] { return model }
        let model = MusicBrowseModel(sources: [MusicHomeFeed(source)], keptAs: Self.key(source), changedAt: changedAt(source.platform))
        models[source.id] = model
        return model
    }

    /// `platform`'s sources changed: their homes load again when next shown.
    public func sourcesChanged(_ platform: MusicPlatform) {
        models = models.filter { MusicHomeSource(id: $0.key)?.platform != platform }
        var changes = defaults.dictionary(forKey: Self.changedKey) ?? [:]
        changes[platform.rawValue] = Date().timeIntervalSince1970
        defaults.set(changes, forKey: Self.changedKey)
        revision += 1
    }
}
