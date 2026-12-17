import Foundation
import Testing
@testable import TVCore

/// Xunlei in Cloud Files, with a stand-in for its API and account service, in the shapes AList's `thunder` driver
/// reads (token refresh, captcha tokens for a signed request, page tokens).
@Suite(.serialized) struct XunleiFilesTests {
    @Test func theCaptchaSignatureFollowsTheAppsSaltChain() {
        // Worked out independently (Python, hashlib) from the driver's algorithm.
        let made = XunleiFiles.captchaSign(device: "0123456789abcdef0123456789abcdef", time: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(made.timestamp == "1700000000000" && made.sign == "1.cc950d448d3aeabc80ad961e2062725e")
    }

    @Test func listingRowsBecomeFoldersAndFiles() throws {
        let folder = try #require(XunleiFiles.file(["kind": "drive#folder", "id": "VF1", "name": "庆余年",
                                                    "modified_time": "2024-05-01T20:00:00.546+08:00"]))
        #expect(folder.isFolder && folder.id == "VF1" && folder.size == 0)
        #expect(abs((folder.modified?.timeIntervalSince1970 ?? 0) - 1_714_564_800.546) < 0.001)
        let file = try #require(XunleiFiles.file(["kind": "drive#file", "id": "VV1", "name": "第1集.mkv", "size": "1234567"]))
        #expect(!file.isFolder && file.size == 1_234_567)
        #expect(XunleiFiles.file(["kind": "drive#file", "id": "VV2", "name": "gone.mp4", "trashed": true]) == nil)
        #expect(XunleiFiles.file(["kind": "drive#file", "name": "no id.mp4"]) == nil)
        #expect(XunleiFiles.expired(4122, status: 200) && XunleiFiles.expired(0, status: 401) && !XunleiFiles.expired(9, status: 400))
        #expect(XunleiFiles.captchaStale(9, error: "") && XunleiFiles.captchaStale(0, error: "captcha_invalid"))
    }

    @Test func theDriveRefreshesGetsACaptchaTokenAndPagesThroughAFolder() async throws {
        XunleiStub.reset()
        let saved = XunleiSaved(XunleiStub.account(access: "old", refresh: "r1", expired: true))
        let drive = XunleiFiles(session: XunleiStub.session, load: { saved.account }, store: { saved.replace($0, with: $1) })
        let files = try await drive.list("0")
        #expect(files.map(\.name) == ["庆余年", "第1集.mkv", "第2集.mp4"])
        // The run-out token was refreshed first and the new tokens saved in the plugins' shape.
        #expect(XunleiStub.calls == ["token r1", "captcha GET:/drive/v1/files", "list  ", "list  p2"])
        #expect(saved.account?.refreshToken == "r2" && saved.account?.accessToken == "a2")
        #expect((saved.account?.expireTime ?? 0) > Date().timeIntervalSince1970 * 1000)
        let link = try await drive.link("VV1", name: "第1集.mkv")
        #expect(link.url.host() == "dl.xunlei.test" && link.length == 1_234_567 && link.headers["User-Agent"] == XunleiFiles.downloadAgent)
        // Captcha tokens are made for one action: the file's own request gets its own.
        #expect(Array(XunleiStub.calls.suffix(2)) == ["captcha GET:/drive/v1/files/{fileID}", "file VV1"])
        // A spent captcha token is fetched again once and the request goes again.
        XunleiStub.expireCaptchas()
        _ = try await drive.list("VF1")
        #expect(Array(XunleiStub.calls.suffix(4)) == ["list VF1 ", "captcha GET:/drive/v1/files", "list VF1 ", "list VF1 p2"])
    }

    @Test func aSignInThatCantBeRefreshedAsksForANewOne() async throws {
        XunleiStub.reset()
        let gone = XunleiSaved(XunleiStub.account(access: "old", refresh: "revoked", expired: true))
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Xunlei"))) {
            try await XunleiFiles(session: XunleiStub.session, load: { gone.account }, store: { gone.replace($0, with: $1) }).list("0")
        }
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("Xunlei"))) {
            try await XunleiFiles(session: XunleiStub.session, load: { nil }, store: { _, _ in }).list("0")
        }
    }

    @Test func aSavedSignInPutsXunleiInCloudFiles() {
        #expect(CloudFiles.drive(key: "xunlei") == .xunlei && CloudFilesDrive.xunlei.root == "0")
        #expect(CloudFilesDrive.xunlei.plays(CloudFile(id: "a", name: "第1集.mkv", isFolder: false)))
        #expect(!CloudFilesDrive.xunlei.plays(CloudFile(id: "a", name: "字幕.srt", isFolder: false)))
    }

    /// Every drive the Sources page shows a card for opens in Cloud Files once it's connected (owner, 12-17: "make sure
    /// every cloud drive is able to browse"). `CloudProvider` lives in the app, so this reads its source: each case must
    /// name a Cloud Files drive by the same key, and `filesDrive` must not leave any out.
    @Test func everyCloudDriveCardBrowses() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let drives = try String(contentsOf: root.appending(path: "App/CloudDriveView.swift"), encoding: .utf8)
        let line = try #require(drives.components(separatedBy: "\n").drop { !$0.contains("enum CloudProvider") }.dropFirst().first)
        let cases = line.replacingOccurrences(of: "case", with: "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(cases.count >= 10)
        for name in cases { #expect(CloudFiles.drive(key: name) != nil, "\(name) has no Cloud Files drive") }
        let library = try String(contentsOf: root.appending(path: "App/SourcesLibraryView.swift"), encoding: .utf8)
        #expect(library.contains("var filesDrive: CloudFilesDrive {"), "filesDrive must name a drive for every card")
    }
}

