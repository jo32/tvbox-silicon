import Foundation
import Testing
@testable import TVCore

// #576 M2: the subtitle-source contract, the script sandbox, and the search across sources.

private func fixtureScript() throws -> String {
    let url = try #require(Bundle.module.url(forResource: "subtitle-source", withExtension: "js", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

private func hint(_ title: String, episode: Int? = 3, languages: [String] = ["zh-Hans", "en"], file: String? = nil) -> SubtitleHint {
    SubtitleHint(title: title, season: episode == nil ? nil : 1, episode: episode, fileName: file, languages: languages)
}

private func expectError(_ expected: SubtitleProviderError, _ body: () async throws -> Void) async {
    do { try await body(); Issue.record("expected \(expected)") }
    catch let error as SubtitleProviderError { #expect(error == expected) }
    catch { Issue.record("unexpected \(error)") }
}

private func expectKind(_ kind: String, _ body: () async throws -> Void) async {
    do { try await body(); Issue.record("expected \(kind)") }
    catch let error as SubtitleProviderError { #expect(error.kind == kind) }
    catch { Issue.record("unexpected \(error)") }
}

@Suite struct SubtitleContractTests {
    @Test func manifestValidation() throws {
        try SubtitleProviderManifest(id: "ok.source", name: "OK", domains: ["api.example.com"]).validate()
        let refused = [
            SubtitleProviderManifest(schema: 2, id: "a", name: "A", domains: ["example.com"]),
            SubtitleProviderManifest(id: "a", name: "A", minimumHost: SubtitleProtocol.version + 1, domains: ["example.com"]),
            SubtitleProviderManifest(id: "Bad Id", name: "A", domains: ["example.com"]),
            SubtitleProviderManifest(id: "a", name: "A", domains: []),
            SubtitleProviderManifest(id: "a", name: "A", domains: ["http://example.com"]),
            SubtitleProviderManifest(id: "a", name: "A", domains: ["example.com"], credentials: [.init(key: "k", title: "K"), .init(key: "k", title: "K2")]),
        ]
        for manifest in refused {
            #expect(throws: SubtitleProviderError.self) { try manifest.validate() }
        }
    }

    @Test func domainsIncludeSubdomainsOnly() throws {
        let manifest = SubtitleProviderManifest(id: "a", name: "A", domains: ["opensubtitles.com"])
        #expect(manifest.allows(URL(string: "https://api.opensubtitles.com/api/v1/subtitles")!))
        #expect(manifest.allows(URL(string: "https://opensubtitles.com/x")!))
        #expect(!manifest.allows(URL(string: "https://evilopensubtitles.com/x")!))
        #expect(!manifest.allows(URL(string: "https://opensubtitles.com.evil.net/x")!))
        #expect(!manifest.allows(URL(string: "file:///etc/passwd")!))
    }

    @Test func hintFromCatalogNames() {
        let show = SubtitleHint(video: "庆余年 第二季 [国语]", episodeName: "第05集", year: "2024", fileName: nil, languages: ["zh-Hans"])
        #expect(show.title == "庆余年")
        #expect(show.season == 2)
        #expect(show.episode == 5)
        #expect(show.year == 2024)
        let film = SubtitleHint(video: "Inception (2010)", episodeName: "HD", year: nil, fileName: "Inception.2010.1080p.BluRay.mkv", languages: ["en"])
        #expect(film.title == "Inception")
        #expect(film.season == nil)
        #expect(film.episode == nil)
        let named = SubtitleHint(video: "The Show", episodeName: "", year: nil, fileName: "The.Show.S03E07.WEB.mkv", languages: ["en"])
        #expect(named.season == 3)
        #expect(named.episode == 7)
    }

    /// A drive source names an episode by its file with the folder's note after it: the note's number is not the episode (#8637).
    @Test func hintFromDriveFiles() {
        func hint(_ video: String, _ episode: String) -> SubtitleHint {
            SubtitleHint(video: video, episodeName: episode, year: nil, fileName: nil, languages: ["zh-Hans"])
        }
        let note = "【01 第一季（2022）全8集 4K（AMZN.WEB-DL.HEVC.HDR.DDP-HDCTV）】"
        #expect(hint("侠探杰克第一季", "[4.8GB]04.mkv" + note).episode == 4)
        let second = hint("侠探杰克", "[4.8GB]07.mkv【02 第二季】")
        #expect(second.season == 2)
        #expect(second.episode == 7)
        #expect(hint("信号", "[3.3GB]1.mkv【X 信号】").episode == 1)
        #expect(hint("Show", "[6.5GB]Show.2025.S01E17.2160p.mp4【太阳鱼 02】").episode == 17)
        let film = hint("泥面人", "[11.7GB]2026.2160p.AMZN.WEB-DL.DDP5.1.DV.HDR.H.265.mkv【03 泥面人（2026）】")
        #expect(film.episode == nil)
        #expect(film.season == nil)
    }

    @Test func languagesNormalize() {
        #expect(SubtitleLanguage.normalized("chs") == "zh-Hans")
        #expect(SubtitleLanguage.normalized("zh_TW") == "zh-Hant")
        #expect(SubtitleLanguage.normalized("eng") == "en")
        #expect(SubtitleLanguage.normalized("en-US") == "en")
        #expect(SubtitleLanguage.normalized("pt-br") == "pt-BR")
        #expect(SubtitleHint.preferredLanguages(["zh-Hans-CN", "ja-JP"]) == ["zh-Hans", "ja", "en"])
    }
}

@Suite struct SubtitleScriptTests {
    @Test func searchAndResolve() async throws {
        let provider = try await SubtitleScriptProvider.load(script: fixtureScript(), label: "fixture-contract")
        #expect(provider.manifest.id == "fixture")
        let found = try await provider.search(hint("Show"), credentials: ["apiKey": "secret"], within: 5)
        #expect(found.map(\.key) == ["a", "b", "c", "key"])
        #expect(found[0].language == "zh-Hans")
        #expect(found[0].format == "srt")
        #expect(found[0].providerName == "Fixture")
        #expect(found[1].language == "en" && found[1].forced && found[1].hearingImpaired)
        #expect(found[3].title == "got key")
        let text = try await provider.resolve(found[0], credentials: [:], within: 5)
        #expect(text.text?.contains("你好") == true)
        let signed = try await provider.resolve(found[1], credentials: [:], within: 5)
        #expect(signed.url?.host() == "cdn.fixture.invalid")
        #expect((signed.expires?.timeIntervalSinceNow ?? 0) > 30)
    }

    @Test func sandbox() async throws {
        let provider = try await SubtitleScriptProvider.load(script: fixtureScript(), label: "fixture-sandbox")
        let host = try await provider.search(hint("host"), credentials: [:], within: 5)
        #expect(host.first?.title == "undefined undefined undefined undefined")
        await expectError(.blocked("example.com")) { _ = try await provider.search(hint("blocked"), credentials: ["apiKey": "k"], within: 5) }
        await expectError(.blocked("notfixture.invalid")) { _ = try await provider.search(hint("lookalike"), credentials: [:], within: 5) }
        await expectKind("failed") { _ = try await provider.search(hint("import"), credentials: [:], within: 5) }
        await expectKind("failed") { _ = try await provider.search(hint("broken"), credentials: [:], within: 5) }
    }

    @Test func errorKinds() async throws {
        let provider = try await SubtitleScriptProvider.load(script: fixtureScript(), label: "fixture-errors")
        await expectError(.rateLimited(retryAfter: 30)) { _ = try await provider.search(hint("limited"), credentials: [:], within: 5) }
        await expectError(.authExpired) { _ = try await provider.search(hint("expired"), credentials: [:], within: 5) }
        await expectError(.noResults) { _ = try await provider.search(hint("nothing"), credentials: [:], within: 5) }
        let started = Date()
        await expectError(.timeout) { _ = try await provider.search(hint("slow"), credentials: [:], within: 0.5) }
        #expect(Date().timeIntervalSince(started) < 3)
        // The runtime still answers after a call ran out of time.
        let again = try await provider.search(hint("Show"), credentials: [:], within: 5)
        #expect(again.count == 4)
    }

    @Test func refusesScriptsItCantRun() async throws {
        let scripts = [
            "const subtitleSource = { manifest: { schema: 1, id: 'x', domains: ['x.invalid'], minimumHost: 99 }, search() {}, resolve() {} };",
            "const subtitleSource = { manifest: { schema: 1, id: 'x', domains: [] }, search() {}, resolve() {} };",
            "const subtitleSource = { manifest: { schema: 1, id: 'x', domains: ['x.invalid'] } };",
            "this is not javascript",
        ]
        for script in scripts {
            await expectKind("incompatible") { _ = try await SubtitleScriptProvider.load(script: script, label: "refused") }
        }
    }

    @Test func builtInSourcesLoad() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials())
        let items = await library.items()
        #expect(items.map(\.id) == ["opensubtitles", "assrt"])
        #expect(items.allSatisfy { $0.builtIn && !$0.enabled })
        #expect(items[0].credentials.map(\.key) == ["apiKey", "username", "password"])
        await library.setEnabled("assrt", true)
        // Enabled without its token: listed for the search, which says a key is needed without asking it.
        let sources = await library.searchSources()
        #expect(sources.map(\.provider.manifest.id) == ["assrt"])
        let search = SubtitleSearch(files: SubtitleResourceCache(folder: folder.appendingPathComponent("cache")))
        let progress = await search.results(hint("Show"), sources: sources)
        #expect(progress.statuses["assrt"] == .failed(.authRequired))
        #expect(progress.finished)
        // Added scripts can't take a built-in's name.
        await expectKind("incompatible") {
            try await library.add(script: "const subtitleSource = { manifest: { schema: 1, id: 'assrt', domains: ['x.invalid'] }, search() {}, resolve() {} };", origin: nil)
        }
        let added = try await library.add(script: fixtureScript(), origin: URL(string: "https://fixture.invalid/s.js"))
        #expect(added.enabled && !added.builtIn)
        let reopened = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials())
        #expect(await reopened.items().map(\.id) == ["opensubtitles", "assrt", "fixture"])
        await reopened.remove("fixture")
        #expect(await reopened.items().count == 2)
    }

    /// tvOS keeps added scripts in Caches (#1350), which it may clear: the script comes back from its address.
    @Test func aClearedScriptIsFetchedAgainFromItsAddress() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let origin = try #require(URL(string: "https://fixture.invalid/s.js"))
        let script = try fixtureScript()
        let library = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials())
        _ = try await library.add(script: script, origin: origin)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("fixture.js"))
        let asked = Asked()
        let reopened = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials()) { url in
            await asked.add(url)
            return Data(script.utf8)
        }
        #expect(try await reopened.provider("fixture").manifest.id == "fixture")
        #expect(await asked.urls == [origin])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("fixture.js").path))
        #expect(SubtitleSourceLibrary.defaultFolder.lastPathComponent == "SubtitleSources")
    }

    /// #6695, #5954: a subtitle site's own address says it is a web page, where its page run as a script said "SyntaxError".
    @Test func aWebPageIsNotASourceScript() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubtitleSitePage.self]
        let site = try #require(URL(string: "https://subtitles.invalid/"))
        let library = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials())
        await expectError(.failed(L10n.text("This address is a web page, not a source script. A subtitle site needs a script written for it; enter that script's address."))) {
            try await library.add(address: site, session: URLSession(configuration: configuration))
        }
        #expect(await library.items().allSatisfy(\.builtIn))

        // An added script's address that answers a page later: the page isn't kept, so the script can still come back.
        _ = try await library.add(script: fixtureScript(), origin: site)
        let kept = folder.appendingPathComponent("fixture.js")
        try FileManager.default.removeItem(at: kept)
        let reopened = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials()) { _ in SubtitleSitePage.page }
        await expectKind("incompatible") { _ = try await reopened.provider("fixture") }
        #expect(!FileManager.default.fileExists(atPath: kept.path))
    }
}

