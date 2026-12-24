import Foundation
import Testing
@testable import TVCore

/// A Listenify-style extension: what allfm.js and its kind define, in miniature.
private let fakeExtension = #"""
/*!
 * @name Fake FM
 * @description For tests
 * @version v1.2.0
 * @author tests
 */
const $config = argsify($config_str)
const appConfig = {
  ver: 1, name: 'fakefm',
  tabLibrary: { name: '探索', groups: [
    { name: '排行榜', type: 'playlist', ui: 1, ext: { gid: 'charts' } },
    { name: '热门歌手', type: 'artist', ui: 0, ext: { gid: 'artists' } },
    { name: '每日推荐', type: 'song', ext: { gid: 'daily' } },
    { name: '空的', type: 'album', ext: { gid: 'nothing' } },
  ] },
}
function song(id, page) {
  return { id: `s${id}`, name: `Song ${id}`, cover: 'https://img.example/s.jpg', duration: 200,
           artist: { id: 'a', name: 'Singer A/Singer B' }, ext: { source: 'tx', songmid: `m${id}`, page } }
}
async function getConfig() { return jsonify(appConfig) }
async function getPlaylists(ext) {
  const { gid, from } = argsify(ext)
  if (gid !== 'charts') return jsonify({ list: [] })
  return jsonify({ list: [{ id: 'c1', name: `Chart ${from}`, cover: 'https://img.example/c1.jpg', artist: { name: 'fm' }, ext: { gid: 'chart-songs', id: 'c1' } }] })
}
async function getArtists(ext) {
  return jsonify({ list: [{ id: 'a1', name: 'Singer A', cover: 'https://img.example/a.jpg',
    groups: [{ name: '热门歌曲', type: 'song', ext: { gid: 'artist-songs', id: 'a1' } }], ext: { gid: 'artists', id: 'a1' } }] })
}
async function getAlbums(ext) { return jsonify({ list: [] }) }
async function getSongs(ext) {
  const { gid, page } = argsify(ext)
  // Two pages of two songs, then nothing: the collection reads until a page adds nothing.
  if (gid === 'artist-songs' && page <= 2) return jsonify({ list: [song(page * 10 + 1, page), song(page * 10 + 2, page)] })
  if (gid === 'daily' && page === 1) return jsonify({ list: [song(99, 1)] })
  if (gid === 'chart-songs') return jsonify({ list: [song(1, 1)] })
  return jsonify({ list: [] })
}
async function search(ext) {
  const { text, type } = argsify(ext)
  if (type === 'song') return jsonify({ list: [{ ...song(7, 1), name: `${text} hit` }] })
  return jsonify({ list: [{ id: 'p1', name: `${text} list`, ext: { gid: 'chart-songs' } }] })
}
async function getSongInfo(ext) {
  const { songmid, source } = argsify(ext)
  if (songmid === 'm7') {
    const answer = await $lx.request('musicUrl', { type: '320k', musicInfo: { songmid } }, { source })
    return jsonify({ urls: [answer] })
  }
  if (songmid === 'fetch') {
    const { data, status } = await $fetch.get('http://127.0.0.1:1/song', { headers: { Referer: 'https://x.example/' } })
    return jsonify({ urls: [], status, data })
  }
  return jsonify({ urls: [`https://audio.example/${songmid}.mp3`], headers: [{ Referer: 'https://audio.example/' }] })
}
"""#

private struct FakeLX: MusicExtensionLXBridge {
    func request(event: String, data: JSONValue, options: JSONValue) async throws -> JSONValue {
        guard event == "musicUrl", options["source"]?.string == "tx" else { throw TVError.unsupported("wrong request") }
        return .string("https://lx.example/" + (data[path: "musicInfo", "songmid"]?.string ?? "") + ".flac")
    }
}

/// Counts how often it was asked, and hands out a fresh address each time, as a real source would.
private actor CountingLX: MusicExtensionLXBridge {
    private(set) var requests = 0
    private var failNext = false

    func failOnce() { failNext = true }

    func request(event: String, data: JSONValue, options: JSONValue) async throws -> JSONValue {
        requests += 1
        if failNext {
            failNext = false
            throw TVError.unsupported("no LX source yet")
        }
        return .string("https://lx.example/m7-\(requests).flac")
    }
}

private func library() throws -> (MusicExtensionLibrary, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("music-ext-\(UUID().uuidString)")
    let defaults = try #require(UserDefaults(suiteName: "music-ext-\(UUID().uuidString)"))
    return (MusicExtensionLibrary(folder: folder, defaults: defaults), folder)
}

@Test func musicExtensionHeaderAndItemsParse() throws {
    let header = MusicExtension.header(fakeExtension)
    #expect(header["name"] == "Fake FM" && header["version"] == "v1.2.0" && header["description"] == "For tests")
    #expect(MusicExtension.header("const x = 1").isEmpty)
    // A comment that opens `/*/` closes at a later `*/`, not at the one inside its opening.
    #expect(MusicExtension.header("/*/\n * @name Slash\n */")["name"] == "Slash")
    #expect(MusicExtension.header("/*/").isEmpty)
    #expect(LXSourceInfo(script: "/*/\n * @name Slash\n */").name == "Slash")

    let item = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":"qq_001","name":"晴天","cover":"https://y.gtimg.cn/a.jpg","duration":269,"artist":{"name":"周杰伦"},"ext":{"source":"tx","songmid":"001","albumName":"叶惠美"}}"#.utf8))
    let track = try #require(MusicExtensionItems.track(item, extensionID: "E1"))
    #expect(track.id == "ext:E1:qq_001" && track.title == "晴天" && track.artists == ["周杰伦"] && track.album == "叶惠美" && track.duration == 269)
    let songID = try #require(track.ids[.ext])
    let reference = try #require(MusicExtensionReference.decode(songID))
    #expect(reference.extensionID == "E1" && MusicExtensionItems.json(reference.ext)?["songmid"]?.string == "001")
    // Milliseconds are read as such; an ID that can't name a file is hashed.
    let odd = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":"a/b c","name":"x","duration":269000}"#.utf8))
    let oddTrack = try #require(MusicExtensionItems.track(odd, extensionID: "E1"))
    #expect(oddTrack.duration == 269 && !oddTrack.id.contains("/") && oddTrack.id.hasPrefix("ext:E1:"))
    #expect(MusicExtensionItems.track(.object([:]), extensionID: "E1") == nil)

    #expect(MusicExtensionItems.stream(#"{"urls":["https://a.example/x.mp3"]}"#)?.url.absoluteString == "https://a.example/x.mp3")
    #expect(MusicExtensionItems.stream(#"{"urls":[{"url":"https://a.example/y.flac","headers":{"Referer":"https://a.example/"}}]}"#)?.headers == ["Referer": "https://a.example/"])
    #expect(MusicExtensionItems.stream(#"{"urls":[]}"#) == nil && MusicExtensionItems.stream(#"{"urls":["file:///etc/passwd"]}"#) == nil)
    // An unusable first address doesn't hide a playable one after it, and the headers that
    // belong to the chosen address (its own, or the parallel `headers` entry) come with it.
    #expect(MusicExtensionItems.stream(#"{"urls":["file:///etc/passwd","","https://a.example/ok.mp3"]}"#)?.url.absoluteString == "https://a.example/ok.mp3")
    let second = MusicExtensionItems.stream(#"{"urls":[{"url":"ftp://a.example/x.mp3"},{"url":"https://a.example/y.flac","headers":{"Referer":"https://a.example/"}}]}"#)
    #expect(second?.url.absoluteString == "https://a.example/y.flac" && second?.headers == ["Referer": "https://a.example/"])
    let parallel = MusicExtensionItems.stream(#"{"urls":["not a url","https://a.example/z.mp3"],"headers":[{"Referer":"https://bad.example/"},{"Referer":"https://a.example/"}]}"#)
    #expect(parallel?.url.absoluteString == "https://a.example/z.mp3" && parallel?.headers == ["Referer": "https://a.example/"])
    // Every usable address stays available in order — a wrapped one first and the direct one after it —
    // so the resolver can ask again without the one it turned down; a repeat is listed once.
    let all = MusicExtensionItems.streams(#"{"urls":[{"url":"https://wrap.example/hls.m3u8?u=x","headers":{"Referer":"https://a.example/"}},{"url":"https://cdn.example/play.m3u8","headers":{"Referer":"https://a.example/"}},"https://cdn.example/play.m3u8"]}"#)
    #expect(all.map(\.url.absoluteString) == ["https://wrap.example/hls.m3u8?u=x", "https://cdn.example/play.m3u8"])
    #expect(all.allSatisfy { $0.headers == ["Referer": "https://a.example/"] })
    #expect(MusicExtensionItems.streams(#"{"urls":[]}"#).isEmpty)
}

/// Songs, history and favorites saved before extensions existed still load, and an extension's song round-trips.
@Test func musicExtensionTracksKeepSavedDataReadable() throws {
    // Saved as before: the catalogs' tracks encode exactly as they did.
    let saved = MusicTrack(platform: .qq, songID: "001", title: "晴天", artists: ["周杰伦"])
    let decoded = try JSONDecoder().decode(MusicTrack.self, from: JSONEncoder().encode(saved))
    #expect(decoded == saved && decoded.ids == [.qq: "001"])
    let item = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":"s1","name":"x","ext":{"a":1}}"#.utf8))
    let track = try #require(MusicExtensionItems.track(item, extensionID: "E1"))
    let again = try JSONDecoder().decode(MusicTrack.self, from: JSONEncoder().encode(track))
    #expect(again == track)
    let collection = MusicCollection(kind: .playlist, platform: .ext, collectionID: MusicExtensionReference.encode(extensionID: "E1", ext: "{}"), title: "t")
    #expect(try JSONDecoder().decode(MusicCollection.self, from: JSONEncoder().encode(collection)) == collection)
}

@Test func musicExtensionSongsResolveOnlyThroughTheirChannel() throws {
    let resolver = MusicResolver(routes: .test, providers: [EmptyMusicProvider(id: .vkeys, platforms: [.qq])])
    var track = MusicTrack(platform: .ext, songID: "E1\n{}", title: "x", artists: [])
    #expect(resolver.candidates(for: track).isEmpty)
    track.ids[.qq] = "001"
    #expect(resolver.candidates(for: track).map(\.provider) == [.vkeys])
}

@Test func musicExtensionRunsThroughTheRuntime() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = MusicExtensionRuntime(library: library, lx: FakeLX())
    let item = try await library.add(script: fakeExtension, origin: URL(string: "https://scripts.example/fake.js"), runtime: runtime)
    #expect(item.name == "Fake FM" && item.has("getSongInfo") && item.has("getConfig") && library.enabled.map(\.id) == [item.id])
    let catalog = MusicExtensionCatalog(library: library, runtime: runtime)

    // Library groups become shelves named with the extension; an empty group is left out.
    let shelves = try await catalog.browseSections()
    #expect(shelves.map(\.title) == ["Fake FM · 排行榜", "Fake FM · 热门歌手", "Fake FM · 每日推荐"])
    #expect(shelves[0].collections.map(\.title) == ["Chart index"] && shelves[0].collections[0].platform == .ext)
    #expect(shelves[2].collections.first?.artwork?.absoluteString == "https://img.example/s.jpg")

    // An artist opens its song group, page after page until a page adds nothing.
    let artistSongs = try await catalog.tracks(of: shelves[1].collections[0])
    #expect(artistSongs.map(\.title) == ["Song 11", "Song 12", "Song 21", "Song 22"] && artistSongs[0].artists == ["Singer A", "Singer B"])
    #expect(try await catalog.tracks(of: shelves[2].collections[0]).map(\.title) == ["Song 99"])

    let found = try await catalog.search("晴天", page: 1)
    #expect(found.map(\.title) == ["晴天 hit"])
    #expect(try await catalog.searchCollections("晴天", kind: .playlist, page: 1).map(\.title) == ["晴天 list"])

    // A song's address comes from getSongInfo, with its headers; an LX request is answered and the call repeated.
    let provider = try #require(MusicExtensionProvider(library: library, runtime: runtime))
    let plain = try await provider.resolve(try #require(artistSongs[0].ids[.ext]), platform: .ext, quality: .lossless)
    #expect(plain.url.absoluteString == "https://audio.example/m11.mp3" && plain.headers == ["Referer": "https://audio.example/"])
    let throughLX = try await provider.resolve(try #require(found[0].ids[.ext]), platform: .ext, quality: .lossless)
    #expect(throughLX.url.absoluteString == "https://lx.example/m7.flac")
    #expect(MusicResolver(routes: .test, providers: [provider]).candidates(for: found[0]).map(\.provider) == [.extension])

    // $fetch answers {data, status} even when the server can't be reached.
    let fetched = try await runtime.call(item, "getSongInfo", #"{"songmid":"fetch"}"#, seconds: 20)
    #expect(MusicExtensionItems.json(fetched)?["status"]?.int == 0 && MusicExtensionItems.json(fetched)?["data"]?.string == "")

    // Turned off, it lists, searches and plays nothing.
    library.setEnabled(item.id, false)
    #expect(try await catalog.browseSections().isEmpty && catalog.mayBeEmpty)
    #expect(try await catalog.search("晴天", page: 1).isEmpty)
    #expect(MusicExtensionProvider(library: library, runtime: runtime) == nil)
}

@Test func musicExtensionWithoutLXSourceFailsClearly() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX())
    let item = try await library.add(script: fakeExtension, origin: nil, runtime: runtime)
    await #expect(throws: TVError.self) { try await runtime.call(item, "getSongInfo", #"{"songmid":"m7","source":"tx"}"#, seconds: 10) }
    // A script that is not an extension is refused and not kept.
    await #expect(throws: TVError.self) { try await library.add(script: "function getSongs() {}", origin: nil, runtime: runtime) }
    #expect(library.extensions.count == 1)
}

/// An LX answer belongs to the one call that asked for it: the same song asked again goes back to the
/// source, whether the last answer was a failure (a source added since) or an address (since expired).
@Test func musicExtensionLXAnswersAreNotKeptBetweenCalls() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lx = CountingLX()
    let runtime = MusicExtensionRuntime(library: library, lx: lx)
    let item = try await library.add(script: fakeExtension, origin: nil, runtime: runtime)
    let argument = #"{"songmid":"m7","source":"tx"}"#

    await lx.failOnce()
    await #expect(throws: TVError.self) { try await runtime.call(item, "getSongInfo", argument, seconds: 10) }
    #expect(await lx.requests == 1)

    let retried = try await runtime.call(item, "getSongInfo", argument, seconds: 10)
    #expect(MusicExtensionItems.json(retried)?["urls"]?.array?.first?.string == "https://lx.example/m7-2.flac")
    #expect(await lx.requests == 2)

    let replayed = try await runtime.call(item, "getSongInfo", argument, seconds: 10)
    #expect(MusicExtensionItems.json(replayed)?["urls"]?.array?.first?.string == "https://lx.example/m7-3.flac")
    #expect(await lx.requests == 3)
}

@Test func extensionLXRequestsNeedAnLXSource() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lx-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let lx = MusicExtensionLX(library: LXSourceLibrary(folder: folder, defaults: try #require(UserDefaults(suiteName: "lx-\(UUID().uuidString)"))))
    let data: JSONValue = .object(["type": .string("320k"), "musicInfo": .object(["songmid": .string("001")])])
    await #expect(throws: TVError.self) { try await lx.request(event: "musicUrl", data: data, options: .object(["source": .string("tx")])) }
    await #expect(throws: TVError.self) { try await lx.request(event: "lyric", data: data, options: .null) }
}

@MainActor @Test func browseModelTakesAnEmptyExtensionAnswer() async {
    struct Empty: MusicBrowseSource {
        let platform = MusicPlatform.ext
        var mayBeEmpty: Bool { true }
        func browseSections() async throws -> [MusicBrowseSection] { [] }
    }
    let model = MusicBrowseModel(sources: [Empty()])
    await model.load()
    #expect(model.incomplete == false)
    await model.reload(.ext)
    #expect(model.sections.isEmpty)
}

private actor TestMusicPython: MusicPythonServing {
    var calls: [String] = []

    func request(id: String, script: String, function: String, argument: String, seconds: Double) async throws -> String {
        guard script.contains("ExampleMusicClient") else { throw MusicProviderError.noResource }
        calls.append(function)
        switch function {
        case "describe": return #"{"name":"ExampleMusicClient"}"#
        case "search":
            let value = MusicExtensionItems.json(argument)
            #expect(value?["text"]?.string == "晴天" && value?["page"]?.int == 2)
            return #"{"list":[{"id":"7","name":"晴天","artist":"A/B","ext":{"id":"7","text":"晴天","page":2}}]}"#
        case "getSongInfo":
            #expect(MusicExtensionItems.json(argument)?["id"]?.string == "7")
            return #"{"url":"https://example.org/7.mp3","headers":{"Referer":"https://example.org/"}}"#
        default: throw MusicProviderError.noResource
        }
    }

    func close(id: String) async {}
}

@Test @MainActor func musicdlUsesTheExtensionLibraryAndSongChannel() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let python = TestMusicPython()
    let runtime = MusicExtensionRuntime(library: library, python: python)
    let script = "from .base import BaseMusicClient\nclass ExampleMusicClient(BaseMusicClient):\n    def search(self, keyword): return []"
    let item = try await library.add(script: script, origin: nil, runtime: runtime)
    #expect(item.format == .musicdl && item.name == "ExampleMusicClient" && item.has("search"))
    let synced = try #require(library.syncValues.values.first)
    #expect(synced.format == .musicdl && synced.script == script)
    let catalog = MusicExtensionCatalog(library: library, runtime: runtime)
    #expect(try await catalog.browseSections().isEmpty)
    #expect(try await catalog.searchCollections("晴天", kind: .album, page: 1).isEmpty)
    let results = try await catalog.search("晴天", page: 2)
    let id = try #require(results.first?.ids[.ext])
    let provider = try #require(MusicExtensionProvider(library: library, runtime: runtime))
    let stream = try await provider.resolve(id, platform: .ext, quality: .lossless)
    #expect(stream.url.absoluteString == "https://example.org/7.mp3" && stream.headers["Referer"] == "https://example.org/")
    #expect(await python.calls == ["describe", "search", "getSongInfo"])
    library.setEnabled(item.id, false)
    #expect(try await catalog.search("晴天", page: 2).isEmpty)
    await #expect(throws: MusicProviderError.self) { try await provider.resolve(id, platform: .ext, quality: .standard) }
}

@Test func musicdlDownloadsGitHubFileLinksAndRejectsNonMusicPython() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = try #require(URL(string: "https://github.com/example/project/blob/main/client.py"))
    let script = try await MusicExtensionLibrary.download(url, transport: ScriptedTransport { request in
        #expect(request.url?.absoluteString == "https://raw.githubusercontent.com/example/project/main/client.py")
        return Data("class Spider: pass".utf8)
    })
    let python = TestMusicPython()
    let runtime = MusicExtensionRuntime(library: library, python: python)
    await #expect(throws: TVError.self) { try await library.add(script: script, origin: url, runtime: runtime) }
    #expect(library.extensions.isEmpty)
    #expect(await python.calls.isEmpty)
}

@Test @MainActor func musicdlSyncRestoresTheRuntimeAndSource() async throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let script = "from .base import BaseMusicClient\nclass ExampleMusicClient(BaseMusicClient):\n    def search(self, keyword): return []"
    let runtime = MusicExtensionRuntime(library: phone.extensions, python: TestMusicPython())
    try await phone.extensions.add(script: script, origin: nil, runtime: runtime)
    phone.sync.flush()
    mac.sync.flush()
    let restored = try #require(mac.extensions.enabled.first)
    #expect(restored.format == .musicdl)
    #expect(try await mac.extensions.script(for: restored) == script)
    let otherRuntime = MusicExtensionRuntime(library: mac.extensions, python: TestMusicPython())
    let catalog = MusicExtensionCatalog(library: mac.extensions, runtime: otherRuntime)
    #expect(try await catalog.search("晴天", page: 2).first?.title == "晴天")
}

@Test func musicExtensionAddedAgainKeepsOneEntry() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX())
    let first = try await library.add(script: fakeExtension, origin: nil, runtime: runtime)
    let again = try await library.add(script: fakeExtension, origin: nil, runtime: runtime)
    #expect(again.id == first.id && library.extensions.count == 1)
    // A different text from an address is another extension; a newer one from that address replaces it.
    let address = try #require(URL(string: "https://scripts.example/fake.js"))
    let other = try await library.add(script: fakeExtension + "\n// copy\n", origin: address, runtime: runtime)
    let newer = try await library.add(script: fakeExtension + "\n// v2\n", origin: address, runtime: runtime)
    #expect(newer.id == other.id && library.extensions.map(\.id) == [first.id, other.id])
}

// MARK: - Source Variables and cookies (MusicExtensionAccess)

/// Reads `ENV` at load and in a call, and echoes the Cookie header its requests carried (`CookieEchoServer`).
private let accessExtension = #"""
/*!
 * @name Cookie FM
 */
