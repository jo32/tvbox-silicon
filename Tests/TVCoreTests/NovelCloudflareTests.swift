import Foundation
import Testing
@testable import TVCore

/// Book sources with their own request layer answer Cloudflare checks in NovelHTTP, the way comic
/// sources do in MangaHTTP (#7926): the check is recognised, and an earned clearance replaces the
/// source's own ticket and User-Agent while its other cookies stay.
struct NovelCloudflareTests {
    private let page = Data("<title>Just a moment...</title><script src=\"/cdn-cgi/challenge-platform/h/g/orchestrate/chl_page/v1\"></script>".utf8)

    private func answer(_ status: Int, _ fields: [String: String], url: String = "https://www.psmp3.com/list") -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: fields)!
    }

    @Test func recognisesTheCheckByHeaderScriptOrRedirect() {
        #expect(NovelHTTP.isChallenge(answer(403, ["cf-mitigated": "challenge"]), Data()))
        #expect(NovelHTTP.isChallenge(answer(503, ["server": "cloudflare"]), page))
        // 202 while the check runs, as engine.js's bot check counts it.
        #expect(NovelHTTP.isChallenge(answer(202, ["server": "cloudflare"]), page))
        #expect(NovelHTTP.isChallenge(answer(200, [:], url: "https://www.psmp3.com/cdn-cgi/challenge-platform/h/g"), Data()))
        // Another server's 403, a Cloudflare error without the check, and a page that loaded are not the check.
        #expect(!NovelHTTP.isChallenge(answer(403, ["server": "nginx"]), page))
        #expect(!NovelHTTP.isChallenge(answer(403, ["server": "cloudflare"]), Data("Access denied".utf8)))
        #expect(!NovelHTTP.isChallenge(answer(200, ["server": "cloudflare"]), page))
    }

    @Test func aClearanceReplacesTheSourcesTicketAndAgentAndLandsInTheJar() {
        let configuration = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: configuration)
        var request = URLRequest(url: URL(string: "https://www.psmp3.com/list")!)
        request.setValue("Chrome", forHTTPHeaderField: "User-Agent")
        request.setValue("cf_clearance=stale; session=keep", forHTTPHeaderField: "Cookie")
        let clearance = CloudflareClearance(domain: "psmp3.com", cookies: ["cf_clearance": "earned"],
                                            userAgent: "Safari", expires: Date().addingTimeInterval(3600))
        NovelHTTP.applyClearance(clearance, to: &request, session: session)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Safari")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "session=keep")
        let jarred = configuration.httpCookieStorage?.cookies(for: request.url!) ?? []
        #expect(jarred.map(\.name) == ["cf_clearance"])
        #expect(jarred.first?.value == "earned")
    }
}
