import Foundation

/// A catalog entry whose lyrics the listener can pick for a song (#3995): the lyrics found by themselves can belong to
/// another recording (a live cut, a cover, a different edit) and run out of time with what plays, or be another song's.
public struct MusicLyricsCandidate: Identifiable, Hashable, Codable, Sendable {
    public var platform: MusicPlatform
    public var songID: String
    public var title: String
    public var artists: [String]
    public var album: String?
    /// Seconds, as the catalog lists it.
    public var duration: Double?

    public var id: String { platform.rawValue + ":" + songID }
    public var artistLine: String { artists.joined(separator: " / ") }

    public init(platform: MusicPlatform, songID: String, title: String, artists: [String], album: String? = nil, duration: Double? = nil) {
        self.platform = platform; self.songID = songID; self.title = title; self.artists = artists
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }; self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
    }

    /// A search result's entry in `platform`; nil when that catalog didn't list it.
    public init?(_ track: MusicTrack, platform: MusicPlatform) {
        guard let songID = track.ids[platform] else { return nil }
        self.init(platform: platform, songID: songID, title: track.title, artists: track.artists, album: track.album, duration: track.duration)
    }
}

/// Lyrics to choose from: a search of the catalogs that have lyrics (QQ Music and NetEase), the entries closest to the
/// song playing first, then the catalogs' own order, taking turns between them.
public struct MusicLyricsSearch: Sendable {
    public typealias Catalog = MusicCatalogSource & MusicLyricsSource
    let catalogs: [any Catalog]
    let timeout: TimeInterval

    public init(catalogs: [any Catalog], timeout: TimeInterval = 8) { self.catalogs = catalogs; self.timeout = timeout }
    public init(transport: MusicTransport = URLSessionMusicTransport()) {
        self.init(catalogs: [QQMusicCatalog(transport: transport), NeteaseMusicCatalog(transport: transport)])
    }

    /// What the search starts with: the title and the first artist.
    public static func query(for track: MusicTrack) -> String {
        ([track.title] + track.artists.prefix(1)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The first page of each catalog's results for `query`, ranked against `track`. Catalogs that fail are left out.
    public func candidates(_ query: String, near track: MusicTrack?) async -> [MusicLyricsCandidate] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let timeout = timeout
        let lists = await withTaskGroup(of: (Int, [MusicLyricsCandidate]).self) { group in
            for (index, catalog) in catalogs.enumerated() {
                group.addTask {
                    let tracks = (try? await MusicHTTP.withTimeout(timeout) { try await catalog.search(query, page: 1) }) ?? []
                    return (index, tracks.compactMap { MusicLyricsCandidate($0, platform: catalog.platform) })
                }
            }
            var found = Array(repeating: [MusicLyricsCandidate](), count: catalogs.count)
            for await (index, list) in group { found[index] = list }
            return found
        }
        return Self.ranked(lists, near: track)
    }

    /// The lyrics of a chosen entry; nil when its catalog has none or doesn't answer.
    public func lyrics(for candidate: MusicLyricsCandidate) async -> MusicLyrics? {
        guard let catalog = catalogs.first(where: { $0.platform == candidate.platform }) else { return nil }
        let timeout = timeout
        return try? await MusicHTTP.withTimeout(timeout) { try await catalog.lyrics(songID: candidate.songID) }
    }

    /// Each catalog's list in its own order, merged: closest to `track` first, then by place in its list, the
    /// catalogs taking turns. Repeats go.
    static func ranked(_ lists: [[MusicLyricsCandidate]], near track: MusicTrack?) -> [MusicLyricsCandidate] {
        var entries: [(candidate: MusicLyricsCandidate, score: Int, place: Int, catalog: Int)] = []
        var seen = Set<String>()
        for (catalog, list) in lists.enumerated() {
            for (place, candidate) in list.enumerated() where seen.insert(candidate.id).inserted {
                entries.append((candidate, track.map { closeness(candidate, to: $0) } ?? 0, place, catalog))
            }
        }
        return entries.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.place != $1.place { return $0.place < $1.place }
            return $0.catalog < $1.catalog
        }.map(\.candidate)
    }

