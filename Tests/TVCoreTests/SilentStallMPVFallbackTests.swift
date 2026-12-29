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

    @Test func incompleteOperationMatchesDirectAndWrapped() {
        let coreMedia = NSError(domain: "CoreMediaErrorDomain", code: -16170, userInfo: nil)
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                              userInfo: [NSUnderlyingErrorKey: coreMedia])
        let osStatus = NSError(domain: NSOSStatusErrorDomain, code: -16170, userInfo: nil)
        let otherCode = NSError(domain: "CoreMediaErrorDomain", code: -11829, userInfo: nil)
        let otherDomain = NSError(domain: NSURLErrorDomain, code: -16170, userInfo: nil)
        #expect(SilentStallMPVFallback.incompleteOperation(coreMedia))
        #expect(SilentStallMPVFallback.incompleteOperation(wrapped))
        #expect(SilentStallMPVFallback.incompleteOperation(osStatus))
        #expect(!SilentStallMPVFallback.incompleteOperation(otherCode))
        #expect(!SilentStallMPVFallback.incompleteOperation(otherDomain))
        #expect(!SilentStallMPVFallback.incompleteOperation(nil))
    }

    @Test func coreMediaFailureClaimsOnceAndRespectsGuards() {
        var fallback = SilentStallMPVFallback()
        let claimed1 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: false,
                                                      savedDownload: false, hasReplay: false)
        #expect(claimed1)
        #expect(fallback.tried)
        let claimed2 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: false,
                                                      savedDownload: false, hasReplay: false)
        #expect(!claimed2)
        let claimed3 = claim(&fallback)
        #expect(!claimed3)
        fallback.reset()
        let claimed4 = fallback.claimCoreMediaFailure(automatic: false, mpvEnabled: true, isLive: false,
                                                      savedDownload: false, hasReplay: false)
        #expect(!claimed4)
        let claimed5 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: false, isLive: false,
                                                      savedDownload: false, hasReplay: false)
        #expect(!claimed5)
        let claimed6 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: true,
                                                      savedDownload: false, hasReplay: false)
        #expect(!claimed6)
        let claimed7 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: false,
                                                      savedDownload: true, hasReplay: false)
        #expect(!claimed7)
        let claimed8 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: false,
                                                      savedDownload: false, hasReplay: true)
        #expect(!claimed8)
        #expect(!fallback.tried)
        let claimed9 = fallback.claimCoreMediaFailure(automatic: true, mpvEnabled: true, isLive: false,
                                                      savedDownload: false, hasReplay: false)
        #expect(claimed9)
    }
}
