import Foundation
import Testing
import TVCore

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let t0 = Date(timeIntervalSince1970: 1_000_000)

@Suite("Picture in Picture start failure policy")
struct PiPStartFailurePolicyTests {
    /// AVKit calls the failure delegate twice within ~21 microseconds for one refusal (#P1).
    @Test func duplicateCallbackWithinMicrosecondsIsLoggedOnce() {
        var policy = PiPStartFailurePolicy()
        let detail = "error=PGPegasusErrorDomain -1003"
        #expect(policy.recordFailure(detail, now: t0))
        #expect(!policy.recordFailure(detail, now: t0.addingTimeInterval(0.000021)))
        #expect(!policy.allowsAutomaticStart(now: t0.addingTimeInterval(0.7)))
    }

    @Test func cooldownSuppressesEveryCallbackAndExpiresOnItsOwn() {
        var policy = PiPStartFailurePolicy(dedupeInterval: 5, cooldown: 2)
        #expect(policy.recordFailure("error=A", now: t0))
        #expect(!policy.recordFailure("error=B", now: t0.addingTimeInterval(1)))
        #expect(!policy.allowsAutomaticStart(now: t0.addingTimeInterval(1.999)))
        #expect(policy.allowsAutomaticStart(now: t0.addingTimeInterval(2)))
        #expect(!policy.recordFailure("error=A", now: t0.addingTimeInterval(3)))
        #expect(policy.recordFailure("error=A", now: t0.addingTimeInterval(5)))
    }

    @Test func explicitRetryOrSuccessClearsCooldown() {
        var policy = PiPStartFailurePolicy()
        #expect(policy.recordFailure("error=A", now: t0))
        #expect(!policy.allowsAutomaticStart(now: t0.addingTimeInterval(1)))
        policy.reset()
        #expect(policy.allowsAutomaticStart(now: t0.addingTimeInterval(1)))
        #expect(policy.recordFailure("error=A", now: t0.addingTimeInterval(1)))
    }

    @Test func sharedGateDeduplicatesAcrossCallbacks() {
        let gate = PiPStartFailureGate()
        let detail = "error=PGPegasusErrorDomain -1003"
        #expect(gate.recordFailure(detail, now: t0))
        #expect(!gate.recordFailure(detail, now: t0.addingTimeInterval(0.000021)))
        #expect(!gate.allowsAutomaticStart(now: t0.addingTimeInterval(0.7)))
        gate.reset()
        #expect(gate.allowsAutomaticStart(now: t0.addingTimeInterval(1)))
        #expect(gate.recordFailure(detail, now: t0.addingTimeInterval(1)))
    }

    /// Static guard against reintroducing the reinstall-on-failure retry loop in `App/MobilePlayer.swift`.
    @Test func mobilePlayerDoesNotReinstallAfterAFailure() throws {
        let text = try String(contentsOf: root.appending(path: "App/MobilePlayer.swift"), encoding: .utf8)
        let failureStart = try #require(text.range(of: "failedToStartPictureInPictureWithError error: Error)"))
        let failureEnd = try #require(text.range(of: "\n    }\n", range: failureStart.upperBound..<text.endIndex))
        let failureBody = String(text[failureStart.upperBound..<failureEnd.lowerBound])
        #expect(failureBody.contains("PiPStartFailureGate.shared.recordFailure(detail)"))
        #expect(!failureBody.contains("install()"))
        #expect(!failureBody.contains("lastFailure"))

        let installStart = try #require(text.range(of: "private func install() {"))
        let installBody = String(text[installStart.upperBound..<text.index(installStart.upperBound, offsetBy: 400)])
        #expect(installBody.contains("PiPStartFailureGate.shared.allowsAutomaticStart()"))
    }
}