/// A site that answers every request with its home page.
private final class SubtitleSitePage: URLProtocol, @unchecked Sendable {
    static let page = Data("\n<!DOCTYPE html>\n<html><head><title>Subtitles</title></head><body></body></html>".utf8)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"]) else { return }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Self.page)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor Asked {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

/// A source in Swift whose answers and timing a test sets.
private final class StubProvider: SubtitleProvider, @unchecked Sendable {
    let manifest: SubtitleProviderManifest
    let delay: Double
    /// Ignores cancellation, like a script that is still running.
    let stubborn: Bool
    let answer: Result<[SubtitleCandidate], SubtitleProviderError>
    var resources: [SubtitleResource]
    let meter: Meter

    init(_ id: String, delay: Double = 0, stubborn: Bool = false, answer: Result<[SubtitleCandidate], SubtitleProviderError> = .success([]),
         resources: [SubtitleResource] = [], credentials: [SubtitleProviderManifest.Credential] = [], meter: Meter = Meter()) {
        manifest = SubtitleProviderManifest(id: id, name: id.uppercased(), domains: ["\(id).invalid"], credentials: credentials)
        self.delay = delay; self.stubborn = stubborn; self.answer = answer; self.resources = resources; self.meter = meter
    }

    func search(_ hint: SubtitleHint, credentials: [String: String], within seconds: Double) async throws -> [SubtitleCandidate] {
        await meter.begin()
        if stubborn {
            await withCheckedContinuation { continuation in DispatchQueue.global().asyncAfter(deadline: .now() + delay) { continuation.resume() } }
        } else if delay > 0 {
            try await Task.sleep(for: .seconds(delay))
        }
        await meter.end()
        return try answer.get()
    }

