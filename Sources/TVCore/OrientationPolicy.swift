import Foundation

/// Whether a downloaded video should open in portrait in its standalone player.
public enum DownloadPortraitPlayback {
    public static let key = "downloads.portraitPlayback"

    public static func startsPortrait(for url: URL, defaults: UserDefaults = .standard) -> Bool {
        startsPortrait(for: url, enabled: defaults.bool(forKey: key))
    }

    public static func startsPortrait(for url: URL, enabled: Bool) -> Bool {
        enabled && url.scheme == DownloadLibrary.scheme
    }

    public struct Transition: Sendable, Equatable {
        public enum Action: Sendable, Equatable {
            case portrait
            case refresh
        }

        private var hasRequestedPortrait = false

        public init() {}

        public mutating func update(for url: URL, enabled: Bool) -> Action? {
            if DownloadPortraitPlayback.startsPortrait(for: url, enabled: enabled) {
                hasRequestedPortrait = true
                return .portrait
            }
            guard hasRequestedPortrait else { return nil }
            hasRequestedPortrait = false
            return .refresh
        }
    }
}

/// Decides which interface orientations the iPhone app allows and whether a state change should request an explicit
/// geometry update from UIKit.
///
/// Extracted from `PlayerOrientation` so watch-page portrait holds, standalone full-screen covers, and iPhone Duo
/// fold/unfold transitions (#1967, #1528, #2103) stay balanced and unit-tested.
public struct OrientationPolicy: Sendable, Equatable {
    public enum Allowed: Sendable, Equatable {
        case allButUpsideDown
        case landscape
        case portrait
    }

    public enum Request: Sendable, Equatable {
        /// Re-query `supportedInterfaceOrientations` without forcing the scene to portrait.
        case refresh
        case landscape
        case portrait
    }

    public private(set) var lockedLandscape = false
    public private(set) var portraitHoldCount = 0
    public private(set) var standalonePlayerCount = 0
    /// The way the screen stays while the player's controls are locked, however the phone is turned (#10368).
    public private(set) var held: Allowed?

    public init() {}

    public var allowed: Allowed {
        if let held { return held }
        if lockedLandscape { return .landscape }
        if portraitHoldCount > 0 && standalonePlayerCount == 0 { return .portrait }
        return .allButUpsideDown
    }

    /// Explicit rotate button, watch-page Full Screen toggle, or Start in Full Screen.
    public mutating func set(landscape: Bool) -> Request {
        lockedLandscape = landscape
        return landscape ? .landscape : .portrait
    }

    /// Keeps the screen as it is while the controls are locked, or lets it turn again. Never turns it itself.
    public mutating func hold(_ way: Allowed?) -> Request? {
        let before = allowed
        held = way
        return before == allowed ? nil : .refresh
    }

    /// Drops a landscape lock when closing the player or unfolding iPhone Duo to its inner display.
    /// `forcePortrait`: true when closing a landscape-locked player on a compact phone screen; false when unfolding
    /// to a large display so the inner screen isn't forced into portrait (#1967, #1528).
    public mutating func release(forcePortrait: Bool = true) -> Request? {
        guard lockedLandscape else { return nil }
        lockedLandscape = false
        return forcePortrait ? .portrait : .refresh
    }

    /// Reference-counted portrait hold while a watch page is on screen. Releasing it never forces portrait, and
    /// acquiring it does not override a standalone full-screen player presented above it (for example after folding
    /// iPhone Duo from its inner display to its outer display, #1967, #1528, #2103).
    public mutating func holdPortrait(_ hold: Bool) -> Request? {
        let before = allowed
        if hold { portraitHoldCount += 1 }
        else { portraitHoldCount = max(0, portraitHoldCount - 1) }
        let after = allowed
        guard before != after else { return nil }
        return after == .portrait ? .portrait : .refresh
    }

    /// Marks a standalone full-screen player cover as presented or dismissed. While active, any watch page underneath
    /// cannot lock the screen to portrait; once dismissed, the watch page's portrait hold takes effect again.
    public mutating func setStandalonePlayer(_ active: Bool) -> Request? {
        let before = allowed
        if active { standalonePlayerCount += 1 }
        else { standalonePlayerCount = max(0, standalonePlayerCount - 1) }
        let after = allowed
        guard before != after else { return nil }
        return after == .portrait ? .portrait : .refresh
    }
}

