import Foundation

public struct DanmakuResolver: Sendable {
    public let cache: MediaCache
    public let http: DanmakuHTTP
    public let dandanServer: String
    public let dmkuServer: URL
    /// Asked for an official page's comments when dmku fails or has none. It takes `type=json&id=<page>`.
    public let backupServer: URL?
    public let officialLookup: Bool
    public let preferredSource: DanmakuProvider; public let titleMatchingMode: DanmakuTitleMatchingMode
    private let dandanCredentials: DandanplayCredentials?
    public var isCustomServer: Bool { DanmakuService.isCustomServer(dandanServer) }
    public static let defaultBackupServer = URL(string: "https://danmu.zxz.ee/")!
    public init(cache: MediaCache = .shared, http: DanmakuHTTP = .init(),
                dandanServer: String = CatalogDanmakuClient.defaultServer, dmkuServer: URL = URL(string: "https://dmku.hls.one/")!,
                backupServer: URL? = Self.defaultBackupServer, officialLookup: Bool = true,
                preferredSource: DanmakuProvider = .automatic, titleMatchingMode: DanmakuTitleMatchingMode = DanmakuService.titleMatchingMode(), dandanCredentials: DandanplayCredentials? = .bundled) {
        self.cache = cache; self.http = http; self.dandanServer = (try? CatalogDanmakuClient(address: dandanServer).server.absoluteString) ?? dandanServer
        self.dmkuServer = dmkuServer; self.backupServer = backupServer; self.officialLookup = officialLookup
        self.preferredSource = preferredSource; self.titleMatchingMode = titleMatchingMode; self.dandanCredentials = dandanCredentials
    }
    /// Legacy unscoped episode identity. Use the instance method for reading, storing or removing comments.
    public static func episodeKey(_ context: PlaybackHistoryContext) -> String {
        guard let number = CatalogDanmakuMatcher.explicitEpisodeNumber(context.episodeName) else { return context.episodeName }
        // "第01集" and "第1集" are the same episode and share a cache entry; "第1集(上)" and "第1集(下)" are
        // different episodes with the same number, so their keys must differ (#3253).
        let qualifier = CatalogDanmakuMatcher.episodeQualifier(context.episodeName)
        let cut = DanmakuNames.cut(context.episodeName)
        return (["episode:\(number)"] + [qualifier, cut].filter { !$0.isEmpty }).joined(separator: "|")
    }
    /// MediaCache key for this server/platform and episode; pair it with `kind: .danmaku, scope: context.id`.
    public func cacheKey(_ context: PlaybackHistoryContext) -> String {
        String(decoding: try! JSONEncoder().encode(["danmaku-v4", titleMatchingMode.rawValue, DanmakuService.cacheIdentity(server: dandanServer, preferredSource: preferredSource),
            CatalogDanmakuMatcher.normalized(context.videoName), context.year ?? "", Self.episodeKey(context)]), as: UTF8.self)
    }
    public func forget(_ context: PlaybackHistoryContext) { cache.remove(cacheKey(context), kind: .danmaku, scope: context.id) }
    /// What the query read beyond the names (`DanmakuQuery`): the episode's file name, for a server's file-name match
    /// (`CatalogDanmakuClient.match`), and whether the title names a work to search for (a drive folder called
    /// "Season 1" names none, so only the file name is matched).
    public struct Lookup: Sendable, Equatable {
        public var fileName: String?
        public var searchesTitle: Bool
        public init(fileName: String? = nil, searchesTitle: Bool = true) { self.fileName = fileName; self.searchesTitle = searchesTitle }
    }
    /// The answer kept for this episode, if any: comments, or that there are none for now.
    public func cachedResult(_ context: PlaybackHistoryContext) -> AutomaticDanmakuResult? {
        guard let data = cache.data(for: cacheKey(context), kind: .danmaku, scope: context.id),
              var result = try? JSONDecoder().decode(AutomaticDanmakuResult.self, from: data),
              ["loaded", "unmatched", "unavailable"].contains(result.state) else { return nil }
        result.cached = true
        return result
    }
    /// The platform the official server's matching follows. It can follow Dandanplay, iQIYI and Tencent Video (through
    /// their catalogs), and any platform whose official page the source gave. For another one it matches as Automatic:
    /// asking no one and caching "no match" for every episode left the video without comments and gave no reason.
    func officialPreference(_ context: PlaybackHistoryContext) -> DanmakuProvider {
        switch preferredSource {
        case .automatic, .dandan: return preferredSource
        case .iqiyi where officialLookup, .tencent where officialLookup: return preferredSource
        default:
            guard let page = context.officialPage.flatMap({ OfficialVideoPage.validated($0.absoluteString) }),
                  DanmakuProvider(source: CatalogDanmakuMatcher.episodeSource(title: "", url: page)) == preferredSource else { return .automatic }
            return preferredSource
        }
    }
    /// A manual selection replaces prefetched episodes for this work and invalidates their in-flight tickets.
    /// Call after loading the selection, then use the returned ticket for `remember` and `cache`.
    public func invalidateEpisodes(for context: PlaybackHistoryContext) -> MediaCache.Ticket {
        cache.remove(kind: .danmaku, scope: context.id)
        return cache.ticket()
    }
    /// Store manual/imported results using precisely the same namespace as automatic resolution.
    public func cache(_ result: AutomaticDanmakuResult, for context: PlaybackHistoryContext, ticket: MediaCache.Ticket? = nil) {
        if let data = try? JSONEncoder().encode(result) {
            cache.store(data, for: cacheKey(context), kind: .danmaku, scope: context.id, ttl: 7 * 86400, ticket: ticket ?? cache.ticket())
        }
    }
    private func lookupKey(_ context: PlaybackHistoryContext) -> String {
        String(decoding: try! JSONEncoder().encode(["danmaku-mapping-v3", titleMatchingMode.rawValue, CatalogDanmakuMatcher.normalized(context.videoName), context.year ?? "",
            DanmakuService.cacheIdentity(server: dandanServer, preferredSource: preferredSource), dmkuServer.absoluteString]), as: UTF8.self)
    }
    private struct Outcome: Sendable {
        var result: AutomaticDanmakuResult?
        var mapping: DanmakuMapping?
        var responded = false
        /// Dandanplay answered and has no work with this title.
        var unlisted = false
        /// The episode's official page was found, but no comment server could be reached for it.
        var unreachable = false
        /// Not an answer: a catalog that has comments has waited long enough for the other one's.
        var waited = false
    }
    /// How long a comment server that timed out or answered 5xx is left out of automatic matching for the
    /// episode it failed on, so the same episode doesn't wait for it again (a Cloudflare 522 takes ~20 s to
    /// arrive). The pause is scoped to that episode's page (#3473): a transient failure while one episode
    /// played used to poison the next episode too, which showed "service unavailable" without ever asking
    /// the server again, even though a hand retry (which clears the pause) matched fine.
    static let serverPause: TimeInterval = 600
    /// How long dmku has before the backup is asked for the same page as well.
    var pageServerWait: Duration = .seconds(4)
    /// How long the platform's own feed, which has every comment, has before the servers are asked as well.
    var platformWait: Duration = .seconds(10)
    /// Comments enough not to wait for the other catalog, and how long it is waited for with fewer: a show both list can
    /// have thousands on one and a handful on the other.
    static let plenty = 500
    var fullerWait: Duration = .seconds(3)
    private static func pauseKey(_ server: URL) -> String { "danmaku-server-down|" + server.absoluteString }
    /// The page a server failed on, or "" when the pause marker has no page (written before this scoping);
    /// nil when the server isn't paused.
    private func pausedPage(_ server: URL) -> String? {
        guard let data = cache.data(for: Self.pauseKey(server), kind: .lookup) else { return nil }
        return String(data: data, encoding: .utf8) ?? ""
    }
    /// Whether the server itself failed, rather than had nothing for this page.
    static func serverFailed(_ error: Error) -> Bool {
        if case TVError.http(let code) = error { return code >= 500 }
        if let error = error as? URLError { return error.code != .cancelled }
        return false
    }
    /// Lets the comment servers be asked again at once, for a retry the viewer asked for.
    public func forgetUnreachableServers() {
        for server in [dmkuServer] + (backupServer.map { [$0] } ?? []) { cache.remove(Self.pauseKey(server), kind: .lookup) }
    }
    /// `picked`: the viewer chose this show by hand, so its next episodes follow it even with automatic matching off
    /// (`hasPick`, #963).
    public func remember(_ mapping: DanmakuMapping, for context: PlaybackHistoryContext, ticket: MediaCache.Ticket, picked: Bool = false) {
        // Older callers supplied a plain dandan mapping. Mark it as a custom catalog mapping so the
        // conservative episode matcher is also used for hand-selected custom tracks.
        let mapping = isCustomServer && mapping.source == nil ? DanmakuMapping(provider: mapping.provider,
            title: mapping.title, year: mapping.year, tracks: mapping.tracks, animeID: mapping.animeID, source: mapping.provider) : mapping
        let key = lookupKey(context)
        var mappings = cache.data(for: key, kind: .lookup).flatMap { try? JSONDecoder().decode([DanmakuMapping].self, from: $0) } ?? []
        mappings.removeAll { $0.provider == mapping.provider }; mappings.insert(mapping, at: 0)
        if let data = try? JSONEncoder().encode(mappings) {
            cache.store(data, for: key, kind: .lookup, ttl: 30 * 86400, ticket: ticket)
        }
        if picked { cache.store(Data([1]), for: pickKey(context), kind: .lookup, ttl: 30 * 86400, ticket: ticket) }
    }
    /// Whether the viewer matched this show (title, year, service) by hand.
    public func hasPick(for context: PlaybackHistoryContext) -> Bool { cache.data(for: pickKey(context), kind: .lookup) != nil }
    public func forgetPick(_ context: PlaybackHistoryContext) { cache.remove(pickKey(context), kind: .lookup) }
    private func pickKey(_ context: PlaybackHistoryContext) -> String { "danmaku-pick|" + lookupKey(context) }
    private func keep(_ mapping: DanmakuMapping?, in mappings: inout [DanmakuMapping], key: String, ticket: MediaCache.Ticket) {
        guard let mapping, !mapping.tracks.isEmpty else { return }
        mappings.removeAll { $0.provider == mapping.provider }; mappings.insert(mapping, at: 0)
        if let data = try? JSONEncoder().encode(mappings) {
            cache.store(data, for: key, kind: .lookup, ttl: 30 * 86400, ticket: ticket)
        }
    }
    private func keep(_ result: AutomaticDanmakuResult, context: PlaybackHistoryContext, ticket: MediaCache.Ticket) -> AutomaticDanmakuResult {
        cache(result, for: context, ticket: ticket)
        return result
    }
    /// `first` is asked before the comment servers: the source's own comments (a CatPawOpen bundle's, #506), or nil.
    /// `savedOnly`: automatic matching is off, so only a show matched before (by hand, `hasPick`) is followed and
    /// nothing is searched.
    public func resolve(_ context: PlaybackHistoryContext, ticket: MediaCache.Ticket? = nil,
                        first: (@Sendable (PlaybackHistoryContext) async -> AutomaticDanmakuResult?)? = nil,
                        savedOnly: Bool = false, lookup: Lookup = .init()) async throws -> AutomaticDanmakuResult {
        let ticket = ticket ?? cache.ticket()
        try Task.checkCancellation()
        let key = cacheKey(context)
        if let result = cachedResult(context) { return result }
        // A custom service is an explicit routing choice, including when it returns nothing or fails.
        if isCustomServer { return try await resolveCustom(context, ticket: ticket, savedOnly: savedOnly, lookup: lookup) }
        let preferredSource = officialPreference(context)
        if !savedOnly, preferredSource == .automatic, let first, let result = await first(context), !result.comments.isEmpty {
            try Task.checkCancellation()
            return keep(result, context: context, ticket: ticket)
        }
        try Task.checkCancellation()
        let lookupKey = lookupKey(context)
        var mappings = cache.data(for: lookupKey, kind: .lookup).flatMap { try? JSONDecoder().decode([DanmakuMapping].self, from: $0) } ?? []
        let saved = mappings
        // Dandanplay allows this app few requests, shared by every install, so it goes last: only when the other
        // providers find nothing. A title that already matched there (automatically, or picked by hand) asks it
        // first, as that costs one request; the wait stays bounded so the others aren't held up.
        let dandanSaved = saved.first { $0.provider == "dandan" }
        let allowsDandan = preferredSource == .automatic || preferredSource == .dandan
        // Mappings are kept per platform preference, so a Dandanplay one saved under another preference was picked by
        // hand there; it is used like a platform's hand pick on a custom server, not ignored.
        let dandanFirst = dandanSaved?.track(for: context, matchingMode: titleMatchingMode) != nil
        var responded = preferredSource != .automatic, unreachable = false
        if dandanFirst, let outcome = await askDandanplay(context, cached: dandanSaved, lookupKey: lookupKey, wait: 5, ticket: ticket, lookup: lookup) {
            try Task.checkCancellation()
            responded = outcome.responded
            keep(outcome.mapping, in: &mappings, key: lookupKey, ticket: ticket)
            if let result = outcome.result, !result.comments.isEmpty { return keep(result, context: context, ticket: ticket) }
        }
        // A show picked by hand on a platform: that show's next episode, before any search.
        if hasPick(for: context), let picked = saved.first, picked.provider != "dandan", picked.tracks.contains(where: { $0.page != nil }),
           savedOnly || picked.track(for: context, matchingMode: titleMatchingMode) != nil {
            guard picked.track(for: context, matchingMode: titleMatchingMode) != nil else {
                return AutomaticDanmakuResult(comments: [], track: "", source: "", state: "unmatched")
            }
            let outcome = await official(context, provider: picked.provider, cached: picked, ticket: ticket)
            try Task.checkCancellation()
            if let result = outcome.result, !result.comments.isEmpty { return keep(result, context: context, ticket: ticket) }
            responded = responded || outcome.responded; unreachable = outcome.unreachable
        }
        if savedOnly { return AutomaticDanmakuResult(comments: [], track: "", source: "", state: "unmatched") }
        let found: AutomaticDanmakuResult? = try await withThrowingTaskGroup(of: Outcome.self) { group in
            var asked = 0
            if let page = context.officialPage.flatMap({ OfficialVideoPage.validated($0.absoluteString) }),
               preferredSource == .automatic || DanmakuProvider(source: CatalogDanmakuMatcher.episodeSource(title: "", url: page)) == preferredSource {
                group.addTask {
                    let mapping = DanmakuMapping(provider: "direct", title: context.videoName, year: context.year,
                        tracks: [DanmakuTrack(number: CatalogDanmakuMatcher.episodeNumber(context.episodeName), title: context.episodeName, page: page)])
                    return await self.official(context, provider: "direct", cached: mapping, ticket: ticket)
                }
                asked = 1
            } else if officialLookup, lookup.searchesTitle {
                for provider in ["iqiyi", "tencent"] where preferredSource == .automatic || preferredSource.rawValue == provider {
                    asked += 1
                    group.addTask { await self.official(context, provider: provider, cached: saved.first { $0.provider == provider }, ticket: ticket) }
                }
            }
            var best: AutomaticDanmakuResult?
            for try await outcome in group {
                try Task.checkCancellation()
                if outcome.waited { group.cancelAll(); return best }
                responded = responded || outcome.responded
                unreachable = unreachable || outcome.unreachable
                keep(outcome.mapping, in: &mappings, key: lookupKey, ticket: ticket)
                guard let result = outcome.result, result.comments.count > best?.comments.count ?? 0 else { continue }
                if best == nil {
                    let wait = fullerWait
                    group.addTask { try? await Task.sleep(for: wait); return Outcome(waited: true) }
                }
                best = result
                if result.comments.count >= Self.plenty || asked == 1 { group.cancelAll(); return best }
            }
            return best
        }
        if let found { return keep(found, context: context, ticket: ticket) }
        if allowsDandan, !dandanFirst, let outcome = await askDandanplay(context, cached: dandanSaved, lookupKey: lookupKey, wait: 15, ticket: ticket, lookup: lookup) {
            try Task.checkCancellation()
            responded = responded || outcome.responded
            keep(outcome.mapping, in: &mappings, key: lookupKey, ticket: ticket)
            if let result = outcome.result, !result.comments.isEmpty { return keep(result, context: context, ticket: ticket) }
        }
        try Task.checkCancellation()
        // A page that has comments but whose servers are down is "unavailable", not "no match", even when another
        // provider answered that it doesn't list the title.
        let matched = responded && !unreachable
        let result = AutomaticDanmakuResult(comments: [], track: "", source: "", state: matched ? "unmatched" : "unavailable")
        // Short negative caching prevents repeated searches during rapid revisits.
        // An explicit retry bypasses it, and failures expire much sooner than real tracks.
        if let data = try? JSONEncoder().encode(result) {
            cache.store(data, for: key, kind: .danmaku, scope: context.id, ttl: matched ? 300 : 30, ticket: ticket)
        }
        return result
    }
    /// One line per stage of a custom server's automatic match (#10714, #10752): both reports say only
    /// that automatic matching failed while picking by hand worked, and this path recorded nothing, so
    /// no diagnostic log could say whether the search, the title filter, the episode match or the
    /// comments came back empty. The host only, never the address: a self-hosted server keeps its
    /// token in the path, and the titles are the viewer's.
    private func logCustom(_ stage: String) {
        Diagnostics.shared.record(.info, "danmaku", "custom \(stage) host=\(URL(string: dandanServer)?.host() ?? "-")")
    }
    private func resolveCustom(_ context: PlaybackHistoryContext, ticket: MediaCache.Ticket, savedOnly: Bool = false,
                               lookup: Lookup = .init()) async throws -> AutomaticDanmakuResult {
        guard !DandanplayPause.isPaused(dandanServer) else {
            logCustom("paused")
            return customNegative(context, state: "unavailable", ticket: ticket)
        }
        let key = lookupKey(context)
        var mappings = cache.data(for: key, kind: .lookup).flatMap { try? JSONDecoder().decode([DanmakuMapping].self, from: $0) } ?? []
        // Mappings are kept per platform preference (`lookupKey`), so any saved one was found for this preference or
        // picked by hand under it, possibly from another platform; a hand pick is kept rather than searched again.
        let saved = hasPick(for: context) ? mappings.first : mappings.first { $0.track(for: context, matchingMode: titleMatchingMode) != nil }
        var mapping = saved
        logCustom("start saved=\(saved != nil) savedOnly=\(savedOnly) searchesTitle=\(lookup.searchesTitle) "
            + "fileName=\(lookup.fileName != nil) page=\(sourcePage(context) != nil) "
            + "episode=\(CatalogDanmakuMatcher.requestedEpisodeNumber(context.episodeName).map(String.init) ?? "-") "
            + "preference=\(preferredSource == .automatic ? "automatic" : preferredSource.rawValue)")
        do {
            let client = try CatalogDanmakuClient(address: dandanServer, transport: http, credentials: dandanCredentials)
            // The source named the episode's official page: a server that reads pages itself (danmu_api) is asked for
            // exactly that episode before a title search, which can take another season of the same name (#1408).
            if mapping == nil, !savedOnly, let page = sourcePage(context) {
                do {
                    let comments = try await client.comments(page: page)
                    logCustom("page comments=\(comments.count)")
                    try Task.checkCancellation()
                    if !comments.isEmpty {
                        return keep(AutomaticDanmakuResult(comments: comments, track: context.videoName + " · " + context.episodeName,
                            source: Self.pageSource(page), state: "loaded", page: page), context: context, ticket: ticket)
                    }
                } catch {
                    logCustom("page failed \(Diagnostics.describe(error))")
                    // A server without `comment?url=` answers 404, or a list it can't parse: search by title instead.
                    try Self.checkCandidateFailure(error)
                    if Self.serverFailed(error) { throw error }
                }
            }
            if mapping == nil {
                if savedOnly { return AutomaticDanmakuResult(comments: [], track: "", source: "", state: "unmatched") }
                let found = !lookup.searchesTitle ? nil : try await firstCustomMatch(context, client: client, preference: preferredSource) { candidate, track, id -> AutomaticDanmakuResult? in
                    let comments = try await client.comments(CatalogDanmakuEpisode(id: id, title: track.title))
                    logCustom("candidate comments=\(comments.count)")
                    guard !comments.isEmpty else { return nil }
                    let platform = DanmakuProvider(source: track.source ?? candidate.source ?? candidate.provider)
                    let source = platform == .automatic ? candidate.source ?? candidate.provider : platform.title
                    return AutomaticDanmakuResult(comments: comments, track: candidate.title + " · " + track.title,
                        source: source, state: "loaded", page: track.page)
                }
                try Task.checkCancellation()
                logCustom("title match=\(found != nil)")
                if let (candidate, result) = found {
                    keep(candidate, in: &mappings, key: key, ticket: ticket)
                    return keep(result, context: context, ticket: ticket)
                }
                // No title found it: the file's own name, as a server matches a file (#7420).
                if let fileName = lookup.fileName {
                    let result = try await fileMatch(fileName, context: context, client: client, source: nil)
                    logCustom("file match=\(result != nil)")
                    if let result { return keep(result, context: context, ticket: ticket) }
                }
                return customNegative(context, state: "unmatched", ticket: ticket)
            }
            // A show picked by hand may have episodes newer than its saved list: read that show's list again (its
            // own catalog entry, no title search) before calling the episode unmatched.
            if let selected = mapping, selected.track(for: context, matchingMode: titleMatchingMode) == nil, selected.animeID != nil, hasPick(for: context) {
                mapping = try await refreshedCustomMapping(context, saved: selected, client: client) ?? selected
            }
            logCustom("saved track=\(mapping?.track(for: context, matchingMode: titleMatchingMode)?.id != nil)")
            if let selected = mapping, let track = selected.track(for: context, matchingMode: titleMatchingMode), let id = track.id {
                let comments: [CatalogDanmakuComment]
                do {
                    comments = try await client.comments(CatalogDanmakuEpisode(id: id, title: track.title))
                } catch TVError.http(404) where saved != nil {
                    // Only a saved ID is stale. Refresh once, preserving the selected catalog/platform.
                    mapping = try await refreshedCustomMapping(context, saved: selected, client: client)
                    guard let refreshed = mapping, let fresh = refreshed.track(for: context, matchingMode: titleMatchingMode), let freshID = fresh.id else {
                        return customNegative(context, state: "unmatched", ticket: ticket)
                    }
                    comments = try await client.comments(CatalogDanmakuEpisode(id: freshID, title: fresh.title))
                }
                try Task.checkCancellation()
                logCustom("saved comments=\(comments.count)")
                if let mapping, let selectedTrack = mapping.track(for: context, matchingMode: titleMatchingMode) {
                    keep(mapping, in: &mappings, key: key, ticket: ticket)
                    let platform = DanmakuProvider(source: selectedTrack.source ?? mapping.source ?? mapping.provider)
                    let source = platform == .automatic ? mapping.source ?? mapping.provider : platform.title
                    let result = AutomaticDanmakuResult(comments: comments, track: mapping.title + " · " + selectedTrack.title,
                        source: source, state: comments.isEmpty ? "unmatched" : "loaded", page: selectedTrack.page)
                    return comments.isEmpty ? customNegative(context, state: "unmatched", ticket: ticket) : keep(result, context: context, ticket: ticket)
                }
            }
            try Task.checkCancellation()
            return customNegative(context, state: "unmatched", ticket: ticket)
        } catch {
            try Self.checkCancellation(error)
            logCustom("failed \(Diagnostics.describe(error))")
            if error is DandanplayLimitReached { DandanplayPause.pause(dandanServer) }
            // A refused token or address won't fix itself within seconds; ask again only as often as for "no match".
            if error is DanmakuAuthorizationRequired { return customNegative(context, state: "unavailable", ttl: 300, ticket: ticket) }
            // Keep a proven mapping through a transient outage; do not refresh IDs on transport/5xx failures.
            keep(mapping, in: &mappings, key: key, ticket: ticket)
            return customNegative(context, state: "unavailable", ticket: ticket)
        }
    }

