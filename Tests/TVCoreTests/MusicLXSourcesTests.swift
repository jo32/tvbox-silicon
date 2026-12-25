import Foundation
import Security
import Testing
@testable import TVCore

/// An LX Music custom source written the way published ones are: a classic script that destructures
/// `globalThis.lx`, registers its request handler and sends `inited` from a timer.
private let fakeSource = #"""
/*!
 * @name 测试音源
 * @description For the tests
 * @version v1.2.3
 * @author Yingxia
 * @homepage https://example.com/lx
 */
const { EVENT_NAMES, request, on, send, utils, env, version, currentScriptInfo } = globalThis.lx
var calls = 0
const failing = url => new Promise((resolve, reject) => request(url, { timeout: 2000 }, (err, resp) => err ? reject(err) : resolve(resp)))
on(EVENT_NAMES.request, async ({ source, action, info }) => {
  calls++
  if (action !== 'musicUrl') throw new Error('action')
  const { musicInfo, type } = info
  if (musicInfo.songmid === 'offline') { await failing('http://127.0.0.1:1/url'); return 'unreachable' }
  if (musicInfo.songmid === 'bad') return 'ftp://example.com/a.mp3'
  const key = utils.crypto.md5(musicInfo.songmid)
  const aes = utils.buffer.bufToString(utils.crypto.aesEncrypt(utils.buffer.from('abc'), 'aes-128-ecb', '0123456789abcdef', ''), 'hex')
  const random = utils.crypto.randomBytes(8).length
  const zipped = await utils.zlib.inflate(await utils.zlib.deflate('zlib'))
  return `https://audio.example/${source}/${musicInfo.songmid}.${type}?name=${encodeURIComponent(musicInfo.name)}&singer=${encodeURIComponent(musicInfo.singer)}&c=${musicInfo.copyrightId || ''}&k=${key}&aes=${aes}&r=${random}&z=${zipped.toString()}&n=${encodeURIComponent(currentScriptInfo.name)}&v=${version}&e=${env}&calls=${calls}`
})
setTimeout(() => send(EVENT_NAMES.inited, {
  openDevTools: false,
  sources: {
    tx: { name: 'QQ', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac'] },
    mg: { name: 'Migu', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k'] },
    kg: { name: 'Kugou', type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
    wy: { name: 'NetEase', type: 'lyric', actions: ['lyric'], qualitys: [] },
  },
}), 5)
"""#

private func temporaryLibrary() throws -> (LXSourceLibrary, URL, UserDefaults) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lx-test-" + UUID().uuidString)
    let suite = "lx-test-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (LXSourceLibrary(folder: folder, defaults: defaults), folder, defaults)
}

@Test func lxHeaderIsReadAsLXMusicReadsIt() {
    let info = LXSourceInfo(script: fakeSource)
    #expect(info == LXSourceInfo(name: "测试音源", description: "For the tests", version: "v1.2.3", author: "Yingxia", homepage: "https://example.com/lx"))
    let long = LXSourceInfo(script: "/**\n * @name " + String(repeating: "名", count: 40) + "\n*@version 2\n */\nconsole.log(1)")
    #expect(long.name.count == 24 && long.version == "2")
    // No header, or a comment that isn't the first thing in the script: LX Music names it itself.
    #expect(LXSourceInfo(script: "const a = 1 /* @name later */").name == LXSourceInfo(script: "").name)
    #expect(!LXSourceInfo(script: "").name.isEmpty)
}

@Test func lxKeysMapToCatalogsAndInfoMatchesLXFormat() throws {
    #expect(LXSourceKey.platform("tx") == .qq && LXSourceKey.platform("wy") == .netease)
    #expect(LXSourceKey.platform("kw") == .kuwo && LXSourceKey.platform("mg") == .migu && LXSourceKey.platform("kg") == nil)
    for platform in MusicPlatform.allCases where ![.ext, .spider].contains(platform) && !platform.isOwn { #expect(LXSourceKey.platform(LXSourceKey.key(platform)) == platform) }
    #expect(LXSourceKey.quality(from: ["128k", "320k", "flac", "flac24bit"], for: .lossless) == "flac")
    #expect(LXSourceKey.quality(from: ["128k", "320k", "flac", "flac24bit"], for: .high) == "320k")
    #expect(LXSourceKey.quality(from: ["128k", "320k", "flac", "flac24bit"], for: .standard) == "128k")
    #expect(LXSourceKey.quality(from: ["128k", "320k"], for: .lossless) == "320k")
    #expect(LXSourceKey.quality(from: [], for: .high) == "320k")
    #expect(LXSourceKey.quality(from: [], for: .standard) == "128k")

    var track = MusicTrack(platform: .migu, songID: "600902000006889366_60054701923", title: "晴天", artists: ["周杰伦", "费玉清"], album: "叶惠美", duration: 269.4)
    track.ids[.qq] = "0039MnYb0qxYhV"
    let migu = LXSourceKey.musicInfo(songID: "600902000006889366_60054701923", platform: .migu, track: track)
    #expect(migu["source"] == .string("mg") && migu["songmid"] == .string("60054701923") && migu["copyrightId"] == .string("60054701923"))
    #expect(migu["name"] == .string("晴天") && migu["singer"] == .string("周杰伦、费玉清") && migu["albumName"] == .string("叶惠美") && migu["interval"] == .string("04:29"))
    let qq = LXSourceKey.musicInfo(songID: "0039MnYb0qxYhV", platform: .qq, track: nil)
    #expect(qq["source"] == .string("tx") && qq["songmid"] == .string("0039MnYb0qxYhV") && qq["name"] == .string("") && qq["interval"] == .string(""))
}

@Test func lxSourceImportsRunsAndResolves() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime()
    let source = try await library.add(script: fakeSource, origin: URL(string: "https://example.com/lx.js"), runtime: runtime)
    // Kugou has no catalog here, and NetEase only declared lyrics.
    #expect(source.sources == ["tx": ["128k", "320k", "flac"], "mg": ["128k", "320k"]])
    #expect(source.platforms == [.qq, .migu] && source.info.name == "测试音源" && source.enabled)
    #expect(library.sources.map(\.id) == [source.id])

    let health = MusicHealth(file: nil)
    let provider = try #require(LXMusicProvider(sources: library.enabled, library: library, runtime: runtime, health: health))
    #expect(provider.id == .lx && provider.platforms == [.qq, .migu])
    let track = MusicTrack(platform: .qq, songID: "0039MnYb0qxYhV", title: "晴天", artists: ["周杰伦"])
    let stream = try await provider.resolve("0039MnYb0qxYhV", platform: .qq, track: track, quality: .lossless)
    let query = try #require(URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems)
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    #expect(stream.url.path() == "/tx/0039MnYb0qxYhV.flac" && stream.upstream == "lx:测试音源" && stream.claimedQuality == "flac")
    #expect(value("name") == "晴天" && value("singer") == "周杰伦" && value("n") == "测试音源" && value("v") == "2.0.0" && value("e") == "desktop")
    #expect(value("k") == "bd2a3a6c4a5ff5ba5e8dc80a17f0c87f" || value("k")?.count == 32)
    // AES-128-ECB with PKCS#7 padding, as Node's createCipheriv('aes-128-ecb').
    #expect(value("aes")?.count == 32 && value("r") == "8" && value("z") == "zlib")

    // The runtime is kept: the second song reuses it.
    let migu = try await provider.resolve("600902000006889366_60054701923", platform: .migu, track: nil, quality: .lossless)
    #expect(migu.url.path() == "/mg/60054701923.320k" && migu.url.query()?.contains("calls=2") == true)

    // Failures never pass the script's own message on.
    await #expect(throws: MusicProviderError.noResource) { try await provider.resolve("bad", platform: .qq, track: nil, quality: .lossless) }
    await #expect(throws: MusicProviderError.noResource) { try await provider.resolve("offline", platform: .qq, track: nil, quality: .lossless) }
    await #expect(throws: MusicProviderError.noResource) { try await provider.resolve("x", platform: .kuwo, track: nil, quality: .lossless) }

    library.setEnabled(source.id, false)
    #expect(library.enabled.isEmpty && LXMusicProvider(sources: library.enabled) == nil)
    library.remove(source.id)
    #expect(library.sources.isEmpty)
}

@Test func lxSourcesThatDoNotStartAreRefused() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime()
    let kugouOnly = "globalThis.lx.on('request', async () => 'https://a.example/1.mp3'); globalThis.lx.send('inited', { sources: { kg: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } })"
    await #expect(throws: TVError.self) { try await library.add(script: kugouOnly, origin: nil, runtime: runtime) }
    let silent = "globalThis.lx.on('request', async () => 'https://a.example/1.mp3')"
    await #expect(throws: TVError.self) { try await library.add(script: silent, origin: nil, runtime: runtime) }
    let broken = "globalThis.lx.send('inited', { sources: { tx: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] } } }); throw new Error('boom')"
    await #expect(throws: TVError.self) { try await library.add(script: broken, origin: nil, runtime: runtime) }
    await #expect(throws: TVError.self) { try await library.add(script: "<html>not a script</html>", origin: nil, runtime: runtime) }
    #expect(library.sources.isEmpty)
}

/// Some published sources (野草, 小花) compare the MD5 of their own text, `currentScriptInfo.rawScript`, with
/// their server's before they send `inited`; with no text they never start.
@Test func lxSourceReadsItsOwnText() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = """
    /*!
     * @name 自校验音源
     * @version 1
     */
    const { rawScript } = globalThis.lx.currentScriptInfo;
    setTimeout(() => {
        if (!rawScript.trim().startsWith('/*!') || !rawScript.includes('const { rawScript }')) throw new Error('服务器异常');
        globalThis.lx.on('request', async () => 'https://a.example/1.mp3');
        globalThis.lx.send('inited', { sources: { tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k'] } } });
    }, 0);
    """
    let source = try await library.add(script: script, origin: nil, runtime: LXSourceRuntime())
    #expect(source.sources == ["tx": ["128k"]] && source.info.name == "自校验音源")
}

@Test func lxChannelComesAfterTheSubscriptionsChannels() {
    struct Stub: MusicStreamProvider {
        let id: MusicProviderID; let platforms: Set<MusicPlatform>
        func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream { throw MusicProviderError.noResource }
    }
    let resolver = MusicResolver(routes: .test, providers: [Stub(id: .lx, platforms: [.qq, .kuwo]), Stub(id: .vkeys, platforms: [.qq]), Stub(id: .nianxin, platforms: [.kuwo])])
    var track = MusicTrack(platform: .qq, songID: "q", title: "t", artists: ["a"])
    track.ids[.kuwo] = "k"
    #expect(resolver.candidates(for: track).map { "\($0.provider.rawValue):\($0.platform.rawValue)" } == ["nianxin:kuwo", "vkeys:qq", "lx:qq", "lx:kuwo"])
}

private func foregroundLXScript(name: String, wait: Int, catalogs: [String] = ["tx"], tiers: [String] = ["flac"]) -> String {
    let qualities = tiers.map { "'\($0)'" }.joined(separator: ", ")
    let sources = catalogs.map { "\($0): { type: 'music', actions: ['musicUrl'], qualitys: [\(qualities)] }" }.joined(separator: ", ")
    return """
    /*! @name \(name)
     */
    const { on, send } = globalThis.lx;
    on('request', async () => {
      await new Promise(resolve => setTimeout(resolve, \(wait)));
      return 'https://audio.example/\(name)';
    });
    send('inited', { sources: { \(sources) } });
    """
}

private struct OtherCatalog: MusicCatalogSource {
    let platform = MusicPlatform.qq
    let matched: Bool

    func search(_ query: String, page: Int) async throws -> [MusicTrack] {
        matched ? [MusicTrack(platform: .qq, songID: "q", title: "Song", artists: ["Artist"], duration: 120)] : []
    }
}

@Test(arguments: ["missing", "matched", "preview", "matchedPreview", "fast"])
func lxForegroundFallbackSharesTheSecondLookupWithOtherCatalogs(_ scenario: String) async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let first = foregroundLXScript(name: "first", wait: scenario == "fast" ? 0 : 3_500, catalogs: ["wy"])
    let second = foregroundLXScript(name: "second", wait: 0, catalogs: ["wy", "tx"])
    try await library.add(script: first, origin: nil, runtime: runtime)
    try await library.add(script: second, origin: nil, runtime: runtime)
    let provider = try #require(LXMusicProvider(sources: library.enabled, library: library, runtime: runtime, health: health))
    let prober = MusicProber(transport: ScriptTransport(script: "")) { stream in
        let preview = (scenario == "preview" || scenario == "matchedPreview") && stream.upstream == "lx:second"
        return MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: preview ? 30 : 120, completeness: .unknown, evidence: [.header])
    }
    let matched = scenario == "matched" || scenario == "matchedPreview"
    let finder = MusicCompanionFinder(catalogs: [OtherCatalog(matched: matched)])
    let resolver = MusicResolver(routes: .test, providers: [provider], prober: prober, health: health, companions: finder)
    let track = MusicTrack(platform: .netease, songID: "n", title: "Song", artists: ["Artist"], duration: 120)
    let choice = try await resolver.select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.platform == (scenario == "matched" ? .qq : .netease))
    #expect(choice.stream.upstream == (scenario == "missing" || scenario == "matched" ? "lx:second" : "lx:first"))
    #expect(choice.probe.completeness == .complete)
    // A matched catalog found while the first source is slow is asked too (owner 12-16: the next in the play order).
    #expect(await health.remaining("lx") == (scenario == "fast" ? 59 : scenario == "matchedPreview" ? 57 : 58))
}

@Test(arguments: MusicQualityPreference.allCases, ["matchedTier", "wrongTier", "unknown", "background"])
func lxOnlyACompleteRequestedTierCanPreemptTheFirstSource(_ preference: MusicQualityPreference, _ scenario: String) async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    for name in ["first", "second"] {
        let script = foregroundLXScript(name: name, wait: name == "first" ? 3_500 : 0, tiers: ["flac", "320k", "128k"])
        try await library.add(script: script, origin: nil, runtime: runtime)
    }
    let provider = try #require(LXMusicProvider(sources: library.enabled, library: library, runtime: runtime, health: health))
    let tier = preference.wantsLossless ? "flac" : preference == .high ? "320k" : "128k"
    let prober = MusicProber(transport: ScriptTransport(script: "")) { stream in
        #expect(stream.claimedQuality == tier)
        let backup = stream.upstream == "lx:second"
        let wrong = backup && scenario == "wrongTier"
        let unknown = backup && scenario == "unknown"
        let lossless = preference.wantsLossless && !wrong
        let bitrate = preference == .high ? (wrong ? 128 : 320) : (wrong ? 320 : 128)
        let format = MusicAudioFormat(codec: lossless ? .flac : .mp3, bitrate: lossless || unknown ? nil : bitrate)
        return MusicProbeResult(format: format, duration: unknown && lossless ? nil : 120, completeness: .unknown, evidence: [.header])
    }
    let resolver = MusicResolver(routes: .test, providers: [provider], prober: prober, health: health)
    let track = MusicTrack(platform: .qq, songID: "q", title: "Song", artists: ["Artist"], duration: 120)
    let choice = try await resolver.select(track, preference: preference, hedgeSlowLX: scenario != "background")
    #expect(choice.stream.upstream == (scenario == "matchedTier" ? "lx:second" : "lx:first"))
    #expect(choice.probe.completeness == .complete && !choice.degraded)
    #expect(await health.remaining("lx") == (scenario == "background" ? 59 : 58))
}

@Test func lxForegroundDeadlineStillCountsAgainstAStalledSource() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let first = try await library.add(script: foregroundLXScript(name: "first", wait: 7_200), origin: nil, runtime: runtime)
    let fallback = try await library.add(script: foregroundLXScript(name: "fallback", wait: 0), origin: nil, runtime: runtime)
    let key = LXMusicProvider.healthKey(first, .qq)
    await health.record(key, error: .timeout)
    let provider = try #require(LXMusicProvider(sources: [first, fallback], library: library, runtime: runtime, health: health))
    let track = MusicTrack(platform: .qq, songID: "q", title: "Song", artists: ["Artist"], duration: 120)
    let deadline = Date().addingTimeInterval(LXMusicProvider.slowAnswer + 0.5)
    await #expect(throws: MusicProviderError.self) {
        try await provider.resolveForForegroundPlayback("q", platform: .qq, track: track, deadline: deadline) { _ in
            throw MusicProviderError.preview(30)
        }
    }
    #expect(await health.failing(key))
}

@Test(arguments: [true, false]) func lxForegroundFallbackMustVerifyLossless(fallbackIsLossless: Bool) async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let first = try await library.add(script: foregroundLXScript(name: "first", wait: 3_500), origin: nil, runtime: runtime)
    let fallback = try await library.add(script: foregroundLXScript(name: "fallback", wait: 0), origin: nil, runtime: runtime)
    if fallbackIsLossless { await runtime.close(fallback.id) }
    let provider = try #require(LXMusicProvider(sources: [first, fallback], library: library, runtime: runtime, health: health))
    let track = MusicTrack(platform: .qq, songID: "q", title: "t", artists: ["a"], duration: 120)
    let checked = try await provider.resolveForForegroundPlayback("q", platform: .qq, track: track, deadline: Date().addingTimeInterval(10)) { stream in
        let codec: MusicCodec = stream.upstream == "lx:fallback" && !fallbackIsLossless ? .mp3 : .flac
        return MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: 120, completeness: .complete, evidence: [.header])
    }
    #expect(checked?.stream.upstream == (fallbackIsLossless ? "lx:fallback" : "lx:first"))
    #expect(checked?.probe.format.isLossless == true)
    #expect(await health.remaining("lx") == 58)
    #expect(await health.failing(LXMusicProvider.healthKey(first, .qq)) == false)
}

@Test func lxFastForegroundSoundUsesOneRequest() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let first = try await library.add(script: foregroundLXScript(name: "first", wait: 0), origin: nil, runtime: runtime)
    let fallback = try await library.add(script: foregroundLXScript(name: "fallback", wait: 0), origin: nil, runtime: runtime)
    let provider = try #require(LXMusicProvider(sources: [first, fallback], library: library, runtime: runtime, health: health))
    let track = MusicTrack(platform: .qq, songID: "q", title: "t", artists: ["a"], duration: 120)
    let checked = try await provider.resolveForForegroundPlayback("q", platform: .qq, track: track, deadline: Date().addingTimeInterval(10)) { _ in
        MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 120, completeness: .complete, evidence: [.header])
    }
    #expect(checked?.stream.upstream == "lx:first")
    #expect(await health.remaining("lx") == 59)
}

@Test(arguments: [MusicCodec.flac, .mp3], [MusicCompleteness.complete, .preview, .unknown])
func lxParallelCatalogSpendsOneRequestAndRequiresVerifiedLossless(codec: MusicCodec, completeness: MusicCompleteness) async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let cooling = try await library.add(script: foregroundLXScript(name: "cooling", wait: 0, catalogs: ["wy"]), origin: nil, runtime: runtime)
    let first = try await library.add(script: foregroundLXScript(name: "first", wait: 0, catalogs: ["wy"]), origin: nil, runtime: runtime)
    let fallback = try await library.add(script: foregroundLXScript(name: "fallback", wait: 0, catalogs: ["wy"]), origin: nil, runtime: runtime)
    await health.record(LXMusicProvider.healthKey(cooling, .netease), error: .timeout)
    await health.record(LXMusicProvider.healthKey(cooling, .netease), error: .timeout)
    let provider = try #require(LXMusicProvider(sources: [cooling, first, fallback], library: library, runtime: runtime, health: health))
    let track = MusicTrack(platform: .netease, songID: "n", title: "t", artists: ["a"], duration: 120)
    let checked = try await provider.resolveForParallelCatalog("n", platform: .netease, track: track, deadline: Date().addingTimeInterval(5)) { stream in
        #expect(stream.upstream == "lx:first")
        return MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: 120, completeness: completeness, evidence: [.header])
    }
    #expect((checked != nil) == (codec == .flac && completeness == .complete))
    #expect(await health.remaining("lx") == 59)
}

@Test func lxParallelCatalogSkipsTheScriptSolvingAnotherCatalog() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let busy = try await library.add(script: foregroundLXScript(name: "busy", wait: 0, catalogs: ["tx", "wy"]), origin: nil, runtime: runtime)
    let fallback = try await library.add(script: foregroundLXScript(name: "fallback", wait: 0, catalogs: ["wy"]), origin: nil, runtime: runtime)
    await runtime.close(fallback.id)
    let provider = try #require(LXMusicProvider(sources: [busy, fallback], library: library, runtime: runtime, health: health))
    let admitted = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
    let primary = Task {
        defer { admitted.continuation.finish() }
        return try await runtime.musicURL(busy, library: library, key: "tx", quality: "flac", musicInfo: [:]) {
            try await health.admit("lx")
            admitted.continuation.yield(())
            var events = release.stream.makeAsyncIterator()
            _ = await events.next()
        }
    }
    defer { release.continuation.finish(); primary.cancel() }
    var events = admitted.stream.makeAsyncIterator()
    try #require(await events.next() != nil)
    let track = MusicTrack(platform: .netease, songID: "n", title: "t", artists: ["a"], duration: 120)
    let checked = try await provider.resolveForParallelCatalog("n", platform: .netease, track: track, deadline: Date().addingTimeInterval(5)) { _ in
        MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 120, completeness: .complete, evidence: [.header])
    }
    #expect(checked?.stream.upstream == "lx:fallback")
    #expect(await health.remaining("lx") == 58)
    release.continuation.finish()
    let primaryURL = try await primary.value
    #expect(primaryURL.path() == "/busy")
}

@Test func lxParallelCatalogDoesNotEvictAnActiveSessionAtCapacity() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime(), health = MusicHealth(file: nil)
    let cold = try await library.add(script: foregroundLXScript(name: "cold", wait: 0), origin: nil, runtime: runtime)
    let active = try await library.add(script: foregroundLXScript(name: "active", wait: 0), origin: nil, runtime: runtime)
    for number in 1..<LXSourceRuntime.maximumSessions {
        _ = try await library.add(script: foregroundLXScript(name: "warm-\(number)", wait: 0), origin: nil, runtime: runtime)
    }
    let provider = try #require(LXMusicProvider(sources: [cold], library: library, runtime: runtime, health: health))
    let admitted = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
    let primary = Task {
        defer { admitted.continuation.finish() }
        return try await runtime.musicURL(active, library: library, key: "tx", quality: "flac", musicInfo: [:]) {
            admitted.continuation.yield(())
            var events = release.stream.makeAsyncIterator()
            _ = await events.next()
        }
    }
    defer { release.continuation.finish(); primary.cancel() }
    var events = admitted.stream.makeAsyncIterator()
    try #require(await events.next() != nil)

    let track = MusicTrack(platform: .qq, songID: "q", title: "t", artists: ["a"], duration: 120)
    let checked = try await provider.resolveForParallelCatalog("q", platform: .qq, track: track, deadline: Date().addingTimeInterval(5)) { _ in
        Issue.record("A cold speculative lookup reached the probe at capacity")
        return MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 120, completeness: .complete, evidence: [.header])
    }
    #expect(checked == nil)
    #expect(await health.remaining("lx") == 60)
    release.continuation.finish()
    let result = try await primary.value
    #expect(result.path() == "/active")
}

@Test func rsaWithoutPaddingMatchesNode() throws {
    let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 1024]
    let privateKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
    let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
    let pkcs1 = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
    func der(_ tag: UInt8, _ body: Data) -> Data {
        let count = body.count
        let length: [UInt8] = count < 0x80 ? [UInt8(count)] : count < 0x100 ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 0xFF)]
        return Data([tag] + length) + body
    }
    let algorithm = der(0x30, Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]))
    let spki = der(0x30, algorithm + der(0x03, Data([0]) + pkcs1))
    let message = Data("0123456789abcdef".utf8)
    for pem in ["-----BEGIN PUBLIC KEY-----\n" + spki.base64EncodedString(options: .lineLength64Characters) + "\n-----END PUBLIC KEY-----",
                "-----BEGIN RSA PUBLIC KEY-----\n" + pkcs1.base64EncodedString() + "\n-----END RSA PUBLIC KEY-----"] {
        let encrypted = try ScriptCrypto.rsaRaw(publicKey: pem, data: message)
        #expect(encrypted.count == 128)
        let decrypted = try #require(SecKeyCreateDecryptedData(privateKey, .rsaEncryptionRaw, encrypted as CFData, nil) as Data?)
        #expect(decrypted == Data(count: 128 - message.count) + message)
    }
    #expect(throws: ScriptHostError.self) { try ScriptCrypto.rsaRaw(publicKey: "-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----", data: message) }
}

/// People add LX Music sources under Subscriptions too (#1177). Such a file used to fail as a broken JSON configuration
/// ("The data couldn't be read because it isn't in the correct format"); it now reads as an LX source.
@Test func lxSourcesAddedAsSubscriptionsReadAsLXSources() async throws {
    #expect(LXSourceLibrary.script(in: Data(fakeSource.utf8)) == fakeSource)
    // Obfuscated sources keep only the header readable.
    let obfuscated = "\u{FEFF}/*!\n * @name 独家音源\n * @version 5\n */\nglobalThis['SERVER_SCRIPT_CONFIG'] = {};(function(_0x1){})()"
    #expect(LXSourceLibrary.script(in: Data(obfuscated.utf8)) != nil)
    // Mentioning `getSongInfo` in an endpoint is not defining it: some catalogs serve `getSongInfo.php`.
    let endpoint = "/*\n * @name Endpoint\n */\nconst api = 'https://m.kugou.com/app/i/getSongInfo.php'"
    #expect(LXSourceLibrary.script(in: Data(endpoint.utf8)) == endpoint)
    for other in ["{\"sites\": []}", "/*\n * @name Radio\n */\nasync function getSongInfo() {}", "/*\n * @name Radio\n */\ngetSongInfo = async () => {}", "/* no name */ const a = 1", "var rule = {}"] {
        #expect(LXSourceLibrary.script(in: Data(other.utf8)) == nil)
    }
    let folder = FileManager.default.temporaryDirectory.appending(path: "lx-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let picked = folder.appending(path: "lx-\(UUID().uuidString).js")
    try Data(fakeSource.utf8).write(to: picked)
    let address = try ImportedFiles.add(picked)
    defer { ImportedFiles.remove(address.absoluteString) }
    guard case .lxMusicSource(let script) = try await HTTPClient().subscriptionImport(address) else { Issue.record("not an LX source"); return }
    #expect(script == fakeSource)
    // A spider that opens with the same kind of comment is still a subscription.
    let spider = folder.appending(path: "spider-\(UUID().uuidString).js")
    try Data("/*!\n * @name Spider\n */\nexport default { detail, category, homeContent }\n".utf8).write(to: spider)
    let spiderAddress = try ImportedFiles.add(spider)
    defer { ImportedFiles.remove(spiderAddress.absoluteString) }
    guard case .subscription = try await HTTPClient().subscriptionImport(spiderAddress) else { Issue.record("not a subscription"); return }
}

/// #1537: a source moved to the top is asked first from then on, and the order is kept.
@Test func lxSourceMovedToTopIsAskedFirst() async throws {
    let (library, folder, defaults) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime()
    let first = try await library.add(script: fakeSource, origin: nil, runtime: runtime)
    let second = try await library.add(script: fakeSource + "\n// second\n", origin: nil, runtime: runtime)
    let third = try await library.add(script: fakeSource + "\n// third\n", origin: nil, runtime: runtime)
    library.moveToTop(third.id)
    #expect(library.sources.map(\.id) == [third.id, first.id, second.id])
    library.moveToTop(third.id)
    #expect(library.sources.map(\.id) == [third.id, first.id, second.id])
    library.moveToTop("missing")
    #expect(library.sources.count == 3)
    let provider = try #require(LXMusicProvider(sources: library.enabled, library: library, runtime: runtime, health: MusicHealth(file: nil)))
    #expect(await provider.ordered(for: .qq).map(\.id) == [third.id, first.id, second.id])
    #expect(LXSourceLibrary(folder: folder, defaults: defaults).sources.map(\.id) == [third.id, first.id, second.id])
}

@Test func lxSourceAddedAgainKeepsOneEntry() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime()
    let address = try #require(URL(string: "https://example.com/lx.js"))
    let first = try await library.add(script: fakeSource, origin: address, runtime: runtime)
    library.setEnabled(first.id, false)
    // The same text again, here from a file: still the one entry, switched back on.
    let again = try await library.add(script: fakeSource, origin: nil, runtime: runtime)
    #expect(again.id == first.id && again.enabled && again.origin == address)
    #expect(library.sources.map(\.id) == [first.id])
    // A newer text from the same address replaces it in its place.
    let newer = fakeSource + "\n// v2\n"
    let updated = try await library.add(script: newer, origin: address, runtime: runtime)
    #expect(updated.id == first.id && updated.added == first.added && library.sources.count == 1)
    let kept = try await library.script(for: updated)
    #expect(kept == newer)
    // Another script from a file is another source.
    let other = try await library.add(script: fakeSource + "\n// other\n", origin: nil, runtime: runtime)
    #expect(other.id != first.id && library.sources.map(\.id) == [first.id, other.id])
}

/// Answers every request with one script, as an LX source's address would.
private struct ScriptTransport: MusicTransport {
    let script: String
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        MusicHTTPResponse(status: 200, body: Data(script.utf8))
    }
}

/// #1436: Update fetches the script again from its address and replaces it in place; the same text changes nothing
/// (a source switched off stays off), and a source from a file has no address to update from.
@Test func lxSourceUpdatesFromItsAddress() async throws {
    let (library, folder, _) = try temporaryLibrary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = LXSourceRuntime()
    let address = try #require(URL(string: "https://example.com/lx.js"))
    let first = try await library.add(script: fakeSource, origin: address, runtime: runtime)
    library.setEnabled(first.id, false)
    let same = try await library.update(first.id, runtime: runtime, transport: ScriptTransport(script: fakeSource))
    #expect(!same.changed && same.source.id == first.id && library.sources.first?.enabled == false)
    let newer = fakeSource.replacingOccurrences(of: "v1.2.3", with: "v1.3.0")
    let updated = try await library.update(first.id, runtime: runtime, transport: ScriptTransport(script: newer))
    #expect(updated.changed && updated.source.id == first.id && updated.source.info.version == "v1.3.0")
    #expect(library.sources.map(\.id) == [first.id] && library.sources.first?.enabled == false)
    await #expect(throws: TVError.self) {
        try await library.update(first.id, runtime: runtime, transport: ScriptTransport(script: "throw Error('bad')"))
    }
    #expect(try await library.script(for: updated.source) == newer)
    #expect(library.sources.first == updated.source)
    let file = try await library.add(script: fakeSource + "\n// file\n", origin: nil, runtime: runtime)
    await #expect(throws: TVError.self) { try await library.update(file.id, runtime: runtime, transport: ScriptTransport(script: newer)) }
}

/// Settings whose write waits for another thread to read the library, as a write off the main thread waits for SwiftUI.
private final class WaitingDefaults: UserDefaults, @unchecked Sendable {
    var read: (@Sendable () -> Void)?
    private(set) var waitedInVain = false
    override func set(_ value: Any?, forKey defaultName: String) {
        if let read {
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { read(); done.signal() }
            if done.wait(timeout: .now() + 2) == .timedOut { waitedInVain = true }
        }
        super.set(value, forKey: defaultName)
    }
}

/// The list is saved without its lock held: the main thread read it for iCloud while a background change was being
/// written, each waited for the other, and iOS ended the app (6ef31df9719e).
@Test func savingMusicListsNeverHoldsTheirLock() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lx-test-" + UUID().uuidString)
    let suite = "lx-test-" + UUID().uuidString
    let defaults = try #require(WaitingDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let library = LXSourceLibrary(folder: folder, defaults: defaults)
    defaults.read = { _ = library.sources }
    library.update { $0.append(LXSource(id: "a", info: LXSourceInfo(script: fakeSource), sources: [:], origin: nil)) }
    #expect(!defaults.waitedInVain)
    let extensions = MusicExtensionLibrary(folder: folder, defaults: defaults)
    defaults.read = { _ = extensions.extensions }
    extensions.update { _ in }
    #expect(!defaults.waitedInVain)
    #expect(LXSourceLibrary(folder: folder, defaults: defaults).sources.map(\.id) == ["a"])
}
