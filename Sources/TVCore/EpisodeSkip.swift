import Foundation

/// A part of one episode the viewer has skipped besides its intro and outro, such as an ad in the middle (#3223).
public struct SkippedPart: Codable, Hashable, Sendable {
    /// The episode it is in and the line that episode is from (`episode(of:)`): another line's copy may have no ad there,
    /// and a title's other episodes surely don't.
    public var episode: String
    public var start: Double
    public var end: Double
    public init(episode: String, start: Double, end: Double) { self.episode = episode; self.start = start; self.end = end }

    public static func episode(of context: PlaybackHistoryContext) -> String { context.episodeFlag + "|" + context.episodeName }

    /// The one file `context` plays, whatever its title: "HD, episode 1" alone names an episode of any number of titles.
    public static func file(of context: PlaybackHistoryContext) -> String {
        String(decoding: (try? JSONEncoder().encode([context.id, context.episodeFlag, context.episodeID, context.episodeName])) ?? Data(), as: UTF8.self)
    }

    /// The part two typed times make, nil unless the video has room for it.
    public static func between(_ start: Double?, _ end: Double?, episode: String, duration: Double) -> Self? {
        guard let start, let end, start >= 0, start < end, duration.isFinite, end <= duration else { return nil }
        return Self(episode: episode, start: start, end: end)
    }
}

public struct EpisodeSkipSettings: Codable, Equatable, Sendable {
    /// Local title times changed; cloud adoption deliberately does not post this notification.
    public static let changed = Notification.Name("EpisodeSkipSettings.changed")
    public var enabled: Bool
    public var introEnd: Double
    /// Store the distance from the end so episodes with different lengths remain usable.
    public var outroLength: Double
    /// Where the intro begins: 0 for the start; later after a cold open, which then plays (#2653).
    public var introStart: Double
    /// How long the video runs on after the outro ends, as a distance from the end: 0 when the outro runs to the end;
    /// more for a scene after the credits, which then plays (#2653).
    public var outroTail: Double
    /// Other parts to skip, each in one episode of the title (#3223).
    public var parts: [SkippedPart]

    public init(enabled: Bool = false, introEnd: Double = 0, outroLength: Double = 0, introStart: Double = 0, outroTail: Double = 0,
                parts: [SkippedPart] = []) {
        self.enabled = enabled; self.introEnd = introEnd; self.outroLength = outroLength
        self.introStart = introStart; self.outroTail = outroTail; self.parts = parts
    }

    /// The other parts of `episode`, in their order.
    public func otherParts(in episode: String?) -> [SkippedPart] {
        parts.filter { $0.episode == episode }.sorted { $0.start < $1.start }
    }

