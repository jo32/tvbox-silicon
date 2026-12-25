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
    public init(provider: String, title: String, year: String?, tracks: [DanmakuTrack], animeID: String? = nil, source: String? = nil) {
        self.provider = provider; self.title = title; self.year = year; self.tracks = tracks
        self.animeID = animeID; self.source = source
    }
    public func track(for context: PlaybackHistoryContext, matchingMode: DanmakuTitleMatchingMode = DanmakuService.titleMatchingMode()) -> DanmakuTrack? {
        let work = CatalogDanmakuAnime(id: animeID ?? "mapping", title: title, source: source ?? provider, year: year)
        guard CatalogDanmakuMatcher.anime(title: context.videoName, year: context.year, matchingMode: matchingMode, in: [work]) != nil else { return nil }
        // Official catalogs already provide authoritative episode numbers; keep their existing behavior.
        if animeID == nil, source == nil {
            if let number = CatalogDanmakuMatcher.episodeNumber(context.episodeName) {
                let matches = tracks.filter { $0.number == number }
                return matches.count == 1 ? matches.first : nil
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
    public init(comments: [CatalogDanmakuComment], track: String, source: String, cached: Bool = false, state: String) {
        self.comments = comments; self.track = track; self.source = source; self.cached = cached; self.state = state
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
    public let http: DanmakuHTTP; public let matchingMode: DanmakuTitleMatchingMode
    public init(http: DanmakuHTTP = .init(), titleMatchingMode: DanmakuTitleMatchingMode = DanmakuService.titleMatchingMode()) { self.http = http; self.matchingMode = titleMatchingMode }
    public func iqiyi(_ context: PlaybackHistoryContext) async throws -> DanmakuMapping? {
        func search(_ keyword: String) async throws -> DanmakuMapping? {
            var url = URLComponents(string: "https://mesh.if.iqiyi.com/portal/lw/search/homePageV3")!
            url.queryItems = ["key": keyword, "current_page": "1", "mode": "1", "source": "input", "pcv": "13.074.22699",
                "version": "13.074.22699", "pageNum": "1", "pageSize": "25", "pu": "", "u": UUID().uuidString,
                "userVip": "0", "vipType": "-1", "osShortName": "win10"].map { URLQueryItem(name: $0.key, value: $0.value) }
            let root = try await http.json(url.url!, referer: "https://www.iqiyi.com/")
            return Self.parseIQiyi(root, context: context, matchingMode: matchingMode)
        }
        if let mapping = try await search(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName)) { return mapping }
        // "新聊斋2026" for a work the catalog calls 新聊斋 (#9590): the matcher can only drop the year from results a
        // search returned, so a search the year emptied is asked again without it.
        guard let dated = CatalogDanmakuMatcher.trailingYear(context.videoName) else { return nil }
        try Task.checkCancellation()
        return try await search(dated.title)
    }
    public static func parseIQiyi(_ root: [String: Any], context: PlaybackHistoryContext, matchingMode: DanmakuTitleMatchingMode = .smart) -> DanmakuMapping? {
        let templates = (root["data"] as? [String: Any])?["templates"] as? [[String: Any]] ?? []
        let albums = templates.flatMap { item -> [[String: Any]] in
            if let album = item["albumInfo"] as? [String: Any] { return [album] }
            return item["intentAlbumInfos"] as? [[String: Any]] ?? []
        }
        // Repeated templates for the same album are common; remakes remain ambiguous. Only an album with episodes (or a
        // movie's page) counts: a short clip titled like the show ("狂飙", 片花) has no usable comments (#3839, #3841).
        var seen = Set<String>()
        let candidates = albums.enumerated().compactMap { entry -> (anime: CatalogDanmakuAnime, tracks: [DanmakuTrack])? in
            let (index, album) = entry
            guard let rawTitle = album["title"] as? String else { return nil }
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
            return (CatalogDanmakuAnime(id: id, title: title, source: "iqiyi", year: year), tracks)
        }
        let matches = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: .automatic, matchingMode: matchingMode,
            in: candidates.map { $0.anime })
        guard matches.count == 1, let matchedAnime = matches.first else { return nil }
        let matchedCandidates: [(anime: CatalogDanmakuAnime, tracks: [DanmakuTrack])] = candidates.filter { candidate in candidate.anime == matchedAnime }
        let bestMatch: (anime: CatalogDanmakuAnime, tracks: [DanmakuTrack])? = matchedCandidates.max { lhs, rhs in lhs.tracks.count < rhs.tracks.count }
        guard let match = bestMatch else { return nil }
        let metadata = CatalogDanmakuMatcher.titleMetadata(match.anime.title)
        return DanmakuMapping(provider: "iqiyi", title: match.anime.title, year: match.anime.year ?? metadata.year, tracks: match.tracks)
    }
    private static func iqiyiTracks(_ album: [String: Any]) -> [DanmakuTrack] {
        let tracks = (album["videos"] as? [[String: Any]] ?? []).compactMap { row -> DanmakuTrack? in
            let label = (row["number"] as? String) ?? (row["number"] as? NSNumber)?.stringValue ?? ""
            guard let number = Int(label), number > 0, let address = row["pageUrl"] as? String,
                  let page = OfficialVideoPage.validated(iqiyiTarget(address)) else { return nil }
            return DanmakuTrack(number: number, title: row["title"] as? String ?? label, page: page)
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
        func search(_ keyword: String) async throws -> CatalogDanmakuAnime? {
            let endpoint = URL(string: "https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2")!
            let payload: [String: Any] = ["version": "25071701", "clientType": 1, "query": keyword, "pagenum": 0,
                "pagesize": 30, "uuid": UUID().uuidString, "isPrefetch": true, "isneedQc": true,
                "extraInfo": ["multi_terminal_pc": "1", "themeType": "1", "sugRelatedIds": "{}", "appVersion": ""]]
            let root = try await http.json(endpoint, body: JSONSerialization.data(withJSONObject: payload), referer: "https://v.qq.com/")
            let data = root["data"] as? [String: Any] ?? [:]
            let boxes = data["areaBoxList"] as? [[String: Any]] ?? []
            let items = boxes.flatMap { $0["itemList"] as? [[String: Any]] ?? [] } + ((data["normalList"] as? [String: Any])?["itemList"] as? [[String: Any]] ?? [])
            var seen = Set<String>()
            let candidates = items.compactMap { item -> CatalogDanmakuAnime? in
                guard let info = item["videoInfo"] as? [String: Any], let title = info["title"] as? String,
                      (info["playFlag"] as? Int) != 2, let id = (item["doc"] as? [String: Any])?["id"] as? String,
                      id.range(of: #"^[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else { return nil }
                let year = (info["year"] as? NSNumber)?.stringValue ?? info["year"] as? String; guard seen.insert(id + "|" + CatalogDanmakuMatcher.normalized(HTMLText.plain(title)) + "|" + (CatalogDanmakuMatcher.parseYear(year ?? "") ?? "")).inserted else { return nil }
                return CatalogDanmakuAnime(id: id, title: HTMLText.plain(title), source: "tencent", year: year)
            }
            let matches = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: .automatic, matchingMode: matchingMode, in: candidates)
            return matches.count == 1 ? matches.first : nil
        }
        var match = try await search(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName))
        // "新聊斋2026" for a work the catalog calls 新聊斋 (#9590), as in iqiyi above.
        if match == nil, let dated = CatalogDanmakuMatcher.trailingYear(context.videoName) {
            try Task.checkCancellation()
            match = try await search(dated.title)
        }
        guard let match else { return nil }
        let cid = match.id
        let initial = try await tencentPage(cid: cid, pageContext: "cid=\(cid)&detail_page_type=1&req_from=web_vsite&req_type=0")
        var tracks = Self.tencentTracks(initial, cid: cid)
        // Fetch only the tab containing the current episode, never crawl the whole series.
        if let number = CatalogDanmakuMatcher.episodeNumber(context.episodeName), !tracks.contains(where: { $0.number == number }) {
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
        return DanmakuMapping(provider: "tencent", title: match.title, year: match.year, tracks: tracks)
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
            let number = (p["episode"] as? String).flatMap(Int.init) ?? CatalogDanmakuMatcher.episodeNumber(label)
            guard number != nil else { return nil }
            return DanmakuTrack(number: number, title: label, page: page)
        }
    }
}
