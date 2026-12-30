import Foundation

/// What the podcast-update check last saw of a show: its newest episodes' keys and dates, a fixed number of them.
/// Kept apart from the subscriptions, so their sync and backup shapes never change, and never synced: each device
/// keeps its own.
public struct PodcastSeen: Codable, Hashable, Sendable {
    /// Digest of the complete episode GUID to its publication date.
    public var episodes: [String: Date]

    public init(episodes: [String: Date] = [:]) { self.episodes = episodes }

    /// The oldest date written down: an unseen episode no newer than this is one the check let go of (or a feed's
    /// back catalogue arriving late), not a new one.
    public var oldest: Date? { episodes.values.min() }
}

/// A subscribed show with episodes out that its baseline had not seen, newest first.
public struct PodcastUpdate: Hashable, Sendable, Identifiable {
    public struct Episode: Hashable, Sendable {
        public let guid: String
        public let title: String
        public let published: Date
    }

    public let feed: URL
    /// The show's name, as the subscription has it.
    public let show: String
    public let episodes: [Episode]
    public var id: String { feed.absoluteString }

    public init(feed: URL, show: String, episodes: [Episode]) {
        self.feed = feed; self.show = show; self.episodes = episodes
    }
}

/// The podcast-update check's memory and arithmetic (#8219): which subscribed shows published new episodes since the
/// last check, as the follow-update check does for followed series (`FollowUpdates`, #1186). The episodes are the
/// ones the podcast library already fetched (`PodcastLibrary.refresh`); this only compares them with a baseline kept
/// in user defaults of its own, so it is a pure function of the shows, their episodes, the baseline and the time.
///
/// The baseline only moves with a check. A show seen for the first time is written down silently, so a new
/// subscription (or the first check after an update) never announces the episodes already out. It is bounded: each
/// show keeps its newest `rememberedPerShow` episodes, with fixed-size keys, and shows no longer
/// subscribed or turned off are dropped.
public enum PodcastUpdates {
    static let storageKey = "podcastUpdateBaseline"
    /// How many of a show's newest episodes the baseline keeps.
    public static let rememberedPerShow = 30
    /// An episode published longer ago than this is never news, whatever the baseline says: a feed that changed its
    /// keys, or a show turned back on, would otherwise announce its back catalogue.
    public static let maxAge: TimeInterval = 30 * 24 * 3600

    public static func loadBaseline(from defaults: UserDefaults) -> [String: PodcastSeen] {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([String: PodcastSeen].self, from: data) else { return [:] }
        return saved
    }

    public static func saveBaseline(_ baseline: [String: PodcastSeen], to defaults: UserDefaults) {
        if baseline.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(try? JSONEncoder().encode(baseline), forKey: storageKey)
        }
    }

    public static func key(_ value: String) -> String { PluginChecksum.sha256(Data(value.utf8)) }

    /// Keep only one batch of histories in memory. An interrupted run never advances the baseline.
    @MainActor public static func scan(shows: [PodcastShow], defaults: UserDefaults, now: Date,
                                       allowed: @MainActor @Sendable @escaping () -> Bool,
                                       read: @MainActor @Sendable @escaping (URL) async -> [PodcastEpisode]) async -> [PodcastUpdate]? {
        guard allowed(), !Task.isCancelled else { return nil }
        let previous = loadBaseline(from: defaults)
        var next: [String: PodcastSeen] = [:]
        var updates: [PodcastUpdate] = []
        var remaining = shows.filter(\.isEnabled)[...]
        while !remaining.isEmpty {
            let batch = Array(remaining.prefix(4))
            remaining = remaining.dropFirst(batch.count)
            let histories = await withTaskGroup(of: (String, [PodcastEpisode]).self) { group in
                for show in batch {
                    group.addTask {
                        guard await allowed(), !Task.isCancelled else { return (show.id, []) }
                        return (show.id, await read(show.feed))
                    }
                }
                var result: [String: [PodcastEpisode]] = [:]
                for await (id, episodes) in group { result[id] = episodes }
                return result
            }
            guard allowed(), !Task.isCancelled else { return nil }
            let result = evaluate(shows: batch, episodes: histories, baseline: previous, now: now)
            next.merge(result.baseline) { _, new in new }
            updates += result.updates
        }
        saveBaseline(next, to: defaults)
        return updates
    }

    /// Compares the shows' episodes with the baseline. Returns the shows with new episodes, in the order of `shows`,
    /// and the baseline as this check leaves it: every enabled show with episodes written down as it stands now,
    /// shows no longer subscribed or turned off dropped, and a show without episodes in hand keeping what it had.
    /// `episodes`: by feed address (`PodcastShow.id`), as `PodcastLibrary.episodes` holds them.
    public static func evaluate(shows: [PodcastShow], episodes: [String: [PodcastEpisode]], baseline: [String: PodcastSeen],
                                now: Date) -> (updates: [PodcastUpdate], baseline: [String: PodcastSeen]) {
        var updates: [PodcastUpdate] = []
        var next: [String: PodcastSeen] = [:]
        let since = now.addingTimeInterval(-maxAge)
        for show in shows where show.isEnabled {
            // Episodes without a date can't be told apart from old ones: they are neither news nor written down.
            let dated: [(PodcastEpisode, Date)] = (episodes[show.id] ?? []).compactMap { episode in
                episode.published.map { (episode, $0) }
            }
            guard !dated.isEmpty else {
                if let kept = baseline[key(show.id)] { next[key(show.id)] = kept }
                continue
            }
            var merged = baseline[key(show.id)]?.episodes ?? [:]
            for (episode, published) in dated { merged[key(episode.guid)] = published }
            next[key(show.id)] = PodcastSeen(episodes: newest(merged))
            guard let old = baseline[key(show.id)] else { continue }
            let cutoff = old.oldest
            var announced = Set<String>()
            let fresh = dated.filter { pair in
                let entry = key(pair.0.guid)
                guard old.episodes[entry] == nil, pair.1 >= since else { return false }
                if let cutoff, pair.1 <= cutoff { return false }
                return announced.insert(entry).inserted
            }
            .sorted { ($0.1, $0.0.guid) > ($1.1, $1.0.guid) }
            .map { PodcastUpdate.Episode(guid: $0.0.guid, title: $0.0.title, published: $0.1) }
            if !fresh.isEmpty { updates.append(PodcastUpdate(feed: show.feed, show: show.title, episodes: fresh)) }
        }
        return (updates, next)
    }

    /// The newest `rememberedPerShow` entries; ties keep the lower key, so every device trims alike.
    static func newest(_ entries: [String: Date]) -> [String: Date] {
        guard entries.count > rememberedPerShow else { return entries }
        let kept = entries.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(rememberedPerShow)
        return Dictionary(kept.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// One whole check against saved defaults: the baseline read, compared, written back, and the shows with news
    /// returned. With alerts off (or not allowed) the baseline is removed, so turning them on later starts from a
    /// silent first look instead of announcing what came out meanwhile. With Incognito on nothing is read or
    /// written and nothing is returned.
    @discardableResult
    public static func check(shows: [PodcastShow], episodes: [String: [PodcastEpisode]], defaults: UserDefaults,
                             now: Date, alerting: Bool, incognito: Incognito) -> [PodcastUpdate] {
        guard incognito.remembers(.music) else { return [] }
        guard alerting else {
            saveBaseline([:], to: defaults)
            return []
        }
        let result = evaluate(shows: shows, episodes: episodes, baseline: loadBaseline(from: defaults), now: now)
        saveBaseline(result.baseline, to: defaults)
        return result.updates
    }
}
