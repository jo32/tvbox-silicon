import CoreGraphics
import Foundation

/// Taps on the picture: one waits `interval` for a second before showing or hiding the controls, so a double tap
/// doesn't flash them (#2148). Two in the middle play or pause; two on a side skip 10 seconds with the controls hidden,
/// and each further tap on that side skips 10 more right away.
public struct PictureTaps: Sendable {
    public enum Zone: Sendable { case back, middle, forward }

    public enum Action: Equatable, Sendable {
        /// A first tap that could still become a double tap: wait `interval`, then call `settle()`.
        case wait
        /// Two taps in the middle: play or pause without touching the controls.
        case togglePlayback
        /// Skip `seconds`; `total` is the run so far, for its label. `first` is the second tap of the double tap.
        case skip(seconds: Double, total: Double, first: Bool)
    }

    /// Between the two taps of a double tap.
    public static let interval = 0.3
    /// Between further taps that keep skipping.
    public static let streak = 0.7
    public static let seconds = 10.0

    private var last: (time: Double, zone: Zone)?
    private var skipping: (zone: Zone, total: Double)?
    private var pending = false

    public init() {}

    /// The outer thirds skip; without a timeline to skip on, the whole picture is the middle.
    public static func zone(x: Double, width: Double, seekable: Bool) -> Zone {
        guard seekable, width > 0, x.isFinite else { return .middle }
        return x < width / 3 ? .back : x > width * 2 / 3 ? .forward : .middle
    }

    /// A tap at `time` seconds (any steady clock); a skip moves `step` seconds (`SkipInterval`).
    public mutating func tap(at time: Double, in zone: Zone, step: Double = Self.seconds) -> Action {
        let previous = last
        last = (time, zone)
        let seconds = zone == .back ? -step : step
        if let run = skipping, run.zone == zone, let previous, time - previous.time <= Self.streak {
            pending = false
            skipping = (zone, run.total + step)
            return .skip(seconds: seconds, total: run.total + step, first: false)
        }
        skipping = nil
        guard let previous, previous.zone == zone, time - previous.time <= Self.interval else {
            pending = true
            return .wait
        }
        pending = false
        if zone == .middle {
            // A third tap starts over rather than pausing again.
            last = nil
            return .togglePlayback
        }
        skipping = (zone, step)
        return .skip(seconds: seconds, total: step, first: true)
    }

    /// Called once `interval` has passed after `.wait` without another tap: finishes the single tap and returns `true`
    /// if the controls should toggle.
    public mutating func settle() -> Bool {
        guard pending else { return false }
        pending = false
        last = nil
        return true
    }

    /// Drops any waiting single tap or skip run when another gesture or control takes over.
    public mutating func cancel() {
        pending = false
        last = nil
        skipping = nil
    }
}

/// How far the skip buttons and a double tap on a side move (#929): 10 seconds unless chosen otherwise, from the
/// steps the system's skip symbols are drawn for.
public enum SkipInterval {
    public static let key = "player.skipSeconds"
    public static let standard = 10.0
    public static let choices: [Double] = [5, 10, 15, 30, 45, 60, 75, 90]

    /// A stored value that isn't one of the choices skips the standard 10 seconds.
    public static func seconds(_ stored: Double) -> Double { choices.contains(stored) ? stored : standard }

    /// The interval Settings › Playback holds now, for the places with no stored setting of their own:
    /// the remote commands and the Mac's arrow key skipped a fixed 10 seconds whatever was set.
    public static func current(defaults: UserDefaults = .standard) -> Double {
        seconds(defaults.double(forKey: key))
    }

    public static func symbol(forward: Bool, seconds: Double) -> String {
        (forward ? "goforward." : "gobackward.") + String(Int(Self.seconds(seconds)))
    }
}

/// How the picture meets the screen: fitted, cropped to fill, or stretched to the screen.
public enum VideoFill: String, CaseIterable, Codable, Sendable {
    case fit, fill, stretch
    public static let key = "player.videoFill"
}

