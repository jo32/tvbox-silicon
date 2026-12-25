import Foundation

/// Emby, Jellyfin and Plex keep their posters behind the server's token. A poster's address never carries it: the
/// address is what playback history, favorites, downloads, iCloud sync, backups and the cover cache keep, and a token
/// in it would travel with all of them (#3673's review). The token is added only when the image is fetched, as a
/// header, from the saved server the address belongs to (`PosterLoader`). Addresses saved with a token before are
/// cleaned as they are read (`PlaybackHistoryContext`, `PosterResource`).
public enum MediaServerArtwork {
    /// Query items that hold a media server's token: Emby's and Jellyfin's `api_key`, Plex's `X-Plex-Token`.
    static let tokenNames: Set<String> = ["api_key", "x-plex-token", "x-emby-token"]

    /// The address without a media server's token; any other address as it is.
    public static func stripped(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems,
              items.contains(where: { tokenNames.contains($0.name.lowercased()) }) else { return url }
        let kept = items.filter { !tokenNames.contains($0.name.lowercased()) }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }

    /// The saved Emby, Jellyfin or Plex server an address is at: the same scheme, host and port, under the path the
    /// server is served at.
    static func server(for url: URL, in servers: [AListServer]) -> AListServer? {
        servers.first { ($0.isEmby || $0.isPlex) && isAt(url, $0.address) }
    }

    private static func isAt(_ url: URL, _ address: String) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let base = URLComponents(string: address) else { return false }
        let path = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        return base.scheme?.lowercased() == parts.scheme?.lowercased() && base.host?.lowercased() == parts.host?.lowercased()
            && port(base) == port(parts) && (path.isEmpty || parts.path == path || parts.path.hasPrefix(path + "/"))
    }

    /// Where a media server's picture loads from now: at the backup address while the server is on it (#2552). Any other
    /// address as it is.
    public static func live(_ url: URL, servers: [AListServer]? = nil) -> URL {
        (servers ?? AListServers.load()).first { $0.isMediaLibrary && ServerAddresses.usesBackup($0) && isAt(url, $0.address) }
            .map { ServerAddresses.live(url, $0) } ?? url
    }

    private static func port(_ parts: URLComponents) -> Int? {
        parts.port ?? ["http": 80, "https": 443][parts.scheme?.lowercased() ?? ""]
    }

    /// The headers an image at a saved media server loads with: Plex's token, or the Emby or Jellyfin sign-in's (signing
    /// in when the app hasn't yet). None for any other address, or when the server can't be signed in to.
    public static func headers(for url: URL, servers: [AListServer]? = nil) async -> [String: String] {
        guard let server = server(for: url, in: servers ?? AListServers.load()) else { return [:] }
        if server.isPlex { return server.password.isEmpty ? [:] : ["X-Plex-Token": server.password] }
        return await Emby.shared.artworkHeaders(server)
    }
}
