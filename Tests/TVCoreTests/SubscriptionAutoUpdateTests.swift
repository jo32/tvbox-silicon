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
