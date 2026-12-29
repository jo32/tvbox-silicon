import Foundation

/// Whether the player's 选集 sheet lays its episodes out in one column (#10850). Long episode names used to force
/// one column whatever the viewer picked, so for a title with long names Grid View and List View both showed a
/// list: the layout button changed the rows' label, never the columns. A viewer who has picked a layout gets the
/// one they picked — an explicit Grid View is a grid of cards even for long names, each card still showing the
/// whole name. Only a viewer who has never picked keeps the old behaviour, where long names fall back to rows so
/// the part of a file name that tells two files apart is not cut off by a card (#897).
public enum EpisodeSheetLayout {
    /// One column: List View always, and long names only while no layout has been picked yet. `listOnly` is the
    /// sheet's stored choice as it has always been kept, so a saved List View survives; `chosen` says the viewer
    /// has tapped the layout button at least once, which is what makes a stored grid an explicit one.
    public static func singleColumn(listOnly: Bool, chosen: Bool, longNames: Bool) -> Bool {
        listOnly || (!chosen && longNames)
    }
}