    /// The comments of the episode a server matches by the file's name alone (`CatalogDanmakuClient.match`), when it is
    /// sure of one and its number doesn't contradict the one the name gives. A server without the match answers 404,
    /// which is no match.
    private func fileMatch(_ fileName: String, context: PlaybackHistoryContext, client: CatalogDanmakuClient,
                           source: String?) async throws -> AutomaticDanmakuResult? {
        let matched: (episode: CatalogDanmakuEpisode, animeTitle: String)?
        do { matched = try await client.match(fileName: fileName) } catch {
            try Self.checkCandidateFailure(error)
            if Self.serverFailed(error) { throw error }
            return nil
        }
        guard let matched, Self.agrees(matched.episode.title, with: context.episodeName),
              Self.seasonAgrees(matched.animeTitle, with: context.videoName) else { return nil }
        let comments = try await client.comments(matched.episode)
        try Task.checkCancellation()
        Diagnostics.shared.record(.debug, "danmaku", "file match comments=\(comments.count)")
        guard !comments.isEmpty else { return nil }
        let platform = matched.episode.provider
        return AutomaticDanmakuResult(comments: comments, track: [matched.animeTitle, matched.episode.title].filter { !$0.isEmpty }.joined(separator: " · "),
            source: source ?? (platform == .automatic ? (client.server.host() ?? "") : platform.title), state: "loaded")
    }
    /// A matched episode's number, when its title gives one, is the number the source's name gives.
    static func agrees(_ matched: String, with episodeName: String) -> Bool {
        guard let asked = CatalogDanmakuMatcher.explicitEpisodeNumber(episodeName),
              let found = CatalogDanmakuMatcher.explicitEpisodeNumber(matched) else { return true }
        return asked == found
    }

