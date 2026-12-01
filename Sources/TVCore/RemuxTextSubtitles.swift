import Foundation

/// A text subtitle rendition already read by the repackager. It shares the stream's cue cache and does not read
/// the source again. Keep the track while playing; it returns no lines after its stream is closed.
public struct RemuxTextSubtitleTrack: Sendable {
    /// The rendition's NAME in the master playlist.
    public let name: String
    /// Its position among all subtitle renditions, including styled and bitmap tracks.
    public let position: Int
    private let read: @Sendable (Int64) -> [String]
    private let window: @Sendable (Int64, Int64) -> [SubtitleDocument.Cue]

    init(name: String, position: Int, read: @escaping @Sendable (Int64) -> [String],
         window: @escaping @Sendable (Int64, Int64) -> [SubtitleDocument.Cue] = { _, _ in [] }) {
        self.name = name
        self.position = position
        self.read = read
        self.window = window
    }

    /// Plain lines on screen at `time`, in microseconds on the player item's clock. Cues whose segments have not
    /// been read yet arrive as playback makes them. Negative times have no lines.
    public func texts(at time: Int64) -> [String] { time >= 0 ? read(time) : [] }

    /// The cues read so far that show between `from` and `to` (the player item's clock, as `texts(at:)`), in start
    /// order, their text plain as `texts(at:)` gives it. Cues past what the repackager has read come later.
    public func cues(from: Int64, to: Int64) -> [SubtitleDocument.Cue] { to > max(from, 0) ? window(max(from, 0), to) : [] }
}

/// Prefix end times for the existing sorted cue cache. Rebuilt when that cache changes, so a playhead tick
/// searches it without walking every cue or keeping a second copy of their text.
struct RemuxTextSubtitleIndex {
    private let reach: [Int64]

    init(_ cues: [RemuxPlan.Cue]) {
        var end = Int64.min
        reach = cues.map { cue in
            end = max(end, cue.end)
            return end
        }
    }

    func texts(at time: Int64, in cues: [RemuxPlan.Cue]) -> [String] {
        var low = 0, high = cues.count
        while low < high {
            let middle = low + (high - low) / 2
            if cues[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        var index = low - 1
        var lines: [String] = []
        while index >= 0, reach[index] > time {
            if cues[index].end > time {
                let text = SubtitleDocument.plain(cues[index].text)
                if !text.isEmpty { lines.append(text) }
            }
            index -= 1
        }
        return lines.reversed()
    }
}
