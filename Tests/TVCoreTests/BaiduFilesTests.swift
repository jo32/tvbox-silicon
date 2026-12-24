import Foundation
import Testing
@testable import TVCore

/// Baidu Netdisk in Cloud Files (#1139). The stub answers in the shape of the web API (`pan.baidu.com/api/list`,
/// `/search`, `/filemetas`, `/streaming`) as AList/OpenList and BaiduPCS-Go read it; no real account was available.
@Suite(.serialized) struct BaiduFilesTests {
    static let signedIn = "BDUSS=ok; STOKEN=s"

    func drive(_ cookie: String = signedIn, waited: WaitLog = WaitLog()) -> BaiduFiles {
        BaiduFiles(session: BaiduStub.session, account: { cookie }, wait: { await waited.add($0) })
    }

    @Test func listingRowsBecomeFoldersAndFiles() throws {
        let folder = try #require(BaiduFiles.file(["fs_id": 1, "path": "/电视剧/庆余年", "server_filename": "庆余年", "isdir": 1, "size": 0, "server_mtime": 1_714_565_700]))
        #expect(folder.isFolder && folder.id == "/电视剧/庆余年" && folder.modified == Date(timeIntervalSince1970: 1_714_565_700))
        let file = try #require(BaiduFiles.file(["fs_id": "2", "path": "/电视剧/第1集 a+b.mkv", "server_filename": "第1集 a+b.mkv", "isdir": "0", "size": "1234567"]))
        #expect(!file.isFolder && file.id == "/电视剧/第1集 a+b.mkv" && file.size == 1_234_567)
        // No name: the path's last part.
        #expect(BaiduFiles.file(["path": "/a/b.mp4", "isdir": 0])?.name == "b.mp4")
        #expect(BaiduFiles.file(["server_filename": "x"]) == nil)
    }