    // Times saved before the intro had a start and the outro an end have neither key, nor any other parts.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        introEnd = try values.decode(Double.self, forKey: .introEnd)
        outroLength = try values.decode(Double.self, forKey: .outroLength)
        introStart = try values.decodeIfPresent(Double.self, forKey: .introStart) ?? 0
        outroTail = try values.decodeIfPresent(Double.self, forKey: .outroTail) ?? 0
        parts = try values.decodeIfPresent([SkippedPart].self, forKey: .parts) ?? []
    }

    /// Where the outro starts and ends in a video `duration` long.
    public func outro(in duration: Double) -> ClosedRange<Double>? {
        guard outroLength > 0, duration > outroLength else { return nil }
        return (duration - outroLength)...(duration - min(outroTail, outroLength))
    }

    /// Where the players' progress bars mark the intro's end and the outro's start (#4420), and where each other part
    /// of `episode` starts, in seconds: none while skipping is off, and only the times this video has room for.
    public func barMarks(duration: Double, episode: String? = nil) -> [Double] {
        guard enabled, duration.isFinite, duration > 0 else { return [] }
        var marks: [Double] = []
        if introEnd > 0, introEnd < duration { marks.append(introEnd) }
        marks += otherParts(in: episode).map(\.start).filter { $0 < duration }
        if let outro = outro(in: duration) { marks.append(outro.lowerBound) }
        return marks
    }

    /// Any times the video has room for, as long as the intro ends before the outro starts. Limits on their length
    /// (five minutes, a quarter of the video, 60% left between) refused the right times for short episodes, such as
    /// an anime's 90-second opening in a 12-minute episode (#1003).
    public func validationError(duration: Double) -> String? {
        guard duration.isFinite, duration > 0 else { return L10n.text("Wait for the video duration. Live streams cannot use skipping.") }
        guard introEnd.isFinite, outroLength.isFinite, introStart.isFinite, outroTail.isFinite, introEnd >= 0, outroLength >= 0,
              introStart >= 0, outroTail >= 0 else { return L10n.text("Enter a valid time such as 01:30.") }
        guard introStart == 0 || introStart < introEnd else { return L10n.text("The intro must start before it ends.") }
        guard outroTail == 0 || outroTail < outroLength else { return L10n.text("The outro must start before it ends.") }
        guard introEnd + outroLength < duration else { return L10n.text("The intro must end before the outro starts.") }
        return nil
    }

    /// Whether this title has an intro or an outro to skip. Switched on without either, nothing is skipped (#1405).
    public var hasTimes: Bool { introEnd > 0 || outroLength > 0 }

    /// What the players' menus say beside Skip Intro / Outro (#1488): Off, Not Set, or the times, the outro as the time
    /// left when it starts ("Intro 01:30 · Outro −02:00"), which holds for every episode.
    public var summary: String {
        guard enabled else { return L10n.text("Off") }
        guard hasTimes || !self.parts.isEmpty else { return L10n.text("Not set") }
        var parts: [String] = []
        if introEnd > 0 {
            parts.append(L10n.text("Intro %@", (introStart > 0 ? Self.formatTime(introStart) + "–" : "") + Self.formatTime(introEnd)))
        }
        if outroLength > 0 {
            parts.append(L10n.text("Outro %@", "−" + Self.formatTime(outroLength) + (outroTail > 0 ? "–−" + Self.formatTime(outroTail) : "")))
        }
        if !self.parts.isEmpty { parts.append(L10n.text("Other Parts")) }
        return parts.joined(separator: " · ")
    }

    /// These settings with the intro ending, or the outro starting, at `position`, and switched on: what Apple TV's
    /// "Intro Ends Here" saves, where there is no keyboard for a time (#808). Nil where the rules above refuse it.
    public func marking(intro: Bool, at position: Double, duration: Double) -> Self? {
        guard position.isFinite, duration.isFinite, position >= 0, position <= duration else { return nil }
        var value = self
        value.enabled = true
        if intro {
            value.introEnd = position.rounded(.down)
            if value.introStart >= value.introEnd { value.introStart = 0 }
        } else {
            value.outroLength = (duration - position).rounded(.up)
            if value.outroTail >= value.outroLength { value.outroTail = 0 }
        }
        return value.validationError(duration: duration) == nil ? value : nil
    }

    public static func parseTime(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(part), number <= 86_400,
                  index == 0 || number < 60 else { return nil }
            total = total * 60 + number
            guard total <= 86_400 else { return nil }
        }
        return Double(total)
    }

    public static func formatTime(_ time: Double) -> String {
        guard time.isFinite, (0...86_400).contains(time) else { return "00:00" }
        let seconds = Int(time.rounded(.down))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    public static func scope(origin: URL, source: String, video: String) -> String {
        // JSON encoding avoids collisions between identifiers containing delimiters.
        String(data: try! JSONEncoder().encode([origin.absoluteString, source, video]), encoding: .utf8)!
    }

    public static func load(scope: String, defaults: UserDefaults = .standard) -> Self {
        // Do not migrate a global time into every work: it belongs to an unknown previous film.
        let data = EpisodeSkipStore.for(defaults).map { $0.data(scope) } ?? defaults.data(forKey: titlePrefix + scope)
        var value = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
        value.enabled = isAutomatic(defaults: defaults)
        return value
    }

    /// The one switch for every title (Settings › Playback, and each title's sheet): on, the times saved for a title,
    /// and the credits a source marks, are skipped.
    public static func isAutomatic(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: "episodeSkip.auto.v2") as? Bool ?? loadGlobal(defaults: defaults).enabled
    }

    public static func setAutomatic(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: "episodeSkip.auto.v2")
    }

    public static func loadGlobal(defaults: UserDefaults = .standard) -> Self {
        defaults.data(forKey: "episodeSkip.global.v1").flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    public func saveGlobal(defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: "episodeSkip.global.v1")
    }

    public func save(scope: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        if let store = EpisodeSkipStore.for(defaults) { store.set([scope: data]) } else { defaults.set(data, forKey: Self.titlePrefix + scope) }
        defaults.set(enabled, forKey: "episodeSkip.auto.v2")
        NotificationCenter.default.post(name: Self.changed, object: defaults)
    }
    public static func remove(scope: String, defaults: UserDefaults = .standard) {
        if let store = EpisodeSkipStore.for(defaults) { store.set([scope: nil]) } else { defaults.removeObject(forKey: titlePrefix + scope) }
        NotificationCenter.default.post(name: Self.changed, object: defaults)
    }

    /// Only a title's times travel: `enabled` is the device's global automatic-skipping preference.
    public struct Times: Codable, Equatable, Sendable {
        public var introEnd: Double
        public var outroLength: Double
        public var introStart: Double
        public var outroTail: Double
        /// Nil for a title without any, as in times synced before there were other parts.
        public var parts: [SkippedPart]?

        init(_ settings: EpisodeSkipSettings) {
            introEnd = settings.introEnd; outroLength = settings.outroLength
            introStart = settings.introStart; outroTail = settings.outroTail
            parts = settings.parts.isEmpty ? nil : settings.parts
        }

        var settings: EpisodeSkipSettings {
            EpisodeSkipSettings(introEnd: introEnd, outroLength: outroLength, introStart: introStart, outroTail: outroTail, parts: parts ?? [])
        }
    }

    /// The same subscription/source/title identity as playback history, never an episode's stream URL.
    public static func syncValues(defaults: UserDefaults = .standard) -> [String: Times] {
        var values: [String: Times] = [:]
        for (scope, data) in saved(defaults) {
            guard let parts = try? JSONDecoder().decode([String].self, from: Data(scope.utf8)), parts.count == 3,
                  let settings = try? JSONDecoder().decode(Self.self, from: data) else { continue }
            values[scope] = Times(settings)
        }
        return values
    }

    /// Replaces scoped times after a ledger merge, including removals, without touching either global key.
    public static func adopt(_ items: [CloudSyncItem<Times>], defaults: UserDefaults = .standard) {
        let next = Dictionary(items.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
        let current = syncValues(defaults: defaults)
        var changes: [String: Data?] = [:]
        for scope in current.keys where next[scope] == nil { changes[scope] = .some(nil) }
        for (scope, times) in next where current[scope] != times {
            guard let data = try? JSONEncoder().encode(times.settings) else { continue }
            changes[scope] = data
        }
        write(changes, defaults: defaults)
    }

    /// Where each title's times are kept: rows of the profile's `UserDatabase` once `keep(in:for:)` named it, else
    /// one UserDefaults key per title.
    static let titlePrefix = "episodeSkip.v1."

    /// Every title's saved times by scope, as saved.
    static func saved(_ defaults: UserDefaults) -> [String: Data] {
        if let store = EpisodeSkipStore.for(defaults) { return store.all() }
        var values: [String: Data] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(titlePrefix) {
            if let data = value as? Data { values[String(key.dropFirst(titlePrefix.count))] = data }
        }
        return values
    }

    /// Saves or (nil) removes titles' times, all at once.
    static func write(_ changes: [String: Data?], defaults: UserDefaults) {
        guard !changes.isEmpty else { return }
        if let store = EpisodeSkipStore.for(defaults) { return store.set(changes) }
        for (scope, data) in changes {
            if let data { defaults.set(data, forKey: titlePrefix + scope) } else { defaults.removeObject(forKey: titlePrefix + scope) }
        }
    }

    /// Keeps the titles' times saved with `defaults` in the `UserDatabase` at `database` from now on, copying the
    /// UserDefaults keys there the first time (and leaving them as they are, for an older build); nil goes back to
    /// the keys. A file that can't be opened keeps the keys too.
    ///
    /// Not on Apple TV: there the database lives in Caches, which the system may empty, while UserDefaults is kept, and
    /// the times are few and small.
    public static func keep(in database: URL?, for defaults: UserDefaults) {
        #if os(tvOS)
        return
        #else
        EpisodeSkipStore.attach(database, to: defaults)
        #endif
    }

    /// Forgets every title's times (QA's fresh player settings).
    public static func removeAllTitles(defaults: UserDefaults) {
        write(saved(defaults).mapValues { _ -> Data? in nil }, defaults: defaults)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(titlePrefix) { defaults.removeObject(forKey: key) }
    }

    /// `scope` under a subscription's new address when it was saved under `old`; nil when it belongs to another one.
    /// A subscription whose address the viewer changed (#982) keeps what was saved against its sources this way.
    public static func rescope(_ scope: String, from old: URL, to new: URL) -> String? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(scope.utf8)), parts.count == 3,
              parts[0] == old.absoluteString else { return nil }
        return Self.scope(origin: new, source: parts[1], video: parts[2])
    }

    /// Saved scope keys with `old` moved to `new`, in their order, without repeats.
    static func rescope(_ scopes: [String], from old: URL, to new: URL) -> [String] {
        var seen = Set<String>()
        return scopes.map { rescope($0, from: old, to: new) ?? $0 }.filter { seen.insert($0).inserted }
    }

    /// Moves the intro and outro times saved for a subscription's videos to its new address. Times already saved
    /// under the new one stay.
    public static func moveOrigin(from old: URL, to new: URL, defaults: UserDefaults = .standard) {
        let saved = saved(defaults)
        var changes: [String: Data?] = [:]
        for (key, value) in saved {
            guard let scope = rescope(key, from: old, to: new) else { continue }
            if saved[scope] == nil, changes[scope] ?? nil == nil { changes[scope] = value }
            if changes[key] == nil { changes[key] = .some(nil) }
        }
        write(changes, defaults: defaults)
        NotificationCenter.default.post(name: Self.changed, object: defaults)
    }
}

