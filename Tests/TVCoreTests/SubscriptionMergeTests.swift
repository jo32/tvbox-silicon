import Foundation
import Testing
@testable import TVCore

private let first = URL(string: "https://one.example/tv/a.json")!
private let second = URL(string: "https://two.example/box/b.json")!
private func subscription(_ document: [String: Any], origin: URL) throws -> Subscription {
    try Subscription.parse(JSONSerialization.data(withJSONObject: document), origin: origin)
}
private func site(_ key: String, _ name: String, type: Int, api: String) -> [String: Any] {
    ["key": key, "name": name, "type": type, "api": api]
}

@Test func mergedSourcesKeepTheirOwnSubscription() throws {
    let a = try subscription(["spider": "./a.jar", "sites": [site("vod", "A", type: 1, api: "./api.php"), site("csp", "J", type: 3, api: "csp_A")]], origin: first)
    let b = try subscription(["spider": "./b.jar", "sites": [site("vod", "B", type: 1, api: "./api.php"), site("csp", "K", type: 3, api: "csp_B")]], origin: second)
    let merged = try #require(Subscription.merge([a, b]))
    #expect(merged.sites.map { $0.key } == ["vod", "csp", "vod@" + b.tag, "csp@" + b.tag])
    // Plugins, history and pins see the key the subscription wrote.
    #expect(merged.sites.map { $0.sourceKey } == ["vod", "csp", "vod", "csp"])

    // Callers pass the merged subscription's origin and spider; each source still uses its own.
    let vodB = CatalogClient(site: merged.sites[2], origin: merged.origin, jarURL: merged.spiderURL)
    #expect(try vodB.requestURL(["ac": "detail"]).host() == "two.example")
    #expect(vodB.jarURL?.absoluteString == "https://two.example/box/b.jar")
    let jarA = CatalogClient(site: merged.sites[1], origin: merged.origin, jarURL: merged.spiderURL)
    #expect(jarA.jarURL?.absoluteString == "https://one.example/tv/a.jar")
    #expect(Set(merged.pluginArchives.map { $0.lastPathComponent }) == ["a.jar", "b.jar"])

    // History and pins made before merging still find the first subscription's sources.
    let video = try #require(Video(json: ["vod_id": .string("1"), "vod_name": .string("V")], origin: second))
    let context = PlaybackHistoryContext(origin: merged.origin, site: merged.sites[2], video: video,
                                         episode: Episode(id: "1", name: "1", address: "x", flag: "f", videoID: "1"))
    #expect(context.origin == second && context.sourceKey == "vod")
}

@Test func sameSourceInTwoSubscriptionsAppearsOnce() throws {
    let a = try subscription(["sites": [site("x", "X", type: 1, api: "https://api.example/vod"), site("y", "Y", type: 1, api: "https://api.example/vod")]], origin: first)
    let b = try subscription(["sites": [site("z", "Z", type: 1, api: "https://api.example/vod"), site("w", "W", type: 1, api: "../box/other")]], origin: second)
    let merged = try #require(Subscription.merge([a, b]))
    // Repeats inside one subscription stay; the later subscription's copy is dropped.
    #expect(merged.sites.map { $0.key } == ["x", "y", "w"])
}

@Test func mirroredSubscriptionsShareTheirPluginSources() throws {
    // Mirrors of one subscription host the same spider at different addresses, with the same MD5.
    let md5 = ";md5;aa8d37525617af470b3b8dfc91db8669", other = ";md5;0123456789abcdef0123456789abcdef"
    func plugins(spider: String, jar: String) -> [String: Any] {
        var own = site("own", "O", type: 3, api: "csp_B")
        own["jar"] = jar
        return ["spider": spider, "sites": [site("csp", "J", type: 3, api: "csp_A"), own]]
    }
    let a = try subscription(plugins(spider: "./jar/fan.txt" + md5, jar: "./own.jar" + other), origin: first)
    let mirror = try subscription(plugins(spider: "https://img.example/poster.jpg" + md5, jar: "https://cdn.example/x.jar" + other), origin: second)
    #expect(try #require(Subscription.merge([a, mirror])).sites.map { $0.key } == ["csp", "own"])

    // Without a matching MD5, archives at different addresses may differ, so both stay.
    let unrelated = try subscription(plugins(spider: "https://img.example/poster.jpg" + other, jar: "https://cdn.example/x.jar"), origin: second)
    #expect(try #require(Subscription.merge([a, unrelated])).sites.count == 4)
    let undeclared = try subscription(plugins(spider: "./jar/fan.txt", jar: "./own.jar"), origin: second)
    #expect(try #require(Subscription.merge([a, undeclared])).sites.count == 4)
}

