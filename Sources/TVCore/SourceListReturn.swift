import Foundation

/// Where a source list goes back to when the viewer returns from a source they opened (#8763): a subscription can
/// hold hundreds of sources, and coming back to the top meant scrolling the whole list again to reach the next one.
public enum SourceListReturn {
    /// The source to scroll back to, or nil to stay where the list is: nothing opened yet, the opened source is
    /// among the first few (already on screen, as the picker's current choice is, #6675), it is no longer listed,
    /// or the list is being searched or used to pick a source for something else.
    public static func target(lastOpened: String?, keys: [String], searching: Bool, picking: Bool) -> String? {
        guard !searching, !picking, let lastOpened,
              let index = keys.firstIndex(of: lastOpened), index >= 5 else { return nil }
        return lastOpened
    }
}
