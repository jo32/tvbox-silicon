import Foundation

/// Jumps viewers point out to each other in the comments: "空降 3:25" as an ad begins, meaning it is over at 3:25
/// (#11657, #11036, #11269). Read from the comments already loaded, so no service hears what is playing. Only offered,
/// never taken by itself: a comment can be a joke, or made for another cut.
public enum DanmakuJumps {
    /// The words that make a time in a comment a place to jump to, rather than a time someone mentions.
    static let words = ["空降", "跳到", "跳至", "直达", "跳过", "跳過", "广告", "廣告"]
    /// Comments naming times this close mean the same place ...
    static let agreement = 6.0
    /// ... when they were written within this long of each other.
    static let spread = 60.0
    /// How far ahead a jump can go: an ad break, not "the good part is at 40:00".
    static let reach = 10.0...300.0

    /// The jumps at least two comments agree on, in order, none overlapping. `shifted` is how far the viewer has
    /// moved the comments: their times have it already, the times they name don't.
    public static func find(in comments: [Danmaku], shifted offset: Double = 0, duration: Double) -> [PlaybackSkip] {
        guard duration.isFinite, duration > 0 else { return [] }
        var hints: [(time: Double, target: Double)] = []
        for comment in comments where words.contains(where: comment.text.contains) {
            // One time only: a list of them is a table of contents.
            let stamps = CommentTimestamps.find(in: comment.text)
            guard stamps.count == 1 else { continue }
            let target = Double(stamps[0].seconds) + offset, time = comment.time
            guard target < duration, reach.contains(target - time) else { continue }
            hints.append((max(0, time), target))
        }
        hints.sort { $0.time < $1.time }
        var found: [PlaybackSkip] = [], used = Set<Int>()
        for (index, first) in hints.enumerated() where !used.contains(index) {
            let agreeing = hints.indices.filter {
                $0 >= index && !used.contains($0) && hints[$0].time - first.time <= spread && abs(hints[$0].target - first.target) <= agreement
            }
            guard agreeing.count >= 2, first.time >= (found.last?.end ?? 0) else { continue }
            used.formUnion(agreeing)
            // The earliest time named: a second of the ad is better than a second of the film missed.
            found.append(PlaybackSkip(start: first.time, end: agreeing.map { hints[$0].target }.min() ?? first.target, kind: .jump))
        }
        return found
    }
}
