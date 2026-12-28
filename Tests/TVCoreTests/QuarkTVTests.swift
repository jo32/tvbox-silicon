import CryptoKit
import Foundation
import Testing
@testable import TVCore

/// Quark's and UC's TV sign-in (`QuarkTV`), which plays originals the web API won't hand a free account. Everything
/// here answers from `QuarkTVStub`, written by hand from the interface's answers: no real token or file id is used.
@Suite(.serialized) struct QuarkTVTests {
    private static let time = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func requestsAreSignedAsTheTVAppSignsThem() throws {
        // SHA-256 of "<method>&<path>&<ms>&<key>" and MD5 of "<device><ms>", worked out apart from the app.
        #expect(QuarkTV.signature(method: "GET", path: "/file", time: "1700000000000", key: QuarkTV.client(.quark).signKey)
                == "c28e16e6112ae2e998221c1e67ac9013f4982dbb8e42c4ca32fb8b3d6944c4f3")
        #expect(QuarkTV.signature(method: "GET", path: "/oauth/authorize", time: "1700000000000", key: QuarkTV.client(.uc).signKey)
                == "1e1b17d666930ec4b2a1dd42680ea758a1e6f43184b003423267dc97326275b1")
        #expect(QuarkTV.requestID(deviceID: "0123456789abcdef0123456789abcdef", time: "1700000000000") == "e83b22226e37f79fe90c29707054e497")
        #expect(QuarkTV.newDeviceID().count == 32 && QuarkTV.newDeviceID() != QuarkTV.newDeviceID())

        let request = QuarkTV.request(QuarkTV.client(.quark), path: "/file", query: [("method", "download"), ("fid", "f1")],
                                      accessToken: "tok", deviceID: "0123456789abcdef0123456789abcdef", time: Self.time)
        #expect(request.value(forHTTPHeaderField: "x-pan-tm") == "1700000000000")
        #expect(request.value(forHTTPHeaderField: "x-pan-token") == "c28e16e6112ae2e998221c1e67ac9013f4982dbb8e42c4ca32fb8b3d6944c4f3")
        #expect(request.value(forHTTPHeaderField: "x-pan-client-id") == QuarkTV.client(.quark).clientID)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == QuarkTV.userAgent)
        let url = try #require(request.url)
        #expect(url.host() == "open-api-drive.quark.cn" && url.path() == "/file")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        #expect(query["req_id"] == "e83b22226e37f79fe90c29707054e497" && query["access_token"] == "tok")
        #expect(query["device_gpu"] == "Adreno (TM) 550" && query["activity_rect"] == "{}" && query["platform"] == "tv")
        #expect(query["channel"] == "GENERAL" && query["method"] == "download" && query["fid"] == "f1")
        // Spaces and braces are percent-encoded, never sent as they are.
        #expect(url.absoluteString.contains("activity_rect=%7B%7D") && !url.absoluteString.contains(" "))

        let swap = QuarkTV.tokenRequest(QuarkTV.client(.uc), deviceID: "d", grant: ("refresh_token", "r"), time: Self.time)
        #expect(swap.httpMethod == "POST" && swap.url?.absoluteString == "https://api.extscreen.com/ucdrive/token")
        let body = try #require(try JSONSerialization.jsonObject(with: swap.httpBody ?? Data()) as? [String: String])
        #expect(body["refresh_token"] == "r" && body["device_id"] == "d" && body["channel"] == "UCTVOFFICIALWEB" && body["code"] == nil)
        #expect(body["req_id"] == QuarkTV.requestID(deviceID: "d", time: "1700000000000"))
    }

    @Test func answersAreReadAsTheInterfaceSendsThem() throws {
        #expect(QuarkTV.failure(["status": 0, "req_id": "x", "data": [:]], status: 200) == nil)
        let waiting = try #require(QuarkTV.failure(["status": -1, "errno": 11003, "error_info": "用户未确认授权"], status: 400))
        #expect(waiting.errno == QuarkTV.notApproved)
        let rejected: [String: Any] = ["status": -1, "errno": 11001, "error_info": "Access Token无效"]
        #expect(QuarkTV.tokenRejected(rejected) && QuarkTV.tokenRejected(["status": -1, "errno": 10001]))
        #expect(QuarkTV.tokenRejected(["status": -1, "errno": 1, "error_info": "access_token expired"]))
        #expect(!QuarkTV.tokenRejected(["status": -1, "errno": 11003, "error_info": "用户未确认授权"]))
        #expect(QuarkTV.failure([:], status: 502)?.errno == 502)

        let tokens = Data(#"{"code":200,"message":"OK","data":{"status":0,"errno":0,"access_token":"a","refresh_token":"r","expires_in":3600}}"#.utf8)
        #expect(QuarkTV.account(fromTokens: tokens, deviceID: "d", keeping: nil, now: Self.time)
                == QuarkTVAccount(deviceID: "d", refreshToken: "r", accessToken: "a", expires: Self.time.addingTimeInterval(3600)))
        // A refresh that rotates nothing keeps the refresh token it was made with.
        let kept = Data(#"{"code":200,"data":{"access_token":"a2","refresh_token":""}}"#.utf8)
        #expect(QuarkTV.account(fromTokens: kept, deviceID: "d", keeping: "r", now: Self.time)?.refreshToken == "r")
        #expect(QuarkTV.account(fromTokens: kept, deviceID: "d", keeping: nil, now: Self.time) == nil)
        let refused = Data(#"{"code":200,"message":"OK","data":{"status":-1,"errno":11004,"error_info":"授权码Code无效","access_token":"","refresh_token":"","expires_in":0}}"#.utf8)
        #expect(QuarkTV.account(fromTokens: refused, deviceID: "d", keeping: "r", now: Self.time) == nil)
        #expect(QuarkTV.refusal(refused).contains("errno=11004"))

        let link = try #require(QuarkTV.downloadLink(["status": 0, "data": ["fid": "f", "size": 42, "download_url": "https://cdn.quarktv.test/f"]]))
        #expect(link.url.host() == "cdn.quarktv.test" && link.size == 42)
        #expect(QuarkTV.downloadLink(["data": [["download_url": "https://cdn.quarktv.test/g"]]])?.size == 0)
        #expect(QuarkTV.downloadLink(["data": ["download_url": "javascript:alert(1)"]]) == nil)
        #expect(QuarkTV.total("bytes 0-0/7654321") == 7_654_321 && QuarkTV.total("bytes */0") == nil && QuarkTV.total(nil) == nil)
        // Only these drives have a TV sign-in, each its own code.
        #expect(CloudDriveQRLogin.Drive.quarkTV.tv == .quark && CloudDriveQRLogin.Drive.ucTV.tv == .uc && CloudDriveQRLogin.Drive.quark.tv == nil)
    }

    @Test func oauthJSONIsExportedForPluginsAndAdoptsOnlyNewerRefreshes() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let account = QuarkTVAccount(deviceID: "0123456789abcdef0123456789abcdef", refreshToken: "r1", accessToken: "a1",
                                     expires: start.addingTimeInterval(604_800), startTime: start, expiresIn: 604_800)
        let json = try #require(QuarkTV.exportOAuthJSON(account, at: start))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["access_token"] as? String == "a1" && object["refresh_token"] as? String == "r1")
        #expect(object["device_id"] as? String == account.deviceID && object["scope"] as? String == "netdisk")
        #expect(object["start_time"] as? Int == 1_700_000_000 && object["expires_in"] as? Int == 604_800)
        #expect(object["errno"] as? Int == 0 && object["status"] as? Int == 0 && object["error_info"] as? String == "")
        #expect(object["req_id"] as? String == QuarkTV.requestID(deviceID: account.deviceID, time: "1700000000000"))
        // An older sign-in without timestamps still exports using expires - expires_in.
        let legacy = QuarkTVAccount(deviceID: account.deviceID, refreshToken: "r1", accessToken: "a1",
                                    expires: start.addingTimeInterval(604_800))
        let legacyJSON = try #require(QuarkTV.exportOAuthJSON(legacy, at: start))
        #expect((try JSONSerialization.jsonObject(with: Data(legacyJSON.utf8)) as? [String: Any])?["start_time"] as? Int == 1_700_000_000)

        // Only a same-device, strictly newer refresh is adopted; the partner rotates refresh_token on each refresh.
        var saved = account
        let newer = #"{"device_id":"0123456789abcdef0123456789abcdef","access_token":"a2","refresh_token":"r2","start_time":1700003600,"expires_in":604800}"#
        #expect(QuarkTV.adoptOAuthJSON(newer, current: saved) { saved = $0! })
        #expect(saved.accessToken == "a2" && saved.refreshToken == "r2" && saved.startTime == Date(timeIntervalSince1970: 1_700_003_600))
        let stale = #"{"device_id":"0123456789abcdef0123456789abcdef","access_token":"a0","refresh_token":"r0","start_time":1699999999,"expires_in":604800}"#
        #expect(!QuarkTV.adoptOAuthJSON(stale, current: saved) { saved = $0! })
        let otherDevice = #"{"device_id":"ffffffffffffffffffffffffffffffff","access_token":"a3","refresh_token":"r3","start_time":1700007200,"expires_in":604800}"#
        #expect(!QuarkTV.adoptOAuthJSON(otherDevice, current: saved) { saved = $0! })
        #expect(saved.accessToken == "a2")
    }

    @Test func aPluginHasTheSignInOnlyWhileItsSubscriptionMay() throws {
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent("tv-share-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: profile) }
        let file = profile.appendingPathComponent("external/TVBox/uc_token.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let account = QuarkTVAccount(deviceID: "0123456789abcdef0123456789abcdef", refreshToken: "r1", accessToken: "a1")
        let held: (QuarkTV.Service) -> QuarkTVAccount? = { $0 == .uc ? account : nil }
        let given = TVTokenShare.prepare(profile: profile, allowed: [.ucTV], account: held, adopt: { _, _ in })
        #expect(Array(given.tokens.keys) == ["uc_tv_token"] && !given.revision.isEmpty)
        // Taken back: the app's sign-in goes from the profile, a plugin's own stays.
        try Data(try #require(given.tokens["uc_tv_token"]).utf8).write(to: file)
        let none = TVTokenShare.prepare(profile: profile, allowed: [], account: held, adopt: { _, _ in Issue.record("adopted without leave") })
        #expect(none.tokens.isEmpty && none.revision.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try Data(#"{"device_id":"ffffffffffffffffffffffffffffffff"}"#.utf8).write(to: file)
        _ = TVTokenShare.prepare(profile: profile, allowed: [], account: held, adopt: { _, _ in })
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func anApprovedCodeSavesTheDeviceItWasAskedWith() async throws {
        QuarkTVStub.reset()
        let saved = QuarkTVSaved(nil)
        let tv = QuarkTV(.quark, session: QuarkTVStub.session, load: { saved.account }, store: { saved.replace($0, with: $1) })
        let code = try await tv.startSignIn()
        #expect(code.page.hasPrefix("https://su.quark.cn/") && code.token == "qt1" && code.deviceID.count == 32)
        #expect(try await tv.signInState(token: code.token, deviceID: code.deviceID) == .waiting)
        #expect(try await tv.signInState(token: code.token, deviceID: code.deviceID) == .approved)
        #expect(saved.account?.deviceID == code.deviceID && saved.account?.refreshToken == "r1" && saved.account?.accessToken == "a1")
        #expect(await tv.signedIn)
        // A code the drive no longer knows ends.
        #expect(try await tv.signInState(token: "gone", deviceID: code.deviceID) == .expired)
        #expect(QuarkTVStub.calls.contains("token code c1") && QuarkTVStub.badSignatures == 0)
    }

    @Test func aRejectedTokenIsRefreshedOnceAndTheOriginalPlays() async throws {
        QuarkTVStub.reset()
        let saved = QuarkTVSaved(QuarkTVAccount(deviceID: "dev1", refreshToken: "r1", accessToken: "a1", expires: .distantFuture))
        let tv = QuarkTV(.quark, session: QuarkTVStub.session, load: { saved.account }, store: { saved.replace($0, with: $1) })
        async let first = tv.original("f1", name: "Movie.mkv")
        async let second = tv.original("f1", name: "Movie.mkv")
        let (one, two) = try await (first, second)
        #expect(one.url.host() == "cdn.quarktv.test" && two.url == one.url && one.name == "Movie.mkv")
        // The answer gave no size: the first byte's Content-Range did.
        #expect(one.length == 7_654_321 && one.headers["User-Agent"] == QuarkTV.userAgent && one.headers["Cookie"] == nil)
        // Two requests found the token stale at once; the refresh token, which rotates, was spent once.
        #expect(QuarkTVStub.calls.filter { $0.hasPrefix("token") } == ["token refresh_token r1"])
        #expect(saved.account?.accessToken == "a2" && saved.account?.refreshToken == "r2" && saved.account?.deviceID == "dev1")
        #expect(QuarkTVStub.badSignatures == 0)
    }

    @Test func aRefusedRefreshEndsTheSignIn() async throws {
        QuarkTVStub.reset()
        let saved = QuarkTVSaved(QuarkTVAccount(deviceID: "dev1", refreshToken: "revoked", accessToken: ""))
        let tv = QuarkTV(.quark, session: QuarkTVStub.session, load: { saved.account }, store: { saved.replace($0, with: $1) })
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Quark"))) { try await tv.original("f1", name: "Movie.mkv") }
        #expect(saved.account == nil)
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Quark"))) { try await tv.original("f1", name: "Movie.mkv") }
    }

    @Test func theWebRefusalFallsToTheTVSignIn() async throws {
        QuarkTVStub.reset()
        let saved = QuarkTVSaved(QuarkTVAccount(deviceID: "dev1", refreshToken: "r2", accessToken: "a2"))
        let tv = QuarkTV(.quark, session: QuarkTVStub.session, load: { saved.account }, store: { saved.replace($0, with: $1) })
        let drive = QuarkFiles(.quark, session: QuarkTVStub.session, account: { "__pus=web" }, tv: tv)
        let source = try await drive.original("f1", name: "Movie.mkv")
        #expect(source.url.host() == "cdn.quarktv.test")
        #expect(QuarkTVStub.calls.first == "web download")

        // Without a TV sign-in the web's refusal stands, and `stream` plays the transcoded copy as before.
        let signedOut = QuarkTVSaved(nil)
        let webOnly = QuarkFiles(.quark, session: QuarkTVStub.session, account: { "__pus=web" },
                                 tv: QuarkTV(.quark, session: QuarkTVStub.session, load: { signedOut.account }, store: { signedOut.replace($0, with: $1) }))
        await #expect(throws: TVError.self) { try await webOnly.original("f1", name: "Movie.mkv") }
        let copy = try await webOnly.stream("f1", name: "Movie.mkv")
        #expect(CloudStreams.isDriveCopy(copy))
        CloudStreams.stop(copy)
        let original = try await drive.stream("f1", name: "Movie.mkv")
        #expect(!CloudStreams.isDriveCopy(original))
        CloudStreams.stop(original)
    }
}

/// The TV sign-in a test's drive reads and saves.
final class QuarkTVSaved: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: QuarkTVAccount?
    init(_ account: QuarkTVAccount?) { saved = account }
    var account: QuarkTVAccount? { lock.withLock { saved } }
    func replace(_ refreshToken: String?, with account: QuarkTVAccount?) {
        lock.withLock { if refreshToken == nil || saved?.refreshToken == refreshToken { saved = account } }
    }
}

/// Quark's TV interface, its partner's token swap, a CDN and the web API, as hand-written answers. The code "qt1" is
/// approved on its second check (code "c1" → tokens a1/r1); the refresh token "r1" gets a2/r2; only "a2" lists a
/// download link; the web API refuses every download as a free account's (23018). Every TV request's signature is checked.
final class QuarkTVStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var checks = 0
    nonisolated(unsafe) private static var unsigned = 0
    static var calls: [String] { lock.withLock { log } }
    static var badSignatures: Int { lock.withLock { unsigned } }
    static func reset() { lock.withLock { log = []; checks = 0; unsigned = 0 } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuarkTVStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool {
        ["open-api-drive.quark.cn", "api.extscreen.com", "cdn.quarktv.test", "drive-pc.quark.cn"].contains(request.url?.host() ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private static func note(_ call: String) { lock.withLock { log.append(call) } }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                               uniquingKeysWith: { a, _ in a })
        let body = request.httpBodyStream.map { stream -> [String: Any] in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        } ?? [:]
        if url.host() == "open-api-drive.quark.cn" {
            let stamp = request.value(forHTTPHeaderField: "x-pan-tm") ?? ""
            let signed = request.value(forHTTPHeaderField: "x-pan-token") == QuarkTV.signature(method: request.httpMethod ?? "GET", path: url.path(),
                                                                                               time: stamp, key: QuarkTV.client(.quark).signKey)
                && query["req_id"] == QuarkTV.requestID(deviceID: query["device_id"] ?? "", time: stamp)
            if !signed { Self.lock.withLock { Self.unsigned += 1 } }
        }
        var status = 200, headers = ["Content-Type": "application/json"]
        var answer: [String: Any] = [:]
        switch (url.host() ?? "", url.path()) {
        case ("open-api-drive.quark.cn", "/oauth/authorize"):
            answer = ["status": 0, "req_id": "r", "login_url": "https://su.quark.cn/9_x?uc_param_str=&token=qt1", "query_token": "qt1"]
        case ("open-api-drive.quark.cn", "/oauth/code"):
            let check = Self.lock.withLock { Self.checks += 1; return Self.checks }
            if query["query_token"] == "qt1", check >= 2 { answer = ["status": 0, "code": "c1"] }
            else if query["query_token"] == "qt1" { status = 400; answer = ["status": -1, "errno": 11003, "error_info": "用户未确认授权"] }
            else { status = 400; answer = ["status": -1, "errno": 11002, "error_info": "query_token无效"] }
        case ("open-api-drive.quark.cn", "/file"):
            Self.note("tv file \(query["access_token"] ?? "")")
            if query["access_token"] == "a2", query["method"] == "download", query["fid"] == "f1" {
                answer = ["status": 0, "data": ["fid": "f1", "file_name": "Movie.mkv", "download_url": "https://cdn.quarktv.test/f1?auth=x"]]
            } else { status = 400; answer = ["status": -1, "errno": 11001, "error_info": "Access Token无效"] }
        case ("api.extscreen.com", "/quarkdrive/token"):
            let grant = body["code"] != nil ? "code" : "refresh_token"
            let value = body[grant] as? String ?? ""
            Self.note("token \(grant) \(value)")
            switch (grant, value) {
            case ("code", "c1"): answer = ["code": 200, "message": "OK", "data": ["status": 0, "errno": 0, "access_token": "a1", "refresh_token": "r1", "expires_in": 3600]]
            case ("refresh_token", "r1"): answer = ["code": 200, "message": "OK", "data": ["status": 0, "errno": 0, "access_token": "a2", "refresh_token": "r2", "expires_in": 3600]]
            default: answer = ["code": 200, "message": "OK", "data": ["status": -1, "errno": 11004, "error_info": "refresh_token无效", "access_token": "", "refresh_token": ""]]
            }
        case ("cdn.quarktv.test", _):
            guard request.value(forHTTPHeaderField: "User-Agent") == QuarkTV.userAgent else { status = 403; break }
            status = request.value(forHTTPHeaderField: "Range") == "bytes=0-0" ? 206 : 200
            headers = ["Content-Range": "bytes 0-0/7654321", "Content-Type": "video/x-matroska"]
        case ("drive-pc.quark.cn", "/1/clouddrive/file/download"):
            Self.note("web download")
            status = 400; answer = ["status": 400, "code": 23018, "message": "download file size limit"]
        case ("drive-pc.quark.cn", "/1/clouddrive/file/v2/play"):
            answer = ["status": 200, "code": 0, "data": ["video_list": [["resolution": "low", "accessable": true,
                       "video_info": ["url": "https://cdn.quarktv.test/copy.mp4", "size": 1000, "format": "mp4"]]]]]
        default:
            status = 404
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: answer.isEmpty ? Data([0]) : try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
