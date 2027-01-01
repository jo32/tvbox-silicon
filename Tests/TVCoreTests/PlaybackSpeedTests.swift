import Testing
@testable import TVCore

@Test func speedMenusKeepTheirOrderWithThePlayingSpeedAmongThem() {
    // The menus show these lists as they stand, so a pick stays where it was, between its neighbours (#11213).
    #expect(PlaybackSpeed.speeds == PlaybackSpeed.speeds.sorted())
    #expect(PlaybackSpeed.fineSpeeds == PlaybackSpeed.fineSpeeds.sorted())
    let offered = FineSpeedSlider.menuSpeeds(playing: 1.3)
    #expect(offered == offered.sorted())
    #expect(offered.firstIndex(of: 1.3) == offered.firstIndex(of: 1.25).map { $0 + 1 })
    #expect(FineSpeedSlider.menuSpeeds(playing: 1.5) == PlaybackSpeed.speeds)
}
