import Foundation
import Testing

/// Casting a playing video to a TV, an AirPlay receiver or another Yingxia must keep the viewer's place even
/// when AVPlayer's current time momentarily reads 0 during an engine or route change (#10608).
@Suite struct CastResumeTests {
    @Test func prefersCurrentPositionWhenKnown() {
        #expect(CastResume.position(live: false, current: 357, fallbacks: [120, nil]) == 357)
    }

    @Test func fallsBackWhenCurrentIsZeroOrNonFinite() {
        #expect(CastResume.position(live: false, current: 0, fallbacks: [nil, 357, 120]) == 357)
        #expect(CastResume.position(live: false, current: .nan, fallbacks: [120, 357]) == 120)
        #expect(CastResume.position(live: false, current: -3, fallbacks: [nil, 0, 42]) == 42)
        #expect(CastResume.position(live: false, current: 0, fallbacks: [nil, 0]) == nil)
    }

    @Test func liveStreamsHaveNoResumePosition() {
        #expect(CastResume.position(live: true, current: 357, fallbacks: [357]) == nil)
    }

    @Test func needsSeekOnlyWhenRendererIsBehind() {
        #expect(CastResume.needsSeek(renderer: 0, resumeAt: 357))
        #expect(CastResume.needsSeek(renderer: 350, resumeAt: 357))
        #expect(!CastResume.needsSeek(renderer: 353, resumeAt: 357))
        #expect(!CastResume.needsSeek(renderer: 0, resumeAt: 0))
        #expect(!CastResume.needsSeek(renderer: 0, resumeAt: 1))
    }

    @Test func castPathsUseTheSharedResumePosition() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let playOn = try String(contentsOf: root.appending(path: "App/PlayOn.swift"), encoding: .utf8)
        #expect(playOn.components(separatedBy: "session.castPosition").count - 1 == 2)
        let playback = try String(contentsOf: root.appending(path: "App/PlaybackView.swift"), encoding: .utf8)
        #expect(playback.contains("var castPosition: Double?"))
        #expect(playback.contains("let resumeAt = castPosition"))
        let dlna = try String(contentsOf: root.appending(path: "App/DLNACast.swift"), encoding: .utf8)
        #expect(dlna.contains("CastResume.needsSeek"))
    }
}
