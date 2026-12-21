import Foundation

/// Where the full-screen player's wait puts its words on an iPhone or iPad held sideways while the controls show.
///
/// The words usually stand just above the bottom edge. While the controls show their bottom rows (the title and tags,
/// the time with the Speed and Episodes buttons, and the seek bar), those rows are there too, so the words hang under
/// the top row instead, clear of the play button, and go back down when the controls hide. A stall's words did so
/// (12-17); the first load's stayed at the bottom and sat on the time and the seek bar whenever the stream had its
/// timeline before its first picture (#8439). One rule now serves both waits.
///
/// While the stream connects, the bottom row has only its buttons, at the end of the row, and the words keep their
/// place. Upright, the player lays the words out under the artwork and doesn't use this.
public enum PlaybackWaitPlacement {
    /// From the top of the screen, the line the words hang under, or nil to leave them above the bottom edge.
    /// - Parameters:
    ///   - controlsShow: the controls are up and not locked.
    ///   - bottomRows: the time, the seek bar and the row over them show (not the loading form's buttons alone).
    ///   - topRowBottom: where the top row ends, from the top of the screen; 0 until it has been measured.
    public static func wordsTop(controlsShow: Bool, bottomRows: Bool, topRowBottom: Double) -> Double? {
        guard controlsShow, bottomRows, topRowBottom.isFinite, topRowBottom > 0 else { return nil }
        return topRowBottom
    }
}
