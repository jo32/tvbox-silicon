import Foundation
import Testing
@testable import TVCore

struct LinkRenewalTests {
    /// #11848: a long Bilibili video stopped with the expired-link card, Try Again played on, and a
    /// while later it stopped again. The source answers the same signed address throughout its
    /// validity, so the renewal is that address: opened again from where it stopped, as Try Again
    /// does, instead of being discarded for not being a playlist.
    @Test func sameLinkReopensOnceItHasPlayed() {
        let playing = URL(string: "https://cdn.example.com/video.mp4?deadline=1")!
        let fresh = URL(string: "https://cdn.example.com/video.mp4?deadline=2")!
        #expect(LinkRenewal.reopens(renewed: playing, playing: playing, position: 5_386))
        #expect(LinkRenewal.reopens(renewed: fresh, playing: playing, position: 0))
        // At the start the same address would only be refused again; no address never opens.
        #expect(!LinkRenewal.reopens(renewed: playing, playing: playing, position: 0))
        #expect(!LinkRenewal.reopens(renewed: nil, playing: playing, position: 5_386))
    }
}
