import Foundation
import Testing
@testable import TVCore

/// #6118: a site whose check window keeps being closed is offered a mute; the mute is per site and runs out.
@Suite struct CloudflareCheckMutesTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSecondCloseWithinTheSpanOffersTheMute() {
        var mutes = CloudflareCheckMutes()
        #expect(!mutes.closed("www.Example.com", at: start))
        // The same site under another spelling counts with it.
        #expect(mutes.closed("example.com", at: start.addingTimeInterval(60)))
        // The count starts again after an offer: Don't Mute asks again only after two more closes.
        #expect(!mutes.closed("example.com", at: start.addingTimeInterval(90)))
        #expect(mutes.closed("example.com", at: start.addingTimeInterval(120)))
    }

    @Test func closesFarApartOrOnOtherSitesDoNotOffer() {
        var mutes = CloudflareCheckMutes()
        #expect(!mutes.closed("a.example", at: start))
        #expect(!mutes.closed("b.example", at: start.addingTimeInterval(10)))
        #expect(!mutes.closed("a.example", at: start.addingTimeInterval(CloudflareCheckMutes.span + 1)))
        #expect(!mutes.closed("", at: start))
        #expect(!mutes.closed("", at: start))
    }

    @Test func aMuteHidesOnlyThatSiteUntilItRunsOut() {
        var mutes = CloudflareCheckMutes()
        mutes.mute("mirror1.example", for: 10 * 60, from: start)
        #expect(mutes.isMuted("MIRROR1.example", at: start.addingTimeInterval(60)))
        #expect(mutes.isMuted("www.mirror1.example", at: start.addingTimeInterval(9 * 60)))
        #expect(!mutes.isMuted("mirror2.example", at: start.addingTimeInterval(60)))
        #expect(!mutes.isMuted("mirror1.example", at: start.addingTimeInterval(10 * 60)))
        // While muted, closes are not counted (no window comes forward to close), so nothing is offered.
        #expect(!mutes.closed("mirror1.example", at: start.addingTimeInterval(60)))
        #expect(!mutes.closed("mirror1.example", at: start.addingTimeInterval(61)))
        // Don't Mute (or nothing chosen) mutes nothing.
        mutes.mute("mirror2.example", for: 0, from: start)
        #expect(!mutes.isMuted("mirror2.example", at: start))
        #expect(CloudflareCheckMutes.durations == [600, 3600])
    }
}
