import Foundation
import Testing
@testable import TVCore

@Suite struct CloudflareRelayTests {
    private let page = Data("<title>Just a moment...</title><script src=\"/cdn-cgi/challenge-platform/h/g/orchestrate/chl_page/v1\"></script>".utf8)

    @Test func recognisesTheCheckByHeaderOrByItsScript() {
        #expect(CloudflareRelay.isChallenge(status: 403, headers: ["CF-Mitigated": "challenge"], body: Data()))
        #expect(CloudflareRelay.isChallenge(status: 503, headers: ["Server": "cloudflare"], body: page))
        // Another server's 403, a Cloudflare error without the check, and a page that loaded are not the check.
        #expect(!CloudflareRelay.isChallenge(status: 403, headers: ["Server": "nginx"], body: page))
        #expect(!CloudflareRelay.isChallenge(status: 403, headers: ["Server": "cloudflare"], body: Data("Access denied".utf8)))
        #expect(!CloudflareRelay.isChallenge(status: 200, headers: ["cf-mitigated": "challenge"], body: page))
    }

    @Test func clearancesCoverSubdomainsOutliveTheRelayAndExpire() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let relay = CloudflareRelay(file: file)
        // Whole seconds: the file keeps seconds since 1970, and a Date() with a fraction can come back one bit different,
        // so the clearance read back by a new launch wouldn't be == the one remembered.
        let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded(.down))
        let site = CloudflareClearance(domain: "example.com", cookies: ["cf_clearance": "a"], userAgent: "UA", expires: hour)
        let www = CloudflareClearance(domain: "www.example.com", cookies: ["cf_clearance": "b"], userAgent: "UA", expires: hour)
        let old = CloudflareClearance(domain: "old.test", cookies: ["cf_clearance": "c"], userAgent: "UA", expires: Date().addingTimeInterval(-1))
        await relay.remember(site)
        await relay.remember(www)
        await relay.remember(old)
        #expect(await relay.clearance(for: "example.com") == site)
        #expect(await relay.clearance(for: "api.example.com") == site)
        #expect(await relay.clearance(for: "www.example.com") == www)  // the closest domain wins
        #expect(await relay.clearance(for: "badexample.com") == nil)
        #expect(await relay.clearance(for: "old.test") == nil)
        // A new launch reads them back.
        #expect(await CloudflareRelay(file: file).clearance(for: "api.example.com") == site)
    }

    @Test func withoutASolverPythonIsGivenNoRelay() async {
        CloudflareRelay.install(nil)
        #expect(await CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("none.json")).settings() == .null)
    }
}
