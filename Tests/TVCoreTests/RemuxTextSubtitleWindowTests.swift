import Testing
@testable import TVCore

struct RemuxTextSubtitleWindowTests {
    private func track() -> RemuxTextSubtitleTrack {
        RemuxTextSubtitleTrack(name: "Fixture", position: 2,
            read: { time in [String(time)] },
            window: { from, to in [.init(start: from, end: to, text: "fixture")] })
    }

    @Test func textLookupsRejectNegativeTimeAndForwardNonnegativeTime() {
        let subtitle = track()
        #expect(subtitle.name == "Fixture" && subtitle.position == 2)
        #expect(subtitle.texts(at: -1).isEmpty)
        #expect(subtitle.texts(at: Int64.min).isEmpty)
        #expect(subtitle.texts(at: 0) == ["0"])
        #expect(subtitle.texts(at: 123) == ["123"])
        #expect(subtitle.texts(at: Int64.max) == [String(Int64.max)])
    }

    @Test func windowsClampStartToZeroAndRejectEmptyOrReversedBounds() {
        let subtitle = track()
        #expect(subtitle.cues(from: -100, to: 10) == [.init(start: 0, end: 10, text: "fixture")])
        #expect(subtitle.cues(from: Int64.min, to: Int64.max) == [.init(start: 0, end: Int64.max, text: "fixture")])
        #expect(subtitle.cues(from: 10, to: 20) == [.init(start: 10, end: 20, text: "fixture")])
        #expect(subtitle.cues(from: -100, to: -1).isEmpty)
        #expect(subtitle.cues(from: -100, to: 0).isEmpty)
        #expect(subtitle.cues(from: 10, to: 10).isEmpty)
        #expect(subtitle.cues(from: 20, to: 10).isEmpty)
        #expect(subtitle.cues(from: Int64.max, to: Int64.min).isEmpty)
    }

    @Test func legacyTrackWithoutAWindowReturnsNoCues() {
        let subtitle = RemuxTextSubtitleTrack(name: "Fixture", position: 0, read: { _ in ["fixture"] })
        #expect(subtitle.texts(at: 10) == ["fixture"])
        #expect(subtitle.cues(from: 0, to: 100).isEmpty)
    }
}