    /// How well an entry fits the song: the same title counts most (less for another version), then a shared artist,
    /// then a length within the usual tolerance.
    static func closeness(_ candidate: MusicLyricsCandidate, to track: MusicTrack) -> Int {
        var score = 0
        let title = MusicMatching.normalize(MusicMatching.baseTitle(candidate.title))
        let wanted = MusicMatching.normalize(MusicMatching.baseTitle(track.title))
        if !wanted.isEmpty, !title.isEmpty {
            // Another recording of the song (a live cut, a remix) has its own timing: it counts less.
            if title == wanted { score += MusicMatching.tags(in: candidate.title) == MusicMatching.tags(in: track.title) ? 4 : 2 }
            else if title.contains(wanted) || wanted.contains(title) { score += 1 }
        }
        let artists = Set(candidate.artists.map(MusicMatching.normalize).filter { !$0.isEmpty })
        if track.artists.contains(where: { artists.contains(MusicMatching.normalize($0)) }) { score += 2 }
        if let a = candidate.duration, let b = track.duration, abs(a - b) <= MusicMatching.durationTolerance(b) { score += 1 }
        return score
    }
}

/// The listener's lyrics settings for each song, by the song's ID: how far the lines run ahead of the audio, and the
/// lyrics picked in place of the ones found by themselves (#3995).
public struct MusicLyricsPreferences: @unchecked Sendable {
    public static let offsetsKey = "musicLyricsOffsets"
    public static let choicesKey = "musicLyricsChoices"
    public static let importsKey = "musicLyricsImports"
    /// Seconds either way an offset can go.
    public static let offsetLimit = 10.0
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func offset(for songID: String) -> Double {
        (defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double])?[songID] ?? 0
    }

    /// Keeps `value` rounded to a tenth of a second and held to ±10 s; 0 forgets it. Returns what was kept.
    @discardableResult public func setOffset(_ value: Double, for songID: String) -> Double {
        let kept = Self.clamped(value)
        var offsets = defaults.dictionary(forKey: Self.offsetsKey) as? [String: Double] ?? [:]
        offsets[songID] = kept == 0 ? nil : kept
        defaults.set(offsets, forKey: Self.offsetsKey)
        return kept
    }

    public static func clamped(_ value: Double) -> Double {
        let rounded = (value * 10).rounded() / 10
        return max(-offsetLimit, min(offsetLimit, rounded == 0 ? 0 : rounded))
    }

    public func choice(for songID: String) -> MusicLyricsCandidate? {
        guard let data = (defaults.dictionary(forKey: Self.choicesKey) as? [String: Data])?[songID] else { return nil }
        return try? JSONDecoder().decode(MusicLyricsCandidate.self, from: data)
    }

    /// Nil goes back to the lyrics found by themselves.
    public func setChoice(_ candidate: MusicLyricsCandidate?, for songID: String) {
        setImportedLyrics(nil, for: songID)
        var choices = defaults.dictionary(forKey: Self.choicesKey) as? [String: Data] ?? [:]
        choices[songID] = candidate.flatMap { try? JSONEncoder().encode($0) }
        defaults.set(choices, forKey: Self.choicesKey)
    }

    public func importedLyrics(for songID: String) -> MusicLyrics? {
        guard let data = (defaults.dictionary(forKey: Self.importsKey) as? [String: Data])?[songID] else { return nil }
        return try? JSONDecoder().decode(MusicLyrics.self, from: data)
    }

    /// Attribution can also name an online source; only a saved per-song import selects the import row.
    public func hasImportedLyrics(for songID: String) -> Bool {
        (defaults.dictionary(forKey: Self.importsKey) as? [String: Data])?[songID] != nil
    }

    public func setImportedLyrics(_ lyrics: MusicLyrics?, for songID: String) {
        var imports = defaults.dictionary(forKey: Self.importsKey) as? [String: Data] ?? [:]
        imports[songID] = lyrics.flatMap { try? JSONEncoder().encode($0) }
        defaults.set(imports, forKey: Self.importsKey)
        if lyrics != nil {
            var choices = defaults.dictionary(forKey: Self.choicesKey) as? [String: Data] ?? [:]
            choices.removeValue(forKey: songID)
            defaults.set(choices, forKey: Self.choicesKey)
        }
    }
}
