import Foundation

/// Buffered media time, in seconds. A seek can leave several separate ranges; never fill the gaps between them.
public enum PlaybackBuffer {
    public static func ranges(_ ranges: [(start: Double, end: Double)], duration: Double) -> [Range<Double>] {
        guard duration.isFinite, duration > 0 else { return [] }
        let clipped = ranges.compactMap { range -> Range<Double>? in
            guard range.start.isFinite, range.end.isFinite else { return nil }
            let start = max(0, range.start), end = min(duration, range.end)
            return end > start ? start..<end : nil
        }.sorted { $0.lowerBound < $1.lowerBound }
        var result: [Range<Double>] = []
        for range in clipped {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// `ranges` with the one at `position` reaching `ahead` seconds further: what a cloud stream holds past the player's
    /// own reads (#8747).
    public static func extended(_ ranges: [Range<Double>], at position: Double, by ahead: Double, duration: Double) -> [Range<Double>] {
        guard ahead.isFinite, ahead > 0, let index = index(ranges, at: position) else { return ranges }
        var next = ranges.map { (start: $0.lowerBound, end: $0.upperBound) }
        next[index].end += ahead
        return Self.ranges(next, duration: duration)
    }

    /// `next`, with the range at `position` not ending before it did in `last`. What a stream holds ahead is an estimate
    /// beside what the player says it loaded: the player takes bytes before it counts them, so their sum fell by
    /// seconds and grew back, over and over.
    public static func steady(_ next: [Range<Double>], after last: [Range<Double>], at position: Double, duration: Double) -> [Range<Double>] {
        guard let index = index(next, at: position), let held = end(last, at: position), held > next[index].upperBound else { return next }
        return extended(next, at: position, by: held - next[index].upperBound, duration: duration)
    }

    /// Seconds of video the app itself holds past what the player has read of the stream at `url`, which ends at `end`;
    /// 0 for any other address.
    public static func ahead(of url: URL, after end: Double?) -> Double {
        max(CloudStreams.bufferedAhead(for: url), Remux.bufferedAhead(for: url, after: end))
    }

    /// The range `position` plays in.
    static func index(_ ranges: [Range<Double>], at position: Double) -> Int? {
        ranges.firstIndex { $0.lowerBound <= position + 0.5 && $0.upperBound >= position }
    }

    /// Where the range `position` plays in ends.
    public static func end(_ ranges: [Range<Double>], at position: Double) -> Double? { index(ranges, at: position).map { ranges[$0].upperBound } }

    /// mpv's `demuxer-cache-state` reports time ranges, unlike byte counters or a single buffered endpoint.
    public static func mpvRanges(_ json: String?, duration: Double) -> [Range<Double>] {
        guard let json, let state = try? JSONDecoder().decode(MPVState.self, from: Data(json.utf8)) else { return [] }
        return ranges(state.ranges.map { (start: $0.start, end: $0.end) }, duration: duration)
    }

    private struct MPVState: Decodable {
        let ranges: [MPVRange]
        enum CodingKeys: String, CodingKey { case ranges = "seekable-ranges" }
    }
    private struct MPVRange: Decodable { let start: Double; let end: Double }
}