/// Which way an iPhone's Full Screen turns (#6813), Settings › Playback. Automatic is how it always went: a picture
/// wider than tall turns the phone sideways, a taller one (a short drama) fills the screen upright. Landscape or
/// Portrait turns every video that way, for someone who'd rather watch wide videos upright, or tall ones sideways.
/// The player's rotate button still turns the video playing either way. iPhone only: iPad, the Mac and Apple TV
/// don't turn the screen for a video.
public enum FullScreenOrientation: String, CaseIterable, Sendable {
    case automatic
    case landscape
    case portrait

    public static let key = "player.fullScreenOrientation"
    public static let standard = FullScreenOrientation.automatic

    public static func current(defaults: UserDefaults = .standard) -> FullScreenOrientation {
        defaults.string(forKey: key).flatMap(FullScreenOrientation.init(rawValue:)) ?? standard
    }

    public var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .landscape: L10n.text("Landscape")
        case .portrait: L10n.text("Portrait")
        }
    }

    /// Settings' note under the picker.
    public static var note: String {
        L10n.text("Which way a video turns in Full Screen. Automatic turns the phone sideways for a wide video and keeps it upright for a tall one, such as a short drama. The player's rotate button still turns the video playing.")
    }

    /// Whether a video page's Full Screen (its button, a double tap, Start in Full Screen) turns the phone sideways.
    /// `pictureLandscape`: the picture is wider than tall, nil while its size is unknown (counted as wide, as before).
    public func landscape(pictureLandscape: Bool?) -> Bool {
        switch self {
        case .automatic: pictureLandscape ?? true
        case .landscape: true
        case .portrait: false
        }
    }

    /// The turn a player of its own screen (a download, Live TV, a link) makes once its picture's size is known, or nil
    /// to leave the screen as the phone holds it. Automatic keeps what it did before: a download turns to its picture's
    /// shape (a square one doesn't turn), anything else follows the phone.
    public func screenPlayerLandscape(pictureSize: CGSize, download: Bool) -> Bool? {
        switch self {
        case .automatic:
            guard download, pictureSize.width > 0, pictureSize.height > 0, pictureSize.width != pictureSize.height else { return nil }
            return pictureSize.width > pictureSize.height
        case .landscape: return true
        case .portrait: return false
        }
    }
}

/// Which way playback itself starts (#11157), Settings \u203a Playback. Follow the Phone is how it always went: a watch
/// page stays upright until Full Screen, and a player of its own screen follows the phone (with Start in Full Screen
/// and Full Screen Orientation deciding its turn, as before). Always Landscape or Always Portrait turns the phone
/// that way as soon as the picture appears \u2014 on a watch page by going Full Screen that way, so the page under it
/// is not turned sideways \u2014 for someone who turns every video the same way by hand today. The rotate button still
/// turns the video playing either way, and Portrait Playback for Offline Downloads still opens a download upright.
/// iPhone only, like Full Screen Orientation.
public enum PlaybackOrientation: String, CaseIterable, Sendable {
    case follow
    case landscape
    case portrait

    public static let key = "player.playbackOrientation"
    public static let standard = PlaybackOrientation.follow

    public static func current(defaults: UserDefaults = .standard) -> PlaybackOrientation {
        defaults.string(forKey: key).flatMap(PlaybackOrientation.init(rawValue:)) ?? standard
    }

    public var title: String {
        switch self {
        case .follow: L10n.text("Follow the Phone")
        case .landscape: L10n.text("Always Landscape")
        case .portrait: L10n.text("Always Portrait")
        }
    }

    /// Settings' note under the picker.
    public static var note: String {
        L10n.text("Which way playback starts. Follow the Phone leaves it as it is now. Always Landscape or Always Portrait turns the phone that way as soon as the picture appears. The player's rotate button still turns the video playing.")
    }

    /// The turn playback makes when its picture first appears, or nil to leave the phone as it is held
    /// (Follow the Phone, the default, so nothing changes unless this is chosen).
    public var startLandscape: Bool? {
        switch self {
        case .follow: nil
        case .landscape: true
        case .portrait: false
        }
    }
}