const atLoad = ENV.get('netease')
async function getConfig() { return jsonify({}) }
async function getSongInfo() { return jsonify({}) }
async function getSongs(ext) {
  const { base } = argsify(ext)
  const own = await $fetch.get(base + 'own', { headers: { cookie: 'keep=1; MUSIC_U=script' } })
  const plain = req(base + 'plain').content
  const other = await $fetch.get('http://localhost:' + base.split(':')[2] + 'other')
  return jsonify({ atLoad, env: ENV.get('netease'), scoped: ENV.get('scoped'), tier: ENV.get('yingxia_tier'),
                   own: own.data, plain, other: other.data })
}
"""#

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    var all: [String] { lock.withLock { names } }
    func add(_ name: String) { lock.withLock { names.append(name) } }
}

private func accessRig(answer: Bool?) throws -> (MusicExtensionAccess, Asked) {
    let asked = Asked()
    let access = MusicExtensionAccess(
        defaults: try #require(UserDefaults(suiteName: "music-access-\(UUID().uuidString)")),
        ask: { request in
            asked.add(request.name)
            return request.isMusicExtension ? answer : nil
        },
        loadVariables: { [SourceVariable(key: "netease", value: "shared-value", config: nil),
                          SourceVariable(key: "scoped", value: "one subscription", config: "https://example.com/tvbox.json"),
                          SourceVariable(key: "yingxia_tier", value: "pro", config: nil)] },
        loadCookies: { [SourceCookie(domain: "127.0.0.1", name: "MUSIC_U", value: "viewer", config: nil),
                        SourceCookie(domain: "127.0.0.1", name: "other", value: "sub-only", config: "https://example.com/tvbox.json"),
                        SourceCookie(domain: "example.com", name: "x", value: "elsewhere", config: nil)] })
    return (access, asked)
}

private func songs(_ runtime: MusicExtensionRuntime, _ item: MusicExtension, _ server: CookieEchoServer) async throws -> [String: JSONValue] {
    let argument = String(decoding: try JSONEncoder().encode(["base": server.url.absoluteString]), as: UTF8.self)
    return try #require(MusicExtensionItems.json(try await runtime.call(item, "getSongs", argument, seconds: 15))?.object)
}

/// Not allowed: none of the viewer's values or cookies reach the extension. Closing the question keeps it unanswered
/// (asked again next time); Don't Allow is kept and not asked again.
@Test func musicExtensionGetsNothingUntilAllowed() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    for answer in [nil, false] as [Bool?] {
        let (access, asked) = try accessRig(answer: answer)
        let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX(), access: access)
        let item = try await library.add(script: accessExtension, origin: nil, runtime: runtime)
        for _ in 0..<2 {
            let got = try await songs(runtime, item, server)
            #expect(got["env"]?.string == "" && got["atLoad"]?.string == "")
            #expect(got["own"]?.string == "keep=1; MUSIC_U=script")
            #expect(got["plain"]?.string?.contains("MUSIC_U") == false)
        }
        #expect(await access.answer(for: item.id) == (answer == nil ? .asks : .denied))
        // Asked on each call while unanswered; once after Don't Allow.
        #expect(asked.all == (answer == nil ? ["Cookie FM", "Cookie FM"] : ["Cookie FM"]))
    }
}

/// Allowed: `ENV` gives the viewer's values for all subscriptions (not one subscription's, not the Yingxia account's),
/// and the app sends their cookies for all subscriptions to the cookie's own site only, over the script's own of the
/// same name. Revoking takes everything away again, values read at load included; another extension never gets them.
@Test func allowedMusicExtensionGetsValuesAndSiteCookiesUntilRevoked() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (access, asked) = try accessRig(answer: nil)
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX(), access: access)
    let item = try await library.add(script: accessExtension, origin: nil, runtime: runtime)
    let other = try await library.add(script: accessExtension + "\n// another one\n", origin: nil, runtime: runtime)
    #expect(item.id != other.id)
    await access.set(item.id, to: .allowed)

    let got = try await songs(runtime, item, server)
    #expect(got["env"]?.string == "shared-value" && got["atLoad"]?.string == "shared-value")
    #expect(got["scoped"]?.string == "" && got["tier"]?.string == "")
    #expect(got["own"]?.string == "keep=1; MUSIC_U=viewer")
    #expect(got["plain"]?.string?.contains("MUSIC_U=viewer") == true)
    #expect(got["plain"]?.string?.contains("sub-only") == false && got["plain"]?.string?.contains("elsewhere") == false)
    // localhost is another site than 127.0.0.1.
    #expect(got["other"]?.string?.contains("MUSIC_U") == false)

    let unrelated = try await songs(runtime, other, server)
    #expect(unrelated["env"]?.string == "" && unrelated["plain"]?.string?.contains("MUSIC_U") == false)
    #expect(await access.answer(for: other.id) == .asks)

    await access.set(item.id, to: .asks)
    let revoked = try await songs(runtime, item, server)
    #expect(revoked["env"]?.string == "" && revoked["atLoad"]?.string == "")
    #expect(revoked["own"]?.string == "keep=1; MUSIC_U=script")
    #expect(revoked["plain"]?.string?.contains("MUSIC_U") == false)
    #expect(asked.all.count == 2)
}

/// Allowed from the question: the call that asked runs again with the values.
@Test func musicExtensionAllowedWhenAskedRunsAgainWithValues() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (access, asked) = try accessRig(answer: true)
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX(), access: access)
    let item = try await library.add(script: accessExtension, origin: nil, runtime: runtime)
    let got = try await songs(runtime, item, server)
    #expect(got["env"]?.string == "shared-value" && got["plain"]?.string?.contains("MUSIC_U=viewer") == true)
    #expect(asked.all == ["Cookie FM"])
    #expect(await access.answer(for: item.id) == .allowed)
}

/// An extension that reads nothing the viewer has, and asks no site they kept cookies for, is never asked about.
@Test func musicExtensionNotNeedingValuesIsNotAsked() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (access, asked) = try accessRig(answer: true)
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX(), access: access)
    let item = try await library.add(script: fakeExtension, origin: nil, runtime: runtime)
    _ = try await runtime.call(item, "getConfig", "{}", seconds: 10)
    #expect(asked.all.isEmpty)
    #expect(await access.answer(for: item.id) == .asks)
}

@Test func musicExtensionUpdatesOnlyItsOwnValidatedScript() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let runtime = MusicExtensionRuntime(library: library, lx: MusicExtensionNoLX())
    let newer = fakeExtension.replacingOccurrences(of: "v1.2.0", with: "v2.0")
    // A file with the very text the server will return must not steal the address or be switched on.
    let file = try await library.add(script: newer, origin: nil, runtime: runtime)
    let item = try await library.add(script: fakeExtension, origin: URL(string: "https://example.org/music.js"), runtime: runtime)
    library.setEnabled(file.id, false)
    library.setEnabled(item.id, false)
    let same = try await library.update(item.id, runtime: runtime, transport: ScriptedTransport { _ in Data(fakeExtension.utf8) })
    #expect(!same.changed && !same.item.enabled)
    let update = try await library.update(item.id, runtime: runtime, transport: ScriptedTransport { _ in Data(newer.utf8) })
    #expect(update.changed && update.item.id == item.id && !update.item.enabled && update.item.version == "v2.0")
    #expect(library.item(file.id)?.enabled == false && library.item(file.id)?.origin == nil)
    let broken = ScriptedTransport { _ in Data("function getConfig() {}".utf8) }
    await #expect(throws: TVError.self) { try await library.update(item.id, runtime: runtime, transport: broken) }
    #expect(library.item(item.id) == update.item)
    #expect(try await library.script(for: update.item) == newer)
}

@Test func musicdlUpdatesInspectOnlyChangedText() async throws {
    let (library, folder) = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let python = TestMusicPython()
    let runtime = MusicExtensionRuntime(library: library, python: python)
    let script = "class ExampleMusicClient(BaseMusicClient): pass"
    let item = try await library.add(script: script, origin: URL(string: "https://example.org/music.py"), runtime: runtime)
    library.setEnabled(item.id, false)
    let same = try await library.update(item.id, runtime: runtime, transport: ScriptedTransport { _ in Data(script.utf8) })
    #expect(!same.changed)
    #expect(await python.calls == ["describe"])
    let replacement = script + "\n# changed"
    let result = try await library.update(item.id, runtime: runtime, transport: ScriptedTransport { _ in Data(replacement.utf8) })
    #expect(result.changed && !result.item.enabled && result.item.format == .musicdl)
    let bad = ScriptedTransport { _ in Data("class BadMusicClient(BaseMusicClient): pass".utf8) }
    await #expect(throws: (any Error).self) { try await library.update(item.id, runtime: runtime, transport: bad) }
    #expect(try await library.script(for: result.item) == replacement)
}
