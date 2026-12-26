import Foundation

/// How a live channel's lines are tried when choosing one (#8326): known fast lines first, then fair, slow, lines not
/// measured yet, and known failures last; lines of the same rank keep their order. Built only from answers
/// `ChannelProbe` already keeps (Check Lines, or the response times shown beside channels), so no extra request is
/// made and the result is predictable.
public enum LiveLineRanking {
    /// Settings › Live TV › Sort Lines by Response Time (#5516), off unless chosen: the player's line list goes by
    /// `sorted` instead of the playlists' order.
    public static let sortsKey = "live.sortLinesBySpeed"

    /// The places of `lines` by the response times already measured, quickest first, then the ones not measured, then the
    /// ones that failed; lines that tie keep their order. Places rather than lines: what is remembered for a channel
    /// (`LiveLineMemory`) goes by the playlists' order, whichever order the list shows.
    public static func sortedIndices(_ lines: [Channel], result: (URL) -> ChannelProbe.Result?) -> [Int] {
        lines.indices.map { index -> (index: Int, time: Int) in
            switch result(lines[index].url) {
            case .answered(let milliseconds): (index, milliseconds)
            case nil: (index, Int.max - 1)
            case .failed: (index, Int.max)
            }
        }.sorted { $0.time < $1.time }.map(\.index)
    }

    /// fast → fair → slow → not measured → failed.
    public static func rank(_ speed: ChannelProbe.Speed?) -> Int {
        guard let speed else { return 3 }
        switch speed {
        case .fast: return 0
        case .fair: return 1
        case .slow: return 2
        case .failed: return 4
        }
    }

    /// `lines` in the order to try them; equal ranks keep their original order.
    public static func ordered(_ lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> [Channel] {
        orderedIndices(Array(lines.indices), lines: lines, speed: speed).map { lines[$0] }
    }

    /// The original index of the line to try first: the best ranked line that has not failed. Lines not measured count
    /// as ordinary, so the first line is chosen when nothing was measured; nil when there are no lines or all failed.
    public static func preferredIndex(_ lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> Int? {
        lines.indices.compactMap { index -> (index: Int, rank: Int)? in
            let measured = speed(lines[index].url)
            return measured == .failed ? nil : (index, rank(measured))
        }.min { $0.rank < $1.rank }?.index
    }

    /// The line a channel opens on (#8326): the remembered one, else for a live channel the fastest line already
    /// measured, else the first. A replay (catch-up) takes no part in the speed choice (#8326 review): the speeds were
    /// measured on the live addresses, not on the replay's, so it opens on the remembered line or its first one, and
    /// `speed` is not asked at all.
    public static func startIndex(remembered: Int?, lines: [Channel], replay: Bool,
                                  speed: (URL) -> ChannelProbe.Speed?) -> Int {
        if let remembered { return remembered }
        guard !replay else { return 0 }
        return preferredIndex(lines, speed: speed) ?? 0
    }

    /// Whether a channel opens on the line remembered for it (#9991). With Sort Lines by Response Time on, the line that
    /// merely played last time gives way to the quickest one measured: it opened there again, and the sorting changed
    /// nothing but the list. A line chosen by hand or locked is the viewer's own and stays, and with no answer measured
    /// there is nothing to go by, so the one that played is still the best guess.
    public static func keepsRemembered(_ remembered: LiveLineMemory.Remembered?, sorts: Bool, measured: Bool) -> Bool {
        guard let remembered, sorts, measured else { return true }
        return remembered.source == .manual || remembered.locked
    }

    /// The order to fall back on `candidates` after a line failed: for a live channel the fastest measured first
    /// (`orderedIndices`); for a replay `candidates` as they are, the playlist's order from the line that failed,
    /// without asking `speed`.
    public static func fallbackOrder(_ candidates: [Int], lines: [Channel], replay: Bool,
                                     speed: (URL) -> ChannelProbe.Speed?) -> [Int] {
        replay ? candidates : orderedIndices(candidates, lines: lines, speed: speed)
    }

    /// `indices` in the order to try them, with the same ranking as `ordered` and equal ranks kept in candidate order.
    public static func orderedIndices(_ indices: [Int], lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> [Int] {
        // Swift's stable sort preserves circular order across the end of the playlist.
        indices.map { index in
            (index: index, rank: rank(lines.indices.contains(index) ? speed(lines[index].url) : nil))
        }.sorted { $0.rank < $1.rank }.map(\.index)
    }
}
