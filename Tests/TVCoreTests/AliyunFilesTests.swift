import CryptoKit
import Foundation
import Testing
@testable import TVCore

/// Aliyun Drive in Cloud Files, with a stand-in for its API: answers shaped as alipan.com's web API sends them, and the
/// request shapes AList's `aliyundrive` driver uses (token refresh, device session, signed requests, marker paging).
@Suite(.serialized) struct AliyunFilesTests {
    @Test func secp256k1PointsMatchTheCurvesKnownMultiples() throws {
        func key(_ last: UInt8) -> Data { Data(repeating: 0, count: 31) + Data([last]) }
        #expect(Secp256k1.publicKey(key(1)).map(AliyunFiles.hex) == "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
            + "483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8")
        #expect(Secp256k1.publicKey(key(2)).map(AliyunFiles.hex) == "c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5"
            + "1ae168fea63dc339a3c58419466ceaeef7f632653266d0e1236431a950cfe52a")
        #expect(Secp256k1.publicKey(key(3)).map(AliyunFiles.hex) == "f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9"
            + "388f7b0f632de8140fe337e62a37f3566500a99934c2231b6cb9fd7584b8e672")
        // n − 1 is −1: G with y negated.
        let last = Data(Secp256k1.bytes(Secp256k1.number("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364140")))
        #expect(Secp256k1.publicKey(last).map(AliyunFiles.hex) == "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
            + "b7c52588d95c3b9aa25b0403f1eef75702e84bb7597aabe663b82f6f04ef2777")
        #expect(Secp256k1.publicKey(Data(count: 32)) == nil)
    }

    @Test func secp256k1SignaturesVerifyWithLowSAndARecoveryID() throws {
        let secret = Data(SHA256.hash(data: Data("user-1".utf8)))
        let publicKey = try #require(Secp256k1.publicKey(secret))
        for message in ["a", "b", "c", "d"] {
            let hash = Data(SHA256.hash(data: Data(message.utf8)))
            let signature = try #require(Secp256k1.sign(hash, secret: secret))
            #expect(signature.count == 65 && signature[64] <= 3)
            #expect(Secp256k1.verify(signature, hash: hash, publicKey: publicKey))
            // s is the lower of the pair.
            let s = Secp256k1.number(signature.dropFirst(32).prefix(32))
            #expect(Secp256k1.compare(s, Secp256k1.number("7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0")) <= 0)
            let other = Data(SHA256.hash(data: Data((message + "!").utf8)))
            #expect(!Secp256k1.verify(signature, hash: other, publicKey: publicKey))
        }
    }

    @Test func theDeviceIsMadeFromTheAccountsID() throws {
        let device = try AliyunFiles.device(user: "u123")
        #expect(device.id == AliyunFiles.hex(Data(SHA256.hash(data: Data("u123".utf8)))))
        #expect(device.publicKey.count == 128 && device.signature.count == 130)
        let hash = Data(SHA256.hash(data: Data("\(AliyunFiles.signatureApp):\(device.id):u123:0".utf8)))
        #expect(Secp256k1.verify(Data(hexText: device.signature), hash: hash, publicKey: Data(hexText: device.publicKey)))
    }

    @Test func answersAreReadAsTheDriveSendsThem() throws {
        let folder = try #require(AliyunFiles.file(["drive_id": "9", "file_id": "f1", "name": "庆余年", "type": "folder",
                                                    "updated_at": "2024-05-01T12:00:00.123Z"], drive: "1"))
        #expect(folder.isFolder && folder.id == "9:f1" && folder.size == 0)
        #expect(abs((folder.modified?.timeIntervalSince1970 ?? 0) - 1_714_564_800.123) < 0.001)
        let file = try #require(AliyunFiles.file(["file_id": "v1", "name": "第1集.mkv", "type": "file", "size": 1_234_567,
                                                  "updated_at": "2024-05-01T12:00:00Z"], drive: "1"))
        #expect(!file.isFolder && file.id == "1:v1" && file.size == 1_234_567 && file.modified == Date(timeIntervalSince1970: 1_714_564_800))
        #expect(AliyunFiles.file(["file_id": "v2", "name": ""], drive: "1") == nil)
        // The resource library first, then the backup drive; an older account has only its default drive.
        #expect(AliyunFiles.drives(["default_drive_id": "1", "backup_drive_id": "1", "resource_drive_id": "2"])
            == [.init(id: "2", name: L10n.text("Resource Library")), .init(id: "1", name: L10n.text("Backup Drive"))])
        #expect(AliyunFiles.drives(["default_drive_id": "1"]) == [.init(id: "1", name: L10n.text("Backup Drive"))])
        let only = try #require(try AliyunFiles.place("0", drives: [.init(id: "1", name: "")]))
        #expect(only.drive == "1" && only.file == "root")
        #expect(try AliyunFiles.place("0", drives: [.init(id: "1", name: ""), .init(id: "2", name: "")]) == nil)
        let named = try #require(try AliyunFiles.place("2:abc", drives: []))
        #expect(named.drive == "2" && named.file == "abc")
        #expect(throws: TVError.self) { try AliyunFiles.place("abc", drives: []) }
        let play: [String: Any] = ["video_preview_play_info": ["live_transcoding_task_list": [
            ["template_id": "LD", "status": "finished", "url": "https://cdn.aliyun.test/ld.m3u8"],
            ["template_id": "FHD", "status": "finished", "url": "https://cdn.aliyun.test/fhd.m3u8"],
            ["template_id": "QHD", "status": "running", "url": ""],
        ]]]
        #expect(AliyunFiles.bestCopy(play)?.lastPathComponent == "fhd.m3u8")
        #expect(AliyunFiles.bestCopy([:]) == nil)
        #expect(AliyunFiles.expired("AccessTokenInvalid", status: 401) && AliyunFiles.expired("", status: 401))
        #expect(AliyunFiles.unsigned("DeviceSessionSignatureInvalid") && !AliyunFiles.unsigned("NotFound.File"))
    }

    @Test func theDriveSignsInRegistersItsDeviceAndPagesThroughAFolder() async throws {
        AliyunStub.reset()
        let saved = AliyunSaved("r1")
        let drive = AliyunFiles(session: AliyunStub.session, load: { saved.token }, store: { saved.replace($0, with: $1) })
        // Two drives: the top folder lists them.
        let top = try await drive.list("0")
        #expect(top.map(\.id) == ["2:root", "1:root"])
        let files = try await drive.list("2:root")
        #expect(files.map(\.name) == ["庆余年", "第1集.mkv", "第2集.mp4"])
        #expect(files.map(\.id) == ["2:f1", "2:v1", "2:v2"])
        // The refresh token was spent and the new one saved; the device registered once, before anything else.
        #expect(saved.token == "r2")
        #expect(AliyunStub.calls == ["token r1", "session r2", "user", "list 2 root ", "list 2 root m1"])
        #expect(AliyunStub.badSignatures == 0)
        let link = try await drive.link("2:v1", name: "第1集.mkv")
        #expect(link.url.host() == "cdn.aliyun.test" && link.length == 1_234_567 && link.headers["Referer"] == AliyunFiles.referer)
        let copy = try await drive.transcoded("2:v1")
        #expect(copy.lastPathComponent == "fhd.m3u8")
        let found = try await drive.search("庆余年", page: 1, size: 50)
        #expect(found.files.map(\.id) == ["2:f1"] && found.total == 1)
    }

    /// The download server can refuse a link the API just gave (#7566): the video then plays the drive's transcoded
    /// copy instead of a stream whose every request fails.
    @Test func aRefusedDownloadLinkPlaysTheTranscodedCopy() async throws {
        AliyunStub.reset()
        let saved = AliyunSaved("r1")
        let drive = AliyunFiles(session: AliyunStub.session, load: { saved.token }, store: { saved.replace($0, with: $1) })
        _ = try await drive.link("2:v1", name: "第1集.mkv")
        #expect(AliyunStub.calls.suffix(2) == ["/v2/file/get_download_url", "cdn v1"])
        AliyunStub.refuseDownloads()
        do {
            _ = try await drive.link("2:v1", name: "第1集.mkv")
            Issue.record("a refused link was handed to the player")
        } catch TVError.http(let status) {
            #expect(status == 403)
        }
        _ = try await drive.stream("2:v1", name: "第1集.mkv")
        // The original was asked for every way before the copy.
        #expect(AliyunStub.calls.suffix(7) == ["/v2/file/get_download_url"] + Array(repeating: "cdn v1", count: AliyunFiles.mediaWays.count)
            + ["/v2/file/get_video_preview_play_info", "cdn fhd.m3u8"])
    }

    /// An original the drive sends too slowly (#10035) gives way to the transcoded copy; one that keeps up doesn't.
    @Test func aSlowOriginalGivesWayToTheTranscodedCopy() async throws {
        AliyunStub.reset()
        let saved = AliyunSaved("r1")
        let drive = AliyunFiles(session: AliyunStub.session, load: { saved.token }, store: { saved.replace($0, with: $1) })
        #expect(try await drive.stream("2:v1", name: "第1集.mkv").scheme == CloudStreams.scheme)
        // 1,234,567 bytes over 100 s want 12 KB/s.
        #expect(await !drive.playsCopy("2:v1", name: "第1集.mkv", speed: 20_000, duration: 100))
        #expect(try await drive.stream("2:v1", name: "第1集.mkv").scheme == CloudStreams.scheme)
        #expect(await drive.playsCopy("2:v1", name: "第1集.mkv", speed: 5_000, duration: 100))
        let copy = try await drive.stream("2:v1", name: "第1集.mkv")
        #expect(copy.lastPathComponent == "fhd.m3u8" && CloudStreams.driveCopy(copy)?.tooSlow == true)
        // The copy refused: the original again.
        AliyunStub.refuseCopies()
        #expect(try await drive.stream("2:v1", name: "第1集.mkv").scheme == CloudStreams.scheme)
    }

    @Test func waitingTwentySecondsOfTheLastTwoMinutesIsSlow() {
        let file = URL(string: "tvbox-files://file?drive=aliyun&id=1")!, next = URL(string: "tvbox-files://file?drive=aliyun&id=2")!
        var slow = SlowOriginal(), said: [Int] = []
        // Ten seconds of waiting, a minute of playing, ten more.
        for second in 0...100 where slow.update(waiting: second <= 10 || second > 70, file: file, now: Double(second)) { said.append(second) }
        #expect(said == [81])
        slow = SlowOriginal()
        // Short waits minutes apart, and the time the app was suspended, are not.
        said = []
        for minute in 0..<10 {
            for second in 0...8 where slow.update(waiting: true, file: file, now: Double(minute * 130 + second)) { said.append(second) }
        }
        // Another episode starts over.
        slow = SlowOriginal()
        for second in 0...30 where slow.update(waiting: true, file: second <= 15 ? file : next, now: Double(second)) { said.append(second) }
        #expect(said.isEmpty)
    }

    /// Both links refused (#9555): the server's reason is the error. A link taken another way plays with those headers.
    @Test func aRefusedCopySaysWhyAndAnotherWayIsKept() async throws {
        AliyunStub.reset()
        let saved = AliyunSaved("r1")
        let drive = AliyunFiles(session: AliyunStub.session, load: { saved.token }, store: { saved.replace($0, with: $1) })
        AliyunStub.refuseEverything()
        do {
            _ = try await drive.stream("2:v1", name: "第1集.mkv")
            Issue.record("a refused copy was handed to the player")
        } catch TVError.unsupported(let message) {
            #expect(message.contains("AccessDenied: denied by test"))
        }
        AliyunStub.reset()
        AliyunStub.takeOnly("https://www.aliyundrive.com/")
        let other = AliyunFiles(session: AliyunStub.session, load: { "r1" }, store: { _, _ in })
        #expect(try await other.link("2:v1", name: "第1集.mkv").headers == ["Referer": "https://www.aliyundrive.com/"])
    }

    @Test func aRefusalIsLoggedByItsCodeAndMessageOnly() {
        let answer = "<?xml version=\"1.0\"?><Error><Code>AccessDenied</Code><Message>Request has expired.</Message><RequestId>secret</RequestId><HostId>bucket.host</HostId></Error>"
        #expect(AliyunFiles.refusal(Data(answer.utf8)) == "AccessDenied: Request has expired.")
        #expect(AliyunFiles.refusal(Data("<html>Forbidden</html>".utf8)) == nil)
        #expect(AliyunFiles.refusal(Data()) == nil)
    }

    @Test func anExpiredTokenRefreshesAndAnUnknownDeviceRegistersAgain() async throws {
        AliyunStub.reset()
        let saved = AliyunSaved("r1")
        let drive = AliyunFiles(session: AliyunStub.session, load: { saved.token }, store: { saved.replace($0, with: $1) })
        _ = try await drive.list("2:root")
        AliyunStub.expireAccess()
        AliyunStub.forgetSessions()
        _ = try await drive.list("2:f1")
        let later = Array(AliyunStub.calls.drop { $0 != "list 2 root m1" }.dropFirst())
        #expect(later == ["list 2 f1 ", "token r2", "list 2 f1 ", "session r3", "list 2 f1 ", "list 2 f1 m1"])
        #expect(saved.token == "r3")
    }

    @Test func aSignInThatCantBeRefreshedAsksForANewOne() async throws {
        AliyunStub.reset()
        let gone = AliyunSaved("revoked")
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Aliyun Drive"))) {
            try await AliyunFiles(session: AliyunStub.session, load: { gone.token }, store: { gone.replace($0, with: $1) }).list("0")
        }
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Aliyun Drive"))) {
            try await AliyunFiles(session: AliyunStub.session, load: { "" }, store: { _, _ in }).list("0")
        }
    }

    @Test func aSavedSignInPutsAliyunDriveInCloudFiles() {
        #expect(CloudFiles.drive(key: "aliyun") == .aliyun && CloudFilesDrive.aliyun.root == "0")
        #expect(CloudFilesDrive.aliyun.name == L10n.text("Aliyun Drive"))
        // Videos in any container play (the drive transcodes those Apple devices can't open); subtitles don't.
        #expect(CloudFilesDrive.aliyun.plays(CloudFile(id: "1:a", name: "第1集.rmvb", isFolder: false)))
        #expect(!CloudFilesDrive.aliyun.plays(CloudFile(id: "1:a", name: "字幕.srt", isFolder: false)))
        #expect(CloudFilesDrive.aliyun.searches)
    }
}

