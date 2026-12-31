import Foundation
import Testing
@testable import TVCore

private final class MockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let status: Int
        let body: String
        if path == "/failure" { status = 503; body = "Unavailable" }
        else if path == "/subscription" {
            status = 200
            body = request.value(forHTTPHeaderField: "User-Agent") == HTTPClient.subscriptionUserAgent
                ? #"{"sites":[{"key":"中文","type":4,"api":"./api"}]}"#
                : "<!doctype html><html>Landing page</html>"
        } else if path == "/short-links" {
            status = 200
            body = #"{"sites":[{"key":"py","type":3,"api":"https://example.com/s/py"},{"key":"jar","type":3,"api":"https://example.com/s/jar"},{"key":"gone","type":3,"api":"https://example.com/failure"},{"key":"csp","type":3,"api":"csp_Test"},{"key":"js","type":3,"api":"https://example.com/s/js?id=7"},{"key":"bare","type":3,"api":"https://example.com/s/bare"}]}"#
        } else if path == "/s/py" {
            status = 200; body = "# -*- coding: utf-8 -*-\nimport sys\nsys.path.append('..')\nfrom base.spider import Spider as BaseSpider\n"
        } else if path == "/s/js" {
            status = 200; body = "import { Crypto } from 'assets://js/lib/cat.js';\nexport default { init, home, category, detail, play, search };\n"
        } else if path == "/s/bare" {
            status = 200; body = "import json\n\nclass Spider:\n    def homeContent(self, filter):\n        return {}\n"
        } else if path == "/s/jar" {
            status = 200; body = "PK\u{03}\u{04}from base.spider import Spider"
        } else if path == "/headers" {
            status = request.value(forHTTPHeaderField: "User-Agent") == "Custom" ? 200 : 403
            body = "#EXTM3U\n#EXTINF:-1,Channel\nhttps://example.com/live.m3u8"
        } else if path == "/missing-id" {
            status = 200; body = #"{"list":[{"vod_play_from":"自动","vod_play_url":"1$opaque-episode"}]}"#
        } else if path == "/x/player/playurl" {
            status = 200
            body = #"{"code":0,"data":{"format":"mp4","durl":[{"url":"https://cdn.example.com/video.mp4"}]}}"#
        } else if path == "/login" {
            status = 200; body = #"{"parse":0,"url":"","errMsg":"未扫码登录无法观看"}"#
        } else if path == "/qualities" {
            status = 200; body = #"{"parse":0,"url":["480P","https://example.com/480.mp4","360P","https://example.com/360.mp4"]}"#
        } else if path == "/cenc" {
            status = 200
            body = #"{"url":"https://cdn.example.com/film.mp4","decryptKey":"00112233445566778899aabbccddeeff","danmaku":"https://example.com/comments.xml"}"#
        } else if path == "/subs" {
            status = 200
            body = #"{"parse":0,"url":"https://cdn.example.com/film.mkv","subs":[{"name":"film.chs.srt","url":"http://127.0.0.1:9978/proxy?do=quark&type=sub","lang":"chs","format":"application/x-subrip"}]}"#
        } else if path == "/paged" {
            // Three pages of search results; the last page repeats, as some sources do.
            let page = min(3, Int(query.first(where: { $0.name == "pg" })?.value ?? "1") ?? 1)
            status = 200; body = #"{"pagecount":4,"list":[{"vod_id":"p\#(page)a","vod_name":"A"},{"vod_id":"p\#(page)b","vod_name":"B"}]}"#
        } else if path == "/cms" {
            // A CMS API: its home answer has no posters; `ac=detail` for those ids has them, in another order.
            status = 200
            if query.contains(where: { $0.name == "ac" && $0.value == "detail" }) {
                let ids = query.first(where: { $0.name == "ids" })?.value ?? ""
                body = ids == "7,8"
                    ? #"{"list":[{"vod_id":8,"vod_name":"B","vod_pic":"https://img.example.com/b.jpg"},{"vod_id":7,"vod_name":"A","vod_pic":"https://img.example.com/a.jpg"}]}"#
                    : #"{"list":[]}"#
            } else {
                body = #"{"class":[{"type_id":1,"type_name":"Movie"}],"list":[{"vod_id":7,"vod_name":"A","vod_remarks":"HD"},{"vod_id":8,"vod_name":"B"},{"vod_id":9,"vod_name":"C","vod_pic":"https://img.example.com/c.jpg"}]}"#
            }
        } else if path == "/bili" {
            status = 200; body = #"{"parse":0,"url":["480P","http://127.0.0.1:-1/proxy?do=bili&aid=123&cid=456&qn=32&type=mpd"]}"#
        } else if query.contains(where: { $0.name == "play" }) {
            status = 200
            body = path == "/parse" ? #"{"parse":1,"url":"https://example.com/watch/1"}"# : #"{"parse":0,"url":"https://example.com/video.m3u8","header":"{\"Referer\":\"https://example.com/\"}"}"#
        } else { status = 200; body = #"{"class":[{"type_id":1,"type_name":"Movie"}],"list":[{"vod_id":12,"vod_name":"Test"}],"pagecount":"3"}"# }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private func client() -> HTTPClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockProtocol.self]
    return HTTPClient(session: URLSession(configuration: config))
}
@Test func httpErrorsSurfaceStatus() async {
    await #expect(throws: (any Error).self) { try await client().get(URL(string: "https://example.com/failure")!) }
}
@Test func subscriptionUserAgentIsSentToPlaylist() async throws {
    let source = LiveSource(name: "Live", url: URL(string: "https://example.com/headers")!, headers: ["User-Agent": "Custom"])
    let channels = try await client().channels(source)
    #expect(channels.count == 1)
    #expect(channels[0].headers["User-Agent"] == "Custom")
}
@Test func standardCatalogAndPlaybackContract() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api","header":{"User-Agent":"SiteAgent"}},{"key":"b","type":4,"api":"/parse"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let home = try await api.home()
    #expect(home.categories.first?.id == "1")
    #expect(home.videos.first?.id == "12")
    #expect(home.pageCount == 3)
    let episode = Episode(id: "1", name: "Episode", address: "opaque-value", flag: "A")
    let play = try await api.playback(episode)
    #expect(play.url.absoluteString == "https://example.com/video.m3u8")
    #expect(play.headers["Referer"] == "https://example.com/")
    #expect(play.headers["User-Agent"] == "SiteAgent")
    let parseAPI = CatalogClient(site: sub.sites[1], origin: base, http: client())
    await #expect(throws: (any Error).self) { try await parseAPI.playback(episode) }
}

