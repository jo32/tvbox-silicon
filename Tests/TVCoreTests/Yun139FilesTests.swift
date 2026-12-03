import Foundation
import Testing
@testable import TVCore

/// China Mobile Cloud (#3955), against answers shaped like its web API's (OpenList's `139` driver). Not checked
/// against a real account.
@Suite(.serialized) struct Yun139FilesTests {
    /// pc:13800000000:tok|1|RCS|<2030-01-01>|x
    static let lasting = "cGM6MTM4MDAwMDAwMDA6dG9rfDF8UkNTfDE4OTM0NTYwMDAwMDB8eA=="

    @Test func signMatchesTheWebApps() {
        // Worked out with Python's quote(safe="-_.~!'()*"), as encodeURIComponent encodes.
        #expect(Yun139Files.sign(#"{"fileId":"F1"}"#, time: "2026-12-02 10:00:00", random: "abcdefghijklmnop") == "CB241F1B2FDEC8CC333D96625A031E8B")
        #expect(Yun139Files.sign(#"{"name":"庆余年 第1集 (4K)!"}"#, time: "2026-12-02 10:00:00", random: "abcdefghijklmnop") == "F0380EF05404ED777E2156CF9D9669D0")
    }

    @Test func signInIsReadFromThePagesCookie() throws {
        let auth = try #require(Yun139Files.Authorization("Basic%20" + Self.lasting))
        #expect(auth.text == Self.lasting && auth.account == "13800000000" && auth.token == "tok|1|RCS|1893456000000|x")
        #expect(auth.expires == Date(timeIntervalSince1970: 1_893_456_000))
        #expect(Yun139Files.Authorization("Basic " + Self.lasting) == auth)
        #expect(Yun139Files.Authorization("") == nil && Yun139Files.Authorization("bm90IGEgdG9rZW4=") == nil)
        let cookie = HTTPCookie(properties: [.domain: ".139.com", .path: "/", .name: "authorization", .value: "Basic%20" + Self.lasting])!
        #expect(WebSignIn.yun139.result(cookies: [cookie]) == .cookie(Self.lasting))
        #expect(WebSignIn.yun139.result(cookies: [], stored: "Basic " + Self.lasting) == .cookie(Self.lasting))
        #expect(WebSignIn.yun139.result(cookies: []) == nil)
    }

    @Test func browsesAndPlaysThroughThePersonalHost() async throws {
        Yun139Stub.reset()
        let drive = Yun139Files(session: Yun139Stub.session, account: { Self.lasting }, save: { _ in Issue.record("no refresh") })
        let files = try await drive.list(Yun139Files.root)
        #expect(files.map(\.name) == ["庆余年", "第1集.mkv", "第2集.mp4"])
        #expect(files[0].isFolder && files[1].size == 1_234_567 && files[1].id == "F1" && files[1].modified != nil)
        let source = try await drive.link("F1", name: "第1集.mkv")
        #expect(source.url.host() == "cdn.example.com" && source.length == 1_234_567)
        let calls = Yun139Stub.calls
        #expect(calls.first == "user-njs.yun.139.com/user/route/qryRoutePolicy")
        #expect(calls.filter { $0 == "user-njs.yun.139.com/user/route/qryRoutePolicy" }.count == 1)
        #expect(calls.contains("personal.example.com/hcy/file/list") && calls.contains("personal.example.com/hcy/file/getDownloadUrl"))
        #expect(Yun139Stub.badSigns == 0)
    }

    @Test func aSignInNearItsEndIsRefreshedAndAnExpiredOneAsksAgain() async throws {
        Yun139Stub.reset()
        let soon = Int64((Date().timeIntervalSince1970 + 5 * 86400) * 1000)
        let near = Data("pc:13800000000:old|1|RCS|\(soon)|x".utf8).base64EncodedString()
        let saved = Saved()
        let drive = Yun139Files(session: Yun139Stub.session, account: { near }, save: { saved.set($0) })
        _ = try await drive.list(Yun139Files.root)
        #expect(saved.value.flatMap(Yun139Files.Authorization.init)?.token == "new|1|RCS|1999999999999|y")
        #expect(Yun139Stub.calls.first == "aas.caiyun.feixin.10086.cn/tellin/authTokenRefresh.do")

        let past = Data("pc:13800000000:old|1|RCS|1000|x".utf8).base64EncodedString()
        await #expect(throws: CloudFilesError.signInRequired(L10n.text("China Mobile Cloud"))) {
            try await Yun139Files(session: Yun139Stub.session, account: { past }, save: { _ in }).list(Yun139Files.root)
        }
    }

    final class Saved: @unchecked Sendable {
        private let lock = NSLock(); private var text: String?
        var value: String? { lock.withLock { text } }
        func set(_ value: String) { lock.withLock { text = value } }
    }
}