/// Each title's skip times in a profile's `UserDatabase`: all in memory (a few hundred small values), so the player
/// reads them without waiting on the file, and each change written as rows in the background.
final class EpisodeSkipStore: @unchecked Sendable {
    private var database: Database
    let url: URL
    private let lock = NSLock()
    private let databaseLock = NSLock()
    private var values: [String: Data]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stores: [ObjectIdentifier: (defaults: UserDefaults, store: EpisodeSkipStore)] = [:]

    /// The store `defaults`' titles are kept in; nil keeps them in `defaults`.
    static func `for`(_ defaults: UserDefaults) -> EpisodeSkipStore? {
        lock.withLock { stores[ObjectIdentifier(defaults)]?.store }
    }

    static func attach(_ url: URL?, to defaults: UserDefaults) {
        let key = ObjectIdentifier(defaults)
        guard let url else { return lock.withLock { stores[key] = nil } }
        if lock.withLock({ stores[key]?.store.url == url.standardizedFileURL }) { return }
        let store = UserDatabase.open(url).flatMap { EpisodeSkipStore(database: $0, url: url.standardizedFileURL, importing: defaults) }
        lock.withLock { stores[key] = store.map { (defaults, $0) } }
    }

    private init?(database: Database, url: URL, importing defaults: UserDefaults) {
        self.database = database; self.url = url
        let prefix = EpisodeSkipSettings.titlePrefix
        do {
            values = try database.write { db in
                try UserDatabase.importOnce("episodeSkip", db) {
                    for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
                        guard let data = value as? Data else { continue }
                        try db.execute("INSERT OR REPLACE INTO skip_times(scope, settings) VALUES (?, ?)", [.text(String(key.dropFirst(prefix.count))), .blob(data)])
                    }
                }
                var values: [String: Data] = [:]
                for (scope, data) in try db.query("SELECT scope, settings FROM skip_times", [], { ($0.string(0), $0.data(1)) }) {
                    if let scope, let data { values[scope] = data }
                }
                return values
            }
        } catch {
            Diagnostics.shared.record(.error, "database", "skip times read failed, keeping them in defaults: \(error)")
            return nil
        }
    }

    func data(_ scope: String) -> Data? { lock.withLock { values[scope] } }
    func all() -> [String: Data] { lock.withLock { values } }

    /// Saves or (nil) removes these titles' times: at once here, in one transaction on the file soon after.
    func set(_ changes: [String: Data?]) {
        let snapshot = lock.withLock { () -> [String: Data] in
            for (scope, data) in changes { values[scope] = data }
            return values
        }
        // When the file went with its folder and was made again (by this store or another), the
        // connection held writes to the file that is gone: everything held goes into the new
        // file whole, and the defaults keys are not copied over it at the next launch. When no
        // file can be opened the change is queued as before and the next save asks again.
        let (target, whole) = databaseLock.withLock { () -> (Database, Bool) in
            guard let current = UserDatabase.current(database) else { return (database, false) }
            let whole = current !== database
            database = current
            return (current, whole)
        }
        target.writeLater { db in
            if whole {
                try UserDatabase.importOnce("episodeSkip", db) {}
                try db.execute("DELETE FROM skip_times")
                for (scope, data) in snapshot {
                    try db.execute("INSERT OR REPLACE INTO skip_times(scope, settings) VALUES (?, ?)", [.text(scope), .blob(data)])
                }
            } else {
                for (scope, data) in changes {
                    if let data {
                        try db.execute("INSERT OR REPLACE INTO skip_times(scope, settings) VALUES (?, ?)", [.text(scope), .blob(data)])
                    } else {
                        try db.execute("DELETE FROM skip_times WHERE scope = ?", [.text(scope)])
                    }
                }
            }
        }
    }
}

