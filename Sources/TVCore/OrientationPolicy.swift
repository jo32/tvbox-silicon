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
    public private(set) var controlLockLandscapeCount = 0
    public private(set) var portraitHoldCount = 0
    public private(set) var standalonePlayerCount = 0

    public init() {}

    /// The player's control lock, engaged while landscape, holds landscape too (#10368).
    public var controlLockLandscape: Bool { controlLockLandscapeCount > 0 }

    public var allowed: Allowed {
        if lockedLandscape || controlLockLandscape { return .landscape }
        if portraitHoldCount > 0 && standalonePlayerCount == 0 { return .portrait }
        return .allButUpsideDown
    }

    /// Explicit rotate button, watch-page Full Screen toggle, or Start in Full Screen.
    public mutating func set(landscape: Bool) -> Request {
        lockedLandscape = landscape
        return landscape ? .landscape : .portrait
    }

    /// Drops a landscape lock when closing the player or unfolding iPhone Duo to its inner display.
    /// `forcePortrait`: true when closing a landscape-locked player on a compact phone screen; false when unfolding
    /// to a large display so the inner screen isn't forced into portrait (#1967, #1528).
    public mutating func release(forcePortrait: Bool = true) -> Request? {
        guard lockedLandscape else { return nil }
        lockedLandscape = false
        return forcePortrait ? .portrait : .refresh
    }

    /// Reference-counted landscape hold from the player's control lock, engaged while landscape (#10368): locking
    /// the controls there also locks the orientation, as Bilibili's lock does. Counted apart from
    /// `lockedLandscape`, so unlocking never drops a lock the rotate button took, and releasing it only refreshes
    /// — the phone's own turning decides what happens next, nothing is forced upright.
    public mutating func setControlLockLandscape(_ hold: Bool) -> Request? {
        let before = allowed
        if hold { controlLockLandscapeCount += 1 }
        else { controlLockLandscapeCount = max(0, controlLockLandscapeCount - 1) }
        let after = allowed
        guard before != after else { return nil }
        return after == .landscape ? .landscape : .refresh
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
