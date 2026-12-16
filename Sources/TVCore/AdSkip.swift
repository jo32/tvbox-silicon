import Foundation

/// Ad segments that a source splices into a video's HLS playlist (#567). They come as their own run of segments between
/// `#EXT-X-DISCONTINUITY` tags, from another host, folder or file-name pattern than the film. Some sources show the same
/// ad at every break, and some mark it `#EXT-X-KEY:METHOD=NONE` between encrypted parts of the film. Only the playlist
/// text is changed; segments still load from the CDN. A wrong cut would remove real video, so the rule is narrow and
/// anything it doesn't clearly recognize is left exactly as it was.
public enum AdSkip {
    public static let key = "player.skipAds"
    public static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// A run is an ad only when it is this short ...
    static let longestRun = 60.0
    /// ... all the runs removed are this share of the video at most ...
    static let largestShare = 0.15
    /// ... they are no more than this many different ads (one shown at every break counts once) ...
    static let mostAds = 4
    /// ... and the video is at least this long (a short clip's intro is part of it).
    static let shortestVideo = 180.0

    public struct Result: Equatable {
        public let text: String
        public let runs: Int
        public let seconds: Double
        /// The host the removed segments came from.
        public let host: String
    }

    private struct Segment {
        var tags: [String]
        var address: String
        var url: URL
        var duration: Double
        var discontinuity: Bool
    }

