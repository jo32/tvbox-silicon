import Testing
@testable import TVCore

struct SilentStallMPVFallbackTests {
    private func claim(
        _ fallback: inout SilentStallMPVFallback,
        automatic: Bool = true,
        mpvEnabled: Bool = true,
        isLive: Bool = false,
        savedDownload: Bool = false,
        hasReplay: Bool = false,
        isRelay: Bool = true
    ) -> Bool {
        fallback.claim(automatic: automatic, mpvEnabled: mpvEnabled, isLive: isLive,
                       savedDownload: savedDownload, hasReplay: hasReplay, isRelay: isRelay)
    }

    @Test func automaticRelayClaimsOnce() {
        var fallback = SilentStallMPVFallback()
        #expect(claim(&fallback))
        #expect(fallback.tried)
        #expect(!claim(&fallback))
    }

    @Test func nonAutomaticDoesNotClaim() {
        var fallback = SilentStallMPVFallback()
        #expect(!claim(&fallback, automatic: false))
        #expect(!fallback.tried)
    }

    @Test func mpvDisabledDoesNotClaim() {
        var fallback = SilentStallMPVFallback()
        #expect(!claim(&fallback, mpvEnabled: false))
        #expect(!fallback.tried)
    }

    @Test func liveDownloadReplayAndDirectLinksDoNotClaim() {
        var fallback = SilentStallMPVFallback()
        #expect(!claim(&fallback, isLive: true))
        #expect(!claim(&fallback, savedDownload: true))
        #expect(!claim(&fallback, hasReplay: true))
        #expect(!claim(&fallback, isRelay: false))
        #expect(!fallback.tried)
    }

    @Test func newPlaybackStartsAgain() {
        var fallback = SilentStallMPVFallback()
        #expect(claim(&fallback))
        fallback.reset()
        #expect(!fallback.tried)
        #expect(claim(&fallback))
    }
}
