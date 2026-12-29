import Foundation
import Testing
@testable import TVCore

@Test func aTapWaitsBeforeTogglingControlsAndTwoOnASideSkip() {
    var taps = PictureTaps()
    #expect(taps.tap(at: 0, in: .forward) == .wait)
    #expect(taps.tap(at: 0.2, in: .forward) == .skip(seconds: 10, total: 10, first: true))
    // The second tap cancelled the pending single tap, so settling does nothing.
    #expect(taps.settle() == false)
    // Each further tap soon after skips 10 more without waiting.
    #expect(taps.tap(at: 0.8, in: .forward) == .skip(seconds: 10, total: 20, first: false))
    #expect(taps.tap(at: 1.4, in: .forward) == .skip(seconds: 10, total: 30, first: false))
    // Too late: a plain tap again.
    #expect(taps.tap(at: 2.2, in: .forward) == .wait)
    #expect(taps.tap(at: 2.4, in: .back) == .wait)
    #expect(taps.tap(at: 2.6, in: .back) == .skip(seconds: -10, total: 10, first: true))
    // The other side ends the run.
    #expect(taps.tap(at: 2.8, in: .forward) == .wait)
    #expect(taps.tap(at: 3.5, in: .forward) == .wait)
    #expect(taps.tap(at: 3.9, in: .forward) == .wait)
    #expect(taps.settle() == true)
    #expect(taps.settle() == false)
}

@Test func twoTapsInTheMiddlePlayOrPauseOnceWithoutTogglingControls() {
    var taps = PictureTaps()
    #expect(taps.tap(at: 0, in: .middle) == .wait)
    #expect(taps.tap(at: 0.25, in: .middle) == .togglePlayback)
    #expect(taps.settle() == false)
    #expect(taps.tap(at: 0.4, in: .middle) == .wait)
    #expect(taps.tap(at: 0.6, in: .middle) == .togglePlayback)
    // A side tap and then a middle one are two single taps.
    #expect(taps.tap(at: 5, in: .back) == .wait)
    #expect(taps.tap(at: 5.1, in: .middle) == .wait)
    #expect(taps.settle() == true)
    // Once a single tap has settled, the next tap starts fresh rather than pairing with it.
    #expect(taps.tap(at: 5.2, in: .middle) == .wait)
    taps.cancel()
    #expect(taps.settle() == false)
    #expect(taps.tap(at: 5.3, in: .middle) == .wait)
}

@Test func pictureZonesAreThirdsWhenThereIsATimeline() {
    #expect(PictureTaps.zone(x: 10, width: 900, seekable: true) == .back)
    #expect(PictureTaps.zone(x: 450, width: 900, seekable: true) == .middle)
    #expect(PictureTaps.zone(x: 890, width: 900, seekable: true) == .forward)
    #expect(PictureTaps.zone(x: 890, width: 900, seekable: false) == .middle)
    #expect(PictureTaps.zone(x: 10, width: 0, seekable: true) == .middle)
}

@Test func slidingAcrossThePictureMovesUpToThreeMinutes() {
    #expect(PictureSeek.target(from: 600, moved: 450, width: 900, duration: 2700) == 690)
    #expect(PictureSeek.target(from: 600, moved: -900, width: 900, duration: 2700) == 420)
    // A short video: the width is the whole video.
    #expect(PictureSeek.target(from: 30, moved: 450, width: 900, duration: 120) == 90)
    #expect(PictureSeek.target(from: 30, moved: -900, width: 900, duration: 120) == 0)
    #expect(PictureSeek.target(from: 100, moved: 900, width: 900, duration: 120) == 120)
    #expect(PictureSeek.target(from: 100, moved: .nan, width: 900, duration: 120) == 100)
    #expect(PictureSeek.target(from: 100, moved: 10, width: 0, duration: 120) == 100)
}

