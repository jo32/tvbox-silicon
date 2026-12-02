import Foundation

/// Senplayer-style precaching: while a short episode plays and the next one's link is already resolved
/// (`Store.resolveNextAhead`), the first few megabytes of its stream are fetched into a local copy, so
/// switching episodes starts playing at once instead of waiting on the source. Only single-file links
/// are precached: a playlist's segments are small and fetched as they play anyway. One link at a time —
/// the next one resolved replaces the last, and a copy older than `lifetime` is never served.
public actor StreamPrecache {
    public static let shared = StreamPrecache()
    /// The prefix fetched ahead: enough for a player to probe the file, read its metadata and start.
    public static let prefix: Int64 = 4 << 20
    /// A link resolved longer ago than this is no longer trusted, as `Store.nextAheadLifetime` is.
    static let lifetime: TimeInterval = 5 * 60

    private struct Entry {
        let url: URL
        let session: RelaySession
        let local: URL
        let at: Date
    }

    private var entry: Entry?

    /// Fetches the first `prefix` bytes of `url` into a copy the relay serves, unless it already holds one.
    /// Fails quietly: precaching is an optimization, and the player plays as before without it.
    public func warm(_ url: URL, headers: [String: String]) async {
        guard Self.precachable(url) else { return }
        if let entry {
            if entry.url == url, Date().timeIntervalSince(entry.at) < Self.lifetime { return }
            MediaRelay.shared.remove(entry.session.id)
            self.entry = nil
        }
        let session = RelaySession(origin: url, headers: headers, trusting: false)
        do {
            let local = try await MediaRelay.shared.add(session, entry: url, kind: .media, fileExtension: RelaySession.mediaExtension(url))
            guard await session.precache(url, prefix: Self.prefix) else {
                MediaRelay.shared.remove(session.id)
                return
            }
            entry = Entry(url: url, session: session, local: local, at: Date())
            Diagnostics.shared.record(.info, "precache", "next episode's first bytes prefetched host=\(url.host() ?? "-")")
        } catch {
            MediaRelay.shared.remove(session.id)
            Diagnostics.shared.record(.debug, "precache", "\(Diagnostics.describe(error))")
        }
    }

    /// The local address that serves `url` from its precached copy; nil when there is none, or it is stale.
    public func served(_ url: URL) -> URL? {
        guard let entry, entry.url == url, Date().timeIntervalSince(entry.at) < Self.lifetime else { return nil }
        return entry.local
    }

    /// A single-file link: not a playlist or manifest, whose segments are fetched as they play anyway.
    static func precachable(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false).lowercased()
        return !path.hasSuffix(".m3u8") && !path.hasSuffix(".m3u") && !path.hasSuffix(".mpd")
    }
}
