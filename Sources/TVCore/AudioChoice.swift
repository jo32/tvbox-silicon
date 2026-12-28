import AVFoundation
import Foundation

/// An explicit audio choice (#2184), remembered the way `SubtitleChoice` remembers subtitles: per title, with the
/// last language still applying to a new title. Without it the next episode falls back to whatever AVPlayer picks
/// first, which for a file with several dubs is often not the one the viewer chose (Italian, say).
public struct AudioChoice: Equatable, Sendable, Codable {
    /// The title it was picked for (`Channel.skipScope`).
    public var scope: String
    public var name: String
    public var language: String?
    public var format: String?
    public var rendition: String?
    /// Commentary (#6818); nil for a plain track and in older records.
    public var kind: TrackKind?

    public init(scope: String, name: String, language: String?, format: String? = nil, rendition: String? = nil, kind: TrackKind? = nil) {
        self.scope = scope; self.name = name; self.language = language; self.format = format; self.rendition = rendition
        self.kind = kind?.isEmpty == true ? nil : kind
    }

    /// Which of an episode's grouped tracks is the picked one: the track with its name and language, else the first
    /// in its language. Nil when the episode has none like it, and its audio stays as the system set it.
    public func index(among tracks: [(name: String, language: String?)]) -> Int? {
        index(among: tracks, in: scope)
    }

    public func index(among tracks: [(name: String, language: String?)], in other: String?) -> Int? {
        match(tracks.map { TrackLabel.Option(displayName: $0.name, language: $0.language, title: nil) }, in: other)
    }

    public func match(_ tracks: [TrackLabel.Option], in other: String?) -> Int? {
        let candidates = TrackLanguage.candidates(language, among: tracks.map(\.language))
        if scope == other {
            let named = candidates.filter { (tracks[$0].title ?? tracks[$0].displayName) == name }
            let exact = named.filter { tracks[$0].format == format }
            if let rendition, let same = exact.first(where: { tracks[$0].rendition == rendition }) { return same }
            if let first = exact.first { return first }
            if let title = named.first { return title }
            if let format, let sameFormat = candidates.first(where: { tracks[$0].format == format }) { return sameFormat }
            // A pre-upgrade record may have AVPlayer's display name instead of the rendition title.
            if let legacy = candidates.first(where: { tracks[$0].displayName == name }) { return legacy }
        }
        // In its language, of the same kind where there is one: the dub, not the commentary listed first.
        return language == nil ? nil : TrackLanguage.closest(candidates, kinds: tracks.map(\.kind), wanted: kind ?? [])
    }

    /// Which of an episode's ungrouped tracks is the picked one: the track with its name in this title, else the
    /// first in its language. Nil when the episode has none like it.
    public func match(_ choices: [UngroupedAudio.Choice], in other: String?) -> CMPersistentTrackID? {
        if scope == other, let named = choices.first(where: { $0.name == name }) { return named.id }
        guard language != nil else { return nil }
        let candidates = TrackLanguage.candidates(language, among: choices.map(\.language))
        return TrackLanguage.closest(candidates, kinds: choices.map { TrackKind.named($0.name) }, wanted: kind ?? []).map { choices[$0].id }
    }

    private static func titleKey(_ scope: String) -> String { key + ".title." + scope }
    private static func sourceKey(_ source: String) -> String { key + ".source." + source }

    /// The title's own pick, else the last one from its source (#6818), else the last language anywhere.
    public static func preference(for scope: String?, source: String? = nil, in defaults: UserDefaults = .standard) -> AudioChoice? {
        if let scope, let data = defaults.data(forKey: titleKey(scope)),
           let local = try? JSONDecoder().decode(AudioChoice.self, from: data) { return local }
        if let source, !source.isEmpty, let data = defaults.data(forKey: sourceKey(source)),
           let choice = try? JSONDecoder().decode(AudioChoice.self, from: data) { return choice }
        return saved(in: defaults)
    }

    /// Remembers a grouped track picked from the player's Audio menu.
    public static func remember(_ track: TrackLabel.Option?, for scope: String?, source: String? = nil, in defaults: UserDefaults = .standard,
                                incognito: Incognito = .shared) {
        store(track.map { AudioChoice(scope: scope ?? "", name: $0.title ?? $0.displayName, language: $0.language,
                                      format: $0.format, rendition: $0.rendition, kind: $0.kind) }, for: scope, source: source, in: defaults,
              incognito: incognito)
    }

    /// Remembers an ungrouped track picked from the player's Audio menu.
    public static func remember(_ choice: UngroupedAudio.Choice, for scope: String?, source: String? = nil, in defaults: UserDefaults = .standard,
                                incognito: Incognito = .shared) {
        store(AudioChoice(scope: scope ?? "", name: choice.name, language: choice.language, kind: TrackKind.named(choice.name)),
              for: scope, source: source, in: defaults, incognito: incognito)
    }

    private static func store(_ choice: AudioChoice?, for scope: String?, source: String?, in defaults: UserDefaults = .standard,
                              incognito: Incognito) {
        guard incognito.remembers(title: scope) else { return }
        // Preserve the old single-slot record for its series before replacing the last language.
        if let old = saved(in: defaults), !old.scope.isEmpty, defaults.object(forKey: titleKey(old.scope)) == nil {
            defaults.set(try? JSONEncoder().encode(old), forKey: titleKey(old.scope))
        }
        if let scope {
            if let choice { defaults.set(try? JSONEncoder().encode(choice), forKey: titleKey(scope)) }
            else { defaults.removeObject(forKey: titleKey(scope)) }
        }
        if let choice, choice.language != nil, let source, !source.isEmpty {
            defaults.set(try? JSONEncoder().encode(choice), forKey: sourceKey(source))
        }
        if choice?.language != nil || scope == nil { save(choice, in: defaults) }
    }

    public static let key = "player.audioChoice"

    /// The last choice made in the player's menu, or nil when none yet.
    public static func saved(in defaults: UserDefaults = .standard) -> AudioChoice? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AudioChoice.self, from: $0) }
    }

    public static func save(_ choice: AudioChoice?, in defaults: UserDefaults = .standard) {
        if let data = choice.flatMap({ try? JSONEncoder().encode($0) }) { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }
}
