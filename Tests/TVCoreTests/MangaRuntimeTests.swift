import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// 禁漫天堂 sends its pages cut into bands in reverse order, and its `modifyImage` script puts them back. The
/// reader loads several pages at once; each one must come out whole, not as stacked bands (#836).
@Test func mangaPagesUnscrambleWhileSeveralLoadAtOnce() async throws {
    let key = "unscrambletest"
    // The 禁漫天堂 script's unscrambling, with a fixed number of bands.
    let code = """
    class UnscrambleTest extends ComicSource {
        name = "Unscramble Test"
        key = "\(key)"
        version = "1.0.0"
        minAppVersion = "1.0.0"
        url = ""
        comic = {
            onImageLoad: (url, comicId, epId) => ({
                modifyImage: `
                    let modifyImage = (image) => {
                        const num = 4
                        let blockSize = Math.floor(image.height / num)
                        let remainder = image.height % num
                        let res = Image.empty(image.width, image.height)
                        let y = 0
                        for (let i = num - 1; i >= 0; i--) {
                            let height = blockSize + (i !== num - 1 ? 0 : remainder)
                            res.fillImageRangeAt(0, y, image, 0, i * blockSize, image.width, height)
                            y += height
                        }
                        return res
                    }
                `
            })
        }
    }
    """
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manga-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await MangaRuntime.start(key: key, code: code, revision: "", profile: folder)
    defer { session.script.close() }
    let answer = await session.script.evaluate("__venera.imageConfig('image', 'https://example.com/1.jpg', '1', '300000').then(JSON.stringify)", within: 10)
    let config = try #require(answer["value"]?.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
    let value = try #require(config["value"] as? [String: Any], "\(config)")
    #expect(value["modifyImage"] as? Bool == true)
    let id = try #require((value["id"] as? NSNumber)?.intValue)

    let pages = 8
    let runtime = MangaRuntime()
    let results = try await withThrowingTaskGroup(of: (Int, [[UInt8]]).self) { group in
        for number in 0..<pages {
            let scrambled = UnscramblePage.make(number, scrambled: true)
            group.addTask { (number, UnscramblePage.rows(try await runtime.modify(in: session, config: id, image: scrambled))) }
        }
        return try await group.reduce(into: [Int: [[UInt8]]]()) { $0[$1.0] = $1.1 }
    }
    for number in 0..<pages {
        #expect(results[number] == UnscramblePage.rows(UnscramblePage.make(number, scrambled: false)), "page \(number) is not put back together")
    }
}

/// A cover whose onThumbnailLoad carries callbacks (onResponse decrypts, modifyImage unscrambles)
/// must be flagged `needsConfig`, so it loads through the whole imageConfig path; a headers-only
/// cover keeps the fast path. The flag used to be dropped with the functions, and such covers
/// fetched their raw encrypted bytes and stayed blank.
@Test func mangaThumbnailHeadersFlagCoversWhoseConfigHasCallbacks() async throws {
    let key = "thumbnailcallbacktest"
    let code = """
    class ThumbnailCallbackTest extends ComicSource {
        name = "Thumbnail Callback Test"
        key = "\(key)"
        version = "1.0.0"
        minAppVersion = "1.0.0"
        url = ""
        comic = {
            onThumbnailLoad: (url) => {
                if (url.includes('encrypted')) return {
                    headers: { Referer: 'https://example.com/' },
                    onResponse: async (bytes) => bytes,
                    modifyImage: 'let modifyImage = (image) => image'
                }
                if (url.includes('retry')) return { onLoadFailed: async () => ({ url: 'https://example.com/other.jpg' }) }
                if (url.includes('post')) return { method: 'POST', data: { a: 1 } }
                return { headers: { Referer: 'https://example.com/' } }
            }
        }
    }
    """
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manga-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await MangaRuntime.start(key: key, code: code, revision: "", profile: folder)
    defer { session.script.close() }
    let urls = ["https://example.com/plain.jpg", "https://example.com/encrypted.jpg",
                "https://example.com/retry.jpg", "https://example.com/post.jpg"]
    let list = urls.map { "'\($0)'" }.joined(separator: ", ")
    let answer = await session.script.evaluate("__venera.thumbnailHeaders([\(list)]).then(JSON.stringify)", within: 10)
    let parsed = try #require(answer["value"]?.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
    let value = try #require(parsed["value"] as? [String: Any], "\(parsed)")
    func needsConfig(_ url: String) -> Bool? { (value[url] as? [String: Any])?["needsConfig"] as? Bool }
    #expect(needsConfig(urls[0]) == false, "a headers-only cover keeps the fast path")
    #expect(needsConfig(urls[1]) == true, "onResponse/modifyImage must not be dropped")
    #expect(needsConfig(urls[2]) == true, "onLoadFailed must not be dropped")
    #expect(needsConfig(urls[3]) == true, "a method/body is not an address and headers")
    let plain = try #require(value[urls[0]] as? [String: Any])
    #expect(plain["url"] as? String == urls[0])
    #expect((plain["headers"] as? [String: Any])?["Referer"] as? String == "https://example.com/")
}

