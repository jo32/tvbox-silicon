import Foundation
import Testing
@testable import TVCore

@Test func noCapLeavesThePlayerVolumeAlone() {
    for level: Float in [0, 0.25, 0.5, 0.75, 1] {
        #expect(VideoVolumeCap.applied(level, cap: VideoVolumeCap.standard) == level)
    }
}

@Test func capLimitsOnlyLevelsAboveIt() {
    #expect(VideoVolumeCap.applied(1, cap: 0.5) == 0.5)
    #expect(VideoVolumeCap.applied(0.75, cap: 0.5) == 0.5)
    #expect(VideoVolumeCap.applied(0.25, cap: 0.5) == 0.25)
    #expect(VideoVolumeCap.applied(0, cap: 0.25) == 0)
}

@Test func capAndLevelAreClampedToTheValidRange() {
    #expect(VideoVolumeCap.applied(-1, cap: -2) == 0)
    #expect(VideoVolumeCap.applied(2, cap: 2) == 1)
    #expect(VideoVolumeCap.applied(.nan, cap: 0.5) == 0)
    #expect(VideoVolumeCap.applied(0.5, cap: .nan) == 0.5)
}

@Test func storedCapDefaultsToOneAndRoundTrips() {
    let suite = "VideoVolumeCapTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(VideoVolumeCap.stored(defaults) == 1)
    #expect(VideoVolumeCap.save(0.25, defaults: defaults) == 0.25)
    #expect(VideoVolumeCap.stored(defaults) == 0.25)
    #expect(VideoVolumeCap.save(4, defaults: defaults) == 1)
    #expect(VideoVolumeCap.stored(defaults) == 1)
}
