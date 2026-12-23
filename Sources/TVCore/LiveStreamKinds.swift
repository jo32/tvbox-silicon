import Foundation

/// Live addresses whose name doesn't say they are a continuous FLV or MPEG-TS stream (`http://host/bilibili/21669525`,
/// which redirects to one). AVPlayer opens neither: it failed, was tried again and only then did `PlaybackRescue` read
/// what the link sends, 2.5 to 4 seconds into every channel (#6918, #8693). What a rescue found is noted here, for the
/// server and the first part of the path, so the next channel there opens the right way at once.
///
/// Kept while the app runs only: nothing about what was watched is saved.
public enum LiveStreamKinds {
    public enum Kind: String, Sendable { case flv, transportStream }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kinds: [String: Kind] = [:]
    /// More servers than this and the notes start over.
    private static let limit = 200

    /// The server and, when the path has more than one part, the first of them; nil for an address that isn't on the
    /// web, or that names a playlist.
    static func key(_ url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(),
              !["m3u8", "m3u"].contains(url.pathExtension.lowercased()) else { return nil }
        let parts = url.path.split(separator: "/")
        return host + ":" + (url.port.map { String($0) } ?? "") + "/" + (parts.count > 1 ? String(parts[0]) : "")
    }

    /// Whether `url` may be such a stream: a web address that doesn't name a playlist.
    public static func reads(_ url: URL) -> Bool { key(url) != nil }

    /// What `url` is expected to send, from another address of its server.
    public static func expected(_ url: URL) -> Kind? {
        guard let key = key(url) else { return nil }
        return lock.withLock { kinds[key] }
    }

    /// Notes the way a rescue opened `url` (`PlaybackRescue.Rescued.rung`); any other way than the two notes nothing.
    public static func note(_ url: URL, rung: String) {
        guard let key = key(url) else { return }
        let kind: Kind
        switch rung {
        case "rescue-flv": kind = .flv
        case "rescue-ts", "rescue-ts-implicit-hlg": kind = .transportStream
        default: return
        }
        lock.withLock {
            if kinds.count >= limit, kinds[key] == nil { kinds = [:] }
            kinds[key] = kind
        }
    }

    /// `url` didn't send what was expected: its server is no longer assumed to.
    public static func forget(_ url: URL) {
        guard let key = key(url) else { return }
        lock.withLock { kinds[key] = nil }
    }
}
