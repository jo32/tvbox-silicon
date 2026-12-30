import Foundation

/// The picture size picked in the player for each title (#8257): a show cropped to fill stays cropped on its next
/// episode instead of falling back to the global size. Keyed by `Channel.skipScope`, like `TitleSpeed`, so every
/// episode, line and download of a title shares one size. A title without one starts at the global Picture Size /
/// Aspect Ratio settings. Kept on this device only, in the player's playback defaults.
public enum TitlePicture {
    public static let key = "player.titlePictures.v1"
    static let limit = 400

    struct Entry: Codable, Equatable {
        var scope: String
        var fill: VideoFill
        // Older builds decode every entry at once. Keep the legacy aspect readable even when a newer
        // ratio was picked, so rolling back cannot make all the remembered pictures unreadable.
        private var legacyAspect: PictureAspect
        private var extendedAspect: String?

        private enum CodingKeys: String, CodingKey {
            case scope, fill, legacyAspect = "aspect", extendedAspect
        }

        var aspect: PictureAspect {
            extendedAspect.flatMap(PictureAspect.init(rawValue:)) ?? legacyAspect
        }

        init(scope: String, fill: VideoFill, aspect: PictureAspect) {
            self.scope = scope
            self.fill = fill
            switch aspect {
            case .original, .widescreen, .standard:
                legacyAspect = aspect
                extendedAspect = nil
            case .fiveFour, .sixteenTen, .eighteenNine:
                legacyAspect = .original
                extendedAspect = aspect.rawValue
            }
        }
    }

    /// The size picked for this title, if one was.
    public static func picture(for scope: String, defaults: UserDefaults = .standard) -> (fill: VideoFill, aspect: PictureAspect)? {
        load(defaults).first { $0.scope == scope }.map { ($0.fill, $0.aspect) }
    }

    /// Remembers the size picked in the player for a title. Picking the global size forgets the title's own, so
    /// it follows the global settings again.
    public static func remember(fill: VideoFill, aspect: PictureAspect, for scope: String,
                                globalFill: VideoFill, globalAspect: PictureAspect, defaults: UserDefaults = .standard,
                                incognito: Incognito = .shared) {
        guard incognito.remembers(title: scope) else { return }
        let entries = load(defaults)
        let own = (fill != globalFill || aspect != globalAspect) ? Entry(scope: scope, fill: fill, aspect: aspect) : nil
        // Already as asked: no write, and the title keeps its place (#8257).
        if entries.first(where: { $0.scope == scope }) == own { return }
        var kept = entries.filter { $0.scope != scope }
        if let own { kept.insert(own, at: 0) }
        save(Array(kept.prefix(limit)), defaults)
    }

    /// A subscription's address changed: its titles keep their sizes (`TitleSpeed.moveOrigin`).
    public static func moveOrigin(from old: URL, to new: URL, defaults: UserDefaults = .standard) {
        let entries = load(defaults)
        var seen = Set<String>()
        let moved = entries.compactMap { entry -> Entry? in
            let scope = EpisodeSkipSettings.rescope(entry.scope, from: old, to: new) ?? entry.scope
            return seen.insert(scope).inserted ? Entry(scope: scope, fill: entry.fill, aspect: entry.aspect) : nil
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