    @Test func integerMetadataRejectsOverflowAndFractionalNumbersWithoutRounding() throws {
        #expect(BaiduFiles.number(NSNumber(value: Int64.min)) == Int64.min)
        #expect(BaiduFiles.number(NSNumber(value: Int64.max)) == Int64.max)
        #expect(BaiduFiles.number(NSNumber(value: Int64(9_007_199_254_740_993))) == 9_007_199_254_740_993)
        #expect(BaiduFiles.number(NSNumber(value: 1.0)) == 1)
        #expect(BaiduFiles.number(NSNumber(value: true)) == 1)
        #expect(BaiduFiles.number(NSNumber(value: false)) == 0)
        #expect(BaiduFiles.number(String(Int64.max)) == Int64.max)
        #expect(BaiduFiles.number("-6") == -6)
        #expect(BaiduFiles.number("1.0") == nil)
        #expect(BaiduFiles.number("9223372036854775808") == nil)
        #expect(BaiduFiles.number(NSNumber(value: UInt64(Int64.max) + 1)) == nil)
        #expect(BaiduFiles.number(NSNumber(value: UInt64.max)) == nil)
        #expect(BaiduFiles.number(NSNumber(value: 0.5)) == nil)
        #expect(BaiduFiles.number(NSNumber(value: Double.infinity)) == nil)
        #expect(BaiduFiles.number(NSNumber(value: Double.nan)) == nil)
        #expect(BaiduFiles.number(NSDecimalNumber(string: "9007199254740993.1")) == nil)
        #expect(BaiduFiles.number(NSDecimalNumber(string: "-9223372036854775809")) == nil)

        let item = try #require(BaiduFiles.file(["path": "/synthetic.bin", "size": NSNumber(value: UInt64.max),
                                               "server_mtime": NSNumber(value: 100.5), "local_mtime": "200"]))
        #expect(item.size == 0)
        // Fractional time metadata retains the previous whole-second conversion.
        #expect(item.modified == Date(timeIntervalSince1970: 100))
    }

    @Test func theDriveListsAFolderByItsPath() async throws {
        BaiduStub.reset()
        let files = try await drive().list("/电视剧")
        #expect(files.map(\.name) == ["庆余年", "第1集 a+b.mkv"])
        let call = try #require(BaiduStub.calls.first)
        #expect(call.hasPrefix("https://pan.baidu.com/api/list?"))
        #expect(call.contains("dir=/%E7%94%B5%E8%A7%86%E5%89%A7") && call.contains("app_id=250528") && call.contains("web=1"))
        #expect(BaiduStub.cookies.first == Self.signedIn)
    }

    @Test func aStaleOrMissingSignInAsksToSignIn() async {
        let name = L10n.text("Baidu Netdisk")
        await #expect(throws: CloudFilesError.signInRequired(name)) { try await drive("BDUSS=old").list("/") }
        await #expect(throws: CloudFilesError.signInRequired(name)) { try await drive("").list("/") }
        // A cookie without BDUSS can't sign in at all.
        await #expect(throws: CloudFilesError.signInRequired(name)) { try await drive("STOKEN=s").list("/") }
    }

    @Test func searchSaysWhetherMoreFollow() async throws {
        BaiduStub.reset()
        let found = try await drive().search("庆余 年", page: 1, size: 2)
        #expect(found.files.map(\.name) == ["庆余年", "第1集 a+b.mkv"] && found.total == 3)
        #expect(BaiduStub.calls.first?.contains("key=%E5%BA%86%E4%BD%99%20%E5%B9%B4") == true)
        #expect(BaiduStub.calls.first?.contains("recursion=1") == true)
    }

    @Test func aVideoPlaysAsTheBestCopyTheAccountMayHave() async throws {
        BaiduStub.reset()
        let waited = WaitLog()
        let url = try await drive(waited: waited).playlist("/电视剧/第1集 a+b.mkv")
        // 1080p is refused, 720p asks to wait first, then plays with the token it gave.
        #expect(url.absoluteString.contains("type=M3U8_AUTO_720") && url.absoluteString.contains("adToken=wait-token"))
        #expect(url.absoluteString.contains("path=/%E7%94%B5%E8%A7%86%E5%89%A7/%E7%AC%AC1%E9%9B%86%20a%2Bb.mkv"))
        #expect(await waited.seconds == [5])
        #expect(BaiduStub.calls.filter { $0.contains("/api/streaming") }.count == 3)
    }

    @Test func aLongWaitIsCapped() async throws {
        BaiduStub.reset()
        let waited = WaitLog()
        _ = try await drive("BDUSS=ok; long=1", waited: waited).playlist("/a.mp4")
        #expect(await waited.seconds == [BaiduFiles.longestWait])
    }

    @Test func theOriginalComesWithItsDownloadLink() async throws {
        BaiduStub.reset()
        let source = try await drive().original("/音乐/歌.flac", name: "歌.flac")
        #expect(source.url.host() == "d.pcs.baidu.com" && source.length == 7_654_321)
        #expect(source.headers["User-Agent"] == BaiduFiles.downloadAgent && source.headers["Cookie"]?.contains("BDUSS=ok") == true)
        let call = try #require(BaiduStub.calls.first)
        #expect(call.contains("/api/filemetas?") && call.contains("dlink=1") && call.contains("web=5"))
        #expect(call.contains("target=%5B%22/%E9%9F%B3%E4%B9%90/%E6%AD%8C.flac%22%5D"))
    }

    /// An SVIP account downloads originals at full speed, so its 4K videos play as themselves, not as the 1080p
    /// copy (#4382). Membership is asked once; other accounts, and files the app can't play itself, keep the copy.
    @Test func anSVIPAccountPlaysTheOriginal() async throws {
        BaiduStub.reset()
        let svip = drive("BDUSS=ok; svip=1")
        let url = try await svip.stream("/电影/a.2160p.mkv", name: "a.2160p.mkv")
        #expect(!url.absoluteString.contains("/api/streaming"))
        #expect(!CloudStreams.isDriveCopy(url))
        #expect(BaiduStub.calls.contains { $0.contains("/api/filemetas?") })
        #expect(!BaiduStub.calls.contains { $0.contains("/api/streaming") })
        _ = try await svip.stream("/电影/b.mp4", name: "b.mp4")
        #expect(BaiduStub.calls.filter { $0.contains("/api/loginStatus?") }.count == 1)

        // A container the app can't open itself still plays as Baidu's copy.
        BaiduStub.reset()
        _ = try await svip.stream("/电影/c.3gp", name: "c.3gp")
        #expect(BaiduStub.calls.contains { $0.contains("/api/streaming") } && !BaiduStub.calls.contains { $0.contains("/api/filemetas?") })

        BaiduStub.reset()
        let free = drive()
        let copy = try await free.stream("/电影/a.2160p.mkv", name: "a.2160p.mkv")
        let freeIsSVIP = await free.isSVIP()
        #expect(copy.absoluteString.contains("/api/streaming") && !freeIsSVIP)
        // The copy is marked as one, as Quark's and UC's are, so the player can say so (#1343).
        #expect(CloudStreams.driveCopy(copy)?.refused == false)
        #expect(!BaiduStub.calls.contains { $0.contains("/api/filemetas?") })

        // An answer that gives only `vip_type` 2 counts as SVIP too.
        BaiduStub.reset()
        let typed = drive("BDUSS=ok; viptype=2")
        let original = try await typed.stream("/电影/a.2160p.mkv", name: "a.2160p.mkv")
        #expect(!original.absoluteString.contains("/api/streaming") && BaiduStub.calls.contains { $0.contains("/api/filemetas?") })
    }

    @Test func cloudFilesKnowsBaidu() throws {
        #expect(CloudFilesDrive.baidu.key == "baidu" && CloudFilesDrive.baidu.root == "/")
        #expect(CloudFiles.drive(key: "baidu") == .baidu)
        // Any video, as Baidu makes an HLS copy of it; songs that play as they are.
        #expect(CloudFilesDrive.baidu.plays(CloudFile(id: "/a.rmvb", name: "a.rmvb", isFolder: false)))
        #expect(CloudFilesDrive.baidu.plays(CloudFile(id: "/a.flac", name: "a.flac", isFolder: false)))
        #expect(!CloudFilesDrive.baidu.plays(CloudFile(id: "/a.ape", name: "a.ape", isFolder: false)))
        #expect(!CloudFilesDrive.baidu.plays(CloudFile(id: "/a.srt", name: "a.srt", isFolder: false)))
        #expect(CloudFilesSource.site(.baidu).key == "builtin.files.baidu" && CloudFilesDrive.baidu.searches)
    }

    @Test func errorsSayWhatBaiduMeant() {
        #expect(BaiduFiles.signedOut(-6) && BaiduFiles.signedOut(9019) && !BaiduFiles.signedOut(0))
        #expect(BaiduFiles.isPlaylist(Data("\n#EXTM3U\n#EXT-X-VERSION:3".utf8)) && !BaiduFiles.isPlaylist(Data(#"{"errno":133}"#.utf8)))
    }

    /// A share page's 302 sets the cookie the next hop needs. Following it must carry the new jar (#2811 follow-up).
    /// After minutes in the background the drive said "not signed in" until the app restarted (#3200): a cookie it set
    /// during the run had gone stale. The saved sign-in, as a relaunch starts from, is tried once before giving up.
    @Test func aCookieThisRunPickedUpThatTheDriveTurnsDownIsDropped() async throws {
        BaiduStub.reset()
        let baidu = drive()
        _ = try await baidu.list("/stale")
        let url = try await baidu.playlist("/电视剧/第1集 a+b.mkv")
        #expect(url.absoluteString.contains("type=M3U8_AUTO_720"))
        let cookies = BaiduStub.cookies
        #expect(cookies.dropFirst().first?.contains("PANPSC=stale") == true)
        #expect(cookies.last == Self.signedIn)
        // Folders list again too.
        _ = try await baidu.list("/stale")
        #expect(try await baidu.list("/电视剧").count == 2)
    }

    @Test func aRedirectCarriesTheCookieItJustSet() async throws {
        BaiduRedirectStub.reset(.once)
        let files = try await BaiduFiles(session: BaiduRedirectStub.session, account: { Self.signedIn }).list("/电视剧")
        #expect(files.map(\.name) == ["庆余年", "第1集 a+b.mkv"])
        let cookies = BaiduRedirectStub.cookies
        #expect(cookies.count == 2)
        #expect(!cookies[0].contains("BAIDUID=fresh"))
        #expect(cookies[1].contains("BAIDUID=fresh"))
    }

    /// Baidu bouncing between two addresses must stop locally, never surface as NSURLError -1007.
    @Test func aRedirectLoopStopsBeforeURLSessionGivesUp() async throws {
        BaiduRedirectStub.reset(.loop)
        do {
            _ = try await BaiduFiles(session: BaiduRedirectStub.session, account: { Self.signedIn }).list("/电视剧")
        } catch let error as URLError {
            #expect(error.code != .httpTooManyRedirects)
        } catch {
            // Expected: a cut-short 302 reads as a Baidu API error rather than a transport error.
        }
        #expect(BaiduRedirectStub.count <= BaiduFiles.redirectLimit)
    }
}

