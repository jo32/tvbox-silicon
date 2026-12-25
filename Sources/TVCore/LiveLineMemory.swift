import Foundation

/// The live line a viewer switched to, or the one that actually played, remembered per channel so returning to it
/// starts on the line that worked (#7325, #8326). A playlist's first line is often an HTTP-FLV address that buffers
/// without a picture on some devices, while a later HLS line plays; asking the viewer to switch by hand on every
/// visit is the bug.
///
/// Keyed by the channel's stable identity (source, group, name), never by its address: playlists renew their URLs.
/// Both the remembered line's address and its position are kept — the address survives a reorder of the lines, the
/// position survives a renewal that only changed hosts. A manual choice is never replaced by an automatic memory,
/// and a locked line is not replaced by either. Kept in the active profile's defaults, like the last channel: every
/// call takes those defaults, so nothing falls back to the standard ones outside the profile.
///
/// In Incognito (#3021) nothing is remembered automatically: the line that played would save the channel's name and
/// address, which is a record of what was watched. A line the viewer chooses or locks is kept on purpose, as favorites
/// are, and forgetting one only removes.
public enum LiveLineMemory {
    /// How a line came to be remembered: chosen by the viewer, or the line that played when the channel opened.
    public enum Source: String, Codable, Sendable {
        case manual, automatic
    }

    /// What is remembered for one channel.
    public struct Remembered: Equatable, Sendable {
        public let url: String
        public let index: Int
        public let source: Source
        public let locked: Bool
    }

    private struct Entry: Codable {
        var scope: String
        var url: String
        var index: Int
        var source: Source?
        var locked: Bool?

        init(scope: String, url: String, index: Int, source: Source, locked: Bool) {
            self.scope = scope; self.url = url; self.index = index; self.source = source; self.locked = locked
        }

        private enum CodingKeys: String, CodingKey { case scope, url, index, source, locked }

        /// Entries saved before #8326 carry no `source` or `locked`: they were explicit choices, so they read as a
        /// manual, unlocked line.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            scope = try container.decode(String.self, forKey: .scope)
            url = try container.decode(String.self, forKey: .url)
            index = try container.decode(Int.self, forKey: .index)
            source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .manual
            locked = try container.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        }