    func resolve(_ candidate: SubtitleCandidate, credentials: [String: String], within seconds: Double) async throws -> SubtitleResource {
        await meter.resolved()
        return resources.isEmpty ? SubtitleResource() : resources.removeFirst()
    }
}

private actor Meter {
    var searches = 0, resolves = 0, running = 0, peak = 0
    func begin() { searches += 1; running += 1; peak = max(peak, running) }
    func end() { running -= 1 }
    func resolved() { resolves += 1 }
}

private func candidate(_ provider: String, _ key: String, title: String = "Show.S01E03.WEB", language: String = "zh-Hans", episode: Int? = nil,
                       url: String? = nil, forced: Bool = false, fileMatch: Bool = false, downloads: Int? = nil) -> SubtitleCandidate {
    SubtitleCandidate(provider: provider, key: key, title: title, language: language, forced: forced, episode: episode, fileMatch: fileMatch,
                      downloads: downloads, url: url.flatMap(URL.init(string:)))
}

private func temporaryCache() -> SubtitleResourceCache {
    SubtitleResourceCache(folder: FileManager.default.temporaryDirectory.appendingPathComponent("subs-" + UUID().uuidString))
}

@Suite struct SubtitleSearchTests {
    @Test func asksThreeAtATimeAndReportsAsTheyAnswer() async throws {
        let meter = Meter()
        let sources = (0..<5).map { index in
            SubtitleSearchSource(StubProvider("s\(index)", delay: 0.2, answer: .success([candidate("s\(index)", "k\(index)", title: "Show.S01E03.r\(index)")]), meter: meter))
        }
        let search = SubtitleSearch(files: temporaryCache())
        var updates: [SubtitleSearchProgress] = []
        for await progress in search.search(hint("Show"), sources: sources) { updates.append(progress) }
        #expect(await meter.peak == 3)
        #expect(await meter.searches == 5)
        #expect(updates.count >= 3)
        #expect(updates.first?.candidates.isEmpty == true)
        #expect(updates.first?.statuses.values.allSatisfy { $0 == .searching } == true)
        #expect(updates.last?.finished == true)
        #expect(updates.last?.candidates.count == 5)
    }

