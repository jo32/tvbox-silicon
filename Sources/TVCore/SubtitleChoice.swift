import Foundation

/// An explicit subtitle choice. Older records contain only AVPlayer's display name and language.
///
/// A pick is remembered three ways: for the title it was made in, for the source the title plays from (#6818), and as
/// the last one anywhere. A new episode takes the title's, a new title from the same source takes the source's, and
/// any other video the last one. Off belongs only to the title where it was picked, except the secondary
/// subtitle's, which is forgotten everywhere (#7296).
public struct SubtitleChoice: Equatable, Sendable, Codable {
    /// The title it was picked for (`Channel.skipScope`).
    public var scope: String
    public var name: String
    public var language: String?
    public var format: String?
    public var rendition: String?
    /// Forced, SDH or commentary (#6818); nil for a plain track and in older records.
    public var kind: TrackKind?

    public init(scope: String, name: String, language: String?, format: String? = nil, rendition: String? = nil, kind: TrackKind? = nil) {
        self.scope = scope; self.name = name; self.language = language; self.format = format; self.rendition = rendition
        self.kind = kind?.isEmpty == true ? nil : kind
    }

    init(scope: String, track: TrackLabel.Option) {
        self.init(scope: scope, name: track.title ?? track.displayName, language: track.language, format: track.format,
                  rendition: track.rendition, kind: track.kind)
    }

    /// Which of an episode's tracks is the picked one: the track with its name and language, else the first in its
    /// language. Nil when the episode has none like it, and its subtitles stay as the system set them.
    public func index(among tracks: [(name: String, language: String?)]) -> Int? {
        index(among: tracks, in: scope)
    }

    public func index(among tracks: [(name: String, language: String?)], in other: String?) -> Int? {
        match(tracks.map { TrackLabel.Option(displayName: $0.name, language: $0.language, title: nil) }, in: other)
    }

    public func match(_ tracks: [TrackLabel.Option], in other: String?) -> Int? {
        var candidates = TrackLanguage.candidates(language, among: tracks.map(\.language))
        if scope == other {
            let named = candidates.filter { (tracks[$0].title ?? tracks[$0].displayName) == name }
            let exact = named.filter { tracks[$0].format == format }
            if let rendition, let same = exact.first(where: { tracks[$0].rendition == rendition }) { return same }
            if let first = exact.first { return first }
            if let title = named.first { return title }
        }
        candidates = sameScript(candidates, of: tracks)
        if scope == other {
            if let format, let sameFormat = candidates.first(where: { tracks[$0].format == format }) { return sameFormat }
            // A pre-upgrade record may have AVPlayer's display name instead of the rendition title.
            if let legacy = candidates.first(where: { tracks[$0].displayName == name }) { return legacy }
        }
        // In its language, of the same kind where there is one: the plain subtitle, not the forced one listed first.
        return language == nil ? nil : TrackLanguage.closest(candidates, kinds: tracks.map(\.kind), wanted: kind ?? [])
    }

    /// Of `candidates`, those in the picked track's Chinese script. Files often tag both scripts `chi` and tell them
    /// apart by title alone, so by language the next show took whichever came first, mostly Traditional (#8705). A
    /// track that doesn't say comes next; all of them stay when nothing better is there.
    private func sameScript(_ candidates: [Int], of tracks: [TrackLabel.Option]) -> [Int] {
        func script(_ language: String?, _ title: String) -> String? {
            let (base, variant) = TrackLanguage.parts(language ?? "")
            guard base == "zh" else { return nil }
            let tag = variant.map { $0 == "hant" ? "zh-Hant" : "zh-Hans" } ?? "zh"
            return SubtitlePriority.script(language: tag, title: title.lowercased(), text: nil)
        }
        guard candidates.count > 1, let wanted = script(language, name) else { return candidates }
        let scripts = candidates.map { script(tracks[$0].language, tracks[$0].title ?? tracks[$0].displayName) }
        for script in [wanted, nil] where scripts.contains(script) {
            return zip(candidates, scripts).filter { $0.1 == script }.map(\.0)
        }
        return candidates
    }

    public enum Preference: Equatable, Codable, Sendable {
        case off
        case track(SubtitleChoice)
    }

    private static func titleKey(_ scope: String, key: String) -> String { key + ".title." + scope }
    private static func sourceKey(_ source: String, key: String) -> String { key + ".source." + source }

