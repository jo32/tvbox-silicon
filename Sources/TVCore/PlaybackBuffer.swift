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