extension PlaybackSkip {
    public func target(duration: Double) -> Double {
        duration.isFinite && duration > 0 && end >= duration - 1 ? max(0, duration - 0.05) : end
    }
}

/// Each segment is skipped once per play-through. Rewinding manually never traps the viewer
/// in an automatic seek loop; restarting playback or applying new settings starts a new pass.
public struct EpisodeSkipPass: Sendable {
    /// How long before the outro the player counts down to skipping it, so the viewer can keep it (#1003).
    public static let outroWarning = 5.0
    private var introHandled = false
    private var outroHandled = false
    private var handledParts = Set<SkippedPart>()
    public init() {}

    /// Seconds until the outro is skipped, while that is `outroWarning` or less; nil before then, and once it is
    /// skipped or kept.
    public func outroCountdown(time: Double, duration: Double, settings: EpisodeSkipSettings) -> Double? {
        guard !outroHandled, settings.enabled, settings.outroLength > 0, time.isFinite,
              settings.validationError(duration: duration) == nil else { return nil }
        // Not once the outro is over: a scene after it plays on.
        if settings.outroTail > 0, time >= duration - settings.outroTail { return nil }
        let left = duration - settings.outroLength - time
        return left > 0 && left <= Self.outroWarning ? left : nil
    }

    /// The viewer keeps this play-through's outro.
    public mutating func keepOutro() { outroHandled = true }