    /// A file match naming the same work in a different season is another season's comments, however sure the
    /// server is of the file (#8084): title search compares work and season, and the filename fallback must not
    /// bypass that. Only an explicit season on both sides can contradict — a catalog alias or a title that omits
    /// its season still passes, as does a different work altogether (a drive folder's name is not the title).
    static func seasonAgrees(_ matchedTitle: String, with videoName: String) -> Bool {
        let matched = CatalogDanmakuMatcher.workKey(matchedTitle)
        let asked = CatalogDanmakuMatcher.workKey(videoName)
        guard !matched.base.isEmpty, matched.base == asked.base,
              let matchedSeason = matched.season, let askedSeason = asked.season else { return true }
        return matchedSeason == askedSeason
    }

    /// The episode's official page from the source, when it is one of the platforms the viewer prefers.
    private func sourcePage(_ context: PlaybackHistoryContext) -> URL? {
        guard let page = context.officialPage.flatMap({ OfficialVideoPage.validated($0.absoluteString) }) else { return nil }
        return preferredSource == .automatic || DanmakuProvider(source: CatalogDanmakuMatcher.episodeSource(title: "", url: page)) == preferredSource ? page : nil
    }
    private static func pageSource(_ page: URL) -> String {
        let platform = DanmakuProvider(source: CatalogDanmakuMatcher.episodeSource(title: "", url: page))
        return platform == .automatic ? page.host() ?? "" : platform.title
    }