@Test func oneSubscriptionMergesToItself() throws {
    let a = try subscription(["spider": "./a.jar", "sites": [site("vod", "A", type: 1, api: "./api.php")], "parses": [["name": "p", "type": 1, "url": "https://p.example/?url="]]], origin: first)
    let merged = try #require(Subscription.merge([a]))
    #expect(merged.sites.map { $0.key } == a.sites.map { $0.key })
    #expect(merged.origin == a.origin && merged.spiderURL == a.spiderURL)
    #expect(merged.parseServices.count == 1)
    #expect(Subscription.merge([]) == nil)
}

@Test func livesAndParsesJoinWithoutRepeats() throws {
    let parse: [String: Any] = ["name": "p", "type": 1, "url": "https://p.example/?url="]
    let a = try subscription(["lives": [["name": "L", "url": "https://live.example/a.m3u"]], "parses": [parse]], origin: first)
    let b = try subscription(["lives": [["name": "L2", "url": "https://live.example/a.m3u"], ["name": "M", "url": "./m.txt"]],
                              "parses": [parse, ["name": "q", "type": 1, "url": "https://q.example/?url="]]], origin: second)
    let merged = try #require(Subscription.merge([a, b]))
    #expect(merged.lives.map { $0.url.absoluteString } == ["https://live.example/a.m3u", "https://two.example/box/m.txt"])
    #expect(merged.parseServices.map { $0.name } == ["p", "q"])
}

@Test func directoriesListTheirSubscriptions() throws {
    let urls = try JSONSerialization.data(withJSONObject: ["urls": [["name": "One", "url": "./one.json"], ["name": "Again", "url": "https://one.example/tv/one.json"]]])
    let entries = try #require(Subscription.directory(urls, origin: first))
    #expect(entries == [SubscriptionEntry(address: "https://one.example/tv/one.json", name: "One", enabled: false)])

    let house = try JSONSerialization.data(withJSONObject: ["storeHouse": [["sourceName": "Repo", "sourceUrl": "https://repo.example/dc"]]])
    #expect(Subscription.directory(house, origin: first)?.map { $0.title } == ["Repo"])

    let plain = try JSONSerialization.data(withJSONObject: ["sites": [site("a", "A", type: 1, api: "./a")]])
    #expect(Subscription.directory(plain, origin: first) == nil)
    #expect(SubscriptionEntry(address: "https://www.repo.example/dc").title == "repo.example · dc")
    #expect(SubscriptionEntry(address: "https://raw.githubusercontent.com/qist/tvbox/master/fty.json").title == "qist/tvbox · fty.json")
    #expect(SubscriptionEntry(address: "https://repo.example").title == "repo.example")
}

@Test func aSubscriptionEntryDecodesWithoutANote() throws {
    // Saved before notes existed: no note key, and the entry must still load.
    let old = Data(#"{"address":"https://one.example/tv/a.json","name":"One","enabled":false}"#.utf8)
    let entry = try JSONDecoder().decode(SubscriptionEntry.self, from: old)
    #expect(entry.note.isEmpty && !entry.enabled && entry.title == "One")
    let noted = SubscriptionEntry(address: entry.address, name: "One", note: "main")
    let roundTrip = try JSONDecoder().decode(SubscriptionEntry.self,
                                             from: JSONEncoder().encode(noted))
    #expect(roundTrip == noted)
}

@Test func aSubscriptionNameReplacesItsAddressAndBlankFallsBack() {
    let address = "https://raw.githubusercontent.com/qist/tvbox/master/fty.json"
    #expect(SubscriptionEntry(address: address).title == "qist/tvbox · fty.json")
    #expect(SubscriptionEntry(address: address, name: " 饭太硬 ").title == "饭太硬")
    #expect(SubscriptionEntry(address: address, name: "  ").title == "qist/tvbox · fty.json")
}

@Test func aBareCMSAddressImportsAsItsOwnSource() throws {
    // A MacCMS endpoint answers its catalogue, not a configuration (#3441).
    let cms = try subscription([
        "code": 1, "msg": "数据列表", "page": 1, "pagecount": 9, "limit": "20", "total": 171,
        "class": [["type_id": 1, "type_pid": 0, "type_name": "电影"], ["type_id": 2, "type_pid": 0, "type_name": "电视剧"]],
        "list": [["vod_id": 42, "vod_name": "示例", "type_id": 1, "vod_remarks": "HD"]],
    ], origin: URL(string: "https://jkunzyapi.example/api.php/provide/vod")!)
    #expect(cms.sites.count == 1)
    #expect(cms.sites[0].type == 1)
    #expect(cms.sites[0].api == "https://jkunzyapi.example/api.php/provide/vod")
    #expect(cms.sites[0].name == "jkunzyapi.example")
    #expect(cms.sites[0].runtime == .api)
    #expect(cms.lives.isEmpty)

    // Either half alone is enough: categories without titles, titles without categories.
    let classes = try subscription(["class": [["type_id": 1, "type_name": "电影"]]],
                                   origin: URL(string: "https://a.example/api.php/provide/vod")!)
    #expect(classes.sites.count == 1)
    let titles = try subscription(["list": [["vod_id": 1, "vod_name": "示例"]]],
                                  origin: URL(string: "https://b.example/api.php/provide/vod")!)
    #expect(titles.sites.count == 1)

    // Other JSON with the same key names is not a CMS answer and still refuses.
    #expect(throws: (any Error).self) {
        try subscription(["class": [["name": "Yoga"]], "list": [["title": "One"]]],
                         origin: URL(string: "https://c.example/data.json")!)
    }
    #expect(throws: (any Error).self) {
        try subscription(["code": 1, "msg": "ok"], origin: URL(string: "https://d.example/api")!)
    }
}