private extension Data {
    init(hexText: String) {
        var bytes = [UInt8](), index = hexText.startIndex
        while index < hexText.endIndex {
            let next = hexText.index(index, offsetBy: 2)
            bytes.append(UInt8(hexText[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes)
    }
}

/// The saved refresh token a test's drive reads and replaces.
final class AliyunSaved: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: String
    init(_ token: String) { saved = token }
    var token: String { lock.withLock { saved } }
    func replace(_ old: String, with new: String) { lock.withLock { if saved == old { saved = new } } }
}

/// Aliyun Drive's API: refresh token "rN" gets access token "aN" and refresh token "rN+1" (a spent one is refused).
/// Requests other than the token's need the current access token and a device session created with the account's
/// public key; each checks the X-Signature against it, as the drive does.
final class AliyunStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var spent: Set<String> = []
    nonisolated(unsafe) private static var current = ""
    nonisolated(unsafe) private static var sessions: [String: String] = [:]
    nonisolated(unsafe) private static var wrongSignatures = 0
    nonisolated(unsafe) private static var downloadsRefused = false
    nonisolated(unsafe) private static var copiesRefused = false
    nonisolated(unsafe) private static var page = AliyunFiles.referer
    static var calls: [String] { lock.withLock { log } }
    static var badSignatures: Int { lock.withLock { wrongSignatures } }
    static func reset() { lock.withLock { log = []; spent = []; current = ""; sessions = [:]; wrongSignatures = 0; downloadsRefused = false; copiesRefused = false; page = AliyunFiles.referer } }
    /// The download server refuses the API's links (HTTP 403), as it did for #7566.
    static func refuseDownloads() { lock.withLock { downloadsRefused = true } }
    static func refuseCopies() { lock.withLock { copiesRefused = true } }
    static func refuseEverything() { lock.withLock { downloadsRefused = true; copiesRefused = true } }
    /// The download server takes requests from this page only.
    static func takeOnly(_ referer: String) { lock.withLock { page = referer } }
    static func expireAccess() { lock.withLock { current = "" } }
    static func forgetSessions() { lock.withLock { sessions = [:] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AliyunStub.self]
        return URLSession(configuration: configuration)
    }()
    override class func canInit(with request: URLRequest) -> Bool {
        ["api.alipan.com", "auth.alipan.com", "cdn.aliyun.test"].contains(request.url?.host() ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let body = request.httpBodyStream.map { stream -> [String: Any] in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        } ?? [:]
        let (status, answer) = Self.lock.withLock { Self.answer(url, body: body, request: request) }
        // The download server answers a range with its piece of the file, and only from the web page.
        let range = url.host() == "cdn.aliyun.test" && status == 206 ? ["Content-Range": "bytes 0-0/1234567"] : [:]
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                             headerFields: ["Content-Type": "application/json"].merging(range) { $1 })!,
                           cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: (answer["xml"] as? String).map { Data($0.utf8) } ?? (try! JSONSerialization.data(withJSONObject: answer)))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static let user = "u1"

    private static func answer(_ url: URL, body: [String: Any], request: URLRequest) -> (Int, [String: Any]) {
        if url.host() == "auth.alipan.com" {
            let token = body["refresh_token"] as? String ?? ""
            log.append("token \(token)")
            guard body["grant_type"] as? String == "refresh_token", token.hasPrefix("r"), let number = Int(token.dropFirst()), !spent.contains(token) else {
                return (400, ["code": "InvalidParameter.RefreshToken", "message": "refresh_token is not valid"])
            }
            spent.insert(token)
            current = "a\(number)"
            return (200, ["access_token": current, "refresh_token": "r\(number + 1)", "user_id": user, "default_drive_id": "1", "expires_in": 7200])
        }
        if url.host() == "cdn.aliyun.test" {
            log.append("cdn \(url.lastPathComponent)")
            let copy = url.pathExtension == "m3u8"
            let allowed = !(copy ? copiesRefused : downloadsRefused) && request.value(forHTTPHeaderField: "Referer") == page
            return allowed ? (206, [:]) : (403, ["xml": "<Error><Code>AccessDenied</Code><Message>denied by test</Message></Error>"])
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + current, !current.isEmpty else {
            if url.path != "/users/v1/users/device/create_session" { log.append(summary(url.path, body)) }
            return (401, ["code": "AccessTokenInvalid", "message": "AccessToken is invalid"])
        }
        let device = request.value(forHTTPHeaderField: "X-Device-Id") ?? ""
        if url.path == "/users/v1/users/device/create_session" {
            log.append("session \(body["refreshToken"] as? String ?? "")")
            sessions[device] = body["pubKey"] as? String
            return (200, ["result": true, "success": true])
        }
        log.append(summary(url.path, body))
        // The signature covers the app, device and user; the drive knows the key only from the device's session.
        guard let key = sessions[device] else { return (400, ["code": "DeviceSessionSignatureInvalid", "message": "signature invalid"]) }
        let hash = Data(SHA256.hash(data: Data("\(AliyunFiles.signatureApp):\(device):\(user):0".utf8)))
        let signature = request.value(forHTTPHeaderField: "X-Signature") ?? ""
        if !Secp256k1.verify(data(signature), hash: hash, publicKey: data(key)) {
            wrongSignatures += 1
            return (400, ["code": "DeviceSessionSignatureInvalid", "message": "signature invalid"])
        }
        switch url.path {
        case "/v2/user/get":
            return (200, ["user_id": user, "default_drive_id": "1", "backup_drive_id": "1", "resource_drive_id": "2"])
        case "/adrive/v3/file/list":
            if body["marker"] as? String == "m1" {
                return (200, ["items": [["drive_id": "2", "file_id": "v2", "name": "第2集.mp4", "type": "file", "size": 99]], "next_marker": ""])
            }
            return (200, ["items": [
                ["drive_id": "2", "file_id": "f1", "name": "庆余年", "type": "folder", "updated_at": "2024-05-01T12:00:00.000Z"],
                ["drive_id": "2", "file_id": "v1", "name": "第1集.mkv", "type": "file", "size": 1_234_567],
            ], "next_marker": "m1"])
        case "/adrive/v3/file/search":
            guard body["drive_id"] as? String == "2" else { return (200, ["items": [], "next_marker": ""]) }
            return (200, ["items": [["drive_id": "2", "file_id": "f1", "name": "庆余年", "type": "folder"]], "next_marker": "", "total_count": 1])
        case "/v2/file/get_download_url":
            return (200, ["url": "https://cdn.aliyun.test/v1?sign=1", "size": 1_234_567, "expiration": "2026-12-17T12:00:00Z"])
        case "/v2/file/get_video_preview_play_info":
            return (200, ["video_preview_play_info": ["live_transcoding_task_list": [
                ["template_id": "FHD", "status": "finished", "url": "https://cdn.aliyun.test/fhd.m3u8"],
                ["template_id": "SD", "status": "finished", "url": "https://cdn.aliyun.test/sd.m3u8"],
            ]]])
        default:
            return (404, ["code": "NotFound", "message": url.path])
        }
    }

    private static func summary(_ path: String, _ body: [String: Any]) -> String {
        switch path {
        case "/adrive/v3/file/list": "list \(body["drive_id"] ?? "") \(body["parent_file_id"] ?? "") \(body["marker"] ?? "")"
        case "/v2/user/get": "user"
        default: path
        }
    }

    private static func data(_ hex: String) -> Data {
        var bytes = [UInt8](), index = hex.startIndex
        while index < hex.endIndex, hex.index(after: index) < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return Data(bytes)
    }
}
