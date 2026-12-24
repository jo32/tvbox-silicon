import Foundation
import Testing
@testable import TVCore

private func qrPlan(_ fields: [String: JSONValue] = [:]) -> LivePluginQRPlan? {
    var challenge = fields
    challenge["kind"] = .string("qrcode")
    return LivePluginQRPlan(manifest: ["loginChallenge": .object(challenge)])
}

@Test func qrLoginPlanKeepsOrdinaryValuesAndDefaults() throws {
    let defaults = try #require(qrPlan())
    #expect(defaults.pollInterval == 2)
    #expect(defaults.timeout == 180)
    #expect(defaults.maxRefreshes == 3)
    let plan = try #require(qrPlan([
        "minLoginChallengeProtocol": .number(2), "pollIntervalMs": .number(2500),
        "timeoutSeconds": .number(90), "maxRefreshes": .number(4),
        "functions": .object(["submitVerification": .string("submit"), "resendVerification": .string("resend")])
    ]))
    #expect(plan.pollInterval == 2.5)
    #expect(plan.timeout == 90)
    #expect(plan.maxRefreshes == 4)
    #expect(plan.verifies && plan.resends)
    let slow = try #require(qrPlan(["pollIntervalMs": .number(90_000), "timeoutSeconds": .number(180)]))
    #expect(slow.pollInterval == 90)
    #expect(slow.timeout == 180)
}

@Test func qrLoginPlanRejectsUnsupportedProtocolAndBoundsScheduling() throws {
    let unsupported: [JSONValue] = [.number(.infinity), .number(-.infinity), .number(.nan),
                                    .number(.greatestFiniteMagnitude), .number(-.greatestFiniteMagnitude),
                                    .number(2.5), .number(3), .string("1e500"), .string("invalid")]
    for value in unsupported {
        #expect(qrPlan(["minLoginChallengeProtocol": value]) == nil)
    }
    let high = try #require(qrPlan([
        "pollIntervalMs": .number(.greatestFiniteMagnitude), "timeoutSeconds": .number(.greatestFiniteMagnitude),
        "maxRefreshes": .number(.greatestFiniteMagnitude)
    ]))
    #expect(high.pollInterval == 600)
    #expect(high.timeout == 600)
    #expect(high.maxRefreshes == 10)
    let shorter = try #require(qrPlan(["pollIntervalMs": .number(90_000), "timeoutSeconds": .number(30)]))
    #expect(shorter.pollInterval == 30)
    let low = try #require(qrPlan(["pollIntervalMs": .number(-1), "timeoutSeconds": .number(-1), "maxRefreshes": .number(-1)]))
    #expect(low.pollInterval == 1)
    #expect(low.timeout == 30)
    #expect(low.maxRefreshes == 0)
    let invalid = try #require(qrPlan(["pollIntervalMs": .number(.nan), "timeoutSeconds": .number(.infinity),
                                      "maxRefreshes": .number(-.infinity)]))
    #expect(invalid.pollInterval == 2)
    #expect(invalid.timeout == 180)
    #expect(invalid.maxRefreshes == 3)
}

@Test func qrLoginReplyBoundsDelaysWithoutStartingSignIn() throws {
    let plan = try #require(qrPlan(["pollIntervalMs": .number(3500), "hint": .string("Scan")]))
    let ordinary: [String: JSONValue] = ["qrContent": .string("example"), "challengeId": .string("test")]
    let defaults = try #require(LivePluginQRChallenge.parse(ordinary, plan: plan))
    #expect(defaults.challengeID == "test")
    #expect(defaults.code.content == "example")
    #expect(defaults.code.pollInterval == 3.5)
    #expect(defaults.code.firstPollDelay == 0)
    #expect(defaults.code.hint == "Scan")
    for (interval, delay, expectedInterval, expectedDelay) in [
        (2500.0, 1800.0, 2.5, 1.8),
        (90_000, 90_000, 90, 90),
        (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude, 180, 180),
        (-1, -1, 1, 0),
        (.infinity, .nan, 3.5, 0)
    ] {
        var reply = ordinary
        reply["pollIntervalMs"] = .number(interval)
        reply["initialPollDelayMs"] = .number(delay)
        let parsed = try #require(LivePluginQRChallenge.parse(reply, plan: plan))
        #expect(parsed.code.pollInterval == expectedInterval)
        #expect(parsed.code.firstPollDelay == expectedDelay)
    }
    let short = try #require(qrPlan(["timeoutSeconds": .number(30)]))
    var reply = ordinary
    reply["pollIntervalMs"] = .number(90_000)
    reply["initialPollDelayMs"] = .number(90_000)
    let bounded = try #require(LivePluginQRChallenge.parse(reply, plan: short))
    #expect(bounded.code.pollInterval == 30)
    #expect(bounded.code.firstPollDelay == 30)
    #expect(LivePluginQRChallenge.parse(["challengeId": .string("test")], plan: plan) == nil)
}

@Test func qrLoginReplyIgnoresUnrepresentableExpiry() throws {
    let plan = try #require(qrPlan())
    var reply: [String: JSONValue] = ["qrContent": .string("example"), "challengeId": .string("test")]
    reply["expiresAt"] = .number(1_800_000_000_250)
    let valid = try #require(LivePluginQRChallenge.parse(reply, plan: plan))
    #expect(valid.code.expires == Date(timeIntervalSince1970: 1_800_000_000.25))
    for invalid in [Double.infinity, .nan, .greatestFiniteMagnitude, -1, 0] {
        reply["expiresAt"] = .number(invalid)
        let parsed = try #require(LivePluginQRChallenge.parse(reply, plan: plan))
        #expect(parsed.code.expires == nil)
    }
}