        var remembered: Remembered {
            Remembered(url: url, index: index, source: source ?? .manual, locked: locked ?? false)
        }
    }

    /// The key in the profile's defaults.
    public static let key = "player.liveLines.v1"
    /// Newest channels kept; older ones start on their first line again.
    private static let limit = 400

    /// A channel's identity across line switches and address renewals.
    public static func scope(sourceID: String?, group: String, name: String) -> String {
        "\(sourceID ?? "")|\(group)|\(name)"
    }

    /// The line to start on for this channel, when one was remembered and is still among its lines.
    /// `byIndex` is false when the lines were sorted (#5516): their places say nothing then, only the address does.
    public static func startIndex(for scope: String, lines: [Channel], byIndex: Bool = true, defaults: UserDefaults) -> Int? {
        guard lines.count > 1, let entry = load(defaults).first(where: { $0.scope == scope }) else { return nil }
        // Prefer the address: a reorder must not pick a different line that happens to share the index.
        if let byURL = lines.firstIndex(where: { $0.url.absoluteString == entry.url }) { return byURL }
        // A renewal can change the host while keeping the order; the index is a safe fallback then.
        return byIndex && lines.indices.contains(entry.index) ? entry.index : nil
    }

    /// What is remembered for `scope`, if anything: where it points, how it was remembered, and whether it's pinned.
    public static func remembered(for scope: String, defaults: UserDefaults) -> Remembered? {
        load(defaults).first(where: { $0.scope == scope })?.remembered
    }

    /// Remembers a line. An explicit choice (`.manual`) is the viewer's and is never replaced by an automatically
    /// remembered one (`.automatic`), and an automatically remembered one never replaces a locked line or a manual
    /// choice. A channel with one line has nothing to remember. `locked` keeps the existing lock when left nil.
    /// An automatic one is not saved at all while `incognito` is on.
    public static func remember(_ index: Int, of lines: [Channel], scope: String, source: Source = .manual,
                                locked: Bool? = nil, defaults: UserDefaults, incognito: Incognito = .shared) {
        guard lines.indices.contains(index), lines.count > 1 else { return }
        if source == .automatic, !incognito.remembers { return }
        let existing = load(defaults).first { $0.scope == scope }
        if source == .automatic, let existing, existing.source == .manual || (existing.locked ?? false) { return }
        let entry = Entry(scope: scope, url: lines[index].url.absoluteString, index: index, source: source,
                          locked: locked ?? existing?.locked ?? false)
        store(entry, defaults)
    }

    /// Puts `entry` first, in place of any entry for its channel, keeping the newest `limit` channels.
    private static func store(_ entry: Entry, _ defaults: UserDefaults) {
        var entries = load(defaults).filter { $0.scope != entry.scope }
        entries.insert(entry, at: 0)
        save(Array(entries.prefix(limit)), defaults)
    }

    /// Pins a line for a channel (often the one playing now), so automatic memories and fallbacks do not replace it.
    /// A channel with one line has nothing to lock; returns whether it was locked.
    ///
    /// Locking doesn't change who chose the line (#8326 review): when the line is the one already remembered, it keeps
    /// that entry's `source`; otherwise it takes `source`, which the caller sets by how the line playing was reached
    /// (`.manual` when the viewer picked it, `.automatic` when it opened by itself or a fallback moved to it). So a line
    /// that was remembered automatically is automatic again once unlocked, and the next line that plays replaces it.
    /// A lock is the viewer's own act, so it is kept in Incognito too, as a manual choice is.
    @discardableResult
    public static func lock(_ index: Int, of lines: [Channel], scope: String, source: Source = .manual,
                            defaults: UserDefaults) -> Bool {
        guard lines.indices.contains(index), lines.count > 1 else { return false }
        let url = lines[index].url.absoluteString
        let existing = load(defaults).first { $0.scope == scope }
        let owner: Source = existing.flatMap { entry -> Source? in entry.url == url ? (entry.source ?? .manual) : nil } ?? source
        store(Entry(scope: scope, url: url, index: index, source: owner, locked: true), defaults)
        return true
    }

    /// Pins or unpins the line already remembered for `scope`; false when nothing was remembered for it.
    @discardableResult
    public static func setLocked(_ locked: Bool, for scope: String, defaults: UserDefaults) -> Bool {
        var entries = load(defaults)
        guard let index = entries.firstIndex(where: { $0.scope == scope }) else { return false }
        entries[index].locked = locked
        save(entries, defaults)
        return true
    }

    /// Forgets the line remembered for `scope`, so the channel starts from its own order (or the fastest measured
    /// line) again.
    public static func clear(_ scope: String, defaults: UserDefaults) {
        let entries = load(defaults)
        let kept = entries.filter { $0.scope != scope }
        guard kept.count != entries.count else { return }
        save(kept, defaults)
    }

    /// Forgets every remembered line.
    public static func clearAll(defaults: UserDefaults) {
        save([], defaults)
    }

    /// When the line that opened counts as having played, so it may be remembered automatically (#8326 review): an item
    /// that reports ready may still never show a frame (an FLV line that buffers without a picture), so readiness alone
    /// never counts. It counts once the player is playing with its picture shown (or a radio stream's sound revealed),
    /// or once mpv or AetherEngine draws its first frame. Kept per play and per line, so each line that opens is
    /// confirmed at most once, and a stall before the picture shows starts the wait for playing over.
    public struct PlayCheck: Sendable {
        public enum Event: Sendable, Equatable {
            /// AVPlayer's item is ready to play: not enough by itself.
            case itemReady
            /// AVPlayer is playing (`timeControlStatus == .playing`).
            case playing
            /// AVPlayer is paused or waiting again.
            case notPlaying
            /// The picture was revealed (a frame is on screen, or a stream with no picture plays its sound).
            case picture
            /// mpv or AetherEngine drew its first frame.
            case engineFirstFrame
        }

        private var attempt: UUID?
        private var line: Int?
        private var playing = false
        private var picture = false
        private var confirmed = false

        public init() {}

        /// Notes `event` for `line` of the play `attempt`; true only the first time that line's playback is confirmed.
        public mutating func note(_ event: Event, line: Int, attempt: UUID) -> Bool {
            if self.attempt != attempt || self.line != line { self = PlayCheck(); self.attempt = attempt; self.line = line }
            switch event {
            case .itemReady: break
            case .playing: playing = true
            case .notPlaying: playing = false
            case .picture: picture = true
            case .engineFirstFrame: playing = true; picture = true
            }
            guard playing, picture, !confirmed else { return false }
            confirmed = true
            return true
        }
    }

    private static func load(_ defaults: UserDefaults) -> [Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private static func save(_ entries: [Entry], _ defaults: UserDefaults) {
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