    /// #967: the viewer's Search Time Limit, 8 s unless they chose another of the offered values; a search given a
    /// limit keeps to it in place of the policy's.
    @Test func searchTimeLimitComesFromTheSetting() async throws {
        let defaults = try #require(UserDefaults(suiteName: "subtitle-limit-\(UUID().uuidString)"))
        #expect(SubtitleSearchPolicy.timeLimit(defaults) == 8)
        defaults.set(15.0, forKey: SubtitleSearchPolicy.timeLimitKey)
        #expect(SubtitleSearchPolicy.timeLimit(defaults) == 15)
        defaults.set(7.0, forKey: SubtitleSearchPolicy.timeLimitKey)
        #expect(SubtitleSearchPolicy.timeLimit(defaults) == 8)
        #expect(SubtitleSearchPolicy().total == 8 && SubtitleSearchPolicy().perSource == 8)

        let sources = [SubtitleSearchSource(StubProvider("fast", answer: .success([candidate("fast", "1")]))),
                       SubtitleSearchSource(StubProvider("stuck", delay: 30, stubborn: true))]
        let started = Date()
        let progress = await SubtitleSearch(files: temporaryCache()).results(hint("Show"), sources: sources, within: 0.5)
        // Far short of the stuck source's 30 seconds: 2 allowed was too close with the whole suite running.
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(progress.statuses["fast"] == .found(1))
        #expect(progress.statuses["stuck"] == .failed(.timeout))
    }