    /// Comments for an episode page the viewer pasted (#1089): a server added by hand reads it itself
    /// (`comment?url=`, any page it supports); the built-in services send an official page to dmku, then the backup.
    public func comments(page address: String) async throws -> AutomaticDanmakuResult {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let comments: [CatalogDanmakuComment], page: URL, source: String
        if isCustomServer {
            guard let link = OfficialVideoPage.validated(text) ?? Self.pastedPage(text) else { throw TVError.invalidURL }
            page = link
            comments = try await CatalogDanmakuClient(address: dandanServer, transport: http, credentials: dandanCredentials).comments(page: page)
            source = Self.pageSource(page)
        } else {
            guard let link = OfficialVideoPage.validated(text) else {
                throw TVError.unsupported(L10n.text("Paste an episode link from iQIYI, Tencent Video, Youku, Mango TV or Bilibili."))
            }
            page = link
            let found = try await pageComments(page, provider: "pasted", ticket: cache.ticket())
            comments = found.comments; source = (found.server.map { $0 + " · " } ?? "") + Self.pageSource(page)
        }
        try Task.checkCancellation()
        return AutomaticDanmakuResult(comments: comments, track: (page.host() ?? "") + page.path, source: source,
                                      state: comments.isEmpty ? "unmatched" : "loaded", page: page)
    }
    /// A pasted web address without its sign-in or fragment.
    static func pastedPage(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty == false else { return nil }
        parts.user = nil; parts.password = nil; parts.fragment = nil
        return parts.url
    }

