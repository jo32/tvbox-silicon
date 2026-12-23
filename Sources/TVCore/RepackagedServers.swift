import Foundation

/// Servers whose last playlist carried a picture AVPlayer doesn't show (HEVC in MPEG-TS), so that it played only
/// repackaged (`HLSRemux`). AVPlayer took 5 to 20 seconds to open such a stream and play two seconds of its sound before
/// that showed, on every episode (#8096). The next stream from the same server is repackaged at once; one that can't be
/// opens as it is, and its server is forgotten.
///
/// Kept while the app runs only: nothing about what was watched is saved.
public enum RepackagedServers {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: Set<String> = []
    private static let limit = 200

    /// The server; nil for one inside this app, whose port says nothing about what it sends.
    static func key(_ url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(),
              !["127.0.0.1", "localhost", "::1"].contains(host) else { return nil }
        return host + ":" + (url.port.map { String($0) } ?? "")
    }

    public static func contains(_ url: URL) -> Bool { key(url).map { key in lock.withLock { servers.contains(key) } } ?? false }

    public static func note(_ url: URL) {
        guard let key = key(url) else { return }
        lock.withLock {
            if servers.count >= limit { servers = [] }
            servers.insert(key)
        }
    }

    public static func forget(_ url: URL) {
        guard let key = key(url) else { return }
        _ = lock.withLock { servers.remove(key) }
    }
}