@Test func playbackSurfacesProviderLoginReason() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/login"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    do {
        _ = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
        Issue.record("Expected the provider's login error")
    } catch { #expect(error.localizedDescription == "未扫码登录无法观看") }
}

/// #3521: a line that won't play (a drive account full or signed out) doesn't pause its source in Global Search; the
/// source's own failures still do.
@Test @MainActor func failingLinesDoNotPauseTheSourceInSearch() async throws {
    // `SourceHealth.shared` keeps its records on disk: a fresh origin each run.
    let base = URL(string: "https://lines-\(UUID().uuidString).example/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"lines","type":4,"api":"https://example.com/failure"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    for _ in 0..<3 { _ = try? await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: "")) }
    #expect(!SourceHealth.shared.paused(sub.sites[0], origin: base))
    for _ in 0..<2 { _ = try? await api.list(category: nil, query: "movie", page: 1) }
    #expect(SourceHealth.shared.paused(sub.sites[0], origin: base))
}

@Test func playResultDanmakuFollowsTheCENCStream() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/cenc"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let channel = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
    #expect(channel.url.scheme == CENCStreams.scheme)
    #expect(DanmakuSource.feed(for: channel.url) == "https://example.com/comments.xml")
}

@Test func playResultSubtitleFilesReachThePlayer() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/subs"}]}"#.utf8), origin: base)
    let api = CatalogClient(site: sub.sites[0], origin: base, http: client())
    let channel = try await api.playback(Episode(id: "a", name: "Episode", address: "id", flag: ""))
    #expect(channel.url.absoluteString == "https://cdn.example.com/film.mkv")
    #expect(channel.subtitles == [ExternalSubtitle(name: "film.chs.srt", url: URL(string: "http://127.0.0.1:9978/proxy?do=quark&type=sub")!,
                                                   language: "chs", format: "application/x-subrip")])
    // Saved channels leave them out: a plugin's addresses last one session.
    let saved = try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(channel))
    #expect(saved.subtitles.isEmpty && saved.url == channel.url)
}

