import Foundation
import Testing
@testable import TVCore

/// Serialized: two tests switch the setting, which every request reads.
@Suite(.serialized) struct MetadataProxyTests {
    let base = URL(string: "https://yingxia-tmdb.getmegaportal.com/v1/")!

    private func relayed(_ address: String) -> String? {
        MetadataProxy.relayed(URL(string: address)!, base: base)?.absoluteString
    }

    @Test func relaysPicturesAndLookupsOfTheListedHosts() {
        #expect(relayed("https://images.tmdb.org/t/p/w500/abc.jpg") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/images.tmdb.org/t/p/w500/abc.jpg")
        #expect(relayed("http://image.tmdb.org/t/p/original/abc.png") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/image.tmdb.org/t/p/original/abc.png")
        #expect(relayed("https://img9.doubanio.com/view/photo/s_ratio_poster/public/p1.webp") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/img9.doubanio.com/view/photo/s_ratio_poster/public/p1.webp")
        #expect(relayed("https://m.douban.com/rexxar/api/v2/subject_collection/tv_hot/items?start=0&count=30")
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/m.douban.com/rexxar/api/v2/subject_collection/tv_hot/items?start=0&count=30")
        // The query keeps its encoding.
        #expect(relayed("https://www.douban.com/j/search_suggest?q=%E5%BA%86%E4%BD%99%E5%B9%B4")
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/www.douban.com/j/search_suggest?q=%E5%BA%86%E4%BD%99%E5%B9%B4")
        #expect(relayed("https://api.graphql.imdb.com/") == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/api.graphql.imdb.com/")
        // The default badge pack and its pictures; the other pack users shared.
        #expect(relayed(BadgePack.defaultAddress)
            == "https://yingxia-tmdb.getmegaportal.com/v1/proxy/streambridge-studio-markers.vercel.app/badges-noframe.json")
        #expect(relayed("https://streambridge-studio-markers.vercel.app/badges/tint19n/stream-001.png") != nil)
        #expect(relayed("https://raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/pppboom.json") != nil)
        #expect(relayed("https://raw.githubusercontent.com/zxxlxj/rex-m/main/xijing-club/resource-icons/stream-001.png") != nil)
    }

    @Test func leavesEverythingElseAlone() {
        for address in [
            "https://imdb-video.media-imdb.com/vi1/1080p.mp4", "https://example.com/poster.jpg", "https://y.gtimg.cn/music/a.jpg",
            "https://imgx.doubanio.com/a.jpg", "https://img1.doubanio.com.evil.com/a.jpg", "https://images.tmdb.org:8443/t/p/w500/a.jpg",
            "https://api.trakt.tv/sync", "file:///tmp/a.jpg", "https://raw.githubusercontent.com/someone/tvbox/main/config.json",
        ] { #expect(relayed(address) == nil, "\(address)") }
    }

    @Test func isOnUntilTurnedOff() {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(MetadataProxy.enabled)
        UserDefaults.standard.set(false, forKey: key)
        #expect(!MetadataProxy.enabled)
    }

    /// The Worker's own failure, or no Worker at all, falls back to the host itself; its real answers don't.
    @Test func fallsBackToTheHostWhenTheWorkerFails() async throws {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        let worker = MetadataProxy.relayed(URL(string: "https://query.wikidata.org/sparql")!)!.host()!
        AgentStubProtocol.register("query.wikidata.org") { _, _ in .init(text: "direct") }
        let session = AgentStubProtocol.session()
        let request = URLRequest(url: URL(string: "https://query.wikidata.org/sparql?query=x")!)

        for status in [502, 429] {
            AgentStubProtocol.register(worker) { _, _ in .init(status: status, text: "worker") }
            let (data, _) = try await MetadataProxy.data(for: request, session: session)
            #expect(String(decoding: data, as: UTF8.self) == "direct", "\(status)")
        }
        // A Worker from before the relay answers its own 404, unmarked.
        AgentStubProtocol.register(worker) { _, _ in .init(status: 404, text: "worker") }
        let (unmarked, _) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: unmarked, as: UTF8.self) == "direct")
        AgentStubProtocol.register(worker) { request, _ in
            .init(status: request.url?.path().hasSuffix("/proxy/query.wikidata.org/sparql") == true ? 404 : 500,
                  headers: ["x-yingxia-proxy": "1"], text: "worker")
        }
        let (data, response) = try await MetadataProxy.data(for: request, session: session)
        #expect(String(decoding: data, as: UTF8.self) == "worker")
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
    }

    @Test func requestsKeepTheirMethodHeadersAndBodyAndStayDirectWhenOff() {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        var request = URLRequest(url: URL(string: "https://api.graphql.imdb.com/")!)
        request.httpMethod = "POST"
        request.setValue("imdb-web-next", forHTTPHeaderField: "x-imdb-client-name")
        request.httpBody = Data("{}".utf8)

        UserDefaults.standard.set(false, forKey: key)
        #expect(MetadataProxy.route(request).url == request.url)

        UserDefaults.standard.set(true, forKey: key)
        let routed = MetadataProxy.route(request)
        #expect(routed.url?.path().hasSuffix("/proxy/api.graphql.imdb.com/") == true)
        #expect(routed.httpMethod == "POST")
        #expect(routed.value(forHTTPHeaderField: "x-imdb-client-name") == "imdb-web-next")
        #expect(routed.httpBody == Data("{}".utf8))
        let video = URL(string: "https://imdb-video.media-imdb.com/vi1/1080p.mp4")!
        #expect(MetadataProxy.route(video) == video)
    }

    /// A cover that failed one way is asked for again once the setting sends it the other way (#9904).
    @Test func aSwitchedSettingIsNoticed() async {
        let key = MetadataProxy.key
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let cover = URL(string: "https://image.tmdb.org/t/p/w500/abc.jpg")!
        // Switched already while the cover was being asked for.
        UserDefaults.standard.set(false, forKey: key)
        #expect(await MetadataProxy.changed(from: true, for: cover))
        // An address the setting doesn't touch has nothing to wait for.
        #expect(await !MetadataProxy.changed(from: false, for: URL(string: "https://example.com/poster.jpg")!))
        // A card gone from the screen stops waiting.
        let waiting = Task { await MetadataProxy.changed(from: false, for: cover) }
        waiting.cancel()
        #expect(await !waiting.value)
    }
}
