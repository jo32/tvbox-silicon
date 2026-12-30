import Foundation

/// What a show's page was last left on (#4726): the season being watched, and the source it was playing from. A page
/// that always began at season one, at the first source the search ranked, meant finding both again on every visit.
/// Kept by the title's own id, for the shows opened most recently, in the profile's defaults: a handful, not a library.
public enum TitleChoice {
    public static let key = "discover.titleChoices"
    /// How many titles are kept; the one opened longest ago goes first.
    static let limit = 60

    struct Entry: Codable {
        var season: Int?
        var source: String?
        var opened: Date
    }

    public static func season(for title: String, defaults: UserDefaults = .standard) -> Int? {
        load(defaults)[title]?.season
    }

    /// The source's copy of the title last played, by its match id (`SourceTitleMatch.Candidate.id`).
    public static func source(for title: String, defaults: UserDefaults = .standard) -> String? {
        load(defaults)[title]?.source
    }

    /// The source a remembered match came from (a match id is its key, then its title there): the calendar asks
    /// for the source last chosen (#5853), even when it now lists the show under another copy.
    public static func sourceKey(of remembered: String) -> String {
        String(remembered.prefix { $0 != "\u{1F}" })
    }

    /// Whether `id` is the remembered match, or another copy from the same source.
    public static func isRemembered(_ id: String, remembered: String?) -> Bool {
        guard let remembered, !sourceKey(of: remembered).isEmpty else { return false }
        return id == remembered || sourceKey(of: id) == sourceKey(of: remembered)
    }

    /// The match to open on: the remembered one, else the same source's best copy, else the search's best.
    public static func preferred(remembered: String?, among ids: [String]) -> String? {
        ids.first { $0 == remembered } ?? ids.first { isRemembered($0, remembered: remembered) } ?? ids.first
    }

    /// Whether the page holds its automatic pick for the remembered source: asked, not yet answered, search
    /// still running, grace not run out. A decisive match arriving first used to settle the page and overwrite
    /// the memory (#5853); an answered, finished or expired wait never holds the page up.
    public static func waitsForRemembered(remembered: String?, among ids: [String], finished: Bool,
                                          graceExpired: Bool, rememberedAnswered: Bool) -> Bool {
        guard let remembered, !sourceKey(of: remembered).isEmpty,
              !finished, !graceExpired, !rememberedAnswered else { return false }
        return !ids.contains { isRemembered($0, remembered: remembered) }
    }

    /// A number below one is a special, not a season, and names nothing to open.
    public static func remember(season: Int, for title: String, defaults: UserDefaults = .standard, now: Date = Date(),
                                incognito: Incognito = .shared) {
        guard season > 0 else { return }
        update(title, defaults, now, incognito) { $0.season = season }
    }

    public static func remember(source: String, for title: String, defaults: UserDefaults = .standard, now: Date = Date(),
                                incognito: Incognito = .shared) {
        guard !source.isEmpty else { return }
        update(title, defaults, now, incognito) { $0.source = source }
    }

    /// One title's entry changed, its date brought up to now; the oldest goes once there are too many.
    private static func update(_ title: String, _ defaults: UserDefaults, _ now: Date, _ incognito: Incognito,
                               _ change: (inout Entry) -> Void) {
        guard incognito.remembers, !title.isEmpty else { return }
        var entries = load(defaults)
        var entry = entries[title] ?? Entry(season: nil, source: nil, opened: now)
        change(&entry)
        entry.opened = now
        entries[title] = entry
        if entries.count > limit {
            let stale = entries.sorted { $0.value.opened < $1.value.opened }.prefix(entries.count - limit)
            for (key, _) in stale { entries[key] = nil }
        }
        save(entries, defaults)
    }

    static func load(_ defaults: UserDefaults) -> [String: Entry] {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries
    }

    static func save(_ entries: [String: Entry], _ defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: key)
    }
}