@Test func aFastSwipeStretchesTheSeekSpanAndASlowOneKeepsIt() {
    // Slow and still: the three-minute span, as before.
    #expect(PictureSeek.span(for: 0) == 180)
    #expect(PictureSeek.span(for: 300) == 180)
    #expect(PictureSeek.span(for: -300) == 180)
    // Twice as fast as the stretch point: twice the span.
    #expect(PictureSeek.span(for: 1200) == 360)
    // A full-width fast swipe crosses six minutes of a 45-minute video.
    #expect(PictureSeek.target(from: 600, moved: 900, width: 900, duration: 2700, span: PictureSeek.span(for: 1200)) == 960)
    #expect(PictureSeek.secondsPerPoint(width: 900, duration: 2700, span: PictureSeek.span(for: 1200)) == 0.4)
}

@Test func aChosenSwipeSpanKeepsAccelerationAndClampsToTheVideo() {
    #expect(PictureSeek.spanChoices == [60, 180, 300, 600])
    #expect(PictureSeek.normalizedSpan(0) == 180)
    #expect(PictureSeek.normalizedSpan(.nan) == 180)
    #expect(PictureSeek.normalizedSpan(999) == 180)
    #expect(PictureSeek.span(for: 300, base: 60) == 60)
    #expect(PictureSeek.span(for: -1200, base: 300) == 600)
    #expect(PictureSeek.span(for: .nan, base: 600) == 600)
    #expect(PictureSeek.span(for: 1200, base: 999) == 360)
    let span = PictureSeek.span(for: 0, base: 600)
    #expect(PictureSeek.target(from: 600, moved: 450, width: 900, duration: 2700, span: span) == 900)
    #expect(PictureSeek.target(from: 30, moved: -900, width: 900, duration: 120, span: span) == 0)
    #expect(PictureSeek.secondsPerPoint(width: 600, duration: 120, span: span) == 0.2)
}

@Test func slidingUpOrDownSetsALevelAwayFromTheEdges() {
    #expect(PictureLevel.value(from: 0.5, moved: -300, height: 800) == 1)
    #expect(PictureLevel.value(from: 0.5, moved: 150, height: 800) == 0.25)
    #expect(PictureLevel.value(from: 0.2, moved: 600, height: 800) == 0)
    #expect(PictureLevel.value(from: 0.4, moved: .nan, height: 800) == 0.4)
    #expect(PictureLevel.value(from: 0.4, moved: 10, height: 0) == 0.4)
    #expect(!PictureLevel.slides(fromY: 20, height: 800))
    #expect(PictureLevel.slides(fromY: 400, height: 800))
    #expect(!PictureLevel.slides(fromY: 780, height: 800))
}

@Test func doubleTapsSkipTheChosenInterval() {
    var taps = PictureTaps()
    #expect(taps.tap(at: 0, in: .back, step: 30) == .wait)
    #expect(taps.tap(at: 0.2, in: .back, step: 30) == .skip(seconds: -30, total: 30, first: true))
    #expect(taps.tap(at: 0.7, in: .back, step: 30) == .skip(seconds: -30, total: 60, first: false))
    // The skip buttons' symbols exist for each choice; anything else stored skips 10 seconds.
    #expect(SkipInterval.seconds(45) == 45)
    #expect(SkipInterval.seconds(7) == 10)
    #expect(SkipInterval.symbol(forward: true, seconds: 5) == "goforward.5")
    #expect(SkipInterval.symbol(forward: false, seconds: 0) == "gobackward.10")
}

@Test func aDoubleTapPlaysOrPausesUnlessSkippingIsTurnedOn() {
    // Play or pause as it starts (#1745): with no side to skip on, two taps anywhere are two in the middle.
    let name = "double-tap-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(PictureDoubleTap.action(nil, defaults) == .playPause)
    var taps = PictureTaps()
    let side = PictureTaps.zone(x: 10, width: 300, seekable: PictureDoubleTap.action(nil, defaults) == .seek)
    #expect(taps.tap(at: 0, in: side) == .wait)
    #expect(taps.tap(at: 0.2, in: side) == .togglePlayback)
    #expect(taps.settle() == false)
}

