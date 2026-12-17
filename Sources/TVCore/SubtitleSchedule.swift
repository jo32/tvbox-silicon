import Foundation

/// The subtitle lines a delayed player shows, by the time AVPlayer handed each over (#599). A line waits
/// `delay` seconds past that time, so a subtitle file running ahead of the picture is pulled back; a cue's end
/// (empty lines) waits like its start, so a line stays up as long as it did. The lines alone are kept: AVPlayer
/// has already decided which cue is showing, and this only moves when it reaches the screen.
public struct SubtitleSchedule: Sendable {
    /// What AVPlayer handed over and when, oldest first.
    public private(set) var pending: [(time: Double, lines: [String])] = []
    public var delay: Double
    /// How far ahead of their time AVPlayer hands lines over (`AVPlayerItemLegibleOutput.advanceIntervalForDelegateInvocation`):
    /// to show them early (a negative `delay`, #6030), and to list what is coming in the Sync panel.
    public var ahead: Double = 0
    /// The playback time `lines(at:)` saw last, to tell a seek from the clock moving on.
    private var lastTime: Double?
    /// A step longer than this between two looks at the clock is a seek, not playback moving on.
    static let seekStep: Double = 2

    public init(delay: Double = 0) {
        self.delay = delay
    }

    /// Adds the lines AVPlayer handed over for `time`. AVPlayer repeats a cue it is still showing, so a later
    /// hand-over for the same time replaces the earlier one.
    public mutating func enqueue(_ lines: [String], at time: Double) {
        guard time.isFinite else { return }
        pending.removeAll { $0.time == time }
        pending.append((time, lines))
        pending.sort { $0.time < $1.time }
        // A queue this long means nothing was ever taken: keep the newest, which is what a seek needs.
        // A minute of lines waits while they are translated (`cues`), each with its end: room for that, twice.
        if pending.count > 240 { pending.removeFirst(pending.count - 240) }
    }

    /// The lines due at `time`, or nil while the lines on screen are still the latest. Everything that has come
    /// due is dropped, so the next call only reports a later change.
    ///
    /// After a seek, what waited belonged to where the video was, and so does the line on screen: both go (an empty
    /// result clears it). Lines AVPlayer already handed over for the new place stay, since they can arrive before the
    /// clock reports the jump.
    public mutating func lines(at time: Double) -> [String]? {
        guard time.isFinite else { return nil }
        defer { lastTime = time }
        let seeked = lastTime.map { abs(time - $0) > Self.seekStep } ?? false
        if seeked { pending.removeAll { $0.time > time + max(ahead, 0) + Self.seekStep || $0.time < time - delay - Self.seekStep } }
        let due = pending.filter { $0.time + delay <= time }
        pending.removeAll { $0.time + delay <= time }
        return due.last?.lines ?? (seeked ? [] : nil)
    }

    /// Forgets what was waiting, for a new item or another track: its times are no longer this playback's.
    public mutating func reset() { pending.removeAll(); lastTime = nil }

    /// The line up now (`current`, by its own time) and those waiting, as cues for a translator reading ahead of
    /// the playhead (#5946), in microseconds as `SubtitleDocument` counts. Each lasts until the next hand-over; the
    /// last, whose end hasn't been handed over yet, `lastLength` seconds. An empty hand-over (a line's end) makes none.
    public func cues(current: (time: Double, lines: [String])?, from: Int64, to: Int64, lastLength: Double = 6) -> [SubtitleDocument.Cue] {
        var entries = pending
        if let current {
            entries.removeAll { $0.time <= current.time }
            entries.insert(current, at: 0)
        }
        var cues: [SubtitleDocument.Cue] = []
        for (index, entry) in entries.enumerated() where !entry.lines.isEmpty {
            let end = index + 1 < entries.count ? entries[index + 1].time : entry.time + lastLength
            let cue = SubtitleDocument.Cue(start: Self.micro(entry.time), end: Self.micro(end), text: entry.lines.joined(separator: "\n"))
            if cue.end > from, cue.start < to { cues.append(cue) }
        }
        return cues
    }

    /// Seconds as microseconds.
    public static func micro(_ seconds: Double) -> Int64 { Int64((seconds * 1_000_000).rounded()) }
}