    @Test func endsByTheDeadlineWhateverIsOut() async throws {
        var policy = SubtitleSearchPolicy()
        policy.total = 0.5; policy.perSource = 0.5
        let sources = [
            SubtitleSearchSource(StubProvider("fast", answer: .success([candidate("fast", "1")]))),
            SubtitleSearchSource(StubProvider("stuck", delay: 30, stubborn: true)),
            SubtitleSearchSource(StubProvider("failing", answer: .failure(.rateLimited(retryAfter: 9)))),
        ]
        let started = Date()
        let progress = await SubtitleSearch(policy: policy, files: temporaryCache()).results(hint("Show"), sources: sources)
        // Far short of the stuck source's 30 seconds (2 allowed was too close with the whole suite running).
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(progress.finished)
        #expect(progress.statuses["fast"] == .found(1))
        #expect(progress.statuses["stuck"] == .failed(.timeout))
        #expect(progress.statuses["failing"] == .failed(.rateLimited(retryAfter: 9)))
        #expect(progress.candidates.map(\.key) == ["1"])
    }

    @Test func ranksDedupesAndFilters() async throws {
        let a = [
            candidate("a", "wrong-episode", title: "Show.S01E04.WEB"),
            candidate("a", "english", title: "Show.S01E03.WEB", language: "en", episode: 3),
            candidate("a", "shared", title: "Show.S01E03.WEB", episode: 3, url: "https://a.invalid/f.srt?token=1"),
            candidate("a", "forced", title: "Show.S01E03.WEB", episode: 3, url: "https://a.invalid/f.srt?token=1", forced: true),
            candidate("a", "hash", title: "x", fileMatch: true),
        ] + (0..<30).map { candidate("a", "filler\($0)", title: "filler", language: "de") }
        let b = [
            candidate("b", "same-file", title: "Show.S01E03.WEB", episode: 3, url: "https://A.invalid/f.srt?token=2", downloads: 5000),
            candidate("b", "traditional", title: "Show.S01E03.WEB", language: "zh-Hant", episode: 3, url: "https://a.invalid/f.srt"),
        ]
        let sources = [SubtitleSearchSource(StubProvider("a", answer: .success(a))), SubtitleSearchSource(StubProvider("b", answer: .success(b)))]
        let progress = await SubtitleSearch(files: temporaryCache()).results(hint("Show", file: "Show.S01E03.WEB.mkv"), sources: sources)
        let keys = progress.candidates.map(\.key)
        #expect(progress.statuses["a"] == .found(20))
        #expect(!keys.contains("wrong-episode"))
        #expect(keys.first == "hash")
        #expect(progress.candidates.first?.reasons.first == .file)
        // The same file from two sources is one result: the better scored.
        #expect(keys.contains("same-file") && !keys.contains("shared"))
        // Forced, another language: kept apart even at the same address.
        #expect(keys.contains("forced") && keys.contains("traditional"))
        #expect(keys.firstIndex(of: "same-file")! < keys.firstIndex(of: "english")!)
        let best = try #require(progress.candidates.first { $0.key == "same-file" })
        #expect(best.reasons == [.episode, .language, .release, .popular])
    }