private actor SearchCollector {
    var results: [SearchSourceResult] = []
    func append(_ result: SearchSourceResult) { results.append(result) }
}

@Test func globalSearchPreservesSourceIdentityAndIsolatesFailure() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"first","type":1,"api":"/api"},{"key":"second","type":4,"api":"/api"},{"key":"broken","type":4,"api":"/failure"},{"key":"disabled","type":1,"api":"/api","searchable":0},{"key":"excluded","type":1,"api":"/api","searchable":2},{"key":"unsupported","type":0,"api":"/api"}]}"#.utf8), origin: base)
    let collector = SearchCollector()
    await GlobalSearch.search(sites: sub.sites, origin: base, jarURL: nil, query: "  movie  ", http: client(), concurrency: 2) {
        await collector.append($0)
    }
    let results = await collector.results
    #expect(Set(results.map(\.id)) == ["first", "second", "broken"])
    #expect(results.filter { $0.page?.videos.first?.id == "12" }.count == 2)
    #expect(results.first { $0.id == "broken" }?.error != nil)
    #expect(results.first { $0.id == "first" }?.page?.pageCount == 3)
}

@Test @MainActor func searchSessionRetainsResultsAndReusesRecentSearch() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("first", config: sub)
    await model.task?.value
    #expect(model.videoCount == 1)
    #expect(!model.busy)
    #expect(model.activeSources.isEmpty)
    model.search("second", config: sub)
    await model.task?.value
    model.search("first", config: sub)
    #expect(!model.busy) // Cached results are available synchronously.
    #expect(model.keyword == "first")
    #expect(model.videoCount == 1)
    #expect(model.completed == model.total)
    model.reset()
    #expect(model.results.isEmpty)
    #expect(model.keyword.isEmpty)
}

@Test @MainActor func replacingSearchDiscardsOldCompletion() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"},{"key":"b","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("old", config: sub)
    let old = model.task
    model.search("new", config: sub)
    #expect(old?.isCancelled == true)
    await old?.value
    await model.task?.value
    #expect(model.keyword == "new")
    #expect(model.results.count == 2)
    #expect(model.completed == 2)
    #expect(!model.busy)
}

@Test @MainActor func stoppedSearchResumesAndSubscriptionChangeInvalidatesCache() async throws {
    let base = URL(string: "https://example.com/config")!
    let json = Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8)
    let sub = try Subscription.parse(json, origin: base)
    let model = SearchModel(http: client())
    model.search("first", config: sub)
    let stopped = model.task
    model.stop()
    await stopped?.value
    #expect(model.stopped)
    #expect(model.results.isEmpty)
    model.resume(config: sub)
    await model.task?.value
    #expect(model.videoCount == 1)
    let changed = try Subscription.parse(json, origin: URL(string: "https://other.example/config")!)
    model.search("first", config: changed)
    #expect(model.busy)
    await model.task?.value
    #expect(model.videoCount == 1)
}

