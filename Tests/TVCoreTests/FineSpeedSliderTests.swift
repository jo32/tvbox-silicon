import Foundation
import Testing
@testable import TVCore

@Test func fineSpeedSliderStopsAreTheFineMenusTenths() {
    // Every stop is one of the fine menu's floats exactly, so a speed set on the slider is kept as valid.
    #expect(FineSpeedSlider.stops.count == 16)
    #expect(FineSpeedSlider.stops.first == 0.5)
    #expect(FineSpeedSlider.stops.last == 2)
    for stop in FineSpeedSlider.stops {
        #expect(PlaybackSpeed.fineSpeeds.contains(stop))
    }
    #expect(FineSpeedSlider.lowest == 0.5)
    #expect(FineSpeedSlider.highest == 2)
}

@Test func fineSpeedSliderPlacesSpeedsAlongItsLength() {
    #expect(FineSpeedSlider.fraction(for: 0.5) == 0)
    #expect(FineSpeedSlider.fraction(for: 2) == 1)
    #expect(abs(FineSpeedSlider.fraction(for: 1) - 1.0 / 3) < 0.0001)
    #expect(abs(FineSpeedSlider.fraction(for: 1.25) - 0.5) < 0.0001)
    // Off the slider: the nearer end.
    #expect(FineSpeedSlider.fraction(for: 0.25) == 0)
    #expect(FineSpeedSlider.fraction(for: 4) == 1)
    #expect(FineSpeedSlider.fraction(for: -3) == 0)
    // Not a number: where normal speed sits.
    #expect(FineSpeedSlider.fraction(for: .nan) == FineSpeedSlider.fraction(for: 1))
    #expect(FineSpeedSlider.fraction(for: .infinity) == FineSpeedSlider.fraction(for: 1))
}

@Test func fineSpeedSliderSnapsToTheNearestTenth() {
    #expect(FineSpeedSlider.speed(at: 0) == 0.5)
    #expect(FineSpeedSlider.speed(at: 1) == 2)
    #expect(FineSpeedSlider.speed(at: 0.5) == 1.3) // 12.5 tenths past 0.5× rounds away from zero
    #expect(FineSpeedSlider.speed(at: 0.49) == 1.2)
    #expect(FineSpeedSlider.speed(at: -0.4) == 0.5)
    #expect(FineSpeedSlider.speed(at: 7) == 2)
    #expect(FineSpeedSlider.speed(at: .nan) == 0.5)
    // A round trip lands on the same stop.
    for stop in FineSpeedSlider.stops {
        #expect(FineSpeedSlider.speed(at: FineSpeedSlider.fraction(for: stop)) == stop)
    }
}

@Test func fineSpeedSliderDragUpIsFaster() {
    let length = 150.0
    // Up the whole height from the bottom: the top.
    #expect(FineSpeedSlider.speed(from: 0.5, moved: -length, length: length) == 2)
    // Down the whole height from 1×: the bottom, no further.
    #expect(FineSpeedSlider.speed(from: 1, moved: length, length: length) == 0.5)
    // One step is a fifteenth of the height.
    #expect(FineSpeedSlider.speed(from: 1, moved: -length / 15, length: length) == 1.1)
    #expect(FineSpeedSlider.speed(from: 1, moved: length / 15, length: length) == 0.9)
    // Less than half a step stays put.
    #expect(FineSpeedSlider.speed(from: 1, moved: -length / 40, length: length) == 1)
    // No movement, or a slider with no height: the start, on the slider.
    #expect(FineSpeedSlider.speed(from: 1.5, moved: 0, length: length) == 1.5)
    #expect(FineSpeedSlider.speed(from: 1.5, moved: -40, length: 0) == 1.5)
    #expect(FineSpeedSlider.speed(from: 1.5, moved: .nan, length: length) == 1.5)
    #expect(FineSpeedSlider.speed(from: 1.5, moved: -40, length: .infinity) == 1.5)
    // A start off the slider drags from its nearer end.
    #expect(FineSpeedSlider.speed(from: 3, moved: 0, length: length) == 2)
    #expect(FineSpeedSlider.speed(from: 0.25, moved: -length / 15, length: length) == 0.6)
}

@Test func fineSpeedSliderStepsOneTenthForVoiceOver() {
    #expect(FineSpeedSlider.step(from: 1, faster: true) == 1.1)
    #expect(FineSpeedSlider.step(from: 1, faster: false) == 0.9)
    #expect(FineSpeedSlider.step(from: 1.25, faster: true) == 1.3)
    #expect(FineSpeedSlider.step(from: 1.25, faster: false) == 1.2)
    // The ends.
    #expect(FineSpeedSlider.step(from: 2, faster: true) == nil)
    #expect(FineSpeedSlider.step(from: 0.5, faster: false) == nil)
    // Off the slider: onto its nearer end, never further out.
    #expect(FineSpeedSlider.step(from: 0.25, faster: true) == 0.5)
    #expect(FineSpeedSlider.step(from: 0.25, faster: false) == nil)
    #expect(FineSpeedSlider.step(from: 3, faster: false) == 2)
    #expect(FineSpeedSlider.step(from: 3, faster: true) == nil)
    #expect(FineSpeedSlider.step(from: .nan, faster: true) == nil)
}

@Test func fineSpeedSliderMenuKeepsTheUsualSpeedsAndThePlayingOne() {
    // A usual speed: the usual menu, nothing added.
    #expect(FineSpeedSlider.menuSpeeds(playing: 1) == PlaybackSpeed.speeds)
    #expect(FineSpeedSlider.menuSpeeds(playing: 4) == PlaybackSpeed.speeds)
    // A 0.1× step: added in its place, so it can be seen and picked again.
    let menu = FineSpeedSlider.menuSpeeds(playing: 1.3)
    #expect(menu.count == PlaybackSpeed.speeds.count + 1)
    #expect(menu == menu.sorted())
    #expect(menu.contains(1.3))
    // Not a speed any menu offers: not added.
    #expect(FineSpeedSlider.menuSpeeds(playing: 1.33) == PlaybackSpeed.speeds)
    #expect(FineSpeedSlider.menuSpeeds(playing: .nan) == PlaybackSpeed.speeds)
}

@Test func fineSpeedSliderSpeedsAreKeptByThePlaybackSpeedRules() throws {
    let suite = "fine-speed-slider-tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: PlaybackSpeed.fineControlKey)
    for stop in FineSpeedSlider.stops {
        #expect(PlaybackSpeed.isValid(stop, defaults: defaults))
    }
    let dragged = FineSpeedSlider.speed(from: 1, moved: -30, length: 150)
    PlaybackSpeed.save(dragged, defaults: defaults)
    #expect(PlaybackSpeed.load(defaults: defaults) == dragged)
    // The slider never goes past 2×, the most an item that can't fast-forward plays.
    #expect(FineSpeedSlider.highest <= PlaybackSpeed.withoutFastForward)
}