/// The filled picture moved up or down a little (#5120): Fill crops the top and the bottom alike, and a source with
/// subtitles burned into its foot loses them. Moved up, the foot shows and more of the top is cropped. A share of the
/// player's height, chosen in the player panel; centred unless chosen.
public enum PictureShift {
    public static let key = "player.pictureShift"
    public static let choices: [Double] = [-0.1, -0.05, 0, 0.05, 0.1]
    public static func clamped(_ value: Double) -> Double {
        choices.min { abs($0 - value) < abs($1 - value) } ?? 0
    }

    /// Fill with the picture moved, never past its own edge. Nil when nothing moves: centred, the picture's size not
    /// known yet, or no more picture above and below than the player shows.
    public static func zoom(_ value: Double, picture: CGSize, in area: CGSize) -> PictureZoom? {
        let share = clamped(value)
        guard share != 0, picture.width > 0, picture.height > 0, area.width > 0, area.height > 0 else { return nil }
        let zoom = PictureZoom(scale: PictureZoom.fillScale(picture: picture, in: area), offset: CGSize(width: 0, height: area.height * share))
            .clamped(picture: picture, in: area)
        return abs(zoom.offset.height) < 0.5 ? nil : zoom
    }
}

/// The shape of the picture before it is sized to the screen.
public enum PictureAspect: String, CaseIterable, Codable, Sendable {
    case original, widescreen, standard, fiveFour, sixteenTen, eighteenNine
    public static let key = "player.pictureAspect"
    /// Remember a ratio for landscape videos and another for portrait ones (#10776): a short drama cut for an
    /// upright phone and a film want different shapes, and one shared choice had to be picked again at every
    /// switch. On unless turned off; the old single value is where both start, so nothing changes until the
    /// viewer picks a different ratio for one shape of video.
    public static let byOrientationKey = "player.pictureAspect.byOrientation"

    public static func byOrientation(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: byOrientationKey) as? Bool ?? false
    }

    /// The old single choice, which both shapes start from and the last pick keeps current.
    public static func shared(_ defaults: UserDefaults = .standard) -> PictureAspect {
        defaults.string(forKey: key).flatMap(PictureAspect.init(rawValue:)) ?? .original
    }

    /// The ratio remembered for this shape of video: its own once picked, else the old single choice (the
    /// migration), else Original.
    public static func remembered(for orientation: PictureOrientation, defaults: UserDefaults = .standard) -> PictureAspect {
        defaults.string(forKey: orientation.key).flatMap(PictureAspect.init(rawValue:)) ?? shared(defaults)
    }

    /// Picks a ratio for this shape of video. The other shape keeps the old single choice, seeded here the
    /// first time so it isn't lost when the shared value moves on; the shared value itself follows the last
    /// pick, so turning the switch off keeps what was last chosen.
    public static func remember(_ aspect: PictureAspect, for orientation: PictureOrientation, defaults: UserDefaults = .standard) {
        if defaults.string(forKey: orientation.other.key) == nil,
           let legacy = defaults.string(forKey: key), PictureAspect(rawValue: legacy) != nil {
            defaults.set(legacy, forKey: orientation.other.key)
        }
        defaults.set(aspect.rawValue, forKey: orientation.key)
        defaults.set(aspect.rawValue, forKey: key)
    }

    public var ratio: CGFloat? {
        switch self {
        case .original: nil
        case .widescreen: 16.0 / 9.0
        case .standard: 4.0 / 3.0
        case .fiveFour: 5.0 / 4.0
        case .sixteenTen: 16.0 / 10.0
        case .eighteenNine: 18.0 / 9.0
        }
    }
}

/// Which way a video's picture lies, for the ratio remembered per shape (#10776). Square counts as landscape:
/// it fills an upright phone no better than a wide picture does.
public enum PictureOrientation: String, Sendable {
    case landscape, portrait

