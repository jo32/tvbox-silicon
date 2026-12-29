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
        let claimed1 = claim(&fallback)
        #expect(claimed1)
        #expect(fallback.tried)
        let claimed2 = claim(&fallback)
        #expect(!claimed2)
    }

    @Test func nonAutomaticDoesNotClaim() {
        var fallback = SilentStallMPVFallback()
        let claimed3 = claim(&fallback, automatic: false)
        #expect(!claimed3)
        #expect(!fallback.tried)
    }

    @Test func mpvDisabledDoesNotClaim() {
        var fallback = SilentStallMPVFallback()
        let claimed4 = claim(&fallback, mpvEnabled: false)
        #expect(!claimed4)
        #expect(!fallback.tried)
    }

    @Test func liveDownloadReplayAndDirectLinksDoNotClaim() {
        var fallback = SilentStallMPVFallback()
        let claimed5 = claim(&fallback, isLive: true)
        #expect(!claimed5)
        let claimed6 = claim(&fallback, savedDownload: true)
        #expect(!claimed6)
        let claimed7 = claim(&fallback, hasReplay: true)
        #expect(!claimed7)
        let claimed8 = claim(&fallback, isRelay: false)
        #expect(!claimed8)
        #expect(!fallback.tried)
    }

    @Test func newPlaybackStartsAgain() {
        var fallback = SilentStallMPVFallback()
        let claimed9 = claim(&fallback)
        #expect(claimed9)
        fallback.reset()
        #expect(!fallback.tried)
        let claimed10 = claim(&fallback)
        #expect(claimed10)
    }
}
