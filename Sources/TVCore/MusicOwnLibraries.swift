import Foundation
import Network

/// Music the listener keeps themselves (#1863, #2256, #4817, #2120, #4860): songs on their own Subsonic-API servers
/// (Navidrome, Airsonic, gonic, LMS, Ampache; `MusicServers.swift`) and audio files in folders on this device
/// (`MusicLocalLibrary.swift`). Their songs are ordinary `MusicTrack`s of `MusicPlatform.server` or `.local`, so the
/// queue, history, Liked Songs, playlists, lyrics, Lock Screen and player styles take them as they take any other; they
/// play straight from where they are (`MusicOwnPlayback`), never through the channels.
///
/// One SQLite file keeps both (`MusicOwnLibraries.database`): the servers (their passwords in the Keychain), the songs
/// each server had starred when last asked, the folders and the index of their files. Application Support, on Apple
/// TV Caches, as `UserDatabase` does; it is never in the App Group.
public enum MusicOwnLibraries {
    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE servers(id TEXT PRIMARY KEY, ord INTEGER NOT NULL, server BLOB NOT NULL);
        CREATE TABLE server_stars(server TEXT NOT NULL, song TEXT NOT NULL, PRIMARY KEY(server, song)) WITHOUT ROWID;
        CREATE TABLE folders(id TEXT PRIMARY KEY, ord INTEGER NOT NULL, folder BLOB NOT NULL);
        CREATE TABLE local_tracks(id TEXT PRIMARY KEY, folder TEXT NOT NULL, path TEXT NOT NULL, size INTEGER NOT NULL,
            modified REAL NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, album_artist TEXT NOT NULL,
            track INTEGER, disc INTEGER, year INTEGER, duration REAL, codec TEXT, artwork INTEGER NOT NULL DEFAULT 0,
            lyrics INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX local_tracks_folder ON local_tracks(folder);
        CREATE INDEX local_tracks_album ON local_tracks(album_artist, album);
        CREATE INDEX local_tracks_artist ON local_tracks(artist);
        """)]

    public static var url: URL {
        #if os(tvOS)
        Database.url(name: "MusicLibrary", location: .caches)
        #else
        Database.url(name: "MusicLibrary", location: .support)
        #endif
    }

    /// The app's file; nil when it can't be opened, and then nothing is kept between launches.
    static let database: Database? = UserDatabase.open(url, migrations: migrations)

    /// A file of its own, for tests.
    static func open(_ url: URL) -> Database? { UserDatabase.open(url, migrations: migrations) }
}

extension MusicPlatform {
    /// The listener's own server, folder or Cloud Files drive, not a catalog.
    public var isOwn: Bool { self == .server || self == .local || self == .cloud }
}

extension MusicTrack {
    /// A song from the listener's own server or folders: it plays from there and is never matched against the catalogs.
    public var isOwn: Bool { ids[.server] != nil || ids[.local] != nil || ids[.cloud] != nil }
}

extension MusicProviderID {
    /// A song on one of the listener's servers, by server ID.
    public static func server(_ id: String) -> MusicProviderID { MusicProviderID(rawValue: "server:" + id) }
    /// A file in one of the listener's folders.
    public static let local = MusicProviderID(rawValue: "local")
    /// A file in Cloud Files (#7896).
    public static let cloud = MusicProviderID(rawValue: "cloud")

    /// The server's or folder's own name, for the player's channel list.
    var ownName: String? {
        if rawValue.hasPrefix("server:") { return MusicServerLibrary.shared.server(String(rawValue.dropFirst(7)))?.displayName ?? L10n.text("Music Server") }
        if self == .local { return L10n.text("Local Music") }
        if self == .cloud { return L10n.text("Cloud Files") }
        return nil
    }
}

/// How a song from the listener's own server or folder plays: from its address there, with the format the server or
/// file reports. Downloads (Cache) of a server's song take the original file.
public enum MusicOwnPlayback {
    /// Nil for any other song.
    public static func selection(for track: MusicTrack, download: Bool = false) async throws -> MusicPlaybackSelection? {
        if let ref = track.ids[.server] { return try await MusicServerLibrary.shared.selection(for: track, ref: ref, download: download) }
        if let id = track.ids[.local] {
            guard !download else { return nil }
            return try await MusicLocalLibrary.shared.selection(for: track, id: id)
        }
        // A file in Cloud Files streams from its drive; it is never cached (#7896).
        if let ref = track.ids[.cloud] {
            guard !download else { return nil }
            return try await MusicCloudFiles.selection(for: track, songID: ref)
        }
        return nil
    }

    /// The server's own lyrics, or the file's (embedded, or an .lrc beside it); nil when it has none, and then the
    /// app's lyrics lookup by title and artist takes over.
    public static func lyrics(for track: MusicTrack) async -> MusicLyrics? {
        if let ref = track.ids[.server] { return await MusicServerLibrary.shared.lyrics(for: track, ref: ref) }
        if let id = track.ids[.local] { return await MusicLocalLibrary.shared.lyrics(id: id) }
        return nil
    }

    static func selection(_ track: MusicTrack, platform: MusicPlatform, songID: String, provider: MusicProviderID,
                          url: URL, probe: MusicProbeResult) -> MusicPlaybackSelection {
        MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: platform, songID: songID, provider: provider),
                               stream: ResolvedMusicStream(url: url, claimedQuality: probe.format.label), probe: probe,
                               degraded: false, attempts: [], untried: [])
    }

    /// A file's codec by its name, for what the index or a server's `suffix` says.
    static func codec(suffix: String) -> MusicCodec {
        switch suffix.lowercased() {
        case "flac": .flac
        case "alac": .alac
        case "wav", "wave", "aif", "aiff", "aifc", "caf": .wav
        case "m4a", "aac", "mp4", "m4b": .aac
        case "mp3": .mp3
        case "ogg", "oga": .vorbis
        case "opus": .opus
        default: .unknown
        }
    }
}

/// Covers of the listener's own songs, by addresses of the app's own: a server's cover needs the password with it,
/// which never goes into an address that is saved (history, Liked Songs, iCloud), and a file's cover is inside it.
/// The artwork loader asks `data(for:)` for them and keeps the answer in its cache like any cover.
public enum MusicOwnArtwork {
    public static let scheme = "yingxia-music"

    /// `yingxia-music://server/<server ID>/<cover ID>`.
    static func server(_ serverID: String, cover: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = "server"
        parts.path = "/" + serverID + "/" + cover
        return parts.url
    }

    /// `yingxia-music://local/<track ID>`: the cover inside the file, or an image beside it.
    static func local(_ trackID: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = "local"
        parts.queryItems = [URLQueryItem(name: "id", value: trackID)]
        return parts.url
    }

    public static func handles(_ url: URL) -> Bool { url.scheme == scheme }

    /// The image, at about `side` pixels where the server can size it; nil when there is none.
    public static func data(for url: URL, side: Int = 600) async -> Data? {
        guard handles(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.host {
        case "server":
            let path = parts.path.split(separator: "/", maxSplits: 1).map(String.init)
            guard path.count == 2 else { return nil }
            return await MusicServerLibrary.shared.cover(server: path[0], cover: path[1], side: side)
        case "local":
            guard let id = parts.queryItems?.first(where: { $0.name == "id" })?.value else { return nil }
            return await MusicLocalLibrary.shared.artworkData(id: id)
        default:
            return nil
        }
    }
}

/// Whether this device is on an expensive network (cellular, or a phone's hotspot), for a server's cellular quality.
public final class MusicNetworkPath: @unchecked Sendable {
    public static let shared = MusicNetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    public static let changed = Notification.Name("MusicNetworkPathChanged")
    private var current: NWPath?
    public var kind: MusicNetworkKind? {
        guard let path = lock.withLock({ current }) else { return nil }
        return MusicQualityPolicy.networkKind(usesWifi: path.usesInterfaceType(.wifi),
                                              usesCellular: path.usesInterfaceType(.cellular), isExpensive: path.isExpensive)
    }
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.current = path }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        monitor.start(queue: DispatchQueue(label: "MusicNetworkPath", qos: .utility))
    }
    /// Speculative video downloads wait for a confirmed inexpensive connection.
    public var allowsEarlyPrecache: Bool {
        guard let path = lock.withLock({ current }) else { return false }
        return path.status == .satisfied && !path.isExpensive && !path.usesInterfaceType(.cellular)
    }
    public var expensive: Bool {
        lock.withLock { current.map { $0.isExpensive || $0.usesInterfaceType(.cellular) } ?? false }
    }
}