    private func customNegative(_ context: PlaybackHistoryContext, state: String, ttl: TimeInterval? = nil,
                                ticket: MediaCache.Ticket) -> AutomaticDanmakuResult {
        logCustom("result state=\(state)")
        let result = AutomaticDanmakuResult(comments: [], track: "", source: "", state: state)
        if let data = try? JSONEncoder().encode(result) {
            cache.store(data, for: cacheKey(context), kind: .danmaku, scope: context.id, ttl: ttl ?? (state == "unmatched" ? 300 : 30), ticket: ticket)
        }
        return result
    }

    private static func checkCancellation(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
    }

    private static func checkCandidateFailure(_ error: Error) throws {
        try checkCancellation(error)
        if error is DanmakuAuthorizationRequired || error is DandanplayLimitReached { throw error }
    }

    private static let candidateLimit = 12
    private func firstCustomMatch<Value>(_ context: PlaybackHistoryContext, client: CatalogDanmakuClient, preference: DanmakuProvider,
                                         pinnedSource: String? = nil,
                                         accept: (DanmakuMapping, DanmakuTrack, String) async throws -> Value?) async throws -> (DanmakuMapping, Value)? {
        func listed(_ keyword: String) async throws -> [CatalogDanmakuAnime] {
            let results = try await client.search(keyword, source: preference)
            try Task.checkCancellation()
            let candidates = CatalogDanmakuMatcher.animeCandidates(title: context.videoName, year: context.year, source: preference, matchingMode: titleMatchingMode, in: results)
            logCustom("search results=\(results.count) candidates=\(candidates.count)")
            return candidates
        }
        var candidates = try await listed(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName))
        // "新聊斋2026" for a work the catalog calls 新聊斋 (#9590).
        if candidates.isEmpty, let dated = CatalogDanmakuMatcher.trailingYear(context.videoName) { candidates = try await listed(dated.title) }
        let groups = Dictionary(grouping: candidates) {
            $0.provider == .automatic ? CatalogDanmakuMatcher.normalized($0.source) : $0.provider.rawValue
        }
        // Platform order is stable, but no order within a platform resolves an ambiguous edition.
        let order = DanmakuProvider.allCases.filter { $0 != .automatic }
        let unique = groups.values.compactMap { group -> CatalogDanmakuAnime? in
            Set(group.map(\.id)).count == 1 ? group.first : nil
        }.sorted { left, right in
            let l = order.firstIndex(of: left.provider) ?? order.count, r = order.firstIndex(of: right.provider) ?? order.count
            return l == r ? left.source < right.source : l < r
        }
        // At most four lists in flight and twelve candidates. Preserve platform order, while one platform's
        // transport or parse failure does not discard another platform's successfully matched episode list.
        var failure: Error?
        var tried = Set<String>()
        let shortlist = Array(unique.prefix(Self.candidateLimit))
        logCustom("candidates unique=\(unique.count) shortlist=\(shortlist.count)")
        batches: for start in stride(from: 0, to: shortlist.count, by: 4) {
            try Task.checkCancellation()
            let batch = Array(shortlist[start..<min(start + 4, shortlist.count)])
            let lists = try await withThrowingTaskGroup(of: (Int, Result<[CatalogDanmakuEpisode], Error>).self) { group in
                for (index, anime) in batch.enumerated() {
                    group.addTask {
                        do { return (index, .success(try await client.episodes(anime))) }
                        catch {
                            try Self.checkCandidateFailure(error)
                            return (index, .failure(error))
                        }
                    }
                }
                var lists = [Result<[CatalogDanmakuEpisode], Error>](repeating: .success([]), count: batch.count)
                for try await (index, result) in group { lists[index] = result }
                return lists
            }
            try Task.checkCancellation()
            for (anime, result) in zip(batch, lists) {
                switch result {
                case .success(let episodes):
                    let mappings = customMappings(context, anime: anime, episodes: episodes, preference: preference, pinnedSource: pinnedSource)
                    logCustom("candidate episodes=\(episodes.count) mappings=\(mappings.count)")
                    for mapping in mappings {
                        try Task.checkCancellation()
                        guard let track = mapping.track(for: context, matchingMode: titleMatchingMode), let id = track.id, tried.insert(id).inserted else { continue }
                        do {
                            if let value = try await accept(mapping, track, id) {
                                try Task.checkCancellation()
                                return (mapping, value)
                            }
                        } catch {
                            try Self.checkCandidateFailure(error)
                            failure = error
                        }
                        if tried.count == Self.candidateLimit { break batches }
                    }
                case .failure(let error):
                    logCustom("candidate episodes failed \(Diagnostics.describe(error))")
                    failure = error
                }
            }
        }
        try Task.checkCancellation()
        if let failure { throw failure }
        return nil
    }

    private func customMappings(_ context: PlaybackHistoryContext, anime: CatalogDanmakuAnime,
                                episodes: [CatalogDanmakuEpisode], preference: DanmakuProvider, pinnedSource: String? = nil) -> [DanmakuMapping] {
        let platforms = preference == .automatic && pinnedSource == nil ? DanmakuProvider.allCases.filter { $0 != .automatic } + [.automatic] : [preference]
        return platforms.compactMap { platform in
            let filtered = episodes.filter { episode in
                if platform == .automatic, let pinnedSource { return episode.source == pinnedSource }
                return episode.provider == platform
            }
            // Duplicate rows for the same service ID must not create false ambiguity.
            var seen = Set<CatalogDanmakuEpisode>()
            let unique = filtered.filter { seen.insert($0).inserted }
            guard CatalogDanmakuMatcher.episode(name: context.episodeName, seriesTitle: anime.title, in: unique) != nil else { return nil }
            let source = platform == .automatic ? pinnedSource ?? anime.source : platform.rawValue
            return DanmakuMapping(provider: source, title: anime.title, year: anime.year,
                tracks: unique.map { DanmakuTrack(number: $0.episodeNumber, title: $0.title, id: $0.id, source: $0.source) }, animeID: anime.id, source: source)
        }
    }

    private func refreshedCustomMapping(_ context: PlaybackHistoryContext, saved: DanmakuMapping,
                                        client: CatalogDanmakuClient) async throws -> DanmakuMapping? {
        let source = saved.source ?? saved.provider
        let platform = DanmakuProvider(source: source)
        if let animeID = saved.animeID {
            let anime = CatalogDanmakuAnime(id: animeID, title: saved.title, source: saved.source ?? saved.provider, year: saved.year)
            do {
                let episodes = try await client.episodes(anime)
                try Task.checkCancellation()
                return customMappings(context, anime: anime, episodes: episodes, preference: platform, pinnedSource: source).first
            } catch TVError.http(404) {
                // Catalog IDs may also have changed. One title search is enough; never retry indefinitely.
            }
        }
        return try await firstCustomMatch(context, client: client, preference: platform, pinnedSource: source) { _, _, _ in true }?.0
    }

    /// Asks Dandanplay, waiting at most `wait` seconds. nil when it isn't asked: its limit was reached a short
    /// while ago, or it recently had no work with this title (kept a week, so every episode of a series it doesn't
    /// list costs one search, not one each).
    private func askDandanplay(_ context: PlaybackHistoryContext, cached: DanmakuMapping?, lookupKey: String,
                               wait: Int, ticket: MediaCache.Ticket, lookup: Lookup = .init()) async -> Outcome? {
        let unlistedKey = "dandan-unlisted|" + lookupKey
        let unlisted = cache.data(for: unlistedKey, kind: .lookup) != nil
        let searches = lookup.searchesTitle && !unlisted
        guard !DandanplayPause.isPaused(dandanServer),
              cached?.track(for: context, matchingMode: titleMatchingMode) != nil || searches || lookup.fileName != nil else { return nil }
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask { await self.dandan(context, cached: cached, searches: searches, fileName: lookup.fileName) }
            group.addTask {
                try? await Task.sleep(for: .seconds(wait))
                return Outcome()
            }
            let result = await group.next() ?? Outcome()
            group.cancelAll()
            return result
        }
        if outcome.unlisted { cache.store(Data([1]), for: unlistedKey, kind: .lookup, ttl: 7 * 86400, ticket: ticket) }
        return outcome
    }
    private func official(_ context: PlaybackHistoryContext, provider: String, cached: DanmakuMapping?, ticket: MediaCache.Ticket) async -> Outcome {
        let started = Date()
        var stage = "lookup"
        var mapping = cached
        do {
            let current = provider == "direct" || mapping?.revision == OfficialDanmakuCatalog.revision
            if !current || mapping?.track(for: context, matchingMode: titleMatchingMode) == nil {
                let catalog = OfficialDanmakuCatalog(http: http, titleMatchingMode: titleMatchingMode)
                mapping = try await provider == "iqiyi" ? catalog.iqiyi(context) : catalog.tencent(context)
            }
            guard let mapping, let track = mapping.track(for: context, matchingMode: titleMatchingMode), let page = track.page,
                  let safe = OfficialVideoPage.validated(page.absoluteString) else { return Outcome(mapping: mapping, responded: true) }
            stage = "comments"
            let (comments, source) = try await pageComments(safe, provider: provider, ticket: ticket)
            try Task.checkCancellation()
            Diagnostics.shared.record(.debug, "danmaku", "provider=\(provider) server=\(source ?? "platform") comments=\(comments.count) seconds=\(Int(Date().timeIntervalSince(started)))")
            return Outcome(result: AutomaticDanmakuResult(comments: comments, track: mapping.title + " · " + track.title,
                source: source.map { $0 + " · " + provider } ?? Self.pageSource(safe), state: comments.isEmpty ? "unmatched" : "loaded", page: safe), mapping: mapping, responded: true)
        } catch {
            if !(error is CancellationError) {
                let failure = error as NSError
                Diagnostics.shared.record(.debug, "danmaku", "provider=\(provider) stage=\(stage) failed=\(failure.domain):\(failure.code) seconds=\(Int(Date().timeIntervalSince(started)))")
            }
            // The page was found: keep it for the next episode, and say its comments couldn't be fetched.
            return stage == "comments" ? Outcome(mapping: mapping, unreachable: true) : Outcome()
        }
    }
    /// An official page's comments: the platform's own feed (`PlatformDanmaku`, no server name then), and the comment
    /// servers when it has none, can't be read or takes longer than `platformWait`.
    private func pageComments(_ safe: URL, provider: String, ticket: MediaCache.Ticket) async throws -> (comments: [CatalogDanmakuComment], server: String?) {
        typealias Answer = Result<(comments: [CatalogDanmakuComment], server: String?), any Error>
        let answers = try await DanmakuHedge.ask(2, every: platformWait) { index -> Answer in
            do {
                if index == 1 {
                    let found = try await serverComments(safe, provider: provider, ticket: ticket)
                    return .success((found.comments, found.server))
                }
                return .success((try await PlatformDanmaku.comments(page: safe, http: http) ?? [], nil))
            } catch {
                try Self.checkCancellation(error)
                if index == 0 { Diagnostics.shared.record(.debug, "danmaku", "provider=\(provider) platform feed failed=\((error as NSError).domain):\((error as NSError).code)") }
                return .failure(error)
            }
        } accepts: { answer in (try? answer.get())?.comments.isEmpty == false }
        // The feed's "none" says less than the servers' failure: a page they are down for is "unavailable".
        guard let last = answers.last(where: { answer in (try? answer.get())?.comments.isEmpty == false }) ?? answers.last(where: { answer in
            if case .success(let found) = answer { return found.server != nil }
            return true
        }) ?? answers.last else { throw URLError(.cannotConnectToHost) }
        return try last.get()
    }
    /// dmku first; the backup when dmku fails, has no comments for the page, or hasn't answered within `pageServerWait`.
    /// It took about 20 s to fail on every page, with no comments until then (#8908).
    private func serverComments(_ safe: URL, provider: String, ticket: MediaCache.Ticket) async throws -> (comments: [CatalogDanmakuComment], server: String) {
        var servers = [(name: "dmku", server: dmkuServer, query: [URLQueryItem(name: "ac", value: "dm"), .init(name: "url", value: safe.absoluteString)])]
        if let backupServer {
            servers.append((backupServer.host() ?? "backup", backupServer, [.init(name: "type", value: "json"), .init(name: "id", value: safe.absoluteString)]))
        }
        // A server that just failed is skipped for a while, and the next one asked at once — but only
        // for the page it failed on, so a new episode asks it again (#3473).
        let asked = servers.filter { entry in
            guard let paused = pausedPage(entry.server), paused.isEmpty || paused == safe.absoluteString else { return true }
            Diagnostics.shared.record(.debug, "danmaku", "provider=\(provider) server=\(entry.name) skipped=paused")
            return false
        }
        let answers = try await DanmakuHedge.ask(asked.count, every: pageServerWait) { index -> (name: String, result: Result<[CatalogDanmakuComment], Error>) in
            let (name, server, query) = asked[index]
            var url = URLComponents(url: server, resolvingAgainstBaseURL: false)!
            url.queryItems = query
            do {
                return (name, .success(try CatalogDanmakuParser.parse(await http.send(URLRequest(url: url.url!, timeoutInterval: 35)))))
            } catch {
                // Given up for the other server's answer, or the viewer left: not the server's failure.
                try Self.checkCancellation(error)
                if Self.serverFailed(error) {
                    cache.store(Data(safe.absoluteString.utf8), for: Self.pauseKey(server), kind: .lookup, ttl: Self.serverPause, ticket: ticket)
                }
                Diagnostics.shared.record(.debug, "danmaku", "provider=\(provider) server=\(name) failed=\((error as NSError).domain):\((error as NSError).code)")
                return (name, .failure(error))
            }
        } accepts: { answer in (try? answer.result.get())?.isEmpty == false }
        var comments: [CatalogDanmakuComment] = [], source = "dmku", failure: Error = URLError(.cannotConnectToHost), answered = false
        for answer in answers {
            switch answer.result {
            case .success(let found): comments = found; source = answer.name; answered = true
            case .failure(let error): failure = error
            }
        }
        if !answered { throw failure }
        return (comments, source)
    }
    private func dandan(_ context: PlaybackHistoryContext, cached: DanmakuMapping?, searches: Bool = true, fileName: String? = nil) async -> Outcome {
        do {
            let client = try CatalogDanmakuClient(address: dandanServer, transport: http, credentials: dandanCredentials)
            var mapping = cached, unlisted = false
            if mapping?.track(for: context , matchingMode: titleMatchingMode) == nil, searches {
                func listed(_ keyword: String) async throws -> CatalogDanmakuAnime? {
                    CatalogDanmakuMatcher.anime(title: context.videoName, matchingMode: titleMatchingMode, in: try await client.search(keyword))
                }
                var anime = try await listed(CatalogDanmakuMatcher.withoutReleaseNotes(context.videoName))
                let dated = CatalogDanmakuMatcher.trailingYear(context.videoName)
                if anime == nil, let dated { anime = try await listed(dated.title) }
                if let anime {
                    let episodes = try await client.episodes(anime)
                    // The year is kept for a title that ends in one: it is matched without it only by that year (#9590).
                    mapping = DanmakuMapping(provider: "dandan", title: anime.title, year: dated == nil ? nil : anime.year,
                        tracks: episodes.map { DanmakuTrack(number: CatalogDanmakuMatcher.episodeNumber($0.title), title: $0.title, id: $0.id) })
                } else { unlisted = true }
            }
        guard let mapping, let track = mapping.track(for: context, matchingMode: titleMatchingMode), let id = track.id else {
                // The title found nothing: a file is matched by its own name, one request (#7420).
                if let fileName, let result = try await fileMatch(fileName, context: context, client: client, source: "Dandanplay") {
                    return Outcome(result: result, mapping: mapping, responded: true, unlisted: unlisted)
                }
                return Outcome(mapping: mapping, responded: true, unlisted: unlisted)
            }
            let comments = try await client.comments(CatalogDanmakuEpisode(id: id, title: track.title))
            try Task.checkCancellation()
            return Outcome(result: AutomaticDanmakuResult(comments: comments, track: mapping.title + " · " + track.title,
                source: "Dandanplay", state: comments.isEmpty ? "unmatched" : "loaded"), mapping: mapping, responded: true)
        } catch is DandanplayLimitReached {
            DandanplayPause.pause(dandanServer)
            Diagnostics.shared.record(.debug, "danmaku", "provider=dandan limit reached; not asked for \(Int(DandanplayPause.length / 60)) min")
            return Outcome()
        } catch { return Outcome() }
    }
}

