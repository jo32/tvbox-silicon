import Foundation

/// Songs from Cloud Files (#7896): an audio file on a signed-in drive (Quark, UC, Baidu Netdisk, 115, …), an AList,
/// WebDAV or SMB server, or a folder on this device plays in the music player, with the folder's other audio files as
/// its queue, and can be added to the listener's playlists. Such a song is a `MusicTrack` of `MusicPlatform.cloud`; it
/// keeps only where the file is (the drive's key, the file's id and name), never a link or a path to save elsewhere, and
/// asks the drive for a fresh stream each time it plays, as Cloud Files does for a video (`CloudFiles.stream`). Like the
/// listener's own server and folder songs (`MusicOwnPlayback`) it never goes through the music channels, and it is not
/// cached: the file stays on its drive.
public enum MusicCloudFiles {
    /// Where a song's file is: the drive's `CloudFilesDrive.key`, the file's id on it, and its name (the drive's link
    /// asks for it, and its extension gives the format).
    public struct Ref: Equatable, Sendable {
        public var drive: String
        public var file: String
        public var name: String

        public init(drive: String, file: String, name: String) {
            self.drive = drive; self.file = file; self.name = name
        }

        /// The song ID: `drive=…&id=…&name=…`, escaped, so any id or name fits.
        public var encoded: String {
            var parts = URLComponents()
            parts.queryItems = [URLQueryItem(name: "drive", value: drive), URLQueryItem(name: "id", value: file),
                                URLQueryItem(name: "name", value: name)]
            return parts.percentEncodedQuery ?? ""
        }

        public static func decode(_ songID: String) -> Ref? {
            var parts = URLComponents()
            parts.percentEncodedQuery = songID
            let items = parts.queryItems ?? []
            func value(_ key: String) -> String? { items.first { $0.name == key }?.value.flatMap { $0.isEmpty ? nil : $0 } }
            guard let drive = value("drive"), let file = value("id"), let name = value("name") else { return nil }
            return Ref(drive: drive, file: file, name: name)
        }
    }

    /// Whether `file` plays in the music player: an audio file, by its type, that the drive hands over in a format
    /// Apple devices play.
    public static func isSong(_ file: CloudFile, in drive: CloudFilesDrive) -> Bool {
        !file.isFolder && file.kind == .audio && drive.plays(file)
    }

    /// The song for an audio file of `drive`. Its title and artist come from the file name ("Artist - Title.flac", with
    /// a leading track number left out); the drive tells nothing more without reading the file.
    public static func track(_ file: CloudFile, in drive: CloudFilesDrive) -> MusicTrack {
        let ref = Ref(drive: drive.key, file: file.id, name: file.name)
        let names = names(fromFileName: file.name)
        return MusicTrack(platform: .cloud, songID: ref.encoded, title: names.title, artists: names.artists, artwork: file.artwork)
    }

    /// The audio files among `files` as songs, in the folder's order.
    public static func tracks(_ files: [CloudFile], in drive: CloudFilesDrive) -> [MusicTrack] {
        files.filter { isSong($0, in: drive) }.map { track($0, in: drive) }
    }

    /// The audio files of a folder, listed now, as songs: Add to Playlist on a folder's row.
    public static func tracks(inFolder folder: String, of drive: CloudFilesDrive) async throws -> [MusicTrack] {
        tracks(try await CloudFiles.list(drive, folder: folder), in: drive)
    }

    /// "01. Artist - Title.mp3" → ("Title", ["Artist"]); "Title.mp3" → ("Title", []). A track number before the name is
    /// left out; a name that is only a number stays as it is.
    static func names(fromFileName name: String) -> (title: String, artists: [String]) {
        var base = (name as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        if let number = base.range(of: #"^\d{1,3}\s*[.\-_、]\s*"#, options: .regularExpression), number.upperBound < base.endIndex {
            base = String(base[number.upperBound...])
        }
        if let dash = base.range(of: " - ") {
            let artist = base[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = base[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return (title, [artist]) }
        }
        return (base.isEmpty ? name : base, [])
    }

    /// The stream for a song of Cloud Files, asked of its drive now: drive links expire, so none is ever kept.
    static func selection(for track: MusicTrack, songID: String) async throws -> MusicPlaybackSelection {
        guard let ref = Ref.decode(songID), let drive = CloudFiles.drive(key: ref.drive) else { throw MusicProviderError.noResource }
        let url: URL
        do {
            url = try await CloudFiles.stream(drive, id: ref.file, name: ref.name)
        } catch CloudFilesError.signInRequired {
            throw MusicProviderError.authRequired
        } catch let error as CloudFilesError {
            throw MusicProviderError.invalidResponse(error.localizedDescription)
        }
        let codec = MusicOwnPlayback.codec(suffix: (ref.name as NSString).pathExtension)
        let probe = MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: track.duration, evidence: [.header])
        return MusicOwnPlayback.selection(track, platform: .cloud, songID: songID, provider: .cloud, url: url, probe: probe)
    }

    /// The name of the drive a song of Cloud Files is on, for what the player says when it can't play.
    public static func driveName(of track: MusicTrack) -> String? {
        track.ids[.cloud].flatMap(Ref.decode).flatMap { CloudFiles.drive(key: $0.drive)?.name }
    }
}
