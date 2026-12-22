import Foundation
import Testing
@testable import TVCore

/// #6118: a site whose check window keeps being closed is offered a mute; the mute is per site and runs out.
/// (`closed` is mutating, so each answer is taken before `#expect`, whose argument runs in a closure.)
@Suite struct CloudflareCheckMutesTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// What `closed` answered for each of the closes, in order.
    private func offers(_ mutes: inout CloudflareCheckMutes, _ closes: [(String, TimeInterval)]) -> [Bool] {
        closes.map { mutes.closed($0.0, at: start.addingTimeInterval($0.1)) }
    }

    @Test func aSecondCloseWithinTheSpanOffersTheMute() {
        var mutes = CloudflareCheckMutes()
        // The same site under another spelling counts with it; after an offer the count starts again, so Don't Mute
        // asks again only after two more closes.
        let answers = offers(&mutes, [("www.Example.com", 0), ("example.com", 60), ("example.com", 90), ("example.com", 120)])
        #expect(answers == [false, true, false, true])
    }

    @Test func closesFarApartOrOnOtherSitesDoNotOffer() {
        var mutes = CloudflareCheckMutes()
        let answers = offers(&mutes, [
            ("a.example", 0), ("b.example", 10), ("a.example", CloudflareCheckMutes.span + 1), ("", 20), ("", 30),
        ])
        #expect(answers == [false, false, false, false, false])
    }

    @Test func aMuteHidesOnlyThatSiteUntilItRunsOut() {
        var mutes = CloudflareCheckMutes()
        mutes.mute("mirror1.example", for: 10 * 60, from: start)
        #expect(mutes.isMuted("MIRROR1.example", at: start.addingTimeInterval(60)))
        #expect(mutes.isMuted("www.mirror1.example", at: start.addingTimeInterval(9 * 60)))
        #expect(!mutes.isMuted("mirror2.example", at: start.addingTimeInterval(60)))
        #expect(!mutes.isMuted("mirror1.example", at: start.addingTimeInterval(10 * 60)))
        // While muted, closes are not counted (no window comes forward to close), so nothing is offered.
        let answers = offers(&mutes, [("mirror1.example", 60), ("mirror1.example", 61)])
        #expect(answers == [false, false])
        // Don't Mute (or nothing chosen) mutes nothing.
        mutes.mute("mirror2.example", for: 0, from: start)
        #expect(!mutes.isMuted("mirror2.example", at: start))
        #expect(CloudflareCheckMutes.durations == [600, 3600])
    }

    @Test func checkWindowsShowUnlessTurnedOff() {
        let key = CloudflareCheckWindows.key, defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.removeObject(forKey: key)
        #expect(CloudflareCheckWindows.shown)
        defaults.set(false, forKey: key)
        #expect(!CloudflareCheckWindows.shown)
        defaults.set(true, forKey: key)
        #expect(CloudflareCheckWindows.shown)
    }
}