/// Asks servers in order, without letting a slow one hold up the next.
enum DanmakuHedge {
    private enum Event<Answer: Sendable>: Sendable { case answer(Int, Answer), waited(Int) }

    /// The answers in the order they came, ending with the first that `accepts` takes, if any. The next server is asked
    /// when the one before it has answered without that, or after `wait` when `early` allows it to be asked by then.
    static func ask<Answer: Sendable>(_ count: Int, every wait: Duration, early: @escaping @Sendable (Int) -> Bool = { _ in true },
                                      _ ask: @escaping @Sendable (Int) async throws -> Answer,
                                      accepts: @Sendable (Answer) -> Bool) async throws -> [Answer] {
        guard count > 0 else { return [] }
        return try await withThrowingTaskGroup(of: Event<Answer>.self) { group in
            var answers: [Answer] = [], started = 0
            func start() {
                let index = started
                started += 1
                group.addTask { .answer(index, try await ask(index)) }
                if started < count, early(started) {
                    group.addTask { try? await Task.sleep(for: wait); return .waited(index) }
                }
            }
            start()
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .answer(_, let answer):
                    answers.append(answer)
                    if accepts(answer) || answers.count == count { group.cancelAll(); return answers }
                    // Nothing is left running, or the newest one said no: go on at once.
                    if started < count, answers.count == started || early(started) { start() }
                case .waited(let index):
                    if index == started - 1, started < count { start() }
                }
            }
            return answers
        }
    }
}