    public init?(size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        self = size.width >= size.height ? .landscape : .portrait
    }

    public var key: String { PictureAspect.key + "." + rawValue }
    public var other: PictureOrientation { self == .landscape ? .portrait : .landscape }
}

/// One video's orientation bucket (#10776). The first size with both sides known locks it, so a size that
/// settles late (a track change, a rotated stream) can't flip the ratio back and forth; a ratio the viewer
/// picks by hand before that size arrives is kept and remembered for the bucket instead of being replaced
/// by it. Reset for the next video, whose shape may differ.
public struct AspectOrientationLock: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// Apply the ratio remembered for this shape.
        case apply(PictureOrientation)
        /// The viewer already picked: remember that pick for this shape, apply nothing.
        case remember(PictureOrientation, PictureAspect)
    }

    public private(set) var orientation: PictureOrientation?
    private var picked: PictureAspect?
    private var suppressed = false

    public init() {}

    /// A ratio with its own claim on this video (a title's remembered picture): the bucket must not replace
    /// it, nor learn from it.
    public mutating func suppress() { suppressed = true }

    public mutating func pickedByHand(_ aspect: PictureAspect) { picked = aspect }

    public mutating func sizeArrived(_ size: CGSize) -> Event? {
        guard orientation == nil, let shape = PictureOrientation(size: size) else { return nil }
        orientation = shape
        if suppressed { return nil }
        if let picked { return .remember(shape, picked) }
        return .apply(shape)
    }

    public mutating func reset() { self = AspectOrientationLock() }
}

/// What two taps on the picture do (#3360). Play or pause unless chosen otherwise: skipping by accident was the
/// commoner complaint (#1745). Seek skips on the sides and plays or pauses in the middle, as in YouTube (#3679);
/// Full Screen switches a video page's player between the page and the whole screen; Off leaves a tap to the
/// controls alone, with no wait for a second one.
public enum PictureDoubleTap: String, CaseIterable, Sendable {
    case playPause, seek, fullScreen, off
    public static let key = "player.doubleTap"
    /// The switch this replaced, Double-Tap to Skip: on, it was Seek.
    public static let legacyKey = "player.doubleTapSkips"

    /// Unchosen, what the old switch said.
    public static func standard(_ defaults: UserDefaults = .standard) -> PictureDoubleTap {
        defaults.bool(forKey: legacyKey) ? .seek : .playPause
    }

    public static func action(_ stored: String?, _ defaults: UserDefaults = .standard) -> PictureDoubleTap {
        stored.flatMap(PictureDoubleTap.init(rawValue:)) ?? standard(defaults)
    }

    /// What two taps do here. A choice that can't apply does nothing rather than pause (#3880): Full Screen where
    /// the picture can neither leave a page nor turn, and Seek on live TV, which has no timeline to skip on. Those
    /// used to play or pause, so on a live channel every choice but Off paused, and changing it seemed to do nothing.
    public func effective(canToggleFullScreen: Bool, canSeek: Bool = true, playingElsewhere: Bool = false) -> PictureDoubleTap {
        // A cast leaves the local player paused. Only changing the view still applies here (#6139).
        if playingElsewhere && self != .fullScreen { return .off }
        return switch self {
        case .fullScreen where !canToggleFullScreen, .seek where !canSeek: .off
        default: self
        }
    }
}

/// The full-screen player's buttons that can be hidden (#3358), and a Save Frame button across from the lock
/// (#2182), which is hidden until turned on: it puts the frame to Photos in one tap, as the options menu's Save
/// Frame does.
/// The thin progress line along the bottom of the picture while the controls are hidden (#8240, #7799, #8948), on
/// iPhone and iPad. Off unless turned on.
public enum MiniProgress {
    public static let key = "player.miniProgress"
}

