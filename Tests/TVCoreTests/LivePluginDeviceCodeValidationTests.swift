import Foundation
import Testing
@testable import TVCore

@Test func deviceCodeStartRepliesRequireAnHTTPSPageAndFiniteTiming() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let reply: [String: JSONValue] = ["userCode": .string("EXAMPLE"), "verificationUri": .string("https://example.invalid/verify")]
    let ordinary = try #require(LivePluginDeviceCode.parse(reply, now: now))
    #expect(ordinary.code == "EXAMPLE")
    #expect(ordinary.page.absoluteString == "https://example.invalid/verify")
    #expect(ordinary.expires == now.addingTimeInterval(600))
    #expect(ordinary.interval == 5)

    for invalid in ["https:verify", "https:///verify", "http://example.invalid/verify"] {
        var malformed = reply
        malformed["verificationUri"] = .string(invalid)
        #expect(LivePluginDeviceCode.parse(malformed, now: now) == nil)
    }
    for invalid in [Double.infinity, -.infinity, .nan] {
        var malformed = reply
        malformed["expiresAt"] = .number(invalid)
        #expect(LivePluginDeviceCode.parse(malformed, now: now) == nil)
        malformed = reply
        malformed["interval"] = .number(invalid)
        #expect(LivePluginDeviceCode.parse(malformed, now: now) == nil)
    }

    for invalid in [Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude, Double(Int.max), Double(Int.min)] {
        var malformed = reply
        malformed["expiresAt"] = .number(invalid)
        #expect(LivePluginDeviceCode.parse(malformed, now: now) == nil)
    }

    var provided = reply
    provided["expiresAt"] = .number(2_000)
    provided["interval"] = .number(90)
    let bounded = try #require(LivePluginDeviceCode.parse(provided, now: now))
    #expect(bounded.expires == Date(timeIntervalSince1970: 2_000))
    #expect(bounded.interval == 60)
    provided["interval"] = .number(0)
    #expect(LivePluginDeviceCode.parse(provided, now: now)?.interval == 2)
    provided["expiresAt"] = .number(900)
    #expect(LivePluginDeviceCode.parse(provided, now: now)?.expires == Date(timeIntervalSince1970: 900))
}
