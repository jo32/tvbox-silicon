import Foundation
import Testing
import TVCore

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite("Certificate rescue failure handling")
struct RescueTLSFailureTests {
    /// A rescued stream whose playlist or segment host has an invalid certificate must stop the rescue.
    @Test func certificateFailureOnRescuedStreamStopsRescue() {
        let tls = NSError(domain: NSURLErrorDomain, code: -1202)
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: PlaybackRescue.trouble(tls)) == .stopAndReport)
        let nested = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: tls])
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: PlaybackRescue.trouble(nested)) == .stopAndReport)
        let proxy495 = NSError(domain: "CoreMediaErrorDomain", code: -16845,
                               userInfo: [NSLocalizedDescriptionKey: "HTTP 495: SSL Certificate Error"])
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: PlaybackRescue.trouble(proxy495)) == .stopAndReport)
    }

    @Test func nonCertificateFailuresKeepExistingRungs() {
        #expect(RescueTLSFailure.decide(rung: nil, trouble: .insecure) == .continueRungs)
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: nil) == .continueRungs)
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: .ignoredRange) == .continueRungs)
        let dropped = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        #expect(RescueTLSFailure.decide(rung: "rescue-hls", trouble: PlaybackRescue.trouble(dropped)) == .continueRungs)
    }

    @Test func refusedOriginHostIsNotRescuedAgainButOtherHostsAre() {
        let memory = RescueTLSFailureMemory()
        #expect(memory.shouldRescue(host: "RR.RXJHWL.COM"))
        memory.noteCertificateFailure(host: "rr.rxjhwl.com")
        #expect(!memory.shouldRescue(host: "RR.RXJHWL.COM"))
        #expect(memory.shouldRescue(host: "tigerstx.rxjhwl.com"))
        memory.reset()
        #expect(memory.shouldRescue(host: "rr.rxjhwl.com"))
    }

    /// Static guard against reopening the origin after a rescued stream's certificate was refused.
    @Test func playbackViewStopsCertificateRescueWithoutReopeningOrigin() throws {
        let text = try String(contentsOf: root.appending(path: "App/PlaybackView.swift"), encoding: .utf8)
        let failedStart = try #require(text.range(of: "private func rescueFailed(after failure: Error?"))
        let failedEnd = try #require(text.range(of: "\n    }\n", range: failedStart.upperBound..<text.endIndex))
        let failedBody = String(text[failedStart.upperBound..<failedEnd.lowerBound])
        let tlsStart = try #require(failedBody.range(of: "if RescueTLSFailure.decide(rung: rung, trouble: PlaybackRescue.trouble(failure)) == .stopAndReport {"))
        let tlsEnd = try #require(failedBody.range(of: "return true", range: tlsStart.upperBound..<failedBody.endIndex))
        let tlsBranch = String(failedBody[tlsStart.upperBound..<tlsEnd.lowerBound])
        #expect(tlsBranch.contains("RescueTLSFailureMemory.shared.noteCertificateFailure"))
        #expect(tlsBranch.contains("giveUp(failure, item: item, channel: channel, url: origin"))
        #expect(!tlsBranch.contains("configure(channel, url: origin"))

        let linkStart = try #require(text.range(of: "private func rescueLink(after failure: Error?"))
        let linkEnd = try #require(text.range(of: "\n    }\n", range: linkStart.upperBound..<text.endIndex))
        let linkBody = String(text[linkStart.upperBound..<linkEnd.lowerBound])
        #expect(linkBody.contains("RescueTLSFailureMemory.shared.shouldRescue(host:"))
    }
}