/// The time played and the time left at the two ends of the seek bar instead of in a row above it (#8273), with the
/// new player controls on iPhone and iPad. Off unless turned on.
public enum TimeBesideBar {
    public static let key = "player.timeBesideBar"
}

/// The wall-clock time the video ends at, beside the seek bar's played/total time (#11824), with the
/// new player controls on iPhone and iPad. Off unless turned on.
public enum FinishTime {
    public static let key = "player.finishTime"
}

public enum PlayerButtons {
    public static let airPlayKey = "player.button.airPlay"
    public static let pictureSizeKey = "player.button.pictureSize"
    /// The Picture Aspect Ratio menu beside Picture Size (#6923).
    public static let pictureAspectKey = "player.button.pictureAspect"
    public static let danmakuKey = "player.button.danmaku"
    /// Subtitles beside Danmaku instead of in the options menu (#3650).
    public static let subtitlesKey = "player.button.subtitles"
    public static let rotateKey = "player.button.rotate"
    public static let saveFrameKey = "player.button.saveFrame"
    /// The heart on a live channel's picture, which keeps the channel (#6587). Off unless turned on (12-18): Picture
    /// Size, Picture Aspect Ratio and this are pinned buttons now, which the player panel has as tiles anyway.
    public static let favoriteKey = "player.button.favorite"
    /// A direct entry to setting intro/outro times for eligible videos (#8933, #8719). Off unless turned on, as
    /// the other pinned buttons are: the options have it anyway.
    public static let skipKey = "player.button.skip"
    /// Change Source in one tap (#5262), for a video that stalls. Off unless turned on, as the others are.
    public static let sourceKey = "player.button.source"
    /// The Audio page in one tap while a video has several tracks (#8974). Off unless turned on, as the others are.
    public static let audioKey = "player.button.audio"
    /// Speed and Episodes, beside the seek bar on iPhone and iPad (#5025). On unless turned off: hidden, holding the
    /// picture still plays faster.
    public static let speedKey = "player.button.speed"
    public static let episodesKey = "player.button.episodes"

    public static func offersSkipSettings(enabled: Bool, canSkip: Bool, isLive: Bool) -> Bool {
        enabled && canSkip && !isLive
    }
}

/// Leaving the app with a video playing keeps its sound playing instead of starting Picture in Picture (#2968), as a
/// music app would; the picture is back on return. Off unless turned on.
public enum BackgroundSound {
    public static let key = "player.backgroundSound"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
}

/// Audio Only for the video playing now: the picture is put away and only its sound plays, in the
/// foreground, with the screen locked and with the app left, as a music app would. It is the viewer's
/// choice for this sitting, not a setting: nothing is stored, the next video starts with its picture,
/// and turning it off brings the picture back where the sound has reached. It stands in for Play Sound
/// in Background (`BackgroundSound`) for this video alone, so nobody has to turn that on for every
/// video to listen to one; while it is on, leaving the app does not float the picture either.
public enum AudioOnlyPlayback {
    /// Whether leaving the app keeps the sound playing: the setting, or Audio Only for this video.
    public static func keepsSoundInBackground(backgroundSound: Bool, audioOnly: Bool) -> Bool {
        backgroundSound || audioOnly
    }

    /// Whether leaving the app floats the picture: never while only the sound is wanted.
    public static func startsPictureInPictureWhenLeaving(allowed: Bool, backgroundSound: Bool, audioOnly: Bool) -> Bool {
        allowed && !keepsSoundInBackground(backgroundSound: backgroundSound, audioOnly: audioOnly)
    }

    /// Whether leaving the app pauses the video (`MobilePlayerView`): only when nothing carries it on
    /// away from the screen — no floating window, no sound kept playing, not cast or AirPlayed, and
    /// not already paused by the viewer.
    public static func pausesWhenLeaving(pictureInPictureAllowed: Bool, backgroundSound: Bool, audioOnly: Bool,
                                         pictureInPictureActive: Bool, playingElsewhere: Bool, paused: Bool) -> Bool {
        !pictureInPictureAllowed && !keepsSoundInBackground(backgroundSound: backgroundSound, audioOnly: audioOnly)
            && !pictureInPictureActive && !playingElsewhere && !paused
    }
}