/// #3522: Retry failed sources works while the search is still running; it asks the failed sources and the ones still
/// to answer.
@Test @MainActor func failedSourcesRetryWhileTheSearchRuns() async throws {
    let base = URL(string: "https://retry-\(UUID().uuidString).example/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"bad","type":4,"api":"https://example.com/failure"},{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("movie", config: sub)
    await model.task?.value
    #expect(model.failures.map(\.id) == ["bad"])
    // As if the failure had come in while the other source was still searching.
    model.results.removeAll { $0.id == "a" }; model.completed = 1; model.busy = true
    model.resume(config: sub, retryFailures: true)
    #expect(model.busy)
    await model.task?.value
    #expect(!model.busy)
    #expect(model.completed == model.total)
    #expect(model.results.map(\.id).sorted() == ["a", "bad"])
    #expect(model.videoCount == 1)
}

/// #11621: answers left out for size were never asked again by Retry, and removed failures kept
/// their disk room, so each retry counted them again.
@Test @MainActor func retryAsksOmittedSourcesAndFreesDiskRoom() async throws {
    let base = URL(string: "https://retry-budget-\(UUID().uuidString).example/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"bad","type":4,"api":"https://example.com/failure"},{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let store = try SearchResultStore(url: FileManager.default.temporaryDirectory
        .appendingPathComponent("search-retry-\(UUID().uuidString)/SearchResults.sqlite"))
    defer { Database.remove(store.url) }
    let model = SearchModel(http: client(), store: store)
    // No room for any answer: both sources are left out, counted but not kept.
    model.payloadBudget = SearchPayloadBudget(maximumBytes: 1, maximumItems: 1)
    model.search("movie", config: sub)
    await model.task?.value
    #expect(model.results.isEmpty && model.completed == 2 && model.total == 2)
    // Room again: Retry asks both, the paged source answers, the failure is kept as a failure.
    model.payloadBudget = SearchPayloadBudget()
    model.resume(config: sub, retryFailures: true)
    await model.task?.value
    #expect(model.completed == model.total)
    #expect(model.results.map(\.id).sorted() == ["bad", "p"])
    #expect(model.videoCount == 2)
    // The disk allowance holds each kept answer once, not the removed ones as well.
    let kept = model.results.reduce(SearchPayloadBudget.Cost()) { $0 + SearchPayloadBudget.cost($1) }
    #expect(model.diskBudget.used == kept)
    // Retrying again still holds each answer once.
    model.resume(config: sub, retryFailures: true)
    await model.task?.value
    #expect(model.diskBudget.used == kept)
}

@Test func subscriptionUsesTVBoxIdentityWithChineseDomain() async throws {
    let url = try WebAddress.resolve("http://肥猫.net/subscription")
    let config = try await client().subscription(url)
    #expect(config.sites.first?.key == "中文")
    #expect(config.origin.host == "xn--z7x900a.net")
    let (browserData, _) = try await client().get(url)
    #expect(String(decoding: browserData, as: UTF8.self).contains("Landing page"))
}
/// Mursor's iptv.m3u answers, and its channels play, only for the user agent `qqlive`; a bare playlist has no `ua` field,
/// so people write it after the address as TVBox does after a channel's.
@Test func addressHeadersReachABarePlaylistAndItsChannels() async throws {
    let address = try WebAddress.resolve(typed: "https://example.com/headers?id=1&sign=a|User-Agent=Custom")
    guard case .subscription(let config) = try await client().subscriptionImport(address) else { Issue.record("not a subscription"); return }
    let live = try #require(config.lives.first)
    #expect(live.url.absoluteString == "https://example.com/headers?id=1&sign=a")
    #expect(live.headers == ["User-Agent": "Custom"])
    #expect(try await client().channels(live).first?.headers["User-Agent"] == "Custom")
    // The address keeps its suffix, so a refresh from the stored address sends it again.
    guard case .subscription(let again) = try await client().subscriptionImport(WebAddress.resolve(address.absoluteString)) else {
        Issue.record("refresh lost the headers"); return
    }
    #expect(again.lives.first?.headers == ["User-Agent": "Custom"])
    #expect(Subscription.headerSuffix(URL(string: "https://example.com/a.m3u?b=Mozilla%7Cua=Mozilla%2F5.0%20(X)&Referer=https://r.example/")!).headers
            == ["User-Agent": "Mozilla/5.0 (X)", "Referer": "https://r.example/"])
    // A `|` that belongs to the query is left alone.
    for text in ["https://example.com/a.m3u?ids=1%7C2", "https://example.com/a.m3u?q=a%7Cb=c", "https://example.com/headers"] {
        let url = URL(string: text)!
        let (same, headers) = Subscription.headerSuffix(url)
        #expect(same == url && headers.isEmpty)
    }
    await #expect(throws: (any Error).self) { try await client().subscriptionImport(URL(string: "https://example.com/headers")!) }
}
@Test func onlySpiderScriptsSniffAsPythonOrJavaScript() {
    #expect(Site.sniffedRuntime(Data("from base.spider import Spider\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("\t from base import spider\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("# from base.spider import Spider\n".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("var rule = {}; // from base.spider import".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("<html>from base.spider import Spider</html>".utf8)) == nil)
    // A spider of its own: a bare CatVod class, or a JavaScript spider object. A drpy rule needs an engine beside it.
    #expect(Site.sniffedRuntime(Data("class Spider(object):\n    def detailContent(self, ids):\n        pass\n".utf8)) == .python)
    #expect(Site.sniffedRuntime(Data("class Spider:\n    pass\n".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("<pre>\nclass Spider:\n    def homeContent(self):\n</pre>".utf8)) == nil)
    #expect(Site.sniffedRuntime(Data("globalThis.__JS_SPIDER__ = { homeContent() {}, detailContent() {} }".utf8)) == .javascript)
    #expect(Site.sniffedRuntime(Data("var rule = { title: 'x', detail: 1 }".utf8)) == nil)
}