@Test func theDoubleTapChoiceKeepsTheOldSwitchAndFallsBackWhereItCant() {
    let name = "double-tap-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    // Double-Tap to Skip, turned on before the choice existed, is Seek (#3360).
    defaults.set(true, forKey: PictureDoubleTap.legacyKey)
    #expect(PictureDoubleTap.action(nil, defaults) == .seek)
    // A choice made since wins; anything unknown stored reads as the old switch.
    #expect(PictureDoubleTap.action("fullScreen", defaults) == .fullScreen)
    #expect(PictureDoubleTap.action("sideways", defaults) == .seek)
    // A choice that can't apply here does nothing rather than pause (#3880): Full Screen where the player can't
    // leave it, Seek on live TV. The rest stay as chosen.
    #expect(PictureDoubleTap.fullScreen.effective(canToggleFullScreen: false) == .off)
    #expect(PictureDoubleTap.fullScreen.effective(canToggleFullScreen: true) == .fullScreen)
    #expect(PictureDoubleTap.off.effective(canToggleFullScreen: false) == .off)
    #expect(PictureDoubleTap.seek.effective(canToggleFullScreen: false, canSeek: true) == .seek)
    #expect(PictureDoubleTap.seek.effective(canToggleFullScreen: true, canSeek: false) == .off)
    #expect(PictureDoubleTap.fullScreen.effective(canToggleFullScreen: true, canSeek: false) == .fullScreen)
    // On live TV the picture can turn, so Full Screen applies there too (#8692); only Play/Pause pauses.
    #expect(PictureDoubleTap.fullScreen.effective(canToggleFullScreen: true, canSeek: false) == .fullScreen)
    #expect(PictureDoubleTap.playPause.effective(canToggleFullScreen: false, canSeek: false) == .playPause)
    let live = PictureDoubleTap.allCases.filter { $0.effective(canToggleFullScreen: false, canSeek: false) == .playPause }
    #expect(live == [.playPause])
}

@Test func castingKeepsDoubleTapsFromRestartingTheLocalPlayer() {
    for choice in PictureDoubleTap.allCases {
        let action = choice.effective(canToggleFullScreen: true, playingElsewhere: true)
        #expect(action == (choice == .fullScreen ? .fullScreen : .off))
        #expect(choice.effective(canToggleFullScreen: false, playingElsewhere: true) == .off)
    }
}

@Test func backgroundSoundTakesThePlaceOfPictureInPictureOnLeaving() {
    let name = "background-sound-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!BackgroundSound.isOn(defaults))
    #expect(PictureInPicturePreference.startsWhenLeaving(defaults))
    defaults.set(true, forKey: BackgroundSound.key)
    // Picture in Picture stays on for its button; only leaving no longer starts it (#2968).
    #expect(PictureInPicturePreference.isOn(defaults))
    #expect(!PictureInPicturePreference.startsWhenLeaving(defaults))
}

@Test func thePlayerOptionsReadTheirStoredChoices() {
    #expect(LockButtonSide.side("right") == .right)
    #expect(LockButtonSide.side("") == .left)
    #expect(LockButtonSide.side("middle") == .left)
    // The battery as iOS reports it, in steps of 5%.
    #expect(BatteryPercentage.percent(0.6) == 60)
    #expect(BatteryPercentage.percent(0.05) == 5)
    #expect(BatteryPercentage.percent(1.2) == 100)
    #expect(BatteryPercentage.percent(-1) == 0)
    #expect(BatteryPercentage.percent(.nan) == 0)
    // Picture in Picture is on until turned off.
    let name = "player-options-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(PictureInPicturePreference.isOn(defaults))
    defaults.set(false, forKey: PictureInPicturePreference.key)
    #expect(!PictureInPicturePreference.isOn(defaults))
}

@Test func controlsHideDelayChoicesIncludeOneAndAHalfAndFourSeconds() {
    let choices = PlayerControlsHideDelay.choices
    #expect(choices == [1, 1.5, 2, 2.5, 3, 4, 5])
    #expect(choices == choices.sorted())
    #expect(Set(choices).count == choices.count)
    #expect(choices.contains(1.5))
    #expect(choices.contains(4))
    #expect(!choices.contains(3.5))
}