/// The edge the full-screen lock button sits on: the left, as in Bilibili, or the right, for the thumb of a hand that
/// holds the phone there (#1922).
public enum LockButtonSide: String, CaseIterable, Sendable {
    case left, right
    public static let key = "player.lockSide"

    /// A stored value that isn't a side is the left.
    public static func side(_ stored: String) -> LockButtonSide { LockButtonSide(rawValue: stored) ?? .left }
}

/// Picture in Picture on iPhone and iPad (#1731): off, the player has no button for it and leaving the app while a
/// video plays doesn't start it.
public enum PictureInPicturePreference {
    public static let key = "player.pictureInPicture"
    /// Return to Full Screen (#5028), off unless chosen: a video that was full screen when its window opened comes back
    /// to full screen, not to its page.
    public static let returnsFullScreenKey = "player.pictureInPictureReturnsFullScreen"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    /// Whether leaving the app floats the video: not when Background Sound keeps only its sound playing instead.
    /// The button still starts it.
    public static func startsWhenLeaving(_ defaults: UserDefaults = .standard) -> Bool {
        isOn(defaults) && !BackgroundSound.isOn(defaults)
    }
}

/// Whether the player's controls stay up instead of hiding a few seconds in (#2486).
public enum PlayerControlsVisibility {
    public static let key = "player.keepControlsVisible"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }
}

/// How long the player's controls stay up after the last interaction, before hiding on their own (#3108, #6873).
/// Unset (0) keeps each place's current delay: 3 s on iPhone, 3.5 s elsewhere in the player, 2.5 s on desktop.
/// The choices step by 0.5 s up to 3 s and by 1 s after that: 1.5 s and 4 s were asked for, 3.5 s removed (#6873).
public enum PlayerControlsHideDelay {
    public static let key = "player.controlsHideDelay"
    public static let choices: [Double] = [1, 1.5, 2, 2.5, 3, 4, 5]

    /// The delay as it plays now, or the place's own delay when nothing was saved. A 3.5 s value saved before the
    /// choice was removed reads as 3 s, the nearest remaining choice (#6873).
    public static func value(fallback: Double, _ defaults: UserDefaults = .standard) -> Double {
        let saved = defaults.double(forKey: key)
        return saved > 0 ? normalized(saved) : fallback
    }

    /// A saved value moved onto today's choices: the removed 3.5 s choice becomes 3 s; every other value is kept
    /// as it is (0 stays 0, meaning the place's own delay). A picker without the saved value's tag would show no
    /// selection, so the settings pickers read and write through this.
    public static func normalized(_ saved: Double) -> Double {
        saved == 3.5 ? 3 : saved
    }

    /// Rewrites a 3.5 s value saved before the choice was removed to 3 s, once, when Settings opens (#6873).
    public static func migrate(_ defaults: UserDefaults = .standard) {
        guard defaults.double(forKey: key) == 3.5 else { return }
        defaults.set(3.0, forKey: key)
    }
}

/// The video's tags over the seek bar in full screen (HW, H265, 4K…): shown unless turned off (#1534).
public enum PlaybackTags {
    public static let key = "player.showsTags"
    /// The tags stay in the corner while the controls are hidden, as the time and battery can (#6850). Off by default.
    public static let alwaysKey = "player.tagsAlways"
    /// The always-shown tags sit in the bottom-left corner instead of the bottom-right (#5991), for pictures
    /// whose own marks sit bottom-right. Off by default: the corner they have always had.
    public static let bottomLeftKey = "player.tagsBottomLeft"
    /// Which corner the always-shown tags sit in (#10248): any of the four, under the title at the top
    /// included. The bottom-left switch above is read until a corner is chosen, so nobody's tags move.
    public static let cornerKey = "player.tagsCorner"