@MainActor @Test func searchResultsLoadLaterPagesUntilASourceRunsDry() async throws {
    let base = URL(string: "https://example.com/config.json")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    func settle() async throws { for _ in 0..<200 where model.busy || model.loadingMore { try await Task.sleep(for: .milliseconds(20)) } }
    model.search("x", config: config)
    try await settle()
    #expect(model.videos(for: "p").map(\.id) == ["p1a", "p1b"])
    #expect(model.canLoadMore(nil))
    model.loadMore(nil, config: config); try await settle()
    model.loadMore("p", config: config); try await settle()
    #expect(model.videos(for: "p").map(\.id) == ["p1a", "p1b", "p2a", "p2b", "p3a", "p3b"])
    // Page 4 repeats page 3: nothing new, so the source is done although it claimed four pages.
    model.loadMore("p", config: config); try await settle()
    #expect(!model.canLoadMore("p") && model.batches.count == 2)
}

@Test @MainActor func returningToSearchFollowsTheNewSourceOrderAndKeepsLaterPages() async throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let order = SourceOrder(defaults: defaults)
    let base = URL(string: "https://order-\(UUID().uuidString).example/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/paged"},{"key":"b","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    order.save(sub.sites, origin: base)
    order.enabled = true
    let model = SearchModel(http: client(), store: nil)
    model.order = order
    model.search("x", config: sub)
    await model.task?.value
    model.loadMore(nil, config: sub)
    await model.moreTask?.value
    #expect(model.matches.map(\.id) == ["a", "b"])
    model.leave()
    // A background refresh changed the subscription's own order. Turning off the viewer's order
    // should restore the order this search started with.
    let refreshed = Subscription(origin: base, importedAt: sub.importedAt.addingTimeInterval(60),
                                 sites: [sub.sites[1], sub.sites[0]], lives: [], raw: [:])
    order.save(refreshed.sites, origin: base)
    model.refreshSourceOrder(config: refreshed)
    model.resumeSuspended(config: refreshed)
    #expect(model.matches.map(\.id) == ["b", "a"])
    #expect(model.batches.map(\.source) == ["a", "b"])
    #expect(model.task == nil && model.moreTask == nil)
    order.enabled = false
    model.refreshSourceOrder(config: refreshed)
    #expect(model.matches.map(\.id) == ["a", "b"])
}

@Test @MainActor func leavingCompletedSearchCancelsPaginationWithoutLosingItsCursor() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"p","type":4,"api":"/paged"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("x", config: sub)
    await model.task?.value
    model.loadMore(nil, config: sub)
    let oldPage = model.moreTask
    model.suspend()
    await oldPage?.value
    #expect(!model.loadingMore)
    #expect(model.batches.isEmpty)
    #expect(model.canLoadMore(nil))
    model.loadMore(nil, config: sub)
    #expect(model.moreTask == nil) // A hidden scroll sentinel cannot restart pagination.
    model.resumeSuspended(config: sub)
    model.loadMore(nil, config: sub)
    await model.moreTask?.value
    #expect(model.batches.map(\.page) == [2])
}

@Test @MainActor func explicitStopDoesNotResumeWhenEnteringDetail() async throws {
    let base = URL(string: "https://example.com/config")!
    let sub = try Subscription.parse(Data(#"{"sites":[{"key":"a","type":4,"api":"/api"}]}"#.utf8), origin: base)
    let model = SearchModel(http: client())
    model.search("x", config: sub)
    let old = model.task
    model.stop()
    await old?.value
    model.suspend()
    model.resumeSuspended(config: sub)
    #expect(!model.busy && model.results.isEmpty)
}
