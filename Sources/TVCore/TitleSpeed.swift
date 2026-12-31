import Foundation

/// The speed picked in the player for each title (#3813): short dramas are watched at 2×, a film at 1×, so the
/// speed belongs to the show. Keyed by `Channel.skipScope`, the playback history's key for a title, so every
/// episode, line and download of it shares one speed. A title without one starts at Settings › Playback's speed
/// (`PlaybackSpeed`). Kept on this device only, in the player's playback defaults.
public enum TitleSpeed {
    public static let key = "player.titleSpeeds.v1"
    /// The newest titles kept; older ones fall back to the default speed.
    static let limit = 400

    struct Entry: Codable, Equatable {
        var scope: String
        var speed: Float
    }

    /// The speed picked for this title, if one was.
    public static func speed(for scope: String, defaults: UserDefaults = .standard) -> Float? {
        load(defaults).first { $0.scope == scope }?.speed
    }

    /// The speed a title starts at: its own, else the one set in Settings › Playback (1× when none is).
    /// A fine speed remembered while fine control was on doesn't start the title once it's off — the
    /// menus don't offer it then, so nothing showed as chosen. It stays stored for when fine returns.
    public static func start(for scope: String, defaults: UserDefaults = .standard, settings: UserDefaults = .standard) -> Float {
        if let own = speed(for: scope, defaults: defaults), PlaybackSpeed.isValid(own, defaults: settings) { return own }
        return PlaybackSpeed.load(defaults: settings)
    }

    /// Remembers the speed picked in the player for a title. Picking the default speed forgets the title's own, so
    /// it follows Settings › Playback again.
    public static func remember(_ speed: Float, for scope: String, defaults: UserDefaults = .standard, settings: UserDefaults = .standard,
                                incognito: Incognito = .shared) {
        guard incognito.remembers(title: scope), PlaybackSpeed.isValid(speed, defaults: settings) else { return }
        var entries = load(defaults).filter { $0.scope != scope }
        if speed != PlaybackSpeed.load(defaults: settings) { entries.insert(Entry(scope: scope, speed: speed), at: 0) }
        save(Array(entries.prefix(limit)), defaults)
    }

    /// A subscription's address changed: its titles keep their speeds (`EpisodeSkipSettings.moveOrigin`).
    public static func moveOrigin(from old: URL, to new: URL, defaults: UserDefaults = .standard) {
        let entries = load(defaults)
        var seen = Set<String>()
        let moved = entries.compactMap { entry -> Entry? in
            let scope = EpisodeSkipSettings.rescope(entry.scope, from: old, to: new) ?? entry.scope
            return seen.insert(scope).inserted ? Entry(scope: scope, speed: entry.speed) : nil
        }
        if moved != entries { save(moved, defaults) }
    }

    private static func load(_ defaults: UserDefaults) -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private static func save(_ entries: [Entry], _ defaults: UserDefaults) {
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