actor WaitLog {
    private(set) var seconds: [Int] = []
    func add(_ value: Int) { seconds.append(value) }
}

/// pan.baidu.com's web API for the account "BDUSS=ok", and the not-signed-in answer (errno -6) for any other.
final class BaiduStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [(url: String, cookie: String)] = []
    static var calls: [String] { lock.withLock { log.map(\.url) } }
    static var cookies: [String] { lock.withLock { log.map(\.cookie) } }
    static func reset() { lock.withLock { log = [] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BaiduStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "pan.baidu.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated(unsafe) static let rows: [[String: Any]] = [
        ["category": 6, "fs_id": 3_120_412_211_431_101, "isdir": 1, "local_ctime": 1_714_565_700, "local_mtime": 1_714_565_700, "md5": "",
         "path": "/电视剧/庆余年", "server_ctime": 1_714_565_700, "server_filename": "庆余年", "server_mtime": 1_714_565_700, "size": 0, "share": 0, "unlist": 0],
        ["category": 1, "fs_id": 3_120_412_211_431_102, "isdir": 0, "local_ctime": 1_714_565_700, "local_mtime": 1_714_565_700, "md5": "9b0e2f2b9c0f2f6a",
         "path": "/电视剧/第1集 a+b.mkv", "server_ctime": 1_714_565_700, "server_filename": "第1集 a+b.mkv", "server_mtime": 1_714_565_700, "size": 1_234_567, "share": 0, "unlist": 0],
    ]

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
        Self.lock.withLock { Self.log.append((url.absoluteString, cookie)) }
        let query = url.query(percentEncoded: true) ?? ""
        var body: Data
        if !cookie.hasPrefix("BDUSS=ok") || cookie.contains("PANPSC=stale") {
            body = Self.json(["errno": -6, "request_id": 1])
        } else {
            switch url.path() {
            case "/api/list": body = Self.json(["errno": 0, "guid_info": "", "list": Self.rows, "request_id": 1, "guid": 0])
            case "/api/loginStatus":
                let svip = cookie.contains("svip=1") ? 1 : 0
                if cookie.contains("viptype=2") {
                    // Only the membership type, as Baidu's open API names it: 2 is SVIP.
                    body = Self.json(["errno": 0, "request_id": 1, "login_info": ["uk": 1, "username": "u", "vip_type": "2"]])
                } else {
                    body = Self.json(["errno": 0, "request_id": 1, "login_info": ["uk": 1, "username": "u", "is_vip": 0, "is_svip": svip, "vip_type": svip == 1 ? "21" : "0"]])
                }
            case "/api/search": body = Self.json(["errno": 0, "request_id": 1, "list": Self.rows, "has_more": 1])
            case "/api/filemetas":
                body = Self.json(["errno": 0, "request_id": 1, "info": [["category": 2, "fs_id": 9, "isdir": 0, "path": "/音乐/歌.flac",
                                                                       "server_filename": "歌.flac", "size": 7_654_321,
                                                                       "dlink": "https://d.pcs.baidu.com/file/9b0e2f2b?fid=1-250528-9&rt=pr&sign=x&expires=8h"]]])
            case "/api/streaming":
                if query.contains("M3U8_AUTO_1080") { body = Self.json(["errno": 31346, "request_id": 1]) }
                else if !query.contains("adToken=") {
                    body = Self.json(["errno": 133, "adTime": cookie.contains("long=1") ? 600 : 5, "adToken": "wait-token", "ltime": 0, "request_id": 1])
                } else {
                    body = Data("#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nhttps://nv0.baidupcs.com/video/netdisk-videotran-x/seg-0.ts\n#EXT-X-ENDLIST\n".utf8)
                }
            default: body = Self.json(["errno": 2])
            }
        }
        // A cookie that the drive turns down later in the run.
        let fields = url.path() == "/api/list" && query.contains("dir=/stale") ? ["Set-Cookie": "PANPSC=stale; path=/; domain=.baidu.com"] : [:]
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields)!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
}