/// The saved sign-in a test's drive reads and refreshes.
final class XunleiSaved: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: XunleiAccount?
    init(_ account: XunleiAccount) { saved = account }
    var account: XunleiAccount? { lock.withLock { saved } }
    func replace(_ refreshToken: String, with account: XunleiAccount) {
        lock.withLock { if saved?.refreshToken == refreshToken { saved = account } }
    }
}

/// Xunlei's API: refresh token "rN" gets access token "aN+1" and refresh token "rN+1"; the drive takes only the newest
/// access token, and a captcha token only for the action it was made for (with a good signature).
final class XunleiStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var access = ""
    nonisolated(unsafe) private static var captchas: [String: String] = [:]
    static var calls: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log = []; access = ""; captchas = [:] } }
    static func expireCaptchas() { lock.withLock { captchas = [:] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [XunleiStub.self]
        return URLSession(configuration: configuration)
    }()
    static func account(access: String, refresh: String, expired: Bool) -> XunleiAccount {
        var account = XunleiSignIn.newDevice()
        account.accessToken = access; account.refreshToken = refresh; account.tokenType = "Bearer"; account.userId = "42"
        account.expireTime = (Date().timeIntervalSince1970 + (expired ? -10 : 3600)) * 1000
        return account
    }
    override class func canInit(with request: URLRequest) -> Bool {
        ["api-pan.xunlei.com", "xluser-ssl.xunlei.com", "dl.xunlei.test"].contains(request.url?.host() ?? "")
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
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                             headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func answer(_ url: URL, body: [String: Any], request: URLRequest) -> (Int, [String: Any]) {
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let device = request.value(forHTTPHeaderField: "X-Device-Id") ?? ""
        switch url.path {
        case "/v1/auth/token":
            let token = body["refresh_token"] as? String ?? ""
            log.append("token \(token)")
            guard body["client_secret"] as? String == XunleiSignIn.clientSecret, token.hasPrefix("r"), let number = Int(token.dropFirst()) else {
                return (400, ["error": "invalid_grant", "error_code": 4126, "error_description": "refresh token invalid"])
            }
            access = "a\(number + 1)"
            return (200, ["token_type": "Bearer", "access_token": access, "refresh_token": "r\(number + 1)", "expires_in": 43200, "sub": "42", "user_id": "42"])
        case "/v1/shield/captcha/init":
            let action = body["action"] as? String ?? ""
            log.append("captcha \(action)")
            let meta = body["meta"] as? [String: String] ?? [:]
            let time = Double(meta["timestamp"] ?? "").map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
            guard body["device_id"] as? String == device, meta["user_id"] == "42",
                  meta["captcha_sign"] == XunleiFiles.captchaSign(device: device, time: time).sign else {
                return (400, ["error": "invalid_argument", "error_code": 3])
            }
            captchas[action] = "c-\(action)"
            return (200, ["captcha_token": "c-\(action)", "expires_in": 300])
        default: break
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + access, !access.isEmpty else {
            return (401, ["error": "unauthenticated", "error_code": 16])
        }
        let captcha = request.value(forHTTPHeaderField: "X-Captcha-Token") ?? ""
        if url.path == "/drive/v1/files" {
            log.append("list \(query["parent_id"] ?? "") \(query["page_token"] ?? "")")
            guard captcha == captchas["GET:/drive/v1/files"] else { return (401, ["error": "captcha_invalid", "error_code": 9]) }
            if query["page_token"] == "p2" {
                return (200, ["files": [["kind": "drive#file", "id": "VV2", "name": "第2集.mp4", "size": "99"]], "next_page_token": ""])
            }
            return (200, ["files": [["kind": "drive#folder", "id": "VF1", "name": "庆余年"],
                                    ["kind": "drive#file", "id": "VV1", "name": "第1集.mkv", "size": "1234567"]], "next_page_token": "p2"])
        }
        if url.path.hasPrefix("/drive/v1/files/") {
            let id = url.lastPathComponent
            log.append("file \(id)")
            guard captcha == captchas["GET:/drive/v1/files/{fileID}"] else { return (401, ["error": "captcha_invalid", "error_code": 9]) }
            return (200, ["kind": "drive#file", "id": id, "name": "第1集.mkv", "size": "1234567", "web_content_link": "https://dl.xunlei.test/\(id)?e=1"])
        }
        return (404, ["error": "not_found", "error_code": 5])
    }
}
