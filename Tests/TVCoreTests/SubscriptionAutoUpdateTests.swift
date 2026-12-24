import Foundation
import Testing
@testable import TVCore

/// Auto Update Subscriptions (#5736): which subscriptions are due, and the Update on Launch switch moving over.
@Suite struct SubscriptionAutoUpdateTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func everyDayGoesByCalendarDays() {
        let now = date(10, 9)
        // Fetched yesterday evening, less than 24 hours ago: the first open of a new day refreshes.
        #expect(SubscriptionAutoUpdate.daily.isDue(fetched: date(9, 21), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.daily.isDue(fetched: date(9, 9, 5), now: now, calendar: calendar))
        // Fetched earlier today: not again.
        #expect(!SubscriptionAutoUpdate.daily.isDue(fetched: date(10, 0, 30), now: now, calendar: calendar))
    }

    @Test func everyThreeAndSevenDays() {
        let now = date(10, 9)
        #expect(!SubscriptionAutoUpdate.everyThreeDays.isDue(fetched: date(8, 9), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.everyThreeDays.isDue(fetched: date(7, 23), now: now, calendar: calendar))
        #expect(!SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(4, 9), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(3, 9), now: now, calendar: calendar))
        // A clock set back never makes a copy due early.
        #expect(!SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(12, 9), now: now, calendar: calendar))
    }

    @Test func offOnLaunchAndMissingCopies() {
        let now = date(10, 9)
        #expect(!SubscriptionAutoUpdate.off.isDue(fetched: nil, now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.onLaunch.isDue(fetched: now, now: now, calendar: calendar))
        for mode in [SubscriptionAutoUpdate.daily, .everyThreeDays, .everySevenDays] {
            #expect(mode.isDue(fetched: nil, now: now, calendar: calendar))
        }
    }

    @Test func updateOnLaunchMovesOver() throws {
        let name = "SubscriptionAutoUpdateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SubscriptionAutoUpdate.current(defaults) == .off)
        defaults.set(true, forKey: SubscriptionAutoUpdate.legacyKey)
        #expect(SubscriptionAutoUpdate.current(defaults) == .onLaunch)
        SubscriptionAutoUpdate.migrate(defaults)
        #expect(defaults.object(forKey: SubscriptionAutoUpdate.legacyKey) == nil)
        #expect(defaults.integer(forKey: SubscriptionAutoUpdate.key) == SubscriptionAutoUpdate.onLaunch.rawValue)
        // A choice made since stays; the old switch never overrides it.
        defaults.set(SubscriptionAutoUpdate.daily.rawValue, forKey: SubscriptionAutoUpdate.key)
        defaults.set(false, forKey: SubscriptionAutoUpdate.legacyKey)
        SubscriptionAutoUpdate.migrate(defaults)
        #expect(SubscriptionAutoUpdate.current(defaults) == .daily)
    }

    @Test func appleTVStepsThroughEveryChoice() {
        #expect(SubscriptionAutoUpdate.allCases.map(\.rawValue) == [0, -1, 1, 3, 7])
        var mode = SubscriptionAutoUpdate.off
        var seen: [SubscriptionAutoUpdate] = []
        for _ in SubscriptionAutoUpdate.allCases { seen.append(mode); mode = mode.next }
        #expect(seen == SubscriptionAutoUpdate.allCases && mode == .off)
    }
}

