import Foundation

/// Whether a video starts with its sound off (#6137): watching in an office, or a clip whose sound is wanted later,
/// meant turning the volume down before every play. The player's own mute switch still works as it did, and the
/// sound held back until the picture appears (`PlaybackView.holdSound`) comes back to this setting, not to loud.
enum PlayerStartMuted {
    static let key = "player.startsMuted"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }
}
