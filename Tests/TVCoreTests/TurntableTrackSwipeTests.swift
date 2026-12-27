import Testing
@testable import TVCore

@Test func turntableTrackSwipeRecognizesDeliberateHorizontalMotion() {
    #expect(TurntableTrackSwipe.direction(dx: -70, dy: 8) == .next)
    #expect(TurntableTrackSwipe.direction(dx: 70, dy: -8) == .previous)
    #expect(TurntableTrackSwipe.direction(dx: 48, dy: 32) == .previous)
}

@Test func turntableTrackSwipeIgnoresTapsAndAmbiguousMotion() {
    #expect(TurntableTrackSwipe.direction(dx: 0, dy: 0) == nil)
    #expect(TurntableTrackSwipe.direction(dx: -47, dy: 0) == nil)
    #expect(TurntableTrackSwipe.direction(dx: 10, dy: -80) == nil)
    #expect(TurntableTrackSwipe.direction(dx: 60, dy: 55) == nil)
    #expect(TurntableTrackSwipe.direction(dx: .infinity, dy: 0) == nil)
    #expect(TurntableTrackSwipe.direction(dx: 60, dy: .nan) == nil)
}

@Test func turntableOrbitPitchFollowsTheFinger() {
    // #10299: dragging down tips the view down over the deck; dragging up tips it back.
    #expect(TurntableOrbit.pitch(dragY: 40, degreesPerPoint: 0.5) == 10)
    #expect(TurntableOrbit.pitch(dragY: -40, degreesPerPoint: 0.5) == -10)
    #expect(TurntableOrbit.pitch(dragY: 0, degreesPerPoint: 0.5) == 0)
}
