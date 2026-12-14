import Foundation

/// Whether a video starts with its sound off (#6137): watching in an office, or a clip whose sound is wanted later,
/// meant turning the volume down before every play. Read once as a player is made; the player's own mute switch still
/// works as it did, and one tap brings the sound back for that video.
enum PlayerStartMuted {
    static let key = "player.startsMuted"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}
