import Foundation

/// The main window's size and place, as AppKit saved them before the window had an id.
///
/// A `WindowGroup` without an id saves its frame under a name made of its whole content type, ~3 KB, which holds the
/// address of every private type in it ("(unknown context at $1138464b0)"). The app moves at every launch, so every
/// launch saved two new keys ("NSWindow Frame …", "NSSplitView Subview Frames …") and never read them again: the window
/// was never put back where it was, and a Mac had 729 pairs, 4.4 MB of preferences, past the 4 MB the system allows
/// (it logs a fault at every write, and rewrites the whole file each time). The window now has an id ("main"); these
/// keys are removed once at launch.
public enum StaleWindowFrames {
    static let prefixes = ["NSWindow Frame SwiftUI.WindowGroup<", "NSSplitView Subview Frames SwiftUI.WindowGroup<"]

    /// The keys among `keys` that only an id-less window group wrote.
    public static func stale(_ keys: some Sequence<String>) -> [String] {
        keys.filter { key in prefixes.contains { key.hasPrefix($0) } }
    }

    /// Removes them from `domain` in `defaults`; returns how many there were.
    @discardableResult
    public static func remove(from defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) -> Int {
        guard let domain, let stored = defaults.persistentDomain(forName: domain) else { return 0 }
        let keys = stale(stored.keys)
        keys.forEach(defaults.removeObject(forKey:))
        return keys.count
    }
}
