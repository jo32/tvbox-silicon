import Testing
@testable import TVCore

// The speed menu's order (#11213): the speed playing in the middle, neighbours beside it.
@Suite struct PlaybackSpeedMenuTests {
    @Test func theSpeedPlayingSitsInTheMiddleWithItsNeighboursBesideIt() {
        let offered = PlaybackSpeed.menuOrder(PlaybackSpeed.speeds, playing: 1.5)
        #expect(offered.count == PlaybackSpeed.speeds.count)
        #expect(Set(offered) == Set(PlaybackSpeed.speeds))
        let middle = offered.count / 2
        #expect(offered[middle] == 1.5)
        #expect(offered[middle - 1] == 1.25)
        #expect(offered[middle + 1] == 2)
    }

    @Test func theEndsTurnRoundInsteadOfMovingToAnEnd() {
        for playing: Float in [0.25, 6] {
            let offered = PlaybackSpeed.menuOrder(PlaybackSpeed.speeds, playing: playing)
            #expect(offered[offered.count / 2] == playing)
            #expect(Set(offered) == Set(PlaybackSpeed.speeds))
        }
    }

    @Test func aSpeedTheListDoesNotOfferLeavesTheOrderAlone() {
        #expect(PlaybackSpeed.menuOrder(PlaybackSpeed.speeds, playing: 1.75) == PlaybackSpeed.speeds)
        #expect(PlaybackSpeed.menuOrder([], playing: 1) == [])
        #expect(PlaybackSpeed.menuOrder([1], playing: 1) == [1])
    }
}