/// Redirecting stub for the -1007 fix: `.once` bounces `/api/list` with a Set-Cookie then answers it;
/// `.loop` keeps redirecting to the same hop. Its session refuses automatic redirects so `BaiduFiles`
/// has to follow them itself, the way it does in production.
final class BaiduRedirectStub: URLProtocol, @unchecked Sendable {
    enum Mode { case once, loop }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var mode: Mode = .once
    static var cookies: [String] { lock.withLock { log } }
    static var count: Int { lock.withLock { log.count } }
    static func reset(_ mode: Mode) { lock.withLock { log = []; self.mode = mode } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.protocolClasses = [BaiduRedirectStub.self]
        return URLSession(configuration: configuration, delegate: BaiduNoRedirect(), delegateQueue: nil)
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "pan.baidu.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
        let current = Self.lock.withLock { Self.log.append(cookie); return Self.mode }
        if current == .loop || !cookie.contains("BAIDUID=fresh") {
            // A distinct hop, so `visited` doesn't treat the first redirect as a loop.
            let location = current == .loop ? "https://pan.baidu.com/api/loop?go=1" : url.absoluteString + "&r=1"
            let fields = current == .loop ? ["Location": location] : ["Location": location, "Set-Cookie": "BAIDUID=fresh"]
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: fields)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data())
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let body = BaiduStub.json(["errno": 0, "guid_info": "", "list": BaiduStub.rows, "request_id": 1, "guid": 0])
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
