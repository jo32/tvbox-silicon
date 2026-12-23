import Foundation

/// How many chunks of one download are fetched at once. A drive that caps each connection gave a download on four of them
/// about 1 MB/s (#8087), while the same file played on up to ten. A long download starts on four, adds two at a time while
/// that makes it at least 15% faster, and goes back as soon as it doesn't, or the server refuses one.
struct DownloadConnections {
    /// When a download may grow; tests shorten both.
    struct Growth: Sendable {
        var every: TimeInterval = 4
        var length: Int64 = 64 << 20
    }
    static let step = 2

    private(set) var allowed: Int
    private let base: Int, most: Int, every: TimeInterval
    private var since: (date: Date, received: Int64)
    /// The speed before connections were added, and how many there were.
    private var trial: (speed: Double, from: Int)?
    private var settled = false

    init(base: Int, most: Int, every: TimeInterval, received: Int64, now: Date = Date()) {
        self.base = base; self.most = max(base, most); self.every = every
        allowed = base; since = (now, received)
    }

    /// A chunk arrived, `received` bytes in all so far.
    mutating func arrived(received: Int64, now: Date = Date()) {
        guard !settled, allowed < most || trial != nil else { return }
        let elapsed = now.timeIntervalSince(since.date)
        guard elapsed >= every else { return }
        let speed = Double(received - since.received) / elapsed
        since = (now, received)
        if let earlier = trial, speed < earlier.speed * 1.15 {
            allowed = earlier.from; trial = nil; settled = true
            return
        }
        trial = nil
        guard allowed < most else { return }
        trial = (speed, allowed)
        allowed = min(most, allowed + Self.step)
    }

    /// The server refused a chunk. True when that may be one connection too many: the chunk is asked for again on fewer.
    /// False on the number every download starts with, where it is the link that is refused.
    mutating func refused() -> Bool {
        guard allowed > base else { return false }
        allowed -= 1; trial = nil; settled = true
        return true
    }
}
