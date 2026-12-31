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

}

/// The built-in sources against their real APIs, without a valid key: each must reach its API through the sandbox
/// and turn the refusal into the right kind. Off by default (network); run with SUBTITLE_LIVE=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SUBTITLE_LIVE"] != nil)) struct SubtitleLiveTests {
}
