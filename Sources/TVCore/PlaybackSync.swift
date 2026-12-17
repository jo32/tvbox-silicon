import Foundation

/// Subtitle and sound sync (#6030, #6819, #6620): the maths and memory behind the player's Sync panel.
///
/// An offset is how much later (positive) or earlier (negative) something comes than its own clock says:
/// `shown = start × scale + offset`. Subtitles have one per kind of subtitle (a file beside the video keeps its own in
/// `SubtitleTimingStore`; the video's own tracks keep theirs here), and the sound has one. Both are remembered per show,
/// so the next episode starts where the viewer left the last one.
public enum SyncKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case subtitles, sound
    public var id: String { rawValue }
}

public enum PlaybackSyncMath {
    /// A tenth of a second: the ruler's tick, the smallest change anyone hears or sees (#6303, #6819).
    public static let step: Double = 0.1
    /// How long after a line starts a viewer who hears it has tapped it: a tapped line lands this much before the tap.
    public static let reactionTime: Double = 0.3
    /// Subtitles go as far as a mismatched file allows to be corrected, either way (`SubtitleTiming.delays`).
    public static let subtitleRange: ClosedRange<Double> = SubtitleTiming.delays
    /// Sound: lip-sync errors are tenths of a second, a badly muxed file a few seconds. AetherEngine carries ±2 s
    /// (`soundRange(aether:)`).
    public static let soundRange: ClosedRange<Double> = -5...5
    public static func soundRange(aether: Bool) -> ClosedRange<Double> { aether ? -2...2 : soundRange }

    /// `value` to the nearest tenth, inside `range`; 0 for anything that isn't a number.
    public static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        // Through whole tenths, so stepping 0.1 three times and back again comes to exactly 0 (#6303).
        let tenths = (value / step).rounded()
        let rounded = tenths == 0 ? 0 : tenths / 10
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    /// Pick the line you just heard: the offset that shows a line starting at `start` (its own clock, seconds) when the
    /// viewer heard it, `now` less the time it took to tap.
    public static func offset(lineStart start: Double, scale: Double = 1, heardAt now: Double,
                              reaction: Double = reactionTime, range: ClosedRange<Double> = subtitleRange) -> Double {
        guard start.isFinite, now.isFinite, scale.isFinite, scale > 0 else { return 0 }
        return clamp(now - reaction - start * scale, to: range)
    }

    /// The offset in plain words: "Subtitles 0.8 s earlier", "Sound 0.3 s later", or that there is none.
    public static func readout(_ kind: SyncKind, _ offset: Double) -> String {
        let value = clamp(offset, to: -1000...1000)
        let amount = String(format: "%.1f", abs(value))
        switch (kind, value) {
        case (.subtitles, 0): return L10n.text("No subtitle offset")
        case (.sound, 0): return L10n.text("No sound offset")
        case (.subtitles, ..<0): return L10n.text("Subtitles %@ s earlier", amount)
        case (.subtitles, _): return L10n.text("Subtitles %@ s later", amount)
        case (.sound, ..<0): return L10n.text("Sound %@ s earlier", amount)
        case (.sound, _): return L10n.text("Sound %@ s later", amount)
        }
    }

    /// The ruler's numbers: "0", "+1", "-2".
    public static func tickLabel(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole == 0 ? "0" : String(format: "%+d", whole)
    }
}

/// The fine-tune ruler: ticks a tenth of a second apart that the viewer drags past a fixed mark. Zero holds on for
/// `detent` points more than any other tick, so the ruler settles there rather than sliding through.
public struct SyncRuler: Sendable, Equatable {
    /// Points between two ticks.
    public var spacing: Double
    /// Extra points the ruler stays at 0 for, on each side.
    public var detent: Double
    public var range: ClosedRange<Double>

    public init(spacing: Double = 9, detent: Double = 14, range: ClosedRange<Double>) {
        self.spacing = max(spacing, 1); self.detent = max(detent, 0); self.range = range
    }

    /// Where `value` sits along the ruler, 0 at its middle.
    public func position(of value: Double) -> Double {
        let value = PlaybackSyncMath.clamp(value, to: range)
        let steps = value / PlaybackSyncMath.step * spacing
        return value > 0 ? steps + detent : value < 0 ? steps - detent : 0
    }

    /// The tick at `position`; inside the detent it is 0.
    public func value(at position: Double) -> Double {
        guard position.isFinite, abs(position) > detent else { return 0 }
        let distance = (abs(position) - detent) / spacing * PlaybackSyncMath.step
        return PlaybackSyncMath.clamp(position < 0 ? -distance : distance, to: range)
    }

    /// The ruler dragged `translation` points (rightwards positive) from `start`: the ticks follow the finger, so
    /// dragging right brings the earlier ticks to the mark, as the camera's zoom dial does.
    public func value(dragging translation: Double, from start: Double) -> Double {
        value(at: position(of: start) - translation)
    }