    @Test func keepsResultsPerAccount() async throws {
        let meter = Meter()
        let provider = StubProvider("c", answer: .success([candidate("c", "1")]), credentials: [.init(key: "key", title: "Key")], meter: meter)
        let search = SubtitleSearch(files: temporaryCache())
        _ = await search.results(hint("Show"), sources: [SubtitleSearchSource(provider, credentials: ["key": "one"])])
        let cached = await search.results(hint("Show"), sources: [SubtitleSearchSource(provider, credentials: ["key": "one"])])
        #expect(cached.candidates.count == 1)
        #expect(await meter.searches == 1)
        _ = await search.results(hint("Show"), sources: [SubtitleSearchSource(provider, credentials: ["key": "two"])])
        #expect(await meter.searches == 2)
        await search.forget("c")
        _ = await search.results(hint("Show"), sources: [SubtitleSearchSource(provider, credentials: ["key": "one"])])
        #expect(await meter.searches == 3)
        // No key: not asked at all.
        let missing = await search.results(hint("Other"), sources: [SubtitleSearchSource(provider)])
        #expect(missing.statuses["c"] == .failed(.authRequired))
        #expect(await meter.searches == 3)
    }

    @Test func downloadsOnceAndResolvesExpiredAddressesAgain() async throws {
        let meter = Meter()
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nHello\n"
        let provider = StubProvider("d", resources: [SubtitleResource(url: URL(string: "https://d.invalid/x.srt"), expires: Date(timeIntervalSinceNow: -5)),
                                                     SubtitleResource(text: srt, name: "x.srt", format: "srt")], meter: meter)
        let search = SubtitleSearch(files: temporaryCache())
        let source = SubtitleSearchSource(provider)
        let document = try await search.download(candidate("d", "1", language: "en"), from: source)
        #expect(document.cues.first?.text == "Hello")
        #expect(document.language == "en")
        #expect(await meter.resolves == 2)
        let cached = try await search.download(candidate("d", "1", language: "en"), from: source)
        #expect(cached.cues.count == 1)
        #expect(await meter.resolves == 2)
        // Another account's copy is its own.
        await expectKind("downloadFailed") { _ = try await search.download(candidate("d", "1"), from: SubtitleSearchSource(provider, credentials: ["k": "v"])) }
    }

    @Test func refusesAddressesOutsideTheManifest() async throws {
        let provider = StubProvider("e", resources: [SubtitleResource(url: URL(string: "https://example.com/x.srt"))])
        await expectError(.blocked("example.com")) { _ = try await SubtitleSearch(files: temporaryCache()).download(candidate("e", "1"), from: SubtitleSearchSource(provider)) }
    }

    @Test func resourceCacheDropsLeastRecentlyUsed() async throws {
        let cache = SubtitleResourceCache(folder: FileManager.default.temporaryDirectory.appendingPathComponent("subs-" + UUID().uuidString), limit: 12)
        await cache.store(Data("aaaaaa".utf8), key: "p/1", name: "1", format: nil)
        await cache.store(Data("bbbbbb".utf8), key: "p/2", name: "2", format: nil)
        _ = await cache.data(for: "p/1")
        await cache.store(Data("cccccc".utf8), key: "q/3", name: "3", format: nil)
        #expect(await cache.data(for: "p/1") != nil)
        #expect(await cache.data(for: "p/2") == nil)
        #expect(await cache.data(for: "q/3") != nil)
        #expect(await cache.size == 12)
    }

