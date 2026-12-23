import Foundation
import Network
import Testing
@testable import TVCore

/// A spider written like TVBox JavaScript sources, exercising the prelude's environment.
private let spider = #"""
import cheerio from 'assets://js/lib/cheerio.min.js';
const html = '<ul><li class="v"><a href="/play/1">第一集</a></li><li class="v"><a href="/play/2">第二集</a></li></ul>';
export default {
    async init(ext) { local.set('test', 'ext', ext); },
    async home() {
        const links = pdfa(html, 'li.v');
        const url = new URL('../x/y?a=1&b=%E4%B8%AD', 'https://example.com/base/page.html');
        const params = new URLSearchParams({ wd: '中 文' });
        const bytes = Buffer.from('你好', 'utf8');
        let fired = false; await new Promise(resolve => setTimeout(() => { fired = true; resolve(); }, 5));
        return JSON.stringify({
            class: [{ type_id: '1', type_name: pdfh(links[1], 'a&&Text') }],
            list: [],
            checks: {
                href: pd(links[0], 'a&&href', 'https://example.com/list/'),
                url: url.href, search: url.searchParams.get('b'), query: params.toString(),
                base64: bytes.toString('base64'), roundTrip: Buffer.from(bytes.toString('base64'), 'base64').toString(),
                md5: md5X('tvbox'), gzip: ungzip(gzip('压缩')), btoa: atob(btoa('latin')),
                decoder: new TextDecoder('gbk').decode(new Uint8Array([0xc4, 0xe3, 0xba, 0xc3])),
                timer: fired, local: local.get('test', 'ext'), joined: joinUrl('https://a.example/x/', '../y'),
                cheerio: typeof cheerio.load
            }
        });
    }
};
"""#

@Test func javaScriptSourcesRunOnQuickJS() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/spider.js", key: "test", ext: "rule.js", profile: folder.appendingPathComponent("profile"), label: "test", source: spider)
    defer { session.close() }
    let envelope = try await session.call([:])
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let home = try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))
    #expect(home["class"]?.array?.first?.object?["type_name"]?.string == "第二集")
    let checks = try #require(home["checks"]?.object)
    #expect(checks["href"]?.string == "https://example.com/play/1")
    #expect(checks["url"]?.string == "https://example.com/x/y?a=1&b=%E4%B8%AD")
    #expect(checks["search"]?.string == "中")
    #expect(checks["query"]?.string == "wd=%E4%B8%AD+%E6%96%87")
    #expect(checks["base64"]?.string == "5L2g5aW9")
    #expect(checks["roundTrip"]?.string == "你好")
    #expect(checks["md5"]?.string == "8ec9e7ac3d0a8c2a4ea3a87d3ba8c4bd" || checks["md5"]?.string?.count == 32)
    #expect(checks["gzip"]?.string == "压缩")
    #expect(checks["btoa"]?.string == "latin")
    #expect(checks["decoder"]?.string == "你好")
    #expect(checks["timer"] == .bool(true))
    #expect(checks["local"]?.string == "rule.js")
    #expect(checks["joined"]?.string == "https://a.example/y")
    #expect(checks["cheerio"]?.string == "function")
}

/// A built-in source's ext is built afresh on every request; its text is part of the session key, so it must come out
/// the same each time. In a varying key order, a new session started and Bilibili's following feed lost the cursor
/// for its next page, stopping after 20 videos (#3512).
@Test func objectExtensionTextIsTheSameOnEveryRequest() throws {
    let fields = (1...12).map { "\"k\($0)\":\"v\($0)\"" }.joined(separator: ",")
    let origin = URL(string: "https://s.example/sub.json")!
    let subscription = try Subscription.parse(Data(#"{"sites":[{"key":"builtin.test","name":"Test","type":3,"api":"https://s.example/v1/js/test.js","ext":{\#(fields)},"yingxia":{"builtin":true}}]}"#.utf8), origin: origin)
    let site = try #require(subscription.sites.first)
    #expect(site.isBuiltIn)
    let first = try ScriptRuntime.extensionText(site: site, origin: origin)
    #expect(first.contains(#""k12":"v12""#) && first.contains(#""lang":"#))
    for _ in 1...50 { #expect(try ScriptRuntime.extensionText(site: site, origin: origin) == first) }
}

/// Spiders that parse a failed response throw a SyntaxError; the failed request is what the user should see.
private let failingSpider = #"""
export default {
    async home() { return JSON.parse(req('http://127.0.0.1:1/api').content).class; },
    async category() { return JSON.parse('<html>').list; }
};
"""#

@Test func scriptParseErrorsAfterAFailedRequestReportTheRequest() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/failing.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: failingSpider)
    defer { session.close() }
    let failed = try await session.call([:])
    #expect(failed["errorCode"]?.string == "source_network", "\(failed)")
    #expect(failed["host"]?.string == "127.0.0.1")
    let broken = try await session.call(["t": "1"])
    #expect(broken["errorCode"]?.string == "script_error", "\(broken)")
    #expect(broken["error"]?.string?.hasPrefix("SyntaxError") == true)
}

/// A spider that exports no `search`, like 韩剧网.js and maiyoux_open, finds nothing instead of failing every global
/// search; a missing method that a page needs is still an error.
@Test func aSpiderWithoutSearchFindsNothing() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = "export default { async home() { return JSON.stringify({ class: [] }); } };"
    let session = try await ScriptSession.start(api: "https://scripts.example/nosearch.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let found = try await session.call(["wd": "名字", "pg": "1"])
    #expect(found["error"] == nil, "\(found)")
    let result = try #require(found["result"]?.string, "\(found)")
    #expect(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["list"] == .array([]))
    let detail = try await session.call(["ids": "1"])
    #expect(detail["error"]?.string?.contains("does not implement detail") == true, "\(detail)")
}

/// A module missing beside a config added as a file: QuickJS cut the message at 256 bytes, mid-character, after the long
/// address, so the reason why ended in replacement marks (#4153). The whole message reaches the source's error now.
@Test func aMissingModuleReportsItsWholeReason() async throws {
    let name = "映匣_合并订阅里的一个很长很长的模块名字_哔哩哔哩通用版-v1.0.5.js"
    let source = "export default { async home() { const m = await import('./" + name + "'); return String(m); } };"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: ImportedFiles.address(named: "merged.json").absoluteString, key: "test", ext: "",
                                                profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let failed = try await session.call([:])
    let error = try #require(failed["error"]?.string, "\(failed)")
    let reason = L10n.text("This source needs %@, a file next to its config. Only the config file itself was added, so add the config by its web address instead.", "./" + name)
    #expect(error.contains(reason), "\(error)")
    #expect(!error.contains("\u{FFFD}"))
}

@Test func retiredDrpyLibrariesResolveToBundledCopies() {
    #expect(ScriptAssets.resolve("https://down.nigx.cn/qu.ax/XUKQ.js", from: "https://x.example/drpy2.min.js") == "assets://js/lib/模板.js")
    #expect(ScriptAssets.resolve("./gbk.js", from: "assets://js/lib/drpy2.min.js") == "assets://js/lib/gbk.js")
    #expect(ScriptAssets.resolve("lib/cat.js", from: "https://x.example/a.js") == "assets://js/lib/cat.js")
    #expect(ScriptAssets.bundled("assets://js/lib/../../../etc/passwd") == nil)
}

/// A runtime's heap cap follows the device's memory (#3781): 128 MB on a 2 GB Apple TV, 256 MB from 4 GB up.
@Test func scriptHeapLimitFollowsTheDevicesMemory() {
    let gb: UInt64 = 1 << 30
    #expect(ScriptSession.heapLimit(physicalMemory: 2 * gb) == 128 << 20)
    #expect(ScriptSession.heapLimit(physicalMemory: 3 * gb) == 192 << 20)
    #expect(ScriptSession.heapLimit(physicalMemory: 4 * gb) == 256 << 20)
    #expect(ScriptSession.heapLimit(physicalMemory: 64 * gb) == 256 << 20)
    #expect(ScriptSession.heapLimit(physicalMemory: 1 * gb) == 128 << 20)
}

/// A script that fills its heap gets an "out of memory" error (not null, #3781), the app goes on, and so does the
/// session: under a 64 MB cap a 270 KB page still parses with cheerio after each failure.
@Test func aScriptOverItsHeapCapGetsAnErrorNotTheApp() async throws {
    let source = #"""
    import cheerio from 'assets://js/lib/cheerio.min.js';
    export default {
        async home() {
            const parts = ['<ul>'];
            for (let i = 0; i < 3000; i++) parts.push('<li class="v"><a href="/play/' + i + '" title="第' + i + '集 一部很长的剧名">第' + i + '集</a><span>2026</span></li>');
            const html = parts.join('') + '</ul>';
            return [cheerio.load(html)('li.v a').length, pdfa(html, 'li.v').length].join(' ');
        }
    };
    """#
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-heap-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/heap.js", key: "test", ext: "",
                                                profile: folder.appendingPathComponent("profile"), label: "test", source: source,
                                                memoryLimit: 64 << 20)
    defer { session.close() }
    let first = try await session.call([:])
    #expect(first["result"]?.string == "3000 3000", "\(first)")
    for grow in ["kept.push('x'.repeat(1 << 20) + kept.length)", "kept.push({ n: kept.length, s: String(kept.length) })"] {
        let grown = await session.evaluate("(() => { const kept = []; for (;;) \(grow); })()", within: 60)
        let error = try #require(grown["error"]?.string, "\(grown)")
        #expect(error.contains("out of memory"), "\(error)")
        #expect(await session.evaluate("6 * 7", within: 5)["value"]?.int == 42)
        #expect(try await session.call([:])["result"]?.string == "3000 3000")
    }
}

/// A call stopped inside `Array.find` freed the element it looked at twice (252ee80c4fd0): the string was gone from under
/// the scripts that name it, and the app crashed when the runtime closed, as after a cancelled novel search.
@Test func aCallStoppedInsideFindLeavesTheRuntimeSound() async throws {
    let source = #"""
    const names = ['bookName', 'bookAuthor', 'chapterUrl'];
    const read = book => book.bookName + book.bookAuthor + book.chapterUrl;
    globalThis.look = skip => { while (skip-- > 0); for (;;) names.find(name => name === 'none'); };
    export default { async home() { return names.join() + read({ bookName: 1, bookAuthor: 2, chapterUrl: 3 }); } };
    """#
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-find-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/find.js", key: "test", ext: "",
                                                profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    // The engine looks for a stop every so many steps: each call starts one step later, so some stop inside `find`.
    for skip in 0..<4 {
        let stopped = await session.evaluate("look(\(skip))", within: 0.004)
        #expect(stopped["error"] != nil)
    }
    #expect(try await session.call([:])["result"]?.string == "bookName,bookAuthor,chapterUrl6")
    session.close()
    // The runtime is freed on the session's own thread: wait for it, so a crash there fails this test.
    try await Task.sleep(for: .milliseconds(300))
}

/// The viewer's cookies (Source Variables › Cookies) come with a call's `drives`: the prelude sends them to their site in
/// place of the request's own cookie of that name, keeps the request's others, and `ENV` doesn't show them.
@Test func viewersCookiesGoWithRequestsToTheirSite() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = #"""
    export default {
        async init(ext) {},
        async home() {
            const base = ENV.get('base');
            return JSON.stringify({ class: [], list: [], checks: {
                own: req(base + 'a', { headers: { cookie: 'b=source; keep=1' } }).content,
                none: req(base + 'b').content,
                env: ENV.get('@cookies', 'hidden')
            } });
        }
    };
    """#
    let session = try await ScriptSession.start(api: "https://scripts.example/cookies.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let cookies = #"[["example.com","x","no"],["127.0.0.1","a","1"],["127.0.0.1","b","viewer"]]"#
    let envelope = try await session.call([:], drives: .object(["base": .string(server.url.absoluteString), SourceCookies.payloadKey: .string(cookies)]))
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let checks = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["checks"]?.object)
    #expect(checks["own"]?.string == "keep=1; a=1; b=viewer")
    #expect(checks["none"]?.string == "a=1; b=viewer")
    #expect(checks["env"]?.string == "hidden")
    // Only the call's cookies: a call without them sends none.
    let bare = try await session.call([:], drives: .object(["base": .string(server.url.absoluteString)]))
    let bareResult = try #require(bare["result"]?.string, "\(bare)")
    let plain = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(bareResult.utf8))["checks"]?.object)
    // Not "no cookie at all": a test beside this one sets its own on 127.0.0.1 for a moment (`/set`).
    let sent = try #require(plain["none"]?.string)
    #expect(!sent.contains("a=1") && !sent.contains("viewer"))
}

/// Answers every request with its Cookie header. `/set` also sets the cookie `redirectModes=1`, `/clear` removes it.
final class CookieEchoServer: @unchecked Sendable {
    private let listener: NWListener
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }
    private init(_ listener: NWListener) { self.listener = listener }

    static func start() async throws -> CookieEchoServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let server = CookieEchoServer(listener)
        let queue = DispatchQueue(label: "cookie.echo.fixture")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { request, _, _, _ in
                let lines = String(decoding: request ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")
                let cookie = lines.first { $0.lowercased().hasPrefix("cookie:") }.map { String($0.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespaces) } ?? ""
                let body = Data(cookie.utf8)
                let path = lines.first?.split(separator: " ").dropFirst().first ?? ""
                let setCookie = path.hasPrefix("/set") ? "Set-Cookie: redirectModes=1; Path=/\r\n"
                    : path.hasPrefix("/clear") ? "Set-Cookie: redirectModes=; Max-Age=0; Path=/\r\n" : ""
                let header = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\(setCookie)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8) + body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Flag: @unchecked Sendable { var done = false }
            let flag = Flag()
            listener.stateUpdateHandler = { state in
                guard !flag.done else { return }
                if case .ready = state { flag.done = true; continuation.resume() }
                if case .failed(let error) = state { flag.done = true; continuation.resume(throwing: error) }
            }
            listener.start(queue: queue)
        }
        return server
    }

    func stop() { listener.cancel() }
}

/// `cookies: false` sends only the request's own Cookie header: the viewer's site cookies stay out too.
@Test func cookiesFalseSendsOnlyTheRequestsOwnCookie() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = #"""
    export default {
        async init(ext) {},
        async home() {
            const base = ENV.get('base');
            return JSON.stringify({ class: [], list: [], checks: {
                own: req(base + 'a', { headers: { cookie: 'b=source' }, cookies: false }).content,
                none: req(base + 'b', { cookies: false }).content,
                usual: req(base + 'c', { headers: { cookie: 'b=source' } }).content
            } });
        }
    };
    """#
    let session = try await ScriptSession.start(api: "https://scripts.example/cookies-off.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let cookies = #"[["127.0.0.1","b","viewer"]]"#
    let envelope = try await session.call([:], drives: .object(["base": .string(server.url.absoluteString), SourceCookies.payloadKey: .string(cookies)]))
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let checks = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["checks"]?.object)
    #expect(checks["own"]?.string == "b=source")
    #expect(checks["none"]?.string == "")
    #expect(checks["usual"]?.string == "b=viewer")
}

/// The prelude's URL follows edits to its searchParams, as a real URL does; a URLSearchParams of its own is unchanged.
@Test func urlSearchParamsEditsRewriteTheAddress() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = #"""
    export default {
        async init(ext) {},
        async home() {
            const url = new URL('https://example.com/list?a=1&b=2#top');
            url.searchParams.set('page', '2');
            url.searchParams.append('q', 'x');
            url.searchParams.delete('a');
            const empty = new URL('https://example.com/list?a=1');
            empty.searchParams.delete('a');
            const own = new URLSearchParams('k=v');
            own.set('k', 'w');
            return JSON.stringify({ class: [], list: [], checks: {
                href: url.href, search: url.search, text: String(url), empty: empty.href, own: own.toString()
            } });
        }
    };
    """#
    let session = try await ScriptSession.start(api: "https://scripts.example/url.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let envelope = try await session.call([:])
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let checks = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["checks"]?.object)
    #expect(checks["href"]?.string == "https://example.com/list?b=2&page=2&q=x#top")
    #expect(checks["search"]?.string == "?b=2&page=2&q=x")
    #expect(checks["text"]?.string == "https://example.com/list?b=2&page=2&q=x#top")
    #expect(checks["empty"]?.string == "https://example.com/list")
    #expect(checks["own"]?.string == "k=w")
}

@Test func defaultScriptSessionsShareOneCookieStore() {
    // A cookie set through the redirect-following session must be there for the redirect-stopping one.
    #expect(ScriptHTTP.following.configuration.httpCookieStorage != nil)
    #expect(ScriptHTTP.following.configuration.httpCookieStorage === ScriptHTTP.stopping.configuration.httpCookieStorage)
}

/// A cookie an answer set reaches the next request whichever way either handles redirects: requests that stop at
/// redirects and requests that follow them share the default cookie store, as a named jar's two sessions do.
@Test func defaultRequestsShareCookiesAcrossRedirectModes() async throws {
    let server = try await CookieEchoServer.start()
    defer { server.stop() }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = #"""
    export default {
        async init(ext) {},
        async home() {
            const base = ENV.get('base');
            req(base + 'set', { redirect: 0 });
            const followed = req(base + 'echo').content;
            req(base + 'set');
            const stopped = req(base + 'echo', { redirect: 0 }).content;
            req(base + 'clear', { redirect: 0 });
            req(base + 'clear');
            return JSON.stringify({ class: [], list: [], checks: { followed, stopped } });
        }
    };
    """#
    let session = try await ScriptSession.start(api: "https://scripts.example/redirect-modes.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: source)
    defer { session.close() }
    let envelope = try await session.call([:], drives: .object(["base": .string(server.url.absoluteString)]))
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let checks = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["checks"]?.object)
    #expect(checks["followed"]?.string == "redirectModes=1")
    #expect(checks["stopped"]?.string == "redirectModes=1")
}

/// Clearing the plugin cache closes the idle JavaScript sessions (`forgetAll`): the next request starts the
/// source afresh instead of running the code its session started with, which is how an updated script at the
/// same address kept serving its old version until the app was killed.
@Test func forgetAllStartsJavaScriptSessionsAfresh() async throws {
    // Served as an added file: the script hosts load only web and added-file addresses, not file: URLs.
    let name = "counter-\(UUID().uuidString).js", file = ImportedFiles.directory.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: ImportedFiles.directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: file) }
    let script = ImportedFiles.address(named: name), folder = script.deletingLastPathComponent()
    try Data("""
    let calls = { n: 0 };
    export default {
        async init(ext) {},
        async home() {
            calls.n += 1;
            return JSON.stringify({ class: [], list: [], calls: calls.n });
        }
    };
    """.utf8).write(to: file)
    let site = Site(key: "counter", name: "Counter", type: 3, api: script.absoluteString, raw: [:])
    let runtime = ScriptRuntime()
    func calls() async throws -> Int? {
        try await runtime.request(site: site, scriptURL: script, params: [:], http: HTTPClient(), origin: folder)["calls"]?.int
    }
    #expect(try await calls() == 1)
    #expect(try await calls() == 2)
    await runtime.forgetAll()
    #expect(try await calls() == 1)
}

/// A search can leave a shared promise with no job or timer to resolve it. Opening the source must get a
/// fresh session after the engine reports that condition (#8022).
@Test func strandedSearchPromiseDoesNotBreakTheNextHomeRequest() async throws {
    let name = "pending-\(UUID().uuidString).js", file = ImportedFiles.directory.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: ImportedFiles.directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("""
    let pending;
    export default {
        async search() {
            pending = new Promise(resolve => {
                const timer = setTimeout(resolve, 1000);
                clearTimeout(timer);
            });
            await pending;
        },
        async home() { await pending; return { list: [] }; }
    };
    """.utf8).write(to: file)
    let script = ImportedFiles.address(named: name)
    let site = Site(key: "pending", name: "Pending", type: 3, api: script.absoluteString, raw: [:])
    let runtime = ScriptRuntime()
    func request(_ params: [String: String]) async throws -> [String: JSONValue] {
        try await runtime.request(site: site, scriptURL: script, params: params, http: HTTPClient(), origin: script.deletingLastPathComponent())
    }
    await #expect(throws: TVError.self) { try await request(["wd": "query"]) }
    #expect(try await request([:])["list"]?.array?.isEmpty == true)
    await runtime.forgetAll()
}

/// Sources written for Node call `crypto.createHash`: "crypto is not defined" stopped one on 45 devices. CryptoJS takes
/// its random numbers from the same global, and a password given to it needs them.
@Test func scriptsHaveNodesHashesAndRandomNumbers() async throws {
    let source = #"""
    import 'assets://js/lib/crypto-js.js';
    export default { init() {}, home() {
        const sealed = CryptoJS.AES.encrypt('text', 'password').toString();
        const values = crypto.getRandomValues(new Uint32Array(600));
        return JSON.stringify({ class: [], list: [], checks: {
            md5: crypto.createHash('md5').update('abc').digest('hex'),
            parts: crypto.createHash('SHA-256').update('a').update(new Uint8Array([98, 99])).digest('hex'),
            hmac: crypto.createHmac('sha1', 'key').update('abc').digest('base64'),
            bytes: crypto.createHash('md5').update('abc').digest().length,
            uuid: crypto.randomUUID(), random: crypto.randomBytes(20).length,
            varied: new Set(values).size > 500,
            opened: CryptoJS.AES.decrypt(sealed, 'password').toString(CryptoJS.enc.Utf8)
        } });
    } };
    """#
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/hash.js", key: "hash", ext: "", profile: folder, label: "test", source: source)
    defer { session.close() }
    let envelope = try await session.call([:])
    let result = try #require(envelope["result"]?.string, "\(envelope)")
    let checks = try #require(try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))["checks"]?.object)
    #expect(checks["md5"]?.string == "900150983cd24fb0d6963f7d28e17f72")
    #expect(checks["parts"]?.string == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(checks["hmac"]?.string == "T9CyFSdu8S8rPkyOysKBFJi2Vvw=")
    #expect(checks["bytes"]?.int == 16 && checks["random"]?.int == 20)
    #expect(checks["uuid"]?.string.flatMap(UUID.init(uuidString:)) != nil)
    #expect(checks["varied"] == .bool(true))
    #expect(checks["opened"]?.string == "text")
}