    /// One tick on, either way (a key press, the remote's swipe, VoiceOver).
    public func value(stepping steps: Int, from start: Double) -> Double {
        PlaybackSyncMath.clamp(start + Double(steps) * PlaybackSyncMath.step, to: range)
    }
}

/// A subtitle line the Sync panel lists, in the clock of the subtitle it belongs to (before any offset).
public struct SyncLine: Identifiable, Equatable, Sendable {
    public let start: Double
    public var end: Double?
    public let text: String
    public var id: String { "\(Int((start * 1000).rounded()))|\(text)" }
    public init(start: Double, end: Double? = nil, text: String) { self.start = start; self.end = end; self.text = text }

    /// The lines around `time` (the subtitle's own clock): `before` lines ahead of the one starting last at or before
    /// it, that one, and `after` more. `lines` is in order of start.
    public static func around(_ lines: [SyncLine], time: Double, before: Int = 6, after: Int = 6) -> [SyncLine] {
        guard !lines.isEmpty else { return [] }
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        let current = max(low - 1, 0)
        let first = max(current - before, 0), last = min(current + after + (low == 0 ? 0 : 1), lines.count)
        return Array(lines[first..<last])
    }

    /// The line showing at `time` (the subtitle's own clock), if any: one without an end shows until the next.
    public static func showing(_ lines: [SyncLine], at time: Double) -> SyncLine? {
        guard let index = lines.lastIndex(where: { $0.start <= time }) else { return nil }
        let line = lines[index]
        let end = line.end ?? (index + 1 < lines.count ? lines[index + 1].start : line.start + 5)
        return time < end ? line : nil
    }
}

/// The lines a player handed over lately, for subtitles whose whole list the app can't read (the video's own tracks):
/// enough to pick a line that showed early, and, where the player hands lines over ahead of time, one still to come.
public struct SyncLineHistory: Sendable, Equatable {
    public private(set) var lines: [SyncLine] = []
    public static let limit = 80

    public init() {}

    /// The player's lines from `start`: empty text ends the line before it.
    public mutating func record(_ text: String, at start: Double) {
        guard start.isFinite else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            if let index = lines.lastIndex(where: { $0.start < start }), lines[index].end == nil { lines[index].end = start }
            return
        }
        // A player repeats the line it is still showing; the first time it came is the line's start.
        if let index = lines.lastIndex(where: { $0.start <= start }), lines[index].text == text,
           lines[index].end.map({ start <= $0 }) ?? true { return }
        lines.removeAll { abs($0.start - start) < 0.001 }
        if let index = lines.lastIndex(where: { $0.start < start }), lines[index].end.map({ $0 > start }) ?? true {
            lines[index].end = start
        }
        lines.append(SyncLine(start: start, text: text))
        lines.sort { $0.start < $1.start }
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
    }

    public mutating func reset() { lines = [] }
}

/// Each show's offsets for the video's own subtitles and its sound (#6819, #6620), by the same scope as the remembered
/// audio track and subtitle file timing: the next episode starts with them. A show that was never adjusted has no
/// entry; its subtitles start at Settings' Primary Subtitle Delay (`SubtitleDelay`) and its sound in step.
public enum PlaybackSyncStore {
    static let key = "playbackSync"
    static let limit = 200

    public struct Entry: Codable, Equatable, Sendable {
        /// The video's own subtitles: nil follows Settings' Primary Subtitle Delay.
        public var subtitles: Double?
        public var sound: Double?
        var at: Double = 0
        public init(subtitles: Double? = nil, sound: Double? = nil) { self.subtitles = subtitles; self.sound = sound }
        public var isEmpty: Bool { subtitles == nil && (sound ?? 0) == 0 }
        public static func == (a: Entry, b: Entry) -> Bool { a.subtitles == b.subtitles && a.sound == b.sound }
    }

    public static func load(scope: String?, _ defaults: UserDefaults = .standard) -> Entry {
        guard let scope, let saved = all(defaults)[scope] else { return Entry() }
        return Entry(subtitles: saved.subtitles.map { PlaybackSyncMath.clamp($0, to: PlaybackSyncMath.subtitleRange) },
                     sound: saved.sound.map { PlaybackSyncMath.clamp($0, to: PlaybackSyncMath.soundRange) })
    }

    public static func save(_ entry: Entry, scope: String?, _ defaults: UserDefaults = .standard) {
        guard let scope else { return }
        var entries = all(defaults)
        if entry.isEmpty {
            guard entries[scope] != nil else { return }
            entries[scope] = nil
        } else {
            var stamped = entry
            stamped.at = Date().timeIntervalSince1970
            entries[scope] = stamped
        }
        if entries.count > limit {
            for old in entries.sorted(by: { $0.value.at < $1.value.at }).prefix(entries.count - limit) { entries[old.key] = nil }
        }
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    private static func all(_ defaults: UserDefaults) -> [String: Entry] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }
}