@Test func controlsHideDelayReadsAndNormalizesStoredValues() throws {
    let name = "controls-hide-delay-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    // Unset (or 0): each place keeps its own delay.
    #expect(PlayerControlsHideDelay.value(fallback: 2.5, defaults) == 2.5)
    defaults.set(1.5, forKey: PlayerControlsHideDelay.key)
    #expect(PlayerControlsHideDelay.value(fallback: 2.5, defaults) == 1.5)
    defaults.set(4.0, forKey: PlayerControlsHideDelay.key)
    #expect(PlayerControlsHideDelay.value(fallback: 2.5, defaults) == 4)
    // A 3.5 s value saved before the choice was removed plays and shows as 3 s.
    defaults.set(3.5, forKey: PlayerControlsHideDelay.key)
    #expect(PlayerControlsHideDelay.value(fallback: 2.5, defaults) == 3)
    #expect(PlayerControlsHideDelay.normalized(3.5) == 3)
    #expect(PlayerControlsHideDelay.normalized(2.5) == 2.5)
    #expect(PlayerControlsHideDelay.normalized(0) == 0)
    // Zero or below falls back to the place's own delay.
    defaults.set(-1.0, forKey: PlayerControlsHideDelay.key)
    #expect(PlayerControlsHideDelay.value(fallback: 2.5, defaults) == 2.5)
    // migrate rewrites 3.5 once and leaves other stored values alone.
    defaults.set(3.5, forKey: PlayerControlsHideDelay.key)
    PlayerControlsHideDelay.migrate(defaults)
    #expect(defaults.double(forKey: PlayerControlsHideDelay.key) == 3)
    PlayerControlsHideDelay.migrate(defaults)
    #expect(defaults.double(forKey: PlayerControlsHideDelay.key) == 3)
    // Every choice round-trips unnormalized.
    for choice in PlayerControlsHideDelay.choices { #expect(PlayerControlsHideDelay.normalized(choice) == choice) }
}

@Test func slidingUpGoesToTheNextEpisodeAndDownToTheOneBefore() {
    // Far enough, at any speed; the smallest player asks for 60 points.
    #expect(PictureSlide.goesBack(moved: -130, velocity: 0, height: 800) == false)
    #expect(PictureSlide.goesBack(moved: 130, velocity: 0, height: 800) == true)
    #expect(PictureSlide.goesBack(moved: -100, velocity: -100, height: 800) == nil)
    #expect(PictureSlide.goesBack(moved: -50, velocity: 0, height: 210) == nil)
    #expect(PictureSlide.goesBack(moved: -60, velocity: 0, height: 210) == false)
    // A flick may be short; one flicked back goes nowhere.
    #expect(PictureSlide.goesBack(moved: -40, velocity: -900, height: 800) == false)
    #expect(PictureSlide.goesBack(moved: -10, velocity: -900, height: 800) == nil)
    #expect(PictureSlide.goesBack(moved: -300, velocity: 700, height: 800) == nil)
    #expect(PictureSlide.goesBack(moved: .nan, velocity: 0, height: 800) == nil)
}

@Test func theSlideSettingKeepsWhatWasChosenBefore() {
    #expect(PictureSlide(levels: true, episodes: false) == .levels)
    #expect(PictureSlide(levels: true, episodes: false, rightEpisodes: true) == .rightEpisodes)
    #expect(PictureSlide.rightEpisodes.setsLevels && PictureSlide.rightEpisodes.switchesRightEpisodes)
    #expect(!PictureSlide.rightEpisodes.switchesEpisodes)
    #expect(PictureSlide(levels: false, episodes: false) == .off)
    for slide in PictureSlide.allCases { #expect(PictureSlide(levels: slide.setsLevels, episodes: slide.switchesEpisodes, rightEpisodes: slide.switchesRightEpisodes) == slide) }
}

@Test func skipSettingsEntryOnlyShowsForEnabledEligibleNonLiveVideos() {
    #expect(PlayerButtons.offersSkipSettings(enabled: true, canSkip: true, isLive: false))
    #expect(!PlayerButtons.offersSkipSettings(enabled: false, canSkip: true, isLive: false))
    #expect(!PlayerButtons.offersSkipSettings(enabled: true, canSkip: false, isLive: false))
    #expect(!PlayerButtons.offersSkipSettings(enabled: true, canSkip: true, isLive: true))
}

@Test func thePictureAspectPickerIncludesTheNewRatiosAndKeepsTheOldChoices() {
    #expect(PictureAspect.allCases == [.original, .widescreen, .standard, .fiveFour, .sixteenTen, .eighteenNine])
    #expect(PictureAspect.original.ratio == nil)
    #expect(PictureAspect.widescreen.ratio == CGFloat(16.0 / 9.0))
    #expect(PictureAspect.standard.ratio == CGFloat(4.0 / 3.0))
    #expect(PictureAspect.fiveFour.ratio == CGFloat(5.0 / 4.0))
    #expect(PictureAspect.sixteenTen.ratio == CGFloat(16.0 / 10.0))
    #expect(PictureAspect.eighteenNine.ratio == CGFloat(18.0 / 9.0))
}

@Test func pictureAspectStoredValuesRoundTripWithoutChangingOldValues() throws {
    // The raw strings are stored both in the player settings and in a title's remembered picture.
    #expect(PictureAspect(rawValue: "original") == .original)
    #expect(PictureAspect(rawValue: "widescreen") == .widescreen)
    #expect(PictureAspect(rawValue: "standard") == .standard)
    #expect(PictureAspect(rawValue: "unknown") == nil)
    for aspect in PictureAspect.allCases {
        let encoded = try JSONEncoder().encode(aspect)
        #expect(try JSONDecoder().decode(PictureAspect.self, from: encoded) == aspect)
    }
    // A title remembered before the additional choices were introduced still decodes.
    let old = Data("""
        {"scope":"old-title","fill":"fit","aspect":"standard"}
        """.utf8)
    let entry = try JSONDecoder().decode(TitlePicture.Entry.self, from: old)
    #expect(entry.aspect == .standard)
    #expect(entry.fill == .fit)
    #expect(entry.scope == "old-title")
}

@Test func titlePicturesWithNewRatiosRemainReadableInOlderBuilds() throws {
    // Model the old enum and array decoder: an unknown raw value would otherwise fail the entire array.
    enum OldAspect: String, Codable { case original, widescreen, standard }
    struct OldEntry: Codable {
        var scope: String
        var fill: VideoFill
        var aspect: OldAspect
    }

    let entries: [TitlePicture.Entry] = [
        .init(scope: "old", fill: .fill, aspect: .standard),
        .init(scope: "new1", fill: .fit, aspect: .fiveFour),
        .init(scope: "new2", fill: .fit, aspect: .sixteenTen),
        .init(scope: "new3", fill: .fit, aspect: .eighteenNine)
    ]
    let data = try JSONEncoder().encode(entries)
    #expect(try JSONDecoder().decode([TitlePicture.Entry].self, from: data) == entries)
    let oldEntries = try JSONDecoder().decode([OldEntry].self, from: data)
    #expect(oldEntries.map(\.scope) == ["old", "new1", "new2", "new3"])
    #expect(oldEntries.map(\.aspect) == [.standard, .original, .original, .original])
    #expect(oldEntries.first?.fill == .fill)
}

@Test func pictureShiftSnapsToChoices() {
    #expect(PictureShift.clamped(0) == 0)
    #expect(PictureShift.clamped(-0.07) == -0.05)
    #expect(PictureShift.clamped(0.4) == 0.1)
    #expect(PictureShift.clamped(-0.4) == -0.1)
}

@Test func aMovedPictureShowsItsFootAndNeverAGap() throws {
    let wide = CGSize(width: 1920, height: 1080), phone = CGSize(width: 874, height: 402)
    let up = try #require(PictureShift.zoom(-0.05, picture: wide, in: phone))
    #expect(up.scale == PictureZoom.fillScale(picture: wide, in: phone) && abs(up.offset.height + 20.1) < 0.01 && up.offset.width == 0)
    // A picture hardly taller than the player moves only as far as its own edge.
    let near = CGSize(width: 800, height: 402), edge = try #require(PictureShift.zoom(-0.1, picture: near, in: phone))
    let shown = edge.rect(of: CGRect(origin: .zero, size: PictureZoom.fitted(near, in: phone)), in: phone)
    #expect(abs(shown.maxY - phone.height) < 0.01)
    // Centred, cropped at the sides instead, or of no known size: as Fill always was.
    #expect(PictureShift.zoom(0, picture: wide, in: phone) == nil)
    #expect(PictureShift.zoom(-0.1, picture: wide, in: CGSize(width: 402, height: 874)) == nil)
    #expect(PictureShift.zoom(-0.1, picture: .zero, in: phone) == nil)
}

@Test func videoTagsCornerReadsTheOldBottomLeftSwitchUntilChosen() throws {
    let suite = "playback-tags-tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(PlaybackTags.corner(defaults) == .bottomRight)
    defaults.set(true, forKey: PlaybackTags.bottomLeftKey)
    #expect(PlaybackTags.corner(defaults) == .bottomLeft)
    defaults.set(PlaybackTags.Corner.topLeft.rawValue, forKey: PlaybackTags.cornerKey)
    #expect(PlaybackTags.corner(defaults) == .topLeft)
    defaults.set("nowhere", forKey: PlaybackTags.cornerKey)
    #expect(PlaybackTags.corner(defaults) == .bottomLeft)
}

@Test func aspectRatiosAreRememberedPerOrientationFromTheOldSingleChoice() throws {
    let suite = "picture-aspect-orientation." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // Nothing picked yet: on by default, Original for both shapes.
    #expect(PictureAspect.byOrientation(defaults))
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .original)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .original)
    // The old single choice is where both shapes start (the migration).
    defaults.set(PictureAspect.standard.rawValue, forKey: PictureAspect.key)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .standard)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .standard)
    // Picking for portrait leaves landscape at the old choice, and the shared value follows the last pick.
    PictureAspect.remember(.widescreen, for: .portrait, defaults: defaults)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .widescreen)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .standard)
    #expect(defaults.string(forKey: PictureAspect.key) == PictureAspect.widescreen.rawValue)
    // A later landscape pick doesn't move portrait.
    PictureAspect.remember(.eighteenNine, for: .landscape, defaults: defaults)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .eighteenNine)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .widescreen)
    // Turned off, and a damaged bucket value falls back to the shared choice.
    defaults.set(false, forKey: PictureAspect.byOrientationKey)
    #expect(!PictureAspect.byOrientation(defaults))
    defaults.set("nowhere", forKey: PictureOrientation.portrait.key)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .eighteenNine)
}