/// An `onLoadFailed` retry answers a whole new config, and it must come back whole — the same
/// description `imageConfig` gives. Only its address and headers used to return, so the retry
/// loaded as a plain GET and its onResponse/modifyImage never ran: an encrypted cover whose
/// first address answered 403 stayed blank after retrying elsewhere.
@Test func mangaImageRetryConfigComesBackWhole() async throws {
    let key = "imageretrytest"
    let code = """
    class ImageRetryTest extends ComicSource {
        name = "Image Retry Test"
        key = "\(key)"
        version = "1.0.0"
        minAppVersion = "1.0.0"
        url = ""
        comic = {
            onImageLoad: (url) => {
                if (url.includes('gone')) return { onLoadFailed: async () => null }
                return { onLoadFailed: async () => ({
                    url: 'https://example.com/mirror.jpg',
                    method: 'POST',
                    data: { a: 1 },
                    headers: { Referer: 'https://example.com/', 'X-Number': 2, 'X-Null': null },
                    onResponse: async (bytes) => bytes,
                    modifyImage: 'let modifyImage = (image) => image'
                }) }
            }
        }
    }
    """
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("manga-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await MangaRuntime.start(key: key, code: code, revision: "", profile: folder)
    defer { session.script.close() }
    func ask(_ script: String) async throws -> [String: Any] {
        let answer = await session.script.evaluate(script, within: 10)
        return try #require(answer["value"]?.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
    }
    let first = try #require(try await ask("__venera.imageConfig('image', 'https://example.com/cover.jpg', '1', '1').then(JSON.stringify)")["value"] as? [String: Any])
    #expect(first["onLoadFailed"] as? Bool == true)
    #expect(first["onResponse"] as? Bool == false, "the failed config carries no decryption")
    let id = try #require((first["id"] as? NSNumber)?.intValue)
    let retry = try #require(try await ask("__venera.onLoadFailed(\(id)).then(JSON.stringify)")["value"] as? [String: Any])
    #expect((retry["id"] as? NSNumber)?.intValue == id, "the retry config lives under the same id")
    #expect(retry["url"] as? String == "https://example.com/mirror.jpg")
    #expect(retry["method"] as? String == "POST", "the retry is not fetched as a plain GET")
    #expect(retry["body"] as? String == Data(#"{"a":1}"#.utf8).base64EncodedString(), "the retry body is not dropped")
    let headers = try #require(retry["headers"] as? [String: Any])
    #expect(headers["Referer"] as? String == "https://example.com/")
    #expect(headers["X-Number"] as? String == "2", "header values are stringified, as imageConfig does")
    #expect(headers["X-Null"] == nil, "null headers are dropped, as imageConfig does")
    #expect(retry["onResponse"] as? Bool == true, "the retry's decryption must run on its bytes")
    #expect(retry["modifyImage"] as? Bool == true, "the retry's unscrambling must run")
    #expect(retry["onLoadFailed"] as? Bool == false)
    // And the callback behind the flag is the retry's, reachable under the same id.
    let plain = Data("cover".utf8).base64EncodedString()
    let answered = try await ask("__venera.onResponse(\(id), '\(plain)').then(JSON.stringify)")
    #expect(answered["value"] as? String == plain)
    // A retry that answers nothing stays nothing, not an empty config to fetch.
    let gone = try #require(try await ask("__venera.imageConfig('image', 'https://example.com/gone.jpg', '1', '1').then(JSON.stringify)")["value"] as? [String: Any])
    let goneID = try #require((gone["id"] as? NSNumber)?.intValue)
    let none = try await ask("__venera.onLoadFailed(\(goneID)).then(JSON.stringify)")
    #expect(none["value"] is NSNull, "\(none)")
}

/// One Global Search over ~150 comic sources kept ~150 script runtimes open for the life of the app, each a QuickJS heap
/// on a thread with a 16 MB stack, and an iPad ran out of address space (#8116). Idle runtimes past the limit close,
/// least recently used first; one a call is using never does.
@Suite struct MangaRuntimeShelfTests {
    @Test func idleRuntimesPastTheLimitCloseLeastRecentFirst() {
        var shelf = MangaRuntimeShelf(limit: 3)
        for key in ["a", "b", "c", "d", "e"] { shelf.touch(key) }
        shelf.hold("b")
        #expect(shelf.overflow() == ["a", "c"])
        #expect(shelf.recent == ["b", "d", "e"])
        #expect(shelf.overflow().isEmpty)
    }

    @Test func aRuntimeInUseStaysOpenAndClosesOnceItsLastCallEnds() {
        var shelf = MangaRuntimeShelf(limit: 2)
        for key in ["a", "b", "c"] { shelf.hold(key); shelf.touch(key) }
        shelf.hold("a")
        #expect(shelf.overflow().isEmpty, "a wide search holds more than the limit for a while")
        shelf.letGo("a")
        #expect(shelf.inUse("a"))
        #expect(shelf.overflow().isEmpty)
        shelf.letGo("a")
        #expect(!shelf.inUse("a"))
        #expect(shelf.overflow() == ["a"])
        shelf.letGo("b"); shelf.letGo("c")
        #expect(shelf.overflow().isEmpty)
        #expect(shelf.recent == ["b", "c"])
    }

    @Test func usingARuntimeAgainKeepsItLongest() {
        var shelf = MangaRuntimeShelf(limit: 2)
        for key in ["a", "b", "c"] { shelf.touch(key) }
        shelf.touch("a")
        #expect(shelf.overflow() == ["b"])
        #expect(shelf.recent == ["c", "a"])
    }

    @Test func goingToTheBackgroundClosesEveryIdleRuntime() {
        var shelf = MangaRuntimeShelf(limit: 8)
        for key in ["a", "b", "c"] { shelf.touch(key) }
        shelf.hold("b")
        #expect(shelf.idle() == ["a", "c"])
        #expect(shelf.recent == ["b"])
        // A source closed by reset is no longer counted.
        shelf.remove("b")
        #expect(shelf.recent.isEmpty)
        // Letting go more often than held never counts a source as in use.
        shelf.letGo("b"); shelf.letGo("b")
        #expect(!shelf.inUse("b"))
    }

    @Test func theLimitFollowsTheDevicesMemory() {
        #expect(MangaRuntime.maximumSessions(physicalMemory: 2 << 30) == 4)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 6 << 30) == 6)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 8 << 30) == 8)
        #expect(MangaRuntime.maximumSessions(physicalMemory: 16 << 30) == 12)
    }
}

/// Test pages: 4 bands of 10 rows, every row a different shade of red, and the page's number in green.
private enum UnscramblePage {
    static let width = 6, height = 40

    static func make(_ number: Int, scrambled: Bool) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            let source = scrambled ? (3 - row / 10) * 10 + row % 10 : row
            for column in 0..<width {
                let at = (row * width + column) * 4
                pixels[at] = UInt8(source * 6); pixels[at + 1] = UInt8(number * 20); pixels[at + 2] = 0
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Each row's red and green.
    static func rows(_ image: CGImage) -> [[UInt8]] {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<height).map { row in [pixels[row * width * 4], pixels[row * width * 4 + 1]] }
    }
}

/// A fetch still suspended when the viewer signs out (or the source is reset — both bump the
/// kept-answer generation in `forgetKept`) must not be joined by the next caller, and its
/// answer must not be published: it was fetched as whoever was signed in before (#8481).
@Test func mangaFlightFromBeforeSignOutOrResetIsNotJoinedOrPublished() async {
    let flights = MangaFlights<String>()
    let before = MangaFlightKey(request: "src|comic", revision: "r1", generation: 0)
    let id = UUID()
    let task = Task { try await Task.sleep(for: .seconds(60)); return "signed-in answer" }
    flights.register(id, task, for: before)
    #expect(flights.task(for: before) != nil)
    // Sign-out / reset: the generation moves while the fetch is suspended.
    let after = MangaFlightKey(request: "src|comic", revision: "r1", generation: 1)
    #expect(flights.task(for: after) == nil, "a caller after sign-out joined the signed-in fetch")
    #expect(!before.matches(revision: "r1", generation: 1), "the suspended fetch may still publish")
    #expect(after.matches(revision: "r1", generation: 1))
    task.cancel()
    _ = try? await task.value
}

/// The same for a revision that moves while a fetch is suspended (an update landing without
/// a reset): the next caller asks the new script, and the old script's answer is not kept.
@Test func mangaFlightFromBeforeRevisionChangeIsNotJoinedOrPublished() async {
    let flights = MangaFlights<String>()
    let before = MangaFlightKey(request: "src|explore|0", revision: "r1", generation: 0)
    let id = UUID()
    let task = Task { try await Task.sleep(for: .seconds(60)); return "old script answer" }
    flights.register(id, task, for: before)
    let after = MangaFlightKey(request: "src|explore|0", revision: "r2", generation: 0)
    #expect(flights.task(for: after) == nil, "a caller after the update joined the old script's fetch")
    #expect(!before.matches(revision: "r2", generation: 0), "the suspended fetch may still publish")
    task.cancel()
    _ = try? await task.value
}

/// A details Try Again supersedes the fetch already asking, `forgetPages` invalidates a page
/// fetch already asking, and a superseded fetch finishing removes only itself — never the
/// fetch that replaced it (#8481).
@Test func mangaFreshRetrySupersedesAndForgetPagesInvalidatesFlights() async {
    let flights = MangaFlights<String>()
    let key = MangaFlightKey(request: "src|comic|chapter", revision: "r1", generation: 0)
    let olderID = UUID()
    let older = Task { try await Task.sleep(for: .seconds(60)); return "older" }
    flights.register(olderID, older, for: key)
    let retryID = UUID()
    let retry = Task { try await Task.sleep(for: .seconds(60)); return "retry" }
    flights.register(retryID, retry, for: key)
    #expect(!flights.isCurrent(key, olderID), "the superseded fetch may still publish")
    #expect(flights.isCurrent(key, retryID))
    flights.remove(key, if: olderID)
    #expect(flights.isCurrent(key, retryID), "the superseded fetch removed its replacement")
    flights.invalidate(request: "src|comic|chapter")
    #expect(!flights.isCurrent(key, retryID), "forgetPages left the page fetch publishable")
    #expect(flights.task(for: key) == nil, "forgetPages left the page fetch joinable")
    older.cancel()
    retry.cancel()
    _ = try? await older.value
    _ = try? await retry.value
}

/// Suspend a real runtime fetch at the plugin boundary. Replacement calls answer first.
private actor MangaPluginGate {
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var requests: [String] = []
    let hold: Int
    init(hold: Int) { self.hold = hold }

    func request(_ params: [String: String]) async -> sending [String: Any] {
        requests.append(params["op"] ?? "python")
        let index = requests.count
        if index == hold { await withCheckedContinuation { pending = $0 } }
        let name = "answer-\(index)"
        return ["id": "1", "packageName": "test", "name": name, "settings": [["key": "mode"]],
                "pics": [name], "list": [["vod_id": "comic", "vod_name": name]]]
    }

    func wait() async {
        while pending == nil { await Task.yield() }
    }

    func release() { pending?.resume(); pending = nil }
}

@Suite struct MangaRuntimeFlightTests {
    enum Change: CaseIterable { case signOut, reset, revision, forget, retry, preferences, duringReplay }

    @Test(arguments: Change.allCases)
    func obsoleteAnswersNeverReachTheReader(_ change: Change) async throws {
        let key = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = MangaSources(root: root)
        let data = MangaSourceData(folder: root, accounts: nil)
        let extensionSource = change == .preferences || change == .duringReplay
        sources.list = [MangaInstalledSource(key: key, name: key, version: "1", installed: Date(),
                                             revision: "a", kind: extensionSource ? "tachiyomi" : "py")]
        data.setSetting(key, "mode", "saved")
        data.set(key, "account", "ok")
        let gate = MangaPluginGate(hold: change == .duringReplay || change == .retry ? 2 : 1)
        let runtime = MangaRuntime(sources: sources, sourceData: data) { await gate.request($0) }
        @Sendable func read(fresh: Bool = false) async throws -> String? {
            switch change {
            case .preferences, .duringReplay: return try await runtime.info(key).name
            case .forget: return try await runtime.pages(key, comic: "comic", chapter: nil).first
            case .signOut, .revision: return try await runtime.explore(key, page: 0, cursor: nil).page.comics.first?.title
            case .reset, .retry: return try await runtime.details(key, id: "comic", fresh: fresh).comic.title
            }
        }
        if change == .retry { #expect(try await read() == "answer-1") }
        let old = Task { try await read(fresh: change == .retry) }
        await gate.wait()
        switch change {
        case .signOut: await runtime.signOut(key)
        case .revision: sources.lock.withLock { sources.list[0].revision = "b" }
        case .forget: await runtime.forgetPages(key, comic: "comic", chapter: nil)
        case .retry: break
        default: await runtime.reset(key)
        }
        let replacement = try await read(fresh: change == .retry)
        await gate.release()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(replacement == (change == .duringReplay || change == .retry ? "answer-3" : "answer-2"))
        #expect(try await read() == replacement)
        if change == .preferences { #expect(await gate.requests == ["info", "info", "preferences"]) }
        if change == .duringReplay { #expect(await gate.requests == ["info", "preferences", "info", "preferences"]) }
    }
}

@Test func mangaPythonBrowseHandsOffFreshProxyPageButOnlyKeepsMetadata() async throws {
    let key = UUID().uuidString
    let sources = MangaSources(root: FileManager.default.temporaryDirectory.appendingPathComponent(key))
    sources.list = [MangaInstalledSource(key: key, name: key, version: "1", installed: Date(), revision: "a", kind: "py")]
    let gate = MangaPluginGate(hold: 0)
    let runtime = MangaRuntime(sources: sources) { params in
        _ = await gate.request(params)
        return ["list": [["vod_id": "http://127.0.0.1:42/py-proxy", "vod_name": "First"]]]
    }
    let browse = try await runtime.browseInfo(key)
    #expect(browse.firstPage?.comics.first?.title == "First")
    _ = try await runtime.info(key)
    #expect(await gate.requests.count == 1)
    _ = try await runtime.explore(key, page: 0, cursor: nil)
    #expect(await gate.requests.count == 2)
}

/// A spider whose covers ride its session proxy keeps only its categories and filters. When a
/// later home refresh fails, those known categories still answer info — the source does not
/// lose them with the refresh — while explore, which asked for the comics that were never
/// kept, gets the failure itself instead of an empty grid.
@Test func mangaPythonHomeRefreshFailureKeepsKnownCategoriesWhenCoversAreProxied() async throws {
    let key = UUID().uuidString
    let sources = MangaSources(root: FileManager.default.temporaryDirectory.appendingPathComponent(key))
    sources.list = [MangaInstalledSource(key: key, name: key, version: "1", installed: Date(), revision: "a", kind: "py")]
    let gate = MangaPluginGate(hold: 0)
    let runtime = MangaRuntime(sources: sources) { params in
        _ = await gate.request(params)
        if await gate.requests.count > 1 { throw TVError.unsupported("site down") }
        return ["class": [["type_id": "1", "type_name": "全部"]],
                "list": [["vod_id": "comic", "vod_name": "First", "vod_pic": "http://127.0.0.1:42/py-proxy"]]]
    }
    let browse = try await runtime.browseInfo(key)
    #expect(browse.firstPage?.comics.first?.title == "First")
    #expect(browse.info.categoryParts.first?.categories == ["全部"])
    await #expect(throws: TVError.self) { try await runtime.explore(key, page: 0, cursor: nil) }
    #expect(await gate.requests.count == 2)
    let info = try await runtime.info(key)
    #expect(info.categoryParts.first?.categories == ["全部"])
    #expect(await gate.requests.count == 2)  // answered from the kept home, not the failing spider
}

/// A pull to refresh forgets the kept explore answer and nothing else: the same explore page is
/// asked again instead of serving the ten-minute copy, as the Manga page's refresh relies on.
@Test func mangaForgetExploreAsksTheExplorePageAgain() async throws {
    let key = UUID().uuidString
    let sources = MangaSources(root: FileManager.default.temporaryDirectory.appendingPathComponent(key))
    sources.list = [MangaInstalledSource(key: key, name: key, version: "1", installed: Date(), revision: "a", kind: "py")]
    let gate = MangaPluginGate(hold: 0)
    let runtime = MangaRuntime(sources: sources) { params in
        _ = await gate.request(params)
        return ["list": [["vod_id": "comic", "vod_name": "First"]]]
    }
    _ = try await runtime.explore(key, page: 0, cursor: nil)
    _ = try await runtime.explore(key, page: 0, cursor: nil)
    #expect(await gate.requests.count == 1)  // the kept home answers the second ask
    await runtime.forgetExplore(key)
    _ = try await runtime.explore(key, page: 0, cursor: nil)
    #expect(await gate.requests.count == 2)
}

/// Signing in on a comic source's website (#10508): no cookies keeps and marks nothing;
/// the site's cookies land in the jar and the source reads as signed in.
@Test func mangaWebsiteSignInKeepsCookiesAndMarksTheSource() async throws {
    let key = UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(key)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = MangaSourceData(folder: root, accounts: nil)
    let runtime = MangaRuntime(sources: MangaSources(root: root), sourceData: data)
    await #expect(throws: TVError.self) { try await runtime.signInOnWebsite(key, cookies: [], cookieFields: []) }
    #expect(!data.isSignedIn(key))
    let site = try #require(URL(string: "https://web-sign-in-\(key.lowercased()).example/login"))
    let cookie = try #require(HTTPCookie(properties: [.name: "session", .value: "kept",
                                                      .domain: site.host() ?? "", .path: "/"]))
    // A Cloudflare ticket alone is no sign-in, and never lands in the jar, where the source's User-Agent would spoil it.
    let ticket = try #require(HTTPCookie(properties: [.name: "cf_clearance", .value: "t", .domain: site.host() ?? "", .path: "/"]))
    await #expect(throws: TVError.self) { try await runtime.signInOnWebsite(key, cookies: [ticket], cookieFields: []) }
    try await runtime.signInOnWebsite(key, cookies: [cookie, ticket], cookieFields: [])
    #expect(!MangaCookieJar.shared.cookies(for: site).contains { $0.name == "cf_clearance" })
    #expect(data.isSignedIn(key))
    #expect(MangaCookieJar.shared.cookies(for: site).contains { $0.name == "session" && $0.value == "kept" })
    MangaCookieJar.shared.remove(for: site)
}

/// A source declaring only `registerWebsite` (#10508): the prelude hands it over as `register`, and
/// it becomes the website sign-in page, so the account section offers signing in there. A declared
/// `loginWithWebview` page still wins, an empty one falls through, and neither means no page.
@Test func mangaRegisterWebsiteBecomesTheSignInPage() throws {
    func page(_ account: [String: Any]) throws -> String? {
        try MangaSourceInfo(["key": "registeronly", "account": account]).signInPage
    }
    #expect(try page(["register": "https://example.com/register"]) == "https://example.com/register")
    #expect(try page(["webview": "https://example.com/login", "register": "https://example.com/register"]) == "https://example.com/login")
    #expect(try page(["webview": "", "register": "https://example.com/register"]) == "https://example.com/register")
    #expect(try page([:]) == nil)
}