    /// The playlist without its ad runs, or nil when it has none (or isn't a finished media playlist the rule applies to).
    public static func clean(_ text: String, origin: URL) -> Result? {
        guard text.contains("#EXT-X-ENDLIST"), !text.contains("#EXT-X-STREAM-INF") else { return nil }
        var header: [String] = [], tail: [String] = [], segments: [Segment] = []
        var pending: [String] = [], duration = 0.0, discontinuity = false, started = false
        for line in text.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            if value == "#EXT-X-DISCONTINUITY" { discontinuity = true; continue }
            if value.hasPrefix("#") {
                if value.hasPrefix("#EXTINF:") {
                    started = true
                    duration = Double(value.dropFirst(8).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0
                }
                if started { pending.append(line) } else { header.append(line) }
                continue
            }
            guard started, let url = URL(string: value, relativeTo: origin)?.absoluteURL else { return nil }
            segments.append(Segment(tags: pending, address: line, url: url, duration: duration, discontinuity: discontinuity))
            pending = []; discontinuity = false; duration = 0
        }
        tail = pending
        let total = segments.reduce(0) { $0 + $1.duration }
        guard segments.count > 1, total >= shortestVideo else { return nil }

        // Which family of segments is the film: the one holding most of the time.
        var time: [String: Double] = [:]
        for segment in segments { time[family(segment.url), default: 0] += segment.duration }
        guard let film = time.max(by: { $0.value < $1.value })?.key else { return nil }

        // Runs are split by discontinuity; a playlist with none (fingerprint ads, iQIYI-style) is split where the
        // family changes instead, and the same guards below decide what goes.
        var runs: [Range<Int>] = []
        var start = 0
        let hasDiscontinuity = segments.contains(where: { $0.discontinuity })
        for index in 1..<segments.count {
            let boundary = hasDiscontinuity
                ? segments[index].discontinuity
                : family(segments[index].url) != family(segments[index - 1].url)
            if boundary { runs.append(start..<index); start = index }
        }
        runs.append(start..<segments.count)
        guard runs.count > 1 else { return nil }

        var removed: [Range<Int>] = []
        var ads: Set<String> = []
        for run in runs {
            let length = segments[run].reduce(0) { $0 + $1.duration }
            var share: [String: Double] = [:]
            for segment in segments[run] { share[family(segment.url), default: 0] += segment.duration }
            guard let own = share.max(by: { $0.value < $1.value })?.key, own != film, length <= longestRun else { continue }
            removed.append(run)
            ads.insert(own)
        }
        let seconds = removed.reduce(0.0) { $0 + segments[$1].reduce(0) { $0 + $1.duration } }
        // Without discontinuities the runs are split by family alone, so film segments scattered
        // through another folder each form a run of their own. Cap how many runs go, not just how
        // many ad families they came from, or a tenth of the film can be cut as one ad shown at
        // ten breaks. With discontinuities, the same ad at every break is still one ad.
        guard !removed.isEmpty, ads.count <= mostAds, removed.count < runs.count,
              hasDiscontinuity || removed.count <= mostAds,
              seconds <= total * largestShare else { return nil }
        let dropped = Set(removed.flatMap { Array($0) })
        // The key in effect just before each segment in the original playlist. A removed run can change it
        // (an unencrypted ad sets METHOD=NONE between encrypted parts of the film), so the rebuild below
        // carries it across: every kept segment plays with exactly the key it had, and only the ad is gone.
        var keyBefore: [[String]] = []
        keyBefore.reserveCapacity(segments.count)
        var current = header.filter { $0.hasPrefix("#EXT-X-KEY:") }
        for segment in segments {
            keyBefore.append(current)
            let keys = segment.tags.filter { $0.hasPrefix("#EXT-X-KEY:") }
            if !keys.isEmpty { current = keys }
        }
        // Init sections, byte ranges and the like inside a removed run could be what the rest relies on, so a
        // run holding any of those is left alone. A run holding only keys is cut: the rebuild carries the key
        // that was in effect across it. The one exception is a run that sets the playlist's first real key —
        // the film never had one, so the film after it plays with the ad's key, and cutting the run would
        // leave the film's decryption resting on a key whose only source was the ad. METHOD=NONE is not a
        // real key (it only says the run is unencrypted), so carrying it across is always safe.
        for run in removed {
            let tags = segments[run].flatMap { $0.tags }.filter { !$0.hasPrefix("#EXTINF:") }
            guard tags.allSatisfy({ $0.hasPrefix("#EXT-X-KEY:") }) else { return nil }
            let setsFirstRealKey = !tags.isEmpty && keyBefore[run.lowerBound].isEmpty
                && tags.contains(where: { !$0.contains("METHOD=NONE") })
            if setsFirstRealKey,
               let next = segments.indices[run.upperBound...].first(where: { !dropped.contains($0) }),
               !segments[next].tags.contains(where: { $0.hasPrefix("#EXT-X-KEY:") }) { return nil }
        }

        var lines = header
        var first = true
        var have = header.filter { $0.hasPrefix("#EXT-X-KEY:") }
        for (index, segment) in segments.enumerated() where !dropped.contains(index) {
            // A discontinuity before the very first segment says nothing.
            if segment.discontinuity, !first { lines.append("#EXT-X-DISCONTINUITY") }
            let ownKeys = segment.tags.filter { $0.hasPrefix("#EXT-X-KEY:") }
            if ownKeys.isEmpty, have != keyBefore[index] {
                lines += keyBefore[index]
                have = keyBefore[index]
            } else if !ownKeys.isEmpty {
                have = ownKeys
            }
            lines += segment.tags
            lines.append(segment.address)
            first = false
        }
        lines += tail
        let host = removed.first.flatMap { segments[$0.lowerBound].url.host() } ?? "-"
        return Result(text: lines.joined(separator: "\n") + "\n", runs: removed.count, seconds: seconds, host: host)
    }

    /// Where a segment comes from: its host and its folder. The file name is left out on purpose: sources that
    /// name every segment at random (a fresh hash per segment) would otherwise shatter the film into one family
    /// per segment, and a repeated ad would then hold more time than any single film family and be taken for the
    /// film itself (#5513 follow-up, 8K playlist). Same-folder ads are still told apart by the runs they sit in.
    static func family(_ url: URL) -> String {
        return "\(url.host() ?? "")|\(url.deletingLastPathComponent().path)"
    }
}
