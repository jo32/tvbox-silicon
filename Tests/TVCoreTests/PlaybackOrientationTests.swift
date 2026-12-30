import Foundation
import Testing
@testable import TVCore

@Test func playbackOrientationDefaultsToFollowingThePhone() {
    #expect(PlaybackOrientation.standard == .follow)
    #expect(PlaybackOrientation.follow.startLandscape == nil)
    #expect(PlaybackOrientation.landscape.startLandscape == true)
    #expect(PlaybackOrientation.portrait.startLandscape == false)
    let defaults = UserDefaults(suiteName: "PlaybackOrientationTests")!
    defaults.removeObject(forKey: PlaybackOrientation.key)
    #expect(PlaybackOrientation.current(defaults: defaults) == .follow)
    defaults.set("landscape", forKey: PlaybackOrientation.key)
    #expect(PlaybackOrientation.current(defaults: defaults) == .landscape)
    defaults.set("sideways", forKey: PlaybackOrientation.key)
    #expect(PlaybackOrientation.current(defaults: defaults) == .follow)
}