@Test func subscriptionEntryPartsDefaultOnAndRoundTrip() throws {
    let old = try JSONDecoder().decode(SubscriptionEntry.self, from: Data(#"{"address":"https://example.com/a.json"}"#.utf8))
    #expect(old.sitesEnabled)
    #expect(old.liveEnabled)
    let entry = SubscriptionEntry(address: "https://example.com/a.json", sitesEnabled: false)
    let round = try JSONDecoder().decode(SubscriptionEntry.self, from: JSONEncoder().encode(entry))
    #expect(!round.sitesEnabled)
    #expect(round.liveEnabled)
}

@Test func aSubscriptionLendsOnlyThePartsLeftOn() throws {
    let a = try subscription(["spider": "./a.jar", "sites": [site("vod", "A", type: 1, api: "./api.php")],
                              "lives": [["name": "L", "url": "https://live.example/a.m3u"]]], origin: first)
    let b = try subscription(["sites": [site("other", "B", type: 1, api: "./api.php")],
                              "lives": [["name": "M", "url": "https://live.example/b.m3u"]]], origin: second)
    let noSites = try #require(Subscription.merge([a.filtered(sites: false, live: true), b]))
    #expect(noSites.sites.map { $0.sourceKey } == ["other"])
    #expect(noSites.sites[0].origin(or: noSites.origin) == second)
    #expect(noSites.lives.map(\.name) == ["L", "M"])
    let noLives = try #require(Subscription.merge([a.filtered(sites: true, live: false), b]))
    #expect(noLives.sites.map { $0.sourceKey } == ["vod", "other"])
    #expect(noLives.lives.map(\.name) == ["M"])
    #expect(noLives.spiderURL == a.spiderURL)
    let whole = a.filtered(sites: true, live: true)
    #expect(whole.sites.count == 1 && whole.lives.count == 1)
}

/// Sort By › Date Added (#6467): the newest first, then those from before the date was kept, the last in the list first.
@Test func subscriptionsSortByWhenTheyWereAdded() throws {
    let entries = [SubscriptionEntry(address: "https://a.example"), SubscriptionEntry(address: "https://b.example"),
                   SubscriptionEntry(address: "https://c.example", added: Date(timeIntervalSince1970: 100)),
                   SubscriptionEntry(address: "https://d.example", added: Date(timeIntervalSince1970: 300)),
                   SubscriptionEntry(address: "https://e.example", added: Date(timeIntervalSince1970: 200))]
    let sorted = SubscriptionEntry.newestFirst(entries).map(\.address)
    #expect(sorted == ["https://d.example", "https://e.example", "https://c.example", "https://b.example", "https://a.example"])
    // The date is saved, and a list saved without it still opens.
    let reopened = try JSONDecoder().decode([SubscriptionEntry].self, from: JSONEncoder().encode(entries))
    #expect(reopened == entries)
    let old = try JSONDecoder().decode(SubscriptionEntry.self, from: Data(#"{"address":"https://a.example"}"#.utf8))
    #expect(old.added == nil)
}
