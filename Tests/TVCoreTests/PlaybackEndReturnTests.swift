import Foundation
import Testing
@testable import TVCore

@Test func returnToVideoPageAtEndIsOffUntilTurnedOn() throws {
    let suite = "PlaybackEndReturnTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // iPhone, iPad and the Mac keep stopping on the finished picture until the viewer turns it on (#1827).
    #expect(PlaybackEndReturn.standard == false)
    #expect(PlaybackEndReturn.isOn(defaults) == false)
    defaults.set(true, forKey: PlaybackEndReturn.key)
    #expect(PlaybackEndReturn.isOn(defaults))
    defaults.set(false, forKey: PlaybackEndReturn.key)
    #expect(PlaybackEndReturn.isOn(defaults) == false)
    // The key is the one Settings and backups use.
    #expect(PlaybackEndReturn.key == "player.returnsToPageAtEnd")
}

@Test func returnToVideoPageAtEndLeavesOnlyAnEpisodeOfItsPageThatStillPlays() {
    // Apple TV, or the switch on: an episode of the page it plays from, still in the player, not live.
    #expect(PlaybackEndReturn.leaves(returnsAtEnd: true, live: false, stillPlaying: true, episodeOfPage: true))
    // The switch off on iPhone, iPad and the Mac: the player stays, as before.
    #expect(!PlaybackEndReturn.leaves(returnsAtEnd: false, live: false, stillPlaying: true, episodeOfPage: true))
    // A live channel has no end to return from, and without a session it counts as live.
    #expect(!PlaybackEndReturn.leaves(returnsAtEnd: true, live: true, stillPlaying: true, episodeOfPage: true))
    #expect(!PlaybackEndReturn.leaves(returnsAtEnd: true, live: nil, stillPlaying: true, episodeOfPage: true))
    // The viewer opened something else meanwhile: that one isn't closed.
    #expect(!PlaybackEndReturn.leaves(returnsAtEnd: true, live: false, stillPlaying: false, episodeOfPage: true))
    // A video played without a page to go back to stays.
    #expect(!PlaybackEndReturn.leaves(returnsAtEnd: true, live: false, stillPlaying: true, episodeOfPage: false))
}

@Test func returnToVideoPageAtEndClosesThePlayerOnlyWhenNothingFollows() {
    let leaves = PlaybackEndReturn.leaves(returnsAtEnd: true, live: false, stillPlaying: true, episodeOfPage: true)
    // The last episode or a film ended with Auto-play Next on: back to the video's page.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: leaves) == .exit)
    // Something still follows: it plays, the switch changes nothing.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: leaves) == .nextEpisode)
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: leaves) == .nextFile)
    // Auto-play Next off: the player stays, as on Apple TV.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: false, leavesAtEnd: leaves) == .stay)
    // A video playlist played in order (#6024): its next entry plays, and its end returns as a last episode does.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: leaves,
                                 playlist: .finished) == .exit)
    // The switch off: the last episode stays on its picture, as these players always did.
    let stays = PlaybackEndReturn.leaves(returnsAtEnd: false, live: false, stillPlaying: true, episodeOfPage: true)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: stays) == .stay)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: stays,
                                 playlist: .finished) == .stay)
}

@Test func returnToVideoPageAtEndIsLocalized() {
    // Settings shows its title and note in every language the app has.
    for language in L10n.supportedLanguages {
        let title = L10n.text("Return to Video Page at End", language: language)
        #expect(!title.isEmpty)
        if language != "en" { #expect(title != "Return to Video Page at End") }
    }
    #expect(!PlaybackEndReturn.note.isEmpty)
}