    public enum Corner: String, CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
        public var isTop: Bool { self == .topLeft || self == .topRight }
        public var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        public var title: String {
            switch self {
            case .topLeft: L10n.text("Top Left")
            case .topRight: L10n.text("Top Right")
            case .bottomLeft: L10n.text("Bottom Left")
            case .bottomRight: L10n.text("Bottom Right")
            }
        }
    }

    /// The chosen corner: the corner choice when one is saved, else the old bottom-left switch.
    public static func corner(_ defaults: UserDefaults = .standard) -> Corner {
        if let saved = defaults.string(forKey: cornerKey), let corner = Corner(rawValue: saved) { return corner }
        return defaults.bool(forKey: bottomLeftKey) ? .bottomLeft : .bottomRight
    }
}

/// The battery in the player's status as a number instead of the gauge (#1743). iOS tells apps the level in steps of
/// 5%, so the number is the nearest step: it can read 60% beside the system's 62%.
public enum BatteryPercentage {
    public static let key = "player.batteryPercentage"

    /// 0 to 100 from a level of 0 to 1, whatever the device reports.
    public static func percent(_ level: Double) -> Int {
        guard level.isFinite else { return 0 }
        return Int((min(max(level, 0), 1) * 100).rounded())
    }
}

/// Sliding sideways across the picture moves through the video (Bilibili, Tencent Video): the picture's width is
/// the selected span, or the whole video when it is shorter.
public enum PictureSeek {
    public static let spanKey = "player.slideSeekSpan"
    public static let span = 180.0
    public static let spanChoices: [Double] = [60, 180, 300, 600]

    /// An absent or unsupported saved choice reads as the original three-minute span.
    public static func normalizedSpan(_ stored: Double) -> Double {
        spanChoices.contains(stored) ? stored : span
    }

    /// How fast the finger moves, in points per second, before the span starts stretching.
    public static let spanVelocity = 600.0

    /// A slow slide keeps the selected span for fine control; a fast flick stretches it, so one swipe can
    /// cross more of a long video (#2580).
    public static func span(for velocity: Double, base: Double = span) -> Double {
        let chosen = normalizedSpan(base)
        guard velocity.isFinite else { return chosen }
        return chosen * max(1, abs(velocity) / spanVelocity)
    }

    public static func target(from start: Double, moved x: Double, width: Double, duration: Double, span: Double = span) -> Double {
        guard width > 0, duration > 0, duration.isFinite, start.isFinite, x.isFinite else { return start }
        return min(max(0, start + x / width * min(duration, span)), duration)
    }

    /// How much time one point of the slide moves.
    public static func secondsPerPoint(width: Double, duration: Double, span: Double = span) -> Double {
        guard width > 0, duration > 0, duration.isFinite else { return 0 }
        return min(duration, span) / width
    }
}

/// What sliding up or down the picture does: the brightness and the volume (`PictureLevel`), or, as short-video apps
/// have it, the next and the previous episode (#7095, #8722). A video with neither keeps the brightness and the volume.
public enum PictureSlide: String, CaseIterable, Sendable {
    case levels, episodes, rightEpisodes, off
    public static let episodesKey = "player.slidesEpisodes"
    public static let rightEpisodesKey = "player.slideRightEpisodes"

    public init(levels: Bool, episodes: Bool, rightEpisodes: Bool = false) {
        self = episodes ? .episodes : rightEpisodes ? .rightEpisodes : levels ? .levels : .off
    }
    /// What the settings hold for this choice. `rightEpisodes` keeps the left side's brightness and
    /// gives the right side to episodes instead of volume (#9109, short dramas).
    public var setsLevels: Bool { self != .off }
    public var switchesEpisodes: Bool { self == .episodes }
    public var switchesRightEpisodes: Bool { self == .rightEpisodes }