private final class RefreshProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let data: Data
        switch url.path {
        case "/books":
            data = Data(#"[{"bookSourceUrl":"https://a.example","bookSourceName":"A","searchUrl":"/s","ruleSearch":{}}]"#.utf8)
        case "/comics":
            data = Data(#"[{"key":"good","fileName":"good.js","version":"2"},{"key":"bad","fileName":"bad.js","version":"2"},{"key":"local","fileName":"bad.js","version":"2"}]"#.utf8)
        case "/good.js":
            data = Data(#"class Test extends ComicSource { name="Good"; key="good"; version="2"; minAppVersion="1.0.0"; url="" }"#.utf8)
        case "/ahead": data = Data(#"[{"key":"behind","fileName":"behind.js","version":"2"}]"#.utf8)
        case "/behind.js":
            data = Data(#"class Test extends ComicSource { name="Behind"; key="behind"; version="1"; minAppVersion="1.0.0"; url="" }"#.utf8)
        case "/bad.js": data = Data("throw new Error('broken')".utf8)
        case "/jars":
            data = Data(#"{"extensionList":{"extensions":[{"name":"Test","packageName":"package","resources":{"jarUrl":"https://example.org/new.jar"},"versionName":"2"}]}}"#.utf8)
        case "/plugins":
            data = Data(#"{"plugins":[{"pluginId":"good","version":"2","zipURL":"good.zip"},{"pluginId":"bad","version":"2","zipURL":"bad.zip"},{"pluginId":"local","version":"2","zipURL":"bad.zip"}]}"#.utf8)
        case "/good.zip", "/bad.zip":
            let id = url.deletingPathExtension().lastPathComponent
            let script = "var LiveParsePlugin = {apiVersion: 1};" + (id == "bad" ? "throw Error('broken')" : "")
            data = SubtitleArchiveTests.Zip.make([
                .init(path: "manifest.json", data: Data(#"{"pluginId":"\#(id)","version":"2"}"#.utf8)),
                .init(path: "index.js", data: Data(script.utf8))
            ])
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite @MainActor struct SourceRefreshTests {
    private var http: HTTPClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefreshProtocol.self]
        return HTTPClient(session: URLSession(configuration: config))
    }

    @Test func musicChecksAreLocalToEachItemAndRetryFailures() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        for origin in ["https://example.org/due", "https://example.org/recent", nil] {
            device.addLX("LX", origin: origin, script: "old")
            device.addExtension("Music", origin: origin, script: "old")
        }
        device.lx.update { $0[0].added = .distantPast }
        device.extensions.update { $0[0].added = .distantPast }
        let offline = ScriptedTransport { request in
            #expect(request.url?.path == "/due")
            throw URLError(.notConnectedToInternet)
        }
        #expect(await device.lx.refreshAll(.daily, transport: offline).count == 1)
        #expect(await device.extensions.refreshAll(.everyThreeDays, transport: offline).count == 1)
        let same = ScriptedTransport { _ in Data("old".utf8) }
        #expect(await device.lx.refreshAll(.daily, transport: same).count == 0)
        #expect(await device.extensions.refreshAll(.everyThreeDays, transport: same).count == 0)
        #expect(await device.lx.refreshAll(.daily, transport: offline).count == 0)
        #expect(await device.extensions.refreshAll(.daily, transport: offline).count == 0)
        let failed = ScriptedTransport { _ in throw URLError(.notConnectedToInternet) }
        #expect(await device.lx.refreshAll(.onLaunch, transport: failed).count == 2)
        #expect(await device.extensions.refreshAll(.onLaunch, transport: failed).count == 2)
    }

    @Test func failuresNameTheItemAndSayWhy() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        device.addLX("Night Radio", origin: "https://example.org/lx", script: "old")
        let slow = ScriptedTransport { _ in throw URLError(.timedOut) }
        let failures = await device.lx.refreshAll(.onLaunch, transport: slow)
        #expect(failures.map(\.name) == ["Night Radio"])
        #expect(failures.first?.kind == .lxSource && failures.first?.item == device.lx.sources.first?.id)
        #expect(failures.first?.reason == L10n.text("It took too long to answer."))
        let cancelled = ScriptedTransport { _ in throw CancellationError() }
        #expect(await device.lx.refreshAll(.onLaunch, transport: cancelled).isEmpty)
    }

    @Test func noticeNamesALoneSubscriptionAndCountsTheRest() {
        let home = SourceRefresh.Failure(.subscription, item: "https://a.example/tv.json", name: "Home", reason: "HTTP 404")
        let books = SourceRefresh.Failure(.bookSourceList, item: "https://b.example/books.json", name: "Books", reason: "HTTP 500")
        #expect(SourceRefresh.notice([]) == nil)
        #expect(SourceRefresh.notice([home]) == L10n.text("%@ could not be refreshed; its last copy stays in use.", "Home"))
        #expect(SourceRefresh.notice([home, books]) == L10n.text("%lld sources could not be refreshed. Their last copies stay in use.", 2))
    }

    @Test func bookListsAreDueIndependentlyAndKeepSwitches() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        let books = device.novels
        let url = URL(string: "https://example.org/books")!
        #expect(await books.refreshAll(.off, http: http).count == 0)
        let data = Data(#"[{"bookSourceUrl":"https://a.example","bookSourceName":"Old","searchUrl":"/s","ruleSearch":{}}]"#.utf8)
        try books.add(url, data: data, name: "Mine")
        try books.add(URL(string: "https://example.org/notDue")!, data: data)
        books.setEnabled(false, for: books.all.map(\.key))
        books.lock.withLock { books.listed[0].updated = .distantPast }
        #expect(await books.refreshAll(.everySevenDays, http: http).count == 0)
        #expect(books.lists.first?.updated != .distantPast && books.lists.first?.name == "Mine")
        #expect(books.enabled.isEmpty)
        #expect(await books.refreshAll(.onLaunch, http: http).count == 1)
    }

    @Test func comicsUseRepositoryVersionsAndRetryOnlyTheBrokenScript() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        let comics = device.manga
        comics.addRepository(URL(string: "https://example.org/comics")!)
        for key in ["good", "bad", "local"] {
            device.installComic(key, version: "1", origin: key == "local" ? nil : "https://example.org/\(key).js", code: "old")
        }
        comics.lock.withLock { for index in comics.list.indices { comics.list[index].installed = .distantPast } }
        #expect(await comics.refreshAll(.daily, http: http).count == 1)
        #expect(comics.installed("good")?.version == "2")
        #expect(try comics.code("bad") == "old")
        #expect(comics.installed("bad")?.checked == nil && comics.installed("local")?.checked == nil)
        #expect(await comics.refreshAll(.daily, http: http).count == 1)
        #expect(await comics.refreshAll(.onLaunch, http: http).count == 1)
        #expect(MangaSources(root: comics.root).installed("good")?.checked != nil)
    }

    /// The list names version 2 while its script still says 1: the refresh reported "no valid TVBox sites" each time.
    @Test func aComicListAheadOfItsScriptIsNoFailure() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        device.manga.addRepository(URL(string: "https://example.org/ahead")!)
        device.installComic("behind", version: "1", origin: "https://example.org/behind.js", code: "old")
        #expect(await device.manga.refreshAll(.onLaunch, http: http).isEmpty)
        #expect(try device.manga.code("behind") == "old")
        #expect(device.manga.installed("behind")?.checked != nil)
    }

    /// A list added from a file has no copy to read again: every update called it failed, and sources that don't say which
    /// list they came from weren't updated from their own addresses either.
    @Test func aComicListFromAFileIsNoFailure() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        device.manga.addRepository(ImportedFiles.address("gone-\(UUID().uuidString).json"))
        device.installComic("good", version: "1", origin: "https://example.org/good.js", code: "old")
        #expect(await device.manga.refreshAll(.onLaunch, http: http).isEmpty)
        #expect(device.manga.installed("good")?.version == "2")
    }

    @Test func aComicUpdateReturningAListDoesNotAddARepository() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        device.installComic("old", version: "1", origin: "https://example.org/comics", code: "old")
        let failures = await device.manga.refreshAll(.onLaunch, http: http)
        #expect(failures.first?.kind == .comicSource)
        #expect(device.manga.repositories.isEmpty)
        #expect(try device.manga.code("old") == "old")
    }

    @Test func oneCheckPerTachiyomiPackage() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        let comics = device.manga
        comics.addRepository(URL(string: "https://example.org/jars")!)
        for key in ["package#1", "package#2"] {
            device.installComic(key, version: "2", origin: "https://example.org/old.jar")
        }
        comics.lock.withLock {
            for index in comics.list.indices {
                comics.list[index].kind = "tachiyomi"
                comics.list[index].installed = .distantPast
            }
        }
        #expect(await comics.refreshAll(.daily, http: http).count == 0)
        #expect(comics.installed.allSatisfy { $0.checked != nil })
        comics.lock.withLock { for index in comics.list.indices { comics.list[index].version = "1" } }
        #expect(await comics.refreshAll(.daily, http: http).count == 0)
        #expect(await comics.refreshAll(.onLaunch, http: http).count == 1)
    }

    @Test func liveChecksLoadBeforeReplacingAndSkipMissingOrigins() async throws {
        let device = SourceSyncDevice(SourceSyncCloud())
        defer { device.clean() }
        let plugins = device.plugins
        for id in ["good", "bad", "local"] {
            device.installPlugin(id, version: "1", source: "https://example.org/plugins")
            device.write("old", to: plugins.directory(id).appending(path: "index.js"))
        }
        plugins.update { saved in
            saved.installed[2].source = nil
            saved.installed[1].installedAt = .distantPast
        }
        #expect(await plugins.refreshAll(.daily, http: http).count == 1)
        #expect(plugins.installed("good")?.version == "1")
        #expect(await plugins.refreshAll(.onLaunch, http: http).count == 1)
        #expect(plugins.installed("good")?.version == "2")
        #expect(plugins.installed("bad")?.version == "1")
        #expect(try String(contentsOf: plugins.directory("bad").appending(path: "index.js"), encoding: .utf8) == "old")
        #expect(await plugins.refreshAll(.daily, http: http).count == 1)
    }
}
