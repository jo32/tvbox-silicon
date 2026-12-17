import Foundation

/// Session-only evidence for merged VOD results. No probes, titles or extra reporting.
@MainActor public final class PlaybackRanking {
    public static let shared = PlaybackRanking()
    private struct Sample {
        let id = UUID()
        let date: Date
        let startup: Double?
        var stalled = false
    }
    private var history: [String: [Sample]] = [:]

    @discardableResult public func record(_ key: String, startup: Double?, now: Date = Date()) -> UUID {
        let sample = Sample(date: now, startup: startup)
        if history.count >= 256, history[key] == nil,
           let oldest = history.min(by: { ($0.value.last?.date ?? .distantPast) < ($1.value.last?.date ?? .distantPast) }) {
            history.removeValue(forKey: oldest.key)
        }
        history[key] = Array((history[key] ?? []).suffix(11)) + [sample]
        return sample.id
    }

    public func stall(_ key: String, sample: UUID) {
        guard let index = history[key]?.firstIndex(where: { $0.id == sample }) else { return }
        history[key]?[index].stalled = true
    }

    /// Points relative to a neutral source. Picture contributes the remaining 15 in SearchTitleGroups.
    public func bonus(_ key: String, now: Date = Date()) -> Int {
        guard let samples = history[key] else { return 0 }
        let recent = samples.filter { (0..<604800).contains(now.timeIntervalSince($0.date)) }
        guard let last = recent.last else { return 0 }
        let starts = recent.compactMap(\.startup)
        let count = Double(recent.count)
        let success = Double(starts.count) / count
        let speed = starts.isEmpty ? 0.5 : starts.reduce(0.0) { $0 + max(0, min(1, (8 - $1) / 7)) } / Double(starts.count)
        let smooth = starts.isEmpty ? 0.5 : 1 - Double(recent.filter { $0.stalled && $0.startup != nil }.count) / Double(starts.count)
        let available = last.startup == nil ? 0.0 : 1.0
        let points = 30 * success + 25 * speed + 20 * smooth + 10 * available
        let freshness = 1 - now.timeIntervalSince(last.date) / 604800
        return Int(((points - 42.5) * count / (count + 2) * freshness).rounded())
    }
}
