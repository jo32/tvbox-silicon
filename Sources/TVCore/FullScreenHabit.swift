import Foundation

/// Notices someone who turns every video to full screen by hand as it starts (#11640, #11157). Start in Full Screen has
/// been in Settings all along, and they never found it: after the third time the player offers it, once.
public enum FullScreenHabit {
    static let countKey = "player.fullScreenHabit.count"
    static let offeredKey = "player.fullScreenHabit.offered"
    /// So many videos turned by hand before it is offered.
    static let enough = 3
    /// Turned this soon after the picture appeared, or before it, it was part of starting the video.
    public static let early: TimeInterval = 20

    /// A video was turned to full screen by hand as it started; true the one time to offer Start in Full Screen.
    public static func turned(defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: offeredKey) else { return false }
        let count = defaults.integer(forKey: countKey) + 1
        defaults.set(count, forKey: countKey)
        guard count >= enough else { return false }
        defaults.set(true, forKey: offeredKey)
        return true
    }
}