    /// The episode a slide `y` points down (negative: up) goes to if it ends now, at `velocity` points per second: up is
    /// the next one (false), down the one before (true). Nil when it is too short, or on its way back.
    public static func goesBack(moved y: Double, velocity: Double, height: Double) -> Bool? {
        guard y.isFinite, velocity.isFinite, height > 0, y != 0 else { return nil }
        let onward = y < 0 ? -velocity : velocity
        guard onward > -200, abs(y) >= max(60, height * 0.15) || (abs(y) >= 24 && onward >= 600) else { return nil }
        return y > 0
    }
}

/// Sliding up or down the picture sets the screen's brightness on its left half and the volume on its right (Bilibili,
/// Tencent Video): three quarters of the picture's height is the whole range.
public enum PictureLevel {
    public static let key = "player.slidesLevels"
    /// Slides that start this close to the top or bottom are left to Notification Center, Control Center and the
    /// Home indicator.
    public static let edge = 44.0

    public static func slides(fromY y: Double, height: Double) -> Bool { y >= edge && y <= height - edge }

    public static func value(from start: Double, moved y: Double, height: Double) -> Double {
        guard height > 0, start.isFinite, y.isFinite else { return start }
        return min(max(0, start - y / (height * 0.75)), 1)
    }
}

/// A mouse wheel over the picture on an iPad (#11956). The picture's pan recognizer takes no scroll
/// input by default, so a wheel notch fell through to the page under the player and rolling up closed
/// the video. The wheel now does what a finger slide does, by the pointer's side: brightness on the
/// left, volume on the right, a sideways tilt seeks, as the Mac player's wheel does. It never leaves
/// the player, changes the episode or the live channel, however the finger slides are set: a notch is
/// too easy to roll by accident for those. Only the wheel (discrete scroll) is taken; a trackpad's
/// continuous scroll still scrolls the page, as elsewhere on iPad.
public enum PictureWheel {
    public enum Slide: Sendable { case seek, brightness, volume, move }

    /// What a wheel notch at `x` in a picture `width` wide starts, from its velocity. Nil when the
    /// level slides are off and the notch is upright: the page keeps it, as a finger slide would.
    public static func slide(velocityX: Double, velocityY: Double, x: Double, width: Double,
                             levels: Bool, moves: Bool) -> Slide? {
        guard velocityX.isFinite, velocityY.isFinite, x.isFinite, width > 0 else { return nil }
        if moves { return .move }
        if abs(velocityX) > abs(velocityY) { return .seek }
        guard levels else { return nil }
        return x < width / 2 ? .brightness : .volume
    }

    /// A scroll pan's translation is the content's movement, so rolling the wheel up reports a
    /// positive `y` where a finger sliding up reports a negative one. Negated, wheel up raises the
    /// level and a tilt right seeks forward, as on the Mac.
    public static func moved(width: Double, height: Double) -> (width: Double, height: Double) {
        (-width, -height)
    }
}

/// A swipe in from the left edge of the full-screen player leaves it, as it leaves any other page (#10327, #10329);
/// one that starts further in still seeks. The zone is the screen's own edge in landscape too: measured from the safe
/// area it reached 75 points in beside the Dynamic Island, and took seeks.
public enum PictureEdgeBack {
    public static let inset = 28.0
    public static let threshold = 60.0
    public static let commitVelocity = 500.0

    public static func begins(fromX x: Double, velocityX: Double) -> Bool {
        x.isFinite && velocityX.isFinite && velocityX > 0 && x >= 0 && x <= inset
    }

    public static func triggers(translationX: Double, velocityX: Double) -> Bool {
        translationX.isFinite && velocityX.isFinite && (translationX >= threshold || (translationX > 20 && velocityX >= commitVelocity))
    }
}