    /// A time the viewer set overrides only that kind of credit. Keep the saved target alongside the combined
    /// destination so the player can still offer Undo when it skipped the viewer's intro.
    public mutating func target(time: Double, duration: Double, playing: Bool, settings: EpisodeSkipSettings, episode: String?,
                                source: [PlaybackSkip], skippedSource: inout Set<PlaybackSkip>) -> (seconds: Double, saved: Double?)? {
        guard playing, settings.enabled else { return nil }
        var saved = target(time: time, duration: duration, playing: playing, settings: settings, episode: episode)
        func automatic(_ marker: PlaybackSkip) -> Bool {
            marker.kind == .intro ? settings.introEnd == 0 : settings.outroLength == 0
        }
        var end: Double
        if let saved {
            guard source.contains(where: { $0.start < saved && $0.end > time && !skippedSource.contains($0) }) else { return (saved, saved) }
            end = saved
        } else {
            // Beside the viewer's own times, wait until the length is known, as those times do.
            guard settings.introEnd == 0 && settings.outroLength == 0 || duration.isFinite && duration > 0 else { return nil }
            guard let current = PlaybackSkip.current(source, at: time), !skippedSource.contains(current), automatic(current) else { return nil }
            end = current.target(duration: duration)
            skippedSource.insert(current)
        }
        // A saved part can start inside the credits or span them entirely. Count both on this pass so a rewind sticks.
        let parts = settings.validationError(duration: duration) == nil ? settings.otherParts(in: episode) : []
        var previous: Double
        repeat {
            previous = end
            for marker in source where marker.start < end && marker.end > time && !skippedSource.contains(marker) {
                // One the viewer's own time replaces is still offered, as when they undo that skip.
                guard automatic(marker) else { continue }
                end = max(end, marker.target(duration: duration))
                skippedSource.insert(marker)
            }
            for part in parts where part.start < end && time < part.end - 0.5 && !handledParts.contains(part) {
                handledParts.insert(part)
                let target = min(part.end, duration - 0.05)
                if saved == nil { saved = target }
                end = max(end, target)
            }
        } while end > previous
        return (end, saved)
    }

    /// `episode`: the one playing (`SkippedPart.episode(of:)`), for its other parts to skip.
    public mutating func target(time: Double, duration: Double, playing: Bool, settings: EpisodeSkipSettings, episode: String? = nil) -> Double? {
        guard playing, time.isFinite, time >= 0, time <= duration, settings.enabled,
              settings.validationError(duration: duration) == nil else { return nil }
        // An intro from the start is skipped from wherever play begins before its end; one after a cold open once play
        // reaches it. Either way once, and not after play has passed it.
        if !introHandled {
            if settings.introEnd <= 0 || time >= settings.introEnd {
                introHandled = true
            } else if time >= settings.introStart {
                introHandled = true
                return settings.introEnd
            }
        }
        for part in settings.otherParts(in: episode) where time >= part.start && time < part.end - 0.5 && !handledParts.contains(part) {
            handledParts.insert(part)
            return min(part.end, duration - 0.05)
        }
        if !outroHandled, let outro = settings.outro(in: duration), time >= outro.lowerBound {
            outroHandled = true
            // An outro with a scene after it skips to that scene; one that runs to the end, to the end.
            if settings.outroTail > 0 { return time < outro.upperBound ? outro.upperBound : nil }
            return max(time, duration - 0.05)
        }
        return nil
    }
}
