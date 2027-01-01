import Foundation

public enum OfficialVideoPage {
    /// Allow listed, episode-specific public pages only. Strip tracking and credentials.
    public static func validated(_ address: String) -> URL? {
        guard var parts = URLComponents(string: address), ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil, let host = parts.host?.lowercased() else { return nil }
        let patterns: [String: String] = ["www.iqiyi.com": #"^/v_[a-zA-Z0-9]+\.html$"#,
            "v.qq.com": #"^/x/(?:cover/[a-zA-Z0-9]+/[a-zA-Z0-9]+|page/[a-zA-Z0-9]+)\.html$"#,
            "v.youku.com": #"^/v_show/id_[a-zA-Z0-9=]+\.html$"#,
            "www.mgtv.com": #"^/b/[0-9]+/[0-9]+\.html$"#,
            "www.bilibili.com": #"^(?:/bangumi/play/ep[0-9]+|/video/BV[0-9A-Za-z]+)/?$"#]
        guard let pattern = patterns[host], parts.path.range(of: pattern, options: .regularExpression) != nil else { return nil }
        parts.scheme = "https"; parts.host = host; parts.query = nil; parts.fragment = nil
        return parts.url
    }
}

public struct DanmakuTrack: Codable, Hashable, Sendable {
    public let number: Int?
    public let title: String
    public let page: URL?
    public let id: String?
    public let source: String?
    public init(number: Int?, title: String, page: URL? = nil, id: String? = nil, source: String? = nil) {
        self.number = number; self.title = title; self.page = page; self.id = id; self.source = source
    }
}
public struct DanmakuMapping: Codable, Sendable {
    public let provider: String
    public let title: String
    public let year: String?
    public let tracks: [DanmakuTrack]
    /// Catalog identity retained for refreshing a manual selection when its episode IDs expire.
    public let animeID: String?
    public let source: String?
    /// How the official catalogs were read when this was saved (`OfficialDanmakuCatalog.revision`): one read another way
    /// is looked up again instead of keeping its wrong episode numbers for a month.
    public let revision: Int?
    public init(provider: String, title: String, year: String?, tracks: [DanmakuTrack], animeID: String? = nil, source: String? = nil, revision: Int? = nil) {
        self.provider = provider; self.title = title; self.year = year; self.tracks = tracks
        self.animeID = animeID; self.source = source; self.revision = revision
    }
    public func track(for context: PlaybackHistoryContext, matchingMode: DanmakuTitleMatchingMode = DanmakuService.titleMatchingMode()) -> DanmakuTrack? {
        let work = CatalogDanmakuAnime(id: animeID ?? "mapping", title: title, source: source ?? provider, year: year)
        guard CatalogDanmakuMatcher.anime(title: context.videoName, year: context.year, matchingMode: matchingMode, in: [work]) != nil else { return nil }
        // Official catalogs already provide authoritative episode numbers.
        if animeID == nil, source == nil {
            if let number = CatalogDanmakuMatcher.explicitEpisodeNumber(context.episodeName) {
                // A variety show's parts and other cuts share an episode's number ("第11期下", "第11期加更", #9937): the one
                // the name gives, never another's comments.
                let name = context.episodeName
                let part = CatalogDanmakuMatcher.episodeQualifier(name), cut = CatalogDanmakuMatcher.episodeCut(name)
                let matches = tracks.filter { track in
                    guard track.number == number, CatalogDanmakuMatcher.episodeCut(track.title) == cut else { return false }
                    let other = CatalogDanmakuMatcher.episodeQualifier(track.title)
                    return part.isEmpty || other.isEmpty || other == part
                }
                let exact = matches.count > 1 ? matches.filter { CatalogDanmakuMatcher.episodeQualifier($0.title) == part } : matches
                return exact.count == 1 ? exact.first : nil
            }
            let movies = CatalogDanmakuMatcher.movieTitles
            return tracks.count == 1 && movies.contains(CatalogDanmakuMatcher.normalized(context.episodeName)) ? tracks.first : nil
        }
        let selectedProvider = DanmakuProvider(source: source ?? provider)
        let episodes = tracks.enumerated().compactMap { index, track -> CatalogDanmakuEpisode? in
            let episode = CatalogDanmakuEpisode(id: String(index), title: track.title, episodeNumber: track.number, source: track.source ?? source ?? provider)
            guard selectedProvider == .automatic || episode.provider == selectedProvider else { return nil }
            return episode
        }
        guard let match = CatalogDanmakuMatcher.episode(name: context.episodeName, seriesTitle: title, in: episodes),
              let index = Int(match.id) else { return nil }
        return tracks[index]
    }
}
public struct AutomaticDanmakuResult: Codable, Sendable {
    public let comments: [CatalogDanmakuComment]
    public let track: String
    public let source: String
    public var cached = false
    public var state: String
    /// The platform's page the comments are of, when known: a comment can be sent back there (`BilibiliDanmakuTarget`).
    public var page: URL?
    public init(comments: [CatalogDanmakuComment], track: String, source: String, cached: Bool = false, state: String, page: URL? = nil) {
        self.comments = comments; self.track = track; self.source = source; self.cached = cached; self.state = state; self.page = page
    }
}

/// Bounded, cancellable requests are injectable for deterministic protocol and cache acceptance.
public struct DanmakuHTTP: Sendable {
    public var send: @Sendable (URLRequest) async throws -> Data
    public init(send: @escaping @Sendable (URLRequest) async throws -> Data = Self.live) { self.send = send }
    public static func live(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.httpBytes(for: request, delegate: request.value(forHTTPHeaderField: "X-AppId") == nil ? nil : DandanplayRedirectPolicy.shared)
        guard let response = response as? HTTPURLResponse else { throw TVError.invalidConfiguration }
        guard (200..<300).contains(response.statusCode) else { throw TVError.http(response.statusCode) }
        guard response.expectedContentLength <= CatalogDanmakuParser.maximumBytes else { throw TVError.invalidConfiguration }
        var data = Data()
        for try await byte in bytes {
            guard data.count < CatalogDanmakuParser.maximumBytes else { throw TVError.invalidConfiguration }
            data.append(byte)
        }
        try Task.checkCancellation(); return data
    }
    func json(_ url: URL, body: Data? = nil, referer: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let body { request.httpMethod = "POST"; request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        // A POST carries its page's origin, as a browser's does: Tencent Video's search answers `ret 20607` without
        // it (#3839, #3841).
        if body != nil, let referer, let page = URL(string: referer), let scheme = page.scheme, let host = page.host() {
            request.setValue("\(scheme)://\(host)", forHTTPHeaderField: "Origin")
        }
        let data = try await send(request)
        guard data.count <= CatalogDanmakuParser.maximumBytes, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TVError.invalidConfiguration }
        return root
    }
}

public struct OfficialDanmakuCatalog: Sendable {
    /// Raised when a catalog's episodes are read differently. 2: a variety show's by the number in their titles.
    public static let revision = 2
    public let http: DanmakuHTTP; public let matchingMode: DanmakuTitleMatchingMode
    public init(http: DanmakuHTTP = .init(), titleMatchingMode: DanmakuTitleMatchingMode = DanmakuService.titleMatchingMode()) { self.http = http; self.matchingMode = titleMatchingMode }
    public func iqiyi(_ context: PlaybackHistoryContext) async throws -> DanmakuMapping? {
        let root = try await http.json(Self.iqiyiSearch(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName)), referer: "https://www.iqiyi.com/")
        if let mapping = Self.parseIQiyi(root, context: context, matchingMode: matchingMode) {
            return await finishIQiyi(mapping, context: context)
        }
        // A source may end a title with its year ("新聊斋2026") where the catalog lists the work without it, and the
        // services' own search finds nothing for the title as written (#11355, #10416): ask again without the year, as
        // the custom-server and Dandanplay searches already do. The matcher still only takes a work of that year.
        guard let dated = CatalogDanmakuMatcher.trailingYear(context.videoName) else { return nil }
        let retry = try await http.json(Self.iqiyiSearch(dated.title), referer: "https://www.iqiyi.com/")
        guard let mapping = Self.parseIQiyi(retry, context: context, matchingMode: matchingMode) else { return nil }
        return await finishIQiyi(mapping, context: context)
    }
    private func finishIQiyi(_ mapping: DanmakuMapping, context: PlaybackHistoryContext) async -> DanmakuMapping {
        // iQIYI lists Mango TV's shows by short titles, without the number of an extra cut ("加更版：…"): Mango's own list has it.
        guard mapping.track(for: context, matchingMode: matchingMode) == nil,
              let page = mapping.tracks.compactMap(\.page).first(where: { $0.host() == "www.mgtv.com" }),
              let listed = try? await mango(page), !listed.isEmpty else { return mapping }
        return DanmakuMapping(provider: mapping.provider, title: mapping.title, year: mapping.year, tracks: listed, revision: Self.revision)
    }
    private static func iqiyiSearch(_ keyword: String) -> URL {
        var url = URLComponents(string: "https://mesh.if.iqiyi.com/portal/lw/search/homePageV3")!
        url.queryItems = ["key": keyword, "current_page": "1", "mode": "1", "source": "input", "pcv": "13.074.22699",
            "version": "13.074.22699", "pageNum": "1", "pageSize": "25", "pu": "", "u": UUID().uuidString,
            "userVip": "0", "vipType": "-1", "osShortName": "win10"].map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }
    /// The whole list of the show an episode page on Mango TV belongs to, up to 200 episodes.
    private func mango(_ page: URL) async throws -> [DanmakuTrack] {
        let video = page.deletingPathExtension().lastPathComponent
        var tracks: [DanmakuTrack] = [], next = 1, pages = 1
        while next <= pages {
            let root = try await http.json(URL(string: "https://pcweb.api.mgtv.com/episode/list?_support=10000000&version=5.5.35&video_id=\(video)&page=\(next)&size=50&allowedRC=1")!,
                                           referer: "https://www.mgtv.com/")
            let data = root["data"] as? [String: Any] ?? [:]
            pages = min(4, (data["total_page"] as? NSNumber)?.intValue ?? 1)
            tracks += Self.mangoTracks(data)
            next += 1
        }
        return tracks
    }
    static func mangoTracks(_ data: [String: Any]) -> [DanmakuTrack] {
        (data["list"] as? [[String: Any]] ?? []).compactMap { row in
            guard let video = row["video_id"] as? String, let clip = row["src_clip_id"] as? String,
                  let page = OfficialVideoPage.validated("https://www.mgtv.com/b/\(clip)/\(video).html") else { return nil }
            let titles = [row["t3"], row["t2"], row["t1"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            guard let named = titles.first(where: { CatalogDanmakuMatcher.explicitEpisodeNumber($0) != nil }) else { return nil }
            return DanmakuTrack(number: CatalogDanmakuMatcher.explicitEpisodeNumber(named), title: named, page: page)
        }
    }
    public static func parseIQiyi(_ root: [String: Any], context: PlaybackHistoryContext, matchingMode: DanmakuTitleMatchingMode = .smart) -> DanmakuMapping? {
        let candidates = iqiyiWorks(root)
        let found = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: .automatic, matchingMode: matchingMode,
            in: candidates.map { $0.anime })
        let matches = found.count > 1 ? likelier(found, among: candidates, context: context) : found
        guard matches.count == 1, let matchedAnime = matches.first else { return nil }
        let matchedCandidates: [CatalogWork] = candidates.filter { candidate in candidate.anime == matchedAnime }
        let bestMatch: CatalogWork? = matchedCandidates.max { lhs, rhs in lhs.tracks.count < rhs.tracks.count }
        guard let match = bestMatch else { return nil }
        let metadata = CatalogDanmakuMatcher.titleMetadata(match.anime.title)
        return DanmakuMapping(provider: "iqiyi", title: match.anime.title, year: match.anime.year ?? metadata.year, tracks: match.tracks, revision: revision)
    }
    typealias CatalogWork = (anime: CatalogDanmakuAnime, tracks: [DanmakuTrack], short: Bool)
    /// Of several works with one title and year, those that can be the one playing: a series of 30 episodes and a
    /// 12-episode short drama are both 新聊斋 (2026), and the series was left without comments (#10465, #10586). The ones that
    /// have the episode; then the series rather than the short drama, unless the video's own source is one of short dramas.
    private static func likelier(_ found: [CatalogDanmakuAnime], among works: [CatalogWork], context: PlaybackHistoryContext) -> [CatalogDanmakuAnime] {
        guard let number = CatalogDanmakuMatcher.requestedEpisodeNumber(context.episodeName) else { return found }
        let having = found.filter { anime in works.contains { $0.anime == anime && $0.tracks.contains { $0.number == number } } }
        guard having.count > 1, !context.sourceName.contains("短剧") else { return having }
        return having.filter { anime in !works.contains { $0.anime == anime && $0.short } }
    }
    /// The works an iQIYI search answers, with their episodes.
    static func iqiyiWorks(_ root: [String: Any]) -> [CatalogWork] {
        let templates = (root["data"] as? [String: Any])?["templates"] as? [[String: Any]] ?? []
        let albums = templates.flatMap { item -> [[String: Any]] in
            if let album = item["albumInfo"] as? [String: Any] { return [album] }
            return item["intentAlbumInfos"] as? [[String: Any]] ?? []
        }
        // Repeated templates for the same album are common; remakes remain ambiguous. Only an album with episodes (or a
        // movie's page) counts: a short clip titled like the show ("狂飙", 片花) has no usable comments (#3839, #3841).
        var seen = Set<String>()
        return albums.enumerated().compactMap { entry -> CatalogWork? in
            let (index, album) = entry
            guard let rawTitle = album["title"] as? String else { return nil }
            // Channels of viewers' clips and trailers: a show's recap in 353 one-minute pieces stood beside the show.
            let channel = album["channel"] as? String ?? ""
            guard !["原创", "片花"].contains(where: channel.hasPrefix) else { return nil }
            let title = HTMLText.plain(rawTitle)
            let stableID: String?
            if let rawID = album["qipuId"], !(rawID is NSNull), !String(describing: rawID).isEmpty {
                stableID = String(describing: rawID)
            } else {
                stableID = (album["pageUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            }
            let tracks = iqiyiTracks(album)
            guard !tracks.isEmpty else { return nil }
            let year = (album["year"] as? [String: Any])?["value"] as? String ?? album["superscript"] as? String
            let id = stableID ?? "iqiyi-result-\(index)"
            let normalizedTitle: String = CatalogDanmakuMatcher.normalized(title)
            let parsedYear: String = CatalogDanmakuMatcher.parseYear(year ?? "") ?? ""
            let trackKeys: [String] = tracks.map { track in
                let page: String = track.page?.absoluteString ?? ""
                let number: String = track.number.map { String($0) } ?? ""
                return number + ":" + page
            }
            let identityParts: [String] = [stableID ?? "", normalizedTitle, parsedYear, trackKeys.joined(separator: ",")]
            let identity: String = identityParts.joined(separator: "|")
            guard seen.insert(identity).inserted else { return nil }
            return (CatalogDanmakuAnime(id: id, title: title, source: "iqiyi", year: year), tracks, channel.hasPrefix("短剧"))
        }
    }
    private static func iqiyiTracks(_ album: [String: Any]) -> [DanmakuTrack] {
        // A variety show's clips, extra cuts and episodes are numbered in one row, so its 11th is rarely 第11期 (#9937):
        // only the number in the title says which episode it is.
        let variety = (album["channel"] as? String ?? "").hasPrefix("综艺")
        let tracks = (album["videos"] as? [[String: Any]] ?? []).compactMap { row -> DanmakuTrack? in
            let label = (row["number"] as? String) ?? (row["number"] as? NSNumber)?.stringValue ?? ""
            guard let number = Int(label), number > 0, let address = row["pageUrl"] as? String,
                  let page = OfficialVideoPage.validated(iqiyiTarget(address)) else { return nil }
            let title = row["title"] as? String ?? label
            guard variety else { return DanmakuTrack(number: number, title: title, page: page) }
            return CatalogDanmakuMatcher.explicitEpisodeNumber(title).map { DanmakuTrack(number: $0, title: title, page: page) }
        }
        // Movies may have a single official page but no numbered videos.
        guard tracks.isEmpty, (album["channel"] as? String ?? "").hasPrefix("电影,") else { return tracks }
        return (album["pageUrl"] as? String).flatMap(OfficialVideoPage.validated).map { [DanmakuTrack(number: nil, title: "正片", page: $0)] } ?? []
    }
    /// A show iQIYI lists from another site links its episodes through `common/redirect.html?url=<page>` (长相思 on
    /// Tencent Video): the page it leads to, which the comment servers read.
    static func iqiyiTarget(_ address: String) -> String {
        guard let parts = URLComponents(string: address), parts.host?.lowercased() == "www.iqiyi.com", parts.path == "/common/redirect.html",
              let target = parts.queryItems?.first(where: { $0.name == "url" })?.value else { return address }
        return target
    }
    public func tencent(_ context: PlaybackHistoryContext) async throws -> DanmakuMapping? {
        var candidates = try await tencentWorks(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName))
        var matches = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: .automatic, matchingMode: matchingMode, in: candidates)
        // As iQIYI above (#11355): a title ending in its year ("新聊斋2026") is asked again without it when the
        // title as written finds nothing; the matcher still only takes a work of that year.
        if matches.isEmpty, let dated = CatalogDanmakuMatcher.trailingYear(context.videoName) {
            candidates = try await tencentWorks(dated.title)
            matches = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: .automatic, matchingMode: matchingMode, in: candidates)
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        let cid = match.id
        let initial = try await tencentPage(cid: cid, pageContext: "cid=\(cid)&detail_page_type=1&req_from=web_vsite&req_type=0")
        var tracks = Self.tencentTracks(initial, cid: cid)
        // Fetch only the tab containing the current episode, never crawl the whole series.
        if let number = CatalogDanmakuMatcher.requestedEpisodeNumber(context.episodeName), !tracks.contains(where: { $0.number == number }) {
            let tabs = Self.tencentTabs(initial)
            if let tab = tabs.first(where: { tab in
                let title = tab["title"] as? String ?? ""
                let bounds = title.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                return bounds.count == 2 && bounds[0] <= number && number <= bounds[1]
            }), let page = tab["page_context"] as? String {
                tracks += Self.tencentTracks(try await tencentPage(cid: cid, pageContext: page), cid: cid)
            }
        }
        var pages = Set<URL>()
        tracks = tracks.filter { $0.page.map { pages.insert($0).inserted } ?? false }
        return DanmakuMapping(provider: "tencent", title: match.title, year: match.year, tracks: tracks, revision: Self.revision)
    }
    /// The works a Tencent Video search answers; clips and pages without an episode list are left out by their titles.
    private func tencentWorks(_ keyword: String) async throws -> [CatalogDanmakuAnime] {
        let endpoint = URL(string: "https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2")!
        let payload: [String: Any] = ["version": "25071701", "clientType": 1, "query": keyword, "pagenum": 0,
            "pagesize": 30, "uuid": UUID().uuidString, "isPrefetch": true, "isneedQc": true,
            "extraInfo": ["multi_terminal_pc": "1", "themeType": "1", "sugRelatedIds": "{}", "appVersion": ""]]
        let root = try await http.json(endpoint, body: JSONSerialization.data(withJSONObject: payload), referer: "https://v.qq.com/")
        let data = root["data"] as? [String: Any] ?? [:]
        let boxes = data["areaBoxList"] as? [[String: Any]] ?? []
        let items = boxes.flatMap { $0["itemList"] as? [[String: Any]] ?? [] } + ((data["normalList"] as? [String: Any])?["itemList"] as? [[String: Any]] ?? [])
        var seen = Set<String>()
        return items.compactMap { item -> CatalogDanmakuAnime? in
            guard let info = item["videoInfo"] as? [String: Any], let title = info["title"] as? String,
                  (info["playFlag"] as? Int) != 2, let id = (item["doc"] as? [String: Any])?["id"] as? String,
                  id.range(of: #"^[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else { return nil }
            let year = (info["year"] as? NSNumber)?.stringValue ?? info["year"] as? String; guard seen.insert(id + "|" + CatalogDanmakuMatcher.normalized(HTMLText.plain(title)) + "|" + (CatalogDanmakuMatcher.parseYear(year ?? "") ?? "")).inserted else { return nil }
            return CatalogDanmakuAnime(id: id, title: HTMLText.plain(title), source: "tencent", year: year)
        }
    }

    // MARK: Searching by hand

    /// A work found by hand on a platform; `episodes` when the search already listed them (`episodes(of:)` otherwise).
    public struct Work: Sendable {
        public let anime: CatalogDanmakuAnime
        public let episodes: [CatalogDanmakuEpisode]?
    }
    static let iqiyiPrefix = "iqiyi:", tencentPrefix = "tencent:"
    /// Whether a work was found on a platform itself (`search`), so its episodes are pages rather than a server's numbers.
    public static func isPlatformWork(_ anime: CatalogDanmakuAnime) -> Bool { anime.id.hasPrefix(iqiyiPrefix) || anime.id.hasPrefix(tencentPrefix) }

    /// What iQIYI (which lists other platforms' shows too) and Tencent Video have under a typed title, those whose title
    /// is the one typed first. Dandanplay, the only one asked before, lists little besides anime (#8962).
    public func search(typed keyword: String, source: DanmakuProvider = .automatic) async throws -> [Work] {
        let key = CatalogDanmakuMatcher.normalized(DanmakuNames.title(keyword).title)
        guard !key.isEmpty else { return [] }
        async let iqiyi: [Work] = {
            guard source != .tencent else { return [] }
            return Self.iqiyiWorks(try await http.json(Self.iqiyiSearch(keyword), referer: "https://www.iqiyi.com/")).map { work in
                let episodes = Self.episodes(work.tracks)
                // The platform its pages are on, which is where the comments come from.
                let platform = episodes.first?.source ?? "iqiyi"
                return Work(anime: CatalogDanmakuAnime(id: Self.iqiyiPrefix + work.anime.id, title: work.anime.title, source: platform, year: work.anime.year), episodes: episodes)
            }
        }()
        async let tencent: [Work] = {
            guard source == .automatic || source == .tencent else { return [] }
            return try await tencentWorks(keyword).filter { $0.year.flatMap(CatalogDanmakuMatcher.parseYear) != nil }.map {
                Work(anime: CatalogDanmakuAnime(id: Self.tencentPrefix + $0.id, title: $0.title, source: "tencent", year: $0.year), episodes: nil)
            }
        }()
        let first: Result<[Work], any Error>, second: Result<[Work], any Error>
        do { first = .success(try await iqiyi) } catch { first = .failure(error) }
        do { second = .success(try await tencent) } catch { second = .failure(error) }
        try Task.checkCancellation()
        if case .failure(let error) = first, case .failure = second { throw error }
        // iQIYI lists Tencent Video's shows too: one Tencent answers itself isn't shown twice.
        let name = { (work: Work) in CatalogDanmakuMatcher.normalized(work.anime.title) + "|" + (CatalogDanmakuMatcher.parseYear(work.anime.year ?? "") ?? "") }
        let own = (try? second.get()) ?? [], names = Set(own.map(name))
        let works = ((try? first.get()) ?? []).filter { $0.anime.provider != .tencent || !names.contains(name($0)) } + own
        // Both answer a title they don't know with whatever is popular.
        let found = works.filter { work in
            let title = CatalogDanmakuMatcher.normalized(work.anime.title)
            return !title.isEmpty && (source == .automatic || work.anime.provider == source) && (title.contains(key) || key.contains(title))
        }
        let exact = found.filter { CatalogDanmakuMatcher.normalized($0.anime.title) == key }
        return exact + found.filter { CatalogDanmakuMatcher.normalized($0.anime.title) != key }
    }
    /// A Tencent Video work's episodes, every tab of a long series.
    public func episodes(of anime: CatalogDanmakuAnime) async throws -> [CatalogDanmakuEpisode] {
        guard anime.id.hasPrefix(Self.tencentPrefix) else { return [] }
        let cid = String(anime.id.dropFirst(Self.tencentPrefix.count))
        let initial = try await tencentPage(cid: cid, pageContext: "cid=\(cid)&detail_page_type=1&req_from=web_vsite&req_type=0")
        var tracks = Self.tencentTracks(initial, cid: cid)
        for tab in Self.tencentTabs(initial).dropFirst().prefix(30) {
            guard let page = tab["page_context"] as? String else { continue }
            tracks += Self.tencentTracks(try await tencentPage(cid: cid, pageContext: page), cid: cid)
        }
        return Self.episodes(tracks)
    }
    private static func episodes(_ tracks: [DanmakuTrack]) -> [CatalogDanmakuEpisode] {
        var seen = Set<URL>()
        return tracks.compactMap { track in
            guard let page = track.page, seen.insert(page).inserted else { return nil }
            return CatalogDanmakuEpisode(id: page.absoluteString, title: track.title, episodeNumber: track.number, url: page)
        }
    }
    private func tencentPage(cid: String, pageContext: String) async throws -> [String: Any] {
        let url = URL(string: "https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData?video_appid=3000010&vversion_name=8.2.96&vversion_platform=2")!
        let body: [String: Any] = ["has_cache": 1, "page_params": ["req_from": "web_vsite", "page_id": "vsite_episode_list", "page_type": "detail_operation",
            "id_type": "1", "page_size": "", "cid": cid, "vid": "", "lid": "", "page_num": "", "page_context": pageContext, "detail_page_type": "1"]]
        return try await http.json(url, body: JSONSerialization.data(withJSONObject: body), referer: "https://v.qq.com/")
    }
    private static func tencentModules(_ root: [String: Any]) -> [[String: Any]] {
        let data = root["data"] as? [String: Any] ?? [:]
        return (data["module_list_datas"] as? [[String: Any]] ?? []).flatMap { $0["module_datas"] as? [[String: Any]] ?? [] }
    }
    static func tencentTabs(_ root: [String: Any]) -> [[String: Any]] {
        tencentModules(root).flatMap { module -> [[String: Any]] in
            guard let text = (module["module_params"] as? [String: Any])?["tabs"] as? String,
                  let data = text.data(using: .utf8) else { return [] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        }
    }
    public static func tencentTracks(_ root: [String: Any], cid: String) -> [DanmakuTrack] {
        tencentModules(root).flatMap { ($0["item_data_lists"] as? [String: Any])?["item_datas"] as? [[String: Any]] ?? [] }.compactMap { item in
            guard let p = item["item_params"] as? [String: Any], p["is_trailer"] as? String != "1",
                  let vid = p["vid"] as? String, let page = OfficialVideoPage.validated("https://v.qq.com/x/cover/\(cid)/\(vid).html") else { return nil }
            let label = p["union_title"] as? String ?? p["title"] as? String ?? ""
            // A variety show's episodes have their number only in the title, as 第1期上.
            let number = (p["episode"] as? String).flatMap(Int.init) ?? CatalogDanmakuMatcher.explicitEpisodeNumber(label)
            guard number != nil else { return nil }
            return DanmakuTrack(number: number, title: label, page: page)
        }
    }
}

public extension DanmakuMapping {
    /// A platform's work picked by hand for the video in `context`, under the video's own name: its next episodes follow it.
    static func picked(_ anime: CatalogDanmakuAnime, episodes: [CatalogDanmakuEpisode], for context: PlaybackHistoryContext) -> DanmakuMapping {
        DanmakuMapping(provider: anime.id.hasPrefix(OfficialDanmakuCatalog.tencentPrefix) ? "tencent" : "iqiyi", title: context.videoName, year: context.year,
                       tracks: episodes.map { DanmakuTrack(number: $0.episodeNumber, title: $0.title, page: $0.url) }, revision: OfficialDanmakuCatalog.revision)
    }
    /// The episode of a work found by hand that is the one playing, for the list to open at.
    static func playing(_ anime: CatalogDanmakuAnime, episodes: [CatalogDanmakuEpisode], for context: PlaybackHistoryContext) -> CatalogDanmakuEpisode? {
        guard OfficialDanmakuCatalog.isPlatformWork(anime), let page = picked(anime, episodes: episodes, for: context).track(for: context)?.page else { return nil }
        return episodes.first { $0.url == page }
    }
}