    /// The title's own pick, else the last one from its source (#6818), else the last language anywhere. Off belongs
    /// only to the title where it was picked — except the secondary's: turning it off forgets the source's and the
    /// last records too, so the next title does not turn it back on (#7296). `key` is the slot's record: the main
    /// subtitle's, or the secondary's (`secondaryKey`), kept apart so picking one never overwrites the other (#4168).
    public static func preference(for scope: String?, source: String? = nil, key: String? = nil,
                                  in defaults: UserDefaults = .standard) -> Preference? {
        let key = key ?? Self.key
        if let scope, let data = defaults.data(forKey: titleKey(scope, key: key)),
           let local = try? JSONDecoder().decode(Preference.self, from: data) { return local }
        // A saved order replaces cross-title guesses, including on the first play after upgrading.
        if key == Self.key, SubtitlePriorityList.isSaved(defaults) {
            guard let scope, let old = saved(in: defaults), old.scope == scope else { return nil }
            return .track(old)
        }
        if let source, !source.isEmpty, let data = defaults.data(forKey: sourceKey(source, key: key)),
           let choice = try? JSONDecoder().decode(SubtitleChoice.self, from: data) { return .track(choice) }
        return saved(key: key, in: defaults).map(Preference.track)
    }

    public static func remember(_ track: TrackLabel.Option?, for scope: String?, source: String? = nil, key: String? = nil,
                                in defaults: UserDefaults = .standard, incognito: Incognito = .shared) {
        guard incognito.remembers(title: scope) else { return }
        let key = key ?? Self.key
        keepOldTitleRecord(key: key, in: defaults)
        let choice = track.map { SubtitleChoice(scope: scope ?? "", track: $0) }
        if let scope {
            defaults.set(try? JSONEncoder().encode(choice.map(Preference.track) ?? .off),
                         forKey: titleKey(scope, key: key))
        }
        if let choice, choice.language != nil, let source, !source.isEmpty {
            defaults.set(try? JSONEncoder().encode(choice), forKey: sourceKey(source, key: key))
        }
        // The secondary subtitle is off unless picked, so turning it off is the lasting choice: forget the
        // source's and the last records, or the next title turns it back on (#7296). The main subtitle's Off
        // stays with its title (#6818).
        if choice == nil, key == secondaryKey {
            if let source, !source.isEmpty { defaults.removeObject(forKey: sourceKey(source, key: key)) }
            save(nil, key: key, in: defaults)
        } else if choice?.language != nil || scope == nil { save(choice, key: key, in: defaults) }
    }

    /// A subtitle file picked in the player (#6818): its language becomes the source's and the last one, so the next
    /// title picks the same language among its own tracks or files. The title's own record stays as it was: a file
    /// shown over the title's tracks turned off must not turn one of them on in its next episode.
    public static func rememberLanguage(of track: TrackLabel.Option, source: String?, key: String? = nil,
                                        in defaults: UserDefaults = .standard, incognito: Incognito = .shared) {
        guard incognito.remembers, track.language?.isEmpty == false else { return }
        let key = key ?? Self.key
        keepOldTitleRecord(key: key, in: defaults)
        let choice = SubtitleChoice(scope: "", track: track)
        if let source, !source.isEmpty { defaults.set(try? JSONEncoder().encode(choice), forKey: sourceKey(source, key: key)) }
        save(choice, key: key, in: defaults)
    }

    /// Preserve the old single-slot record for its series before replacing the last language.
    private static func keepOldTitleRecord(key: String, in defaults: UserDefaults) {
        if let old = saved(key: key, in: defaults), !old.scope.isEmpty,
           defaults.object(forKey: titleKey(old.scope, key: key)) == nil {
            defaults.set(try? JSONEncoder().encode(Preference.track(old)), forKey: titleKey(old.scope, key: key))
        }
    }

    public static let key = "player.subtitleChoice"
    /// The secondary subtitle's own record, beside the main one's (#4168).
    public static let secondaryKey = "player.secondarySubtitleChoice"

    /// The last choice made in the player's menu: a track, or nil for Off or none yet.
    public static func saved(key: String? = nil, in defaults: UserDefaults = .standard) -> SubtitleChoice? {
        defaults.data(forKey: key ?? Self.key).flatMap { try? JSONDecoder().decode(SubtitleChoice.self, from: $0) }
    }

    public static func save(_ choice: SubtitleChoice?, key: String? = nil, in defaults: UserDefaults = .standard) {
        let key = key ?? Self.key
        if let data = choice.flatMap({ try? JSONEncoder().encode($0) }) { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    /// The language the viewer last chose for subtitles here: the title's pick, the source's, or the last anywhere;
    /// nil after Off or without one.
    public static func language(for scope: String?, source: String?, in defaults: UserDefaults = .standard) -> (language: String, kind: TrackKind)? {
        guard case .track(let choice)? = preference(for: scope, source: source, in: defaults), let language = choice.language,
              !language.isEmpty else { return nil }
        return (language, choice.kind ?? [])
    }
}