/// The viewer's danmaku servers in order (#1408): each is asked until one has comments. Each keeps its own caches and
/// matches; a show picked by hand on one of them asks that one first, so its next episodes follow the pick.
public struct DanmakuChain: Sendable {
    public let resolvers: [DanmakuResolver]
    /// How long a server has before the next one is asked as well.
    var serverWait: Duration = .seconds(6)
    public init(_ resolvers: [DanmakuResolver]) { self.resolvers = resolvers.isEmpty ? [DanmakuResolver()] : resolvers }
    public var primary: DanmakuResolver { resolvers[0] }
    public func hasPick(for context: PlaybackHistoryContext) -> Bool { resolvers.contains { $0.hasPick(for: context) } }
    public func forget(_ context: PlaybackHistoryContext) { for resolver in resolvers { resolver.forget(context) } }
    public func forgetPick(_ context: PlaybackHistoryContext) { for resolver in resolvers { resolver.forgetPick(context) } }
    public func forgetUnreachableServers() { for resolver in resolvers { resolver.forgetUnreachableServers() } }
    /// `first` (the source's own comments, #4044) is asked before any server, whichever comes first in the list, unless
    /// a show was picked by hand; what it finds is kept with the first server. With one server its answer is returned as
    /// it is; with more, "unavailable" when any of them couldn't be asked.
    public func resolve(_ context: PlaybackHistoryContext, ticket: MediaCache.Ticket? = nil,
                        first: (@Sendable (PlaybackHistoryContext) async -> AutomaticDanmakuResult?)? = nil,
                        savedOnly: Bool = false, lookup: DanmakuResolver.Lookup = .init()) async throws -> AutomaticDanmakuResult {
        let ticket = ticket ?? primary.cache.ticket()
        let picked = resolvers.filter { $0.hasPick(for: context) }
        let ordered = picked + resolvers.filter { resolver in !picked.contains { $0.dandanServer == resolver.dandanServer } }
        if picked.isEmpty, !savedOnly, let first {
            if let cached = primary.cachedResult(context), !cached.comments.isEmpty { return cached }
            if let result = await first(context), !result.comments.isEmpty {
                try Task.checkCancellation()
                primary.cache(result, for: context, ticket: ticket)
                return result
            }
        }
        // In the viewer's order, but a slow server doesn't hold up the ones after it: three asked one by one took a
        // minute (#8908). A show picked by hand waits for its own server, and the built-in services, whose requests are
        // few and shared by every install, wait for the viewer's servers to finish.
        let answers = try await DanmakuHedge.ask(ordered.count, every: serverWait, early: { picked.isEmpty && !savedOnly && ordered[$0].isCustomServer }) {
            try await ordered[$0].resolve(context, ticket: ticket, savedOnly: savedOnly, lookup: lookup)
        } accepts: { !$0.comments.isEmpty }
        if let last = answers.last, !last.comments.isEmpty || resolvers.count == 1 { return last }
        let unavailable = answers.contains { $0.state == "unavailable" }
        return AutomaticDanmakuResult(comments: [], track: "", source: "", state: unavailable ? "unavailable" : "unmatched")
    }
}

/// When a Dandanplay server last said its request limit was used up. Automatic matching leaves that server alone
/// for a while after, rather than spend each episode's wait on a request it would refuse. Picking comments by hand
/// still asks it and shows why when it refuses.
enum DandanplayPause {
    static let length: TimeInterval = 3600
    nonisolated(unsafe) private static var until: [String: Date] = [:]
    private static let lock = NSLock()
    static func isPaused(_ server: String, now: Date = .now) -> Bool { lock.withLock { (until[server] ?? .distantPast) > now } }
    static func pause(_ server: String, now: Date = .now) { lock.withLock { until[server] = now.addingTimeInterval(length) } }
}