    @Test func signedAddressesNormalize() {
        let one = SubtitleSearch.normalized(URL(string: "http://CDN.example.com/a.srt?Expires=1&b=2&X-Amz-Signature=z#t")!)
        let two = SubtitleSearch.normalized(URL(string: "https://cdn.example.com/a.srt?b=2&expires=9")!)
        #expect(one == two)
    }
}

/// A pick belongs to the file, not to the folder or show that shares its scope (#6044).
@Suite struct SubtitleFileChoiceTests {
    @Test func picksAreKeptPerEpisode() throws {
        let name = "SubtitleFileChoiceTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let first = candidate("s", "ep1"), second = candidate("s", "ep2")

        SubtitleFileChoiceStore.remember(first, for: "show", episode: "ep1", defaults)
        SubtitleFileChoiceStore.remember(second, for: "show", episode: "ep2", defaults)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep1", defaults) == first)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep2", defaults) == second)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep3", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "other", episode: "ep1", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "show", defaults) == nil)
    }

    @Test func titleWidePicksStayOffOtherEpisodes() throws {
        let name = "SubtitleFileChoiceFallbackTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let shared = candidate("s", "show")
        struct LegacyEntry: Encodable {
            var candidate: SubtitleCandidate
            var at: Date
        }
        defaults.set(try JSONEncoder().encode(["show": LegacyEntry(candidate: shared, at: Date())]),
                     forKey: SubtitleFileChoiceStore.key)
        // A pick kept before episodes were kept apart was made for one episode nobody knows: it stays off the others.
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep1", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep2", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "show", defaults) == shared)

        // Off after a pick forgets that episode's pick only.
        let own = candidate("s", "ep1")
        SubtitleFileChoiceStore.remember(own, for: "show", episode: "ep1", defaults)
        SubtitleFileChoiceStore.remember(own, for: "show", episode: "ep2", defaults)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep1", defaults) == own)
        SubtitleFileChoiceStore.remember(nil, for: "show", episode: "ep1", defaults)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep1", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep2", defaults) == own)
        #expect(SubtitleFileChoiceStore.choice(for: "show", defaults) == shared)
    }

    @Test func latestChoiceIsTheLastPickForAnotherEpisode() throws {
        let name = "SubtitleFileChoiceLatestTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let first = candidate("assrt", "ep1"), second = candidate("opensubtitles", "ep2")

        // Nothing picked yet, and a title-wide legacy pick does not count (#8637).
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep3", defaults) == nil)
        SubtitleFileChoiceStore.remember(first, for: "show", defaults)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep3", defaults) == nil)

        SubtitleFileChoiceStore.remember(first, for: "show", episode: "ep1", defaults)
        SubtitleFileChoiceStore.remember(second, for: "show", episode: "ep2", defaults)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep3", defaults) == second)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep2", defaults) == first)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "other", excluding: "ep3", defaults) == nil)
        #expect(SubtitleFileChoiceStore.latestChoice(for: nil, excluding: "ep3", defaults) == nil)

        // Off in the third episode: no earlier pick comes back there or in the next, until the next pick.
        SubtitleFileChoiceStore.remember(nil, for: "show", episode: "ep3", defaults)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep3", defaults) == nil)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep3", defaults) == nil)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep4", defaults) == nil)
        #expect(SubtitleFileChoiceStore.choice(for: "show", episode: "ep2", defaults) == second)
        SubtitleFileChoiceStore.remember(first, for: "show", episode: "ep4", defaults)
        #expect(SubtitleFileChoiceStore.latestChoice(for: "show", excluding: "ep5", defaults) == first)
    }

    /// #10484: a cached film whose source left the subscription plays under an offline scope, and
    /// the subtitle picked for it online comes back instead of asking for a manual add again.
    @Test func anOfflineScopeFindsThePickKeptUnderTheOldAddress() throws {
        let name = "SubtitleFileChoiceOfflineTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let online = EpisodeSkipSettings.scope(origin: URL(string: "https://example.com/tv.json")!,
                                               source: "wanou", video: "anora")
        let offline = EpisodeSkipSettings.scope(origin: URL(string: "tvbox-offline://download/wanou")!,
                                                source: "wanou", video: "anora")
        let picked = candidate("assrt", "anora"), other = candidate("assrt", "other")
        SubtitleFileChoiceStore.remember(picked, for: online, episode: "ep1", defaults)
        SubtitleFileChoiceStore.remember(other, for: online, episode: "ep2", defaults)

        #expect(SubtitleFileChoiceStore.choice(for: offline, episode: "ep1", defaults) == picked)
        #expect(SubtitleFileChoiceStore.choice(for: offline, episode: "ep3", defaults) == nil)
        #expect(SubtitleFileChoiceStore.latestChoice(for: offline, excluding: "ep3", defaults) == other)
        // Another title, and a scope that is not offline, are not bridged.
        let elsewhere = EpisodeSkipSettings.scope(origin: URL(string: "tvbox-offline://download/wanou")!,
                                                  source: "wanou", video: "elsewhere")
        #expect(SubtitleFileChoiceStore.choice(for: elsewhere, episode: "ep1", defaults) == nil)
        let moved = EpisodeSkipSettings.scope(origin: URL(string: "https://other.example/tv.json")!,
                                              source: "wanou", video: "anora")
        #expect(SubtitleFileChoiceStore.choice(for: moved, episode: "ep1", defaults) == nil)

        // Off picked offline wins over the online pick, and off online stops the reuse.
        SubtitleFileChoiceStore.remember(nil, for: offline, episode: "ep1", defaults)
        #expect(SubtitleFileChoiceStore.choice(for: offline, episode: "ep1", defaults) == nil)
        SubtitleFileChoiceStore.remember(nil, for: online, episode: "ep3", defaults)
        #expect(SubtitleFileChoiceStore.latestChoice(for: offline, excluding: "ep3", defaults) == nil)
    }

    @Test func aReusedSourceNeedsAFileOfThisEpisode() {
        let previous = candidate("s", "old", title: "Show.S01E03")
        let hint = SubtitleHint(title: "Show", season: 1, episode: 4)
        func match(_ found: SubtitleCandidate...) -> String? {
            SubtitleFileChoiceStore.match(in: found, continuing: previous, hint: hint)?.key
        }
        #expect(match(candidate("s", "unnamed", title: "Show"), candidate("s", "ep3", title: "Show.S01E03"),
                      candidate("s", "ep4", title: "Show.S01E04")) == "ep4")
        #expect(match(candidate("s", "said", title: "Show", episode: 4)) == "said")
        #expect(match(candidate("s", "season2", title: "Show.S02E04")) == nil)
        #expect(match(candidate("s", "english", title: "Show.S01E04", language: "en")) == nil)
        #expect(match(candidate("s", "forced", title: "Show.S01E04", forced: true)) == nil)
        #expect(match(candidate("other", "ep4", title: "Show.S01E04")) == nil)
    }
}

/// The built-in sources against their real APIs, without a valid key: each must reach its API through the sandbox
/// and turn the refusal into the right kind. Off by default (network); run with SUBTITLE_LIVE=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SUBTITLE_LIVE"] != nil)) struct SubtitleLiveTests {
    @Test func builtInsReachTheirAPIs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = SubtitleSourceLibrary(folder: folder, credentials: MemorySubtitleCredentials())
        let assrt = try await library.provider("assrt")
        await expectError(.authExpired) { _ = try await assrt.search(hint("Inception", episode: nil), credentials: ["token": "not-a-token"], within: 10) }
        let opensubtitles = try await library.provider("opensubtitles")
        await expectError(.authRequired) { _ = try await opensubtitles.search(hint("Inception", episode: nil), credentials: ["apiKey": "not-a-key"], within: 10) }
    }
}
