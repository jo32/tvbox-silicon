import Foundation

/// Optional community lyrics. An empty mirror uses AMLL and its official repository; a mirror receives only catalog IDs.
public struct MusicOnlineTTMLSettings: Equatable, Sendable {
    public static let enabledKey = "musicOnlineTTMLEnabled"
    public static let mirrorTemplateKey = "musicOnlineTTMLMirrorTemplate"
    public var enabled: Bool
    public var mirrorTemplate: String

    public init(enabled: Bool = false, mirrorTemplate: String = "") {
        self.enabled = enabled
        self.mirrorTemplate = mirrorTemplate
    }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(enabled: defaults.bool(forKey: enabledKey), mirrorTemplate: defaults.string(forKey: mirrorTemplateKey) ?? "")
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(template, forKey: Self.mirrorTemplateKey)
    }

    /// `%s` is the catalog song ID; `%p` is `ncm-lyrics` or `qq-lyrics`.
    public static func isValidMirrorTemplate(_ value: String) -> Bool {
        let template = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { return true }
        guard template.utf8.count <= 2_048, template.contains("%s") else { return false }
        let sample = template.replacingOccurrences(of: "%s", with: "123")
            .replacingOccurrences(of: "%p", with: "ncm-lyrics")
        guard sample.removingPercentEncoding != nil,
              let url = URLComponents(string: sample), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.url != nil else { return false }
        return true
    }

    fileprivate var template: String { mirrorTemplate.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A small in-memory cache. Stale successful lyrics remain available when the service is temporarily down.
public actor MusicOnlineTTMLCache {
    public static let shared = MusicOnlineTTMLCache()
    private static let maximumEntries = 128
    private static let maximumBytes = 8 * 1_024 * 1_024
    private struct Entry {
        // Keep encoded bytes, rather than thousands of retained word/string objects, within the cache budget.
        var payload: Data?
        var expires: Date
        var access: UInt64
        var bytes: Int
    }
    fileprivate struct Value: Sendable {
        var lyrics: MusicLyrics?
        var fresh: Bool
    }
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private var bytes = 0

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    fileprivate func value(for key: String) -> Value? {
        guard var entry = entries[key] else { return nil }
        sequence &+= 1
        entry.access = sequence
        entries[key] = entry
        return Value(lyrics: entry.payload.flatMap { try? JSONDecoder().decode(MusicLyrics.self, from: $0) },
                     fresh: entry.expires > now())
    }

    fileprivate func store(_ lyrics: MusicLyrics?, for key: String) {
        let payload = lyrics.flatMap { try? JSONEncoder().encode($0) }
        guard lyrics == nil || payload != nil else { return }
        let cost = key.utf8.count + (payload?.count ?? 0) + 128
        if let old = entries.removeValue(forKey: key) { bytes -= old.bytes }
        guard cost <= Self.maximumBytes else { return }
        sequence &+= 1
        entries[key] = Entry(payload: payload, expires: now().addingTimeInterval(lyrics == nil ? 3_600 : 7 * 86_400),
                             access: sequence, bytes: cost)
        bytes += cost
        while entries.count > Self.maximumEntries || bytes > Self.maximumBytes {
            guard let oldest = entries.min(by: { $0.value.access < $1.value.access })?.key,
                  let removed = entries.removeValue(forKey: oldest) else { break }
            bytes -= removed.bytes
        }
    }
}

/// Loads word-timed TTML by catalog ID, then by strict recording metadata when using the official API.
public struct MusicOnlineTTMLSource: Sendable {
    private static let api = "https://api.amll.dev/v1/lyrics"
    private static let repository = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main"
    private static let jsonLimit = 2 * 1_024 * 1_024
    private static let ttmlLimit = 1_024 * 1_024
    private let settings: MusicOnlineTTMLSettings
    private let transport: any MusicTransport
    private let cache: MusicOnlineTTMLCache

    public init(settings: MusicOnlineTTMLSettings, transport: any MusicTransport = URLSessionMusicTransport(),
                cache: MusicOnlineTTMLCache = .shared) {
        self.settings = settings; self.transport = transport; self.cache = cache
    }

    public func lyrics(for track: MusicTrack, playing platform: MusicPlatform?) async -> MusicLyrics? {
        guard settings.enabled, !Task.isCancelled,
              MusicOnlineTTMLSettings.isValidMirrorTemplate(settings.template) else { return nil }
        let key = cacheKey(track, platform: platform)
        let cached = await cache.value(for: key)
        guard !Task.isCancelled else { return nil }
        if let cached, cached.fresh { return cached.lyrics }
        let result: Result
        do {
            result = try await MusicHTTP.withTimeout(8) { try await self.lookup(track, platform: platform) }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            return cached?.lyrics
        }
        guard !Task.isCancelled else { return nil }
        switch result {
        case .found(let lyrics):
            await cache.store(lyrics, for: key)
            return Task.isCancelled ? nil : lyrics
        case .missing:
            await cache.store(nil, for: key)
            return nil
        case .unavailable:
            return Task.isCancelled ? nil : cached?.lyrics
        }
    }

    private enum Result: Sendable { case found(MusicLyrics), missing, unavailable }

    private func lookup(_ track: MusicTrack, platform: MusicPlatform?) async throws -> Result {
        let order: [MusicPlatform] = platform == .qq ? [.qq, .netease] : [.netease, .qq]
        var unavailable = false
        for catalog in order {
            try Task.checkCancellation()
            var ids = track.ids[catalog].map { [$0] } ?? []
            if catalog == .qq {
                var numericID = track.qqSongID.flatMap { Int64($0).map({ $0 > 0 }) == true ? $0 : nil }
                // The documented QQ repository uses numeric song IDs. Resolve an older saved MID
                // before slow service misses consume the budget needed to reach that file.
                if settings.template.isEmpty, numericID == nil, let mid = ids.first,
                   !mid.isEmpty, mid.utf8.count <= 512, Int64(mid) == nil {
                    do { numericID = try await qqSongID(for: mid) }
                    catch {
                        try Task.checkCancellation()
                        if error is CancellationError { throw error }
                        unavailable = true
                    }
                }
                if let numericID, !ids.contains(numericID) {
                    if settings.template.isEmpty { ids.insert(numericID, at: 0) }
                    else { ids.append(numericID) }
                }
            }
            for id in ids {
                try Task.checkCancellation()
                guard !id.isEmpty, id.utf8.count <= 512 else { continue }
                let result = try await catalogLyrics(songID: id, platform: catalog)
                switch result {
                case .found: return result
                case .unavailable: unavailable = true
                case .missing: break
                }
            }
        }
        try Task.checkCancellation()
        // Custom mirrors must not silently leak metadata to a different service.
        if settings.template.isEmpty, canSearch(track) {
            let result = try await search(track, platform: platform)
            switch result {
            case .found: return result
            case .unavailable: unavailable = true
            case .missing: break
            }
        }
        return unavailable ? .unavailable : .missing
    }

    private func catalogLyrics(songID: String, platform: MusicPlatform) async throws -> Result {
        guard let url = url(songID: songID, platform: platform) else { return .missing }
        let service = try await get(url, platform: platform, json: settings.template.isEmpty)
        if case .found = service { return service }
        try Task.checkCancellation()
        // The repository is the documented catalog-ID lookup. It also works when the API is
        // unavailable or its index has not caught up with a newly merged TTML document.
        guard settings.template.isEmpty, let repositoryURL = repositoryURL(songID: songID, platform: platform) else {
            return service
        }
        let repository = try await get(repositoryURL, platform: platform, json: false)
        if case .found = repository { return repository }
        // A failure at either upstream must not overwrite stale, successfully cached lyrics.
        if case .unavailable = service { return .unavailable }
        return repository
    }

    private func repositoryURL(songID: String, platform: MusicPlatform) -> URL? {
        // Both repository folders use positive numeric catalog IDs, never QQ MIDs or URL paths.
        guard !songID.isEmpty, songID.utf8.allSatisfy({ (48...57).contains($0) }),
              Int64(songID).map({ $0 > 0 }) == true else { return nil }
        let directory = platform == .netease ? "ncm-lyrics" : "qq-lyrics"
        return URL(string: "\(Self.repository)/\(directory)/\(songID).ttml")
    }

    private func qqSongID(for mid: String) async throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [
            "songinfo": ["module": "music.pf_song_detail_svr", "method": "get_song_detail_yqq",
                         "param": ["song_mid": mid]],
        ])
        let url = MusicHTTP.url("https://u.y.qq.com/cgi-bin/musicu.fcg", [("data", String(decoding: data, as: UTF8.self))])
        let request = MusicHTTP.request(url, timeout: 2, headers: ["Referer": "https://y.qq.com/"])
        let response = try await MusicHTTP.withTimeout(2) { try await transport.send(request, limit: Self.jsonLimit + 1) }
        try Task.checkCancellation()
        guard (200..<300).contains(response.status), !response.truncated, response.body.count <= Self.jsonLimit,
              let json = try? JSONDecoder().decode(JSONValue.self, from: response.body),
              json["code"]?.int == 0, json[path: "songinfo", "code"]?.int == 0,
              let song = json[path: "songinfo", "data", "track_info"], song["mid"]?.string == mid,
              let id = song["id"]?.int, id > 0 else {
            throw MusicProviderError.invalidResponse("QQ song details did not identify the requested MID")
        }
        return String(id)
    }

    private func url(songID: String, platform: MusicPlatform) -> URL? {
        if settings.template.isEmpty {
            return MusicHTTP.url(Self.api + "/get", [(platform == .netease ? "ncmMusicId" : "qqMusicId", songID)])
        }
        // Encode an ID as one URL component even if a malformed catalog supplied slashes or query delimiters.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let id = songID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: settings.template.replacingOccurrences(of: "%s", with: id)
            .replacingOccurrences(of: "%p", with: platform == .netease ? "ncm-lyrics" : "qq-lyrics"))
    }

    private func get(_ url: URL, platform: MusicPlatform, json: Bool) async throws -> Result {
        let response: MusicHTTPResponse
        do {
            // Reserve repository time even when an old QQ MID first needs a two-second resolution.
            let timeout: TimeInterval = settings.template.isEmpty ? (json ? 2 : 3) : 8
            response = try await MusicHTTP.withTimeout(timeout) {
                try await transport.send(MusicHTTP.request(url, timeout: timeout),
                                         limit: (json ? Self.jsonLimit : Self.ttmlLimit) + 1)
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return .unavailable
        }
        try Task.checkCancellation()
        if response.status == 404 || response.status == 400 || response.status == 204 { return .missing }
        guard (200..<300).contains(response.status), !response.truncated,
              response.body.count <= (json ? Self.jsonLimit : Self.ttmlLimit) else { return .unavailable }
        let text: String
        if json {
            guard let envelope = try? JSONDecoder().decode(LyricsEnvelope.self, from: response.body) else { return .unavailable }
            if envelope.status == 404 || envelope.status == 400 { return .missing }
            guard envelope.status == nil || envelope.status == 200 else { return .unavailable }
            guard let lyrics = envelope.data?.lyrics, !lyrics.isEmpty else { return .missing }
            text = lyrics
        } else {
            guard let decoded = String(data: response.body, encoding: .utf8) else { return .unavailable }
            text = decoded
        }
        // A damaged document is a temporary provider failure, not proof that this song has no words.
        guard text.utf8.count <= Self.ttmlLimit,
              var lyrics = MusicLyrics.parseTTML(text, platform: platform) else { return .unavailable }
        guard lyrics.synced, lyrics.lines.contains(where: { !($0.words?.isEmpty ?? true) }) else { return .missing }
        lyrics.sourceName = "AMLL TTML DB"
        return .found(lyrics)
    }

    private func canSearch(_ track: MusicTrack) -> Bool {
        !MusicMatching.normalize(track.title).isEmpty && !track.artists.isEmpty
            && track.artists.allSatisfy { !MusicMatching.normalize($0).isEmpty }
            && track.album.map { !MusicMatching.normalize($0).isEmpty } == true
    }

    private func search(_ track: MusicTrack, platform: MusicPlatform?) async throws -> Result {
        let request = MusicHTTP.request(MusicHTTP.url(Self.api + "/search", [("musicName", track.title), ("pageSize", "50")]), timeout: 8)
        let response: MusicHTTPResponse
        do { response = try await transport.send(request, limit: Self.jsonLimit + 1) }
        catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return .unavailable
        }
        try Task.checkCancellation()
        if response.status == 404 { return .missing }
        guard (200..<300).contains(response.status), !response.truncated, response.body.count <= Self.jsonLimit,
              let envelope = try? JSONDecoder().decode(SearchEnvelope.self, from: response.body),
              envelope.status == nil || envelope.status == 200,
              let data = envelope.data else { return .unavailable }
        // Uniqueness on an incomplete page cannot establish recording identity. Keep the lookup bounded
        // instead of guessing that a second, equally good recording is absent from the remaining pages.
        guard data.complete else { return .missing }
        let matches = data.items.filter { $0.matches(track) }
        // Two database records fitting the same metadata still need a catalog ID to disambiguate safely.
        let distinct = Dictionary(grouping: matches, by: \.id)
        guard distinct.count == 1, let match = distinct.values.first?.first else { return .missing }
        let matchedPlatform: MusicPlatform
        if platform == .qq, !match.qqMusicIds.isEmpty { matchedPlatform = .qq }
        else if !match.ncmMusicIds.isEmpty { matchedPlatform = .netease }
        else if !match.qqMusicIds.isEmpty { matchedPlatform = .qq }
        else { matchedPlatform = .ext }
        return try await get(MusicHTTP.url(Self.api + "/get", [("id", match.id)]), platform: matchedPlatform, json: true)
    }

    private func cacheKey(_ track: MusicTrack, platform: MusicPlatform?) -> String {
        let ids = track.ids.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { [$0.key.rawValue, $0.value] }
        let values = [settings.template.isEmpty ? Self.api + "|repository-v1" : settings.template, platform?.rawValue ?? "", track.title,
                      track.album ?? "", track.tags.sorted().map(\.rawValue).joined(separator: ","), String(track.artists.count)]
            + track.artists.sorted() + [String(ids.count)] + ids + [track.qqSongID ?? ""]
        return values.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private struct LyricsEnvelope: Decodable {
        var status: Int?
        var data: LyricsData?
    }
    private struct LyricsData: Decodable { var lyrics: String? }
    private struct SearchEnvelope: Decodable {
        var status: Int?
        var data: SearchData?
    }
    private struct SearchData: Decodable {
        var items: [SearchItem]
        var pagination: Pagination?
        var complete: Bool {
            guard items.count <= 50 else { return false }
            if let pagination {
                if pagination.hasMore == true || pagination.hasNext == true || pagination.hasNextPage == true { return false }
                if let total = pagination.total, total != items.count { return false }
                if let page = pagination.page, page != 1 { return false }
                if let pages = pagination.totalPages, pages > 1 { return false }
                if pagination.hasMore == false || pagination.hasNext == false || pagination.hasNextPage == false
                    || pagination.total == items.count { return true }
            }
            // Without an explicit completeness marker, a full page may hide more results.
            return items.count < 50
        }
    }
    private struct Pagination: Decodable {
        var hasMore: Bool?
        var hasNext: Bool?
        var hasNextPage: Bool?
        var total: Int?
        var page: Int?
        var totalPages: Int?
    }
    private struct SearchItem: Decodable {
        var id: String
        var musicNames: [String]
        var artistNames: [String]
        var albumNames: [String]
        var ncmMusicIds: [String]
        var qqMusicIds: [String]
        private enum CodingKeys: String, CodingKey { case id, musicNames, artistNames, albumNames, ncmMusicIds, qqMusicIds }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(Identifier.self, forKey: .id).value
            musicNames = try container.decodeIfPresent([String].self, forKey: .musicNames) ?? []
            artistNames = try container.decodeIfPresent([String].self, forKey: .artistNames) ?? []
            albumNames = try container.decodeIfPresent([String].self, forKey: .albumNames) ?? []
            ncmMusicIds = try container.decodeIfPresent([Identifier].self, forKey: .ncmMusicIds)?.map(\.value) ?? []
            qqMusicIds = try container.decodeIfPresent([Identifier].self, forKey: .qqMusicIds)?.map(\.value) ?? []
        }

        func matches(_ track: MusicTrack) -> Bool {
            guard !id.isEmpty,
                  musicNames.contains(where: { MusicMatching.normalize($0) == MusicMatching.normalize(track.title)
                      && MusicMatching.tags(in: $0) == track.tags }),
                  let album = track.album.map(MusicMatching.normalize), !album.isEmpty,
                  albumNames.contains(where: { MusicMatching.normalize($0) == album }) else { return false }
            let artists = Set(artistNames.map(MusicMatching.normalize))
            return !track.artists.isEmpty && track.artists.allSatisfy { artists.contains(MusicMatching.normalize($0)) }
        }
    }
    private struct Identifier: Decodable {
        var value: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) { value = string }
            else { value = String(try container.decode(Int64.self)) }
        }
    }
}