@Test func theFirstKnownSizeLocksTheOrientationBucket() {
    var lock = AspectOrientationLock()
    // No size yet, or only one side of it: nothing locks.
    #expect(lock.sizeArrived(.zero) == nil)
    #expect(lock.sizeArrived(CGSize(width: 1080, height: 0)) == nil)
    #expect(lock.orientation == nil)
    // The first whole size decides, and a later size of the other shape can't flip it.
    #expect(lock.sizeArrived(CGSize(width: 1080, height: 1920)) == .apply(.portrait))
    #expect(lock.sizeArrived(CGSize(width: 1920, height: 1080)) == nil)
    #expect(lock.orientation == .portrait)
    // The next video decides afresh; square counts as landscape.
    lock.reset()
    #expect(lock.sizeArrived(CGSize(width: 720, height: 720)) == .apply(.landscape))
}

@Test func aHandPickedRatioIsNotReplacedWhenTheSizeArrives() {
    var lock = AspectOrientationLock()
    lock.pickedByHand(.standard)
    // The pick is remembered for the bucket the size locks, not overwritten by it.
    #expect(lock.sizeArrived(CGSize(width: 1920, height: 1080)) == .remember(.landscape, .standard))
    // A title's own remembered picture suppresses the bucket entirely.
    var titled = AspectOrientationLock()
    titled.suppress()
    #expect(titled.sizeArrived(CGSize(width: 1080, height: 1920)) == nil)
    #expect(titled.orientation == .portrait)
}
