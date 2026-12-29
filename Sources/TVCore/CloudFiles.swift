import Foundation

/// A file or folder in Cloud Files: on a signed-in Quark, UC, 115, Baidu Netdisk, Tianyi Cloud, 123pan, Guangya, Aliyun or Xunlei drive, an AList server,
/// a WebDAV share or an Emby or Jellyfin server.
public struct CloudFile: Identifiable, Hashable, Codable, Sendable {
    /// Quark, UC, Guangya, Emby and Jellyfin: the drive's file id. Aliyun Drive: "<drive id>:<file id>". 115: a folder's id, a file's pick code. Baidu Netdisk, AList and WebDAV: the file's full path.
    public let id: String
    public let name: String
    public let isFolder: Bool
    public let size: Int64
    public let modified: Date?
    /// The poster or still a media server keeps for the item.
    public let artwork: URL?
    /// The human-readable title for use in history and Continue Watching. Emby and Jellyfin set this
    /// to the series name for episodes, the movie title for films, and the item name for other videos,
    /// so Continue Watching shows "Breaking Bad" rather than the library or season folder name.
    /// Nil for drives that don't supply title metadata (the folder name is used as a fallback).
    public let title: String?
    /// Watched, as an Emby, Jellyfin or Plex server says (a series or season: every episode in it). Nil when not, or
    /// for drives that don't keep it.
    public let watched: Bool?
    public init(id: String, name: String, isFolder: Bool, size: Int64 = 0, modified: Date? = nil, artwork: URL? = nil, title: String? = nil,
                watched: Bool? = nil) {
        self.id = id; self.name = name; self.isFolder = isFolder; self.size = size; self.modified = modified; self.artwork = artwork; self.title = title
        self.watched = watched
    }

    public enum Kind: Sendable { case folder, video, audio, image, subtitle, other }
    public var kind: Kind { isFolder ? .folder : Self.kind(of: name) }
    public var isPlayable: Bool { kind == .video || kind == .audio }
    /// A book the novel reader imports (TXT/EPUB/PDF, `NovelLocalBook`): in Cloud Files it
    /// was dimmed and did nothing, though the same file picked locally reads (#3428).
    public var isBook: Bool {
        guard !isFolder, let format = NovelLocalBook.Format.from(name: name) else { return false }
        #if os(tvOS)
        return format != .pdf  // No PDFKit there.
        #else
        _ = format
        return true
        #endif
    }

    public static func kind(of name: String) -> Kind {
        // The comic reader's own set (#9121): an AVIF, HEIF or TIFF picture in a drive was "other" and
        // couldn't be opened, while the same file inside a comic archive read as a page.
        if ComicNames.imageExtensions.contains((name as NSString).pathExtension.lowercased()) { return .image }
        return switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "m4v", "mov", "mkv", "ts", "m2ts", "mts", "avi", "flv", "f4v", "wmv", "webm", "rmvb", "rm",
             "mpg", "mpeg", "3gp", "vob", "m3u8", "iso", "strm": .video
        case "mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "ape", "ogg", "opus", "wma": .audio
        case "srt", "ass", "ssa", "vtt", "sub": .subtitle
        default: .other
        }
    }
    /// Containers that play as the drive stores them: those AVPlayer opens, and those `Remux` repackages for it.
    static func playsOriginal(_ name: String) -> Bool { playsNatively(name) || Remux.handles(name: name) || DiscImage.handles(name: name) }

    /// Containers Apple devices open as they are.
    static func playsNatively(_ name: String) -> Bool {
        ["mp4", "m4v", "mov", "ts", "m2ts", "mts", "m3u8", "mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    /// Folders first, then names in Finder order, so "第2集" comes before "第10集".
    public static func arranged(_ files: [CloudFile]) -> [CloudFile] {
        files.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Where Cloud Files browses: a drive signed in under Cloud Drive Accounts, a saved AList server, WebDAV
/// share or Emby or Jellyfin server, or a folder on this device.
public enum CloudFilesDrive: Hashable, Identifiable, Sendable {
    case quark, uc, pan115, baidu, tianyi, pan123, guangya, yun139, aliyun, xunlei, alist(AListServer), local(LocalFolder)
    public var id: String { key }
    /// Names the drive in a file's address and in playback history.
    public var key: String {
        switch self {
        case .quark: "quark"
        case .uc: "uc"
        case .pan115: "pan115"
        case .baidu: "baidu"
        case .tianyi: "tianyi"
        case .pan123: "pan123"
        case .guangya: "guangya"
        case .yun139: "yun139"
        case .aliyun: "aliyun"
        case .xunlei: "xunlei"
        case .alist(let server): "alist." + server.id
        case .local(let folder): "local." + folder.id
        }
    }
    public var name: String {
        switch self {
        case .quark: L10n.text("Quark")
        case .uc: "UC"
        case .pan115: L10n.text("115 Cloud")
        case .baidu: L10n.text("Baidu Netdisk")
        case .tianyi: L10n.text("Tianyi Cloud")
        case .pan123: L10n.text("123pan")
        case .guangya: L10n.text("Guangya Cloud")
        case .yun139: L10n.text("China Mobile Cloud")
        case .aliyun: L10n.text("Aliyun Drive")
        case .xunlei: L10n.text("Xunlei")
        case .alist(let server): server.name
        case .local(let folder): folder.name
        }
    }
    /// Whether `file` plays from this drive: Quark, UC, Baidu Netdisk and Aliyun Drive also transcode videos in containers that don't play
    /// as they are; 115, Tianyi Cloud, 123pan, Guangya, China Mobile Cloud, Xunlei, an AList server, WebDAV share or media server hands over the file as it is.
    /// A playlist kept on 115 names segments it can't serve.
    public func plays(_ file: CloudFile) -> Bool {
        // A `.strm` is a text file naming the address to play (#10690). Only a WebDAV share reads it
        // back (`WebDAV.stream`); on any other drive it would be offered and then fail, so it is
        // a video there for naming and posters, but not one that plays.
        if (file.name as NSString).pathExtension.lowercased() == "strm" {
            if case .alist(let server) = self { return server.isWebDAV }
            return false
        }
        return switch self {
        case .quark, .uc, .baidu, .aliyun: file.kind == .video || (file.kind == .audio && CloudFile.playsNatively(file.name))
        case .pan115, .tianyi, .pan123, .guangya, .yun139, .xunlei, .alist:
            file.isPlayable && (CloudFile.playsNatively(file.name) || (file.kind == .video && CloudFile.playsOriginal(file.name)))
                && !(self == .pan115 && (file.name as NSString).pathExtension.lowercased() == "m3u8")
        // AVPlayer opens HLS only over HTTP, and a playlist's segments may lie anywhere.
        case .local:
            file.isPlayable && (CloudFile.playsNatively(file.name) || (file.kind == .video && CloudFile.playsOriginal(file.name)))
                && (file.name as NSString).pathExtension.lowercased() != "m3u8"
        }
    }

    /// The folder browsing starts in.
    public var root: String {
        if case .alist(let server) = self { return server.root }
        switch self {
        // A local folder's files are named by their path in it.
        case .local: return "/"
        // Baidu Netdisk names folders by their path.
        case .baidu: return "/"
        case .tianyi: return TianyiFiles.root
        case .yun139: return Yun139Files.root
        default: return "0"
        }
    }
}

public enum CloudFilesError: LocalizedError, Equatable, Sendable {
    /// The drive's sign-in is missing or has expired, or the AList server wants an account.
    case signInRequired(String)
    /// The AList folder is protected by a password, or the one given was wrong.
    case passwordRequired
    case unsupportedFormat(String)
    public var errorDescription: String? {
        switch self {
        case .signInRequired(let drive): L10n.text("Sign in to %@ to browse its files.", drive)
        case .passwordRequired: L10n.text("This folder is protected by a password.")
        case .unsupportedFormat(let type): L10n.text("Apple devices can't play %@ files.", type.uppercased())
        }
    }
}

/// Browsing cloud drives and AList servers, and playing their files. A file plays through a
/// `tvbox-files:` address that the player prepares like a plugin's cloud-drive stream: straight from
/// the drive's CDN through `CloudStreams`.
public enum CloudFiles {
    public static let scheme = "tvbox-files"

    /// Whether a listing of a saved file's folder shows the file gone: the folder listed, and no file with its id
    /// (#5464, #7767). A listing that failed proves nothing, so callers only ask with one that came back.
    public static func isGone(_ fileID: String, from files: [CloudFile]) -> Bool {
        !files.contains { $0.id == fileID && !$0.isFolder }
    }

    /// What playing a saved file says once its folder no longer holds it: the drive moved, renamed or deleted it, so
    /// the player's own error (which only said playback failed) is replaced by the file's name and where it stopped.
    public static func goneMessage(_ name: String, stoppedAt position: Double?) -> String {
        guard let position, position >= 1 else {
            return L10n.text("%@ is no longer in its folder on the drive. It may have been moved, renamed or deleted.", name)
        }
        let stopped = Duration.seconds(Int(position)).formatted(.time(pattern: position >= 3600 ? .hourMinuteSecond : .minuteSecond))
        return L10n.text("%@ is no longer in its folder on the drive. It may have been moved, renamed or deleted. You stopped at %@.", name, stopped)
    }
    /// The source key playback history keeps for files played from Cloud Files.
    public static let sourceKey = "builtin.files"
    /// Posted when a drive's account or a server is saved, so the app can add or remove its source.
    public static let drivesChanged = Notification.Name("CloudFilesDrivesChanged")

    /// Signed-in Quark, UC, 115, Baidu Netdisk, Tianyi Cloud, 123pan, Guangya, China Mobile Cloud, Aliyun Drive and Xunlei, the saved AList servers, then the
    /// folders on this device.
    public static func drives() -> [CloudFilesDrive] {
        let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        var drives: [CloudFilesDrive] = []
        if !accounts.quarkCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drives.append(.quark) }
        if !accounts.ucCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drives.append(.uc) }
        if accounts.pan115Cookie?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { drives.append(.pan115) }
        if accounts.baiduCookie?.contains("BDUSS") == true { drives.append(.baidu) }
        if accounts.tianyiToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { drives.append(.tianyi) }
        if accounts.pan123Token?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { drives.append(.pan123) }
        if accounts.guangya?.refreshToken.isEmpty == false { drives.append(.guangya) }
        if accounts.yun139Authorization?.isEmpty == false { drives.append(.yun139) }
        if !accounts.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drives.append(.aliyun) }
        if accounts.xunlei?.refreshToken?.isEmpty == false { drives.append(.xunlei) }
        return drives + AListServers.load().map(CloudFilesDrive.alist) + LocalFolders.folders().map(CloudFilesDrive.local)
    }

    public static func drive(key: String) -> CloudFilesDrive? {
        switch key {
        case "quark": return .quark
        case "uc": return .uc
        case "pan115": return .pan115
        case "baidu": return .baidu
        case "tianyi": return .tianyi
        case "pan123": return .pan123
        case "guangya": return .guangya
        case "yun139": return .yun139
        case "aliyun": return .aliyun
        case "xunlei": return .xunlei
        default:
            // A file opened with the app too, though Cloud Files doesn't list it.
            if key.hasPrefix("local.") { return LocalFolders.folder(id: String(key.dropFirst(6))).map(CloudFilesDrive.local) }
            guard key.hasPrefix("alist.") else { return nil }
            let id = String(key.dropFirst(6))
            return AListServers.load().first { $0.id == id }.map(CloudFilesDrive.alist)
        }
    }

    /// A folder's files and folders, folders first. `password` opens a protected AList folder.
    public static func list(_ drive: CloudFilesDrive, folder: String, password: String? = nil) async throws -> [CloudFile] {
        let files: [CloudFile]
        switch drive {
        case .quark: files = try await QuarkFiles.quark.list(folder)
        case .uc: files = try await QuarkFiles.uc.list(folder)
        case .pan115: files = try await Pan115Files.shared.list(folder)
        case .baidu: files = try await BaiduFiles.shared.list(folder)
        case .tianyi: files = try await TianyiFiles.shared.list(folder)
        case .pan123: files = try await Pan123Files.shared.list(folder)
        case .guangya: files = try await GuangyaFiles.shared.list(folder)
        case .yun139: files = try await Yun139Files.shared.list(folder)
        case .aliyun: files = try await AliyunFiles.shared.list(folder)
        case .xunlei: files = try await XunleiFiles.shared.list(folder)
        case .alist(let server) where server.isWebDAV: files = try await WebDAV.shared.list(server, path: folder)
        case .alist(let server) where server.isSMB: files = try await SMB.shared.list(server, path: folder)
        case .alist(let server) where server.isEmby: files = try await Emby.shared.list(server, id: folder)
        case .alist(let server) where server.isFnOS: files = try await FnOS.shared.list(server, id: folder)
        case .alist(let server) where server.isPlex: files = try await Plex.shared.list(server, id: folder)
        case .alist(let server): files = try await AList.shared.list(server, path: folder, password: password)
        case .local(let local): files = try await LocalFolders.list(local, path: folder)
        }
        return CloudFile.arranged(files)
    }

    /// The channel that plays `file`. Its history entry is the folder's, as a series is one entry
    /// with an episode, so Continue Watching picks the folder up at the file last played.
    public static func channel(_ file: CloudFile, in drive: CloudFilesDrive, folder: String, folderName: String,
                               resumePosition: Double? = nil, subtitles: [ExternalSubtitle] = []) -> Channel {
        // Use the server-supplied title when available (Emby/Jellyfin: series name for episodes, movie
        // title for films), so Continue Watching shows "Breaking Bad" instead of the library or season
        // folder name. Fall back to folderName for drives that don't supply title metadata.
        var context = PlaybackHistoryContext(origin: URL(string: "\(scheme)://\(drive.key)")!, sourceKey: sourceKey, sourceName: drive.name,
                                             videoID: folder, videoName: file.title ?? folderName, poster: file.artwork,
                                             episodeID: file.id, episodeName: file.name, episodeFlag: drive.key)
        context.posterHeaders = [:]
        var channel = channel(context, resumePosition: resumePosition)
        channel.subtitles = subtitles
        return channel
    }

    /// The channel a history entry of a Cloud Files folder resumes.
    public static func channel(_ context: PlaybackHistoryContext, resumePosition: Double? = nil) -> Channel {
        var address = URLComponents()
        address.scheme = scheme; address.host = "file"
        address.queryItems = [URLQueryItem(name: "drive", value: context.episodeFlag), URLQueryItem(name: "id", value: context.episodeID),
                              URLQueryItem(name: "name", value: context.episodeName)]
        return Channel(name: context.episodeName, group: context.sourceName, url: address.url!, skipScope: context.id,
                       historyContext: context, resumePosition: resumePosition)
    }

    public static func isFile(_ url: URL) -> Bool { url.scheme == scheme }

    /// The subtitle files among a folder's (#576): SRT, WebVTT, ASS and SSA files and ZIP archives, as subtitles
    /// the player fetches from the drive itself (`SubtitleFile.download`). Which belong to the video playing, and
    /// which comes on, is `SubtitleMatch`'s choice, as with a drive plugin's `subs`.
    public static func subtitles(_ files: [CloudFile], in drive: CloudFilesDrive) -> [ExternalSubtitle] {
        files.filter { file in
            !file.isFolder && (SubtitleArchive.subtitleExtensions.contains((file.name as NSString).pathExtension.lowercased())
                               || SubtitleArchive.isArchive(name: file.name))
        }.compactMap { file in
            var address = URLComponents()
            address.scheme = scheme; address.host = "file"
            address.queryItems = [URLQueryItem(name: "drive", value: drive.key), URLQueryItem(name: "id", value: file.id),
                                  URLQueryItem(name: "name", value: file.name)]
            return address.url.map { ExternalSubtitle(name: file.name, url: $0) }
        }
    }

    /// The subfolders of a video's folder that hold its subtitles by convention (#8779): a release keeps them in
    /// `Subs` or `字幕` beside the episodes rather than mixed in with them, so the folder's own listing shows none.
    /// Named exactly, never any subfolder: listing every one of a series' folders to look for subtitles would cost
    /// a request each. At most four, in listing order.
    static func subtitleFolders(_ files: [CloudFile]) -> [CloudFile] {
        let names: Set<String> = ["sub", "subs", "subtitle", "subtitles", "字幕", "字幕文件"]
        return Array(files.filter { $0.isFolder && names.contains($0.name.trimmingCharacters(in: .whitespaces).lowercased()) }.prefix(4))
    }

    /// The subtitle files in the folder of a Cloud Files channel, listed now: Continue Watching starts a file before
    /// its folder is listed, and a folder whose subtitles sit in a `Subs` or `字幕` subfolder lists none of its own
    /// (#8779), so those subfolders are listed too, one level down. A subfolder that won't list is skipped, never
    /// the folder's own files with it. Empty for any other channel.
    public static func subtitles(beside channel: Channel) async -> [ExternalSubtitle] {
        // An Emby or Jellyfin server names them with the video, not in its folder.
        if let item = MediaServerPlayback.item(for: channel.url), item.server.isEmby {
            return (try? await Emby.shared.subtitles(item.server, id: item.id)) ?? []
        }
        if let context = channel.historyContext, let drive = CloudFilesSource.drive(sourceKey: context.sourceKey) {
            return await subtitles(besideSource: context, in: drive) { try await list(drive, folder: $0) }
        }
        guard let context = channel.historyContext, context.sourceKey == sourceKey, let drive = drive(key: context.episodeFlag),
              let files = try? await list(drive, folder: context.videoID) else { return [] }
        let inner = await subtitles(inSubfoldersOf: files, in: drive)
        return boundedSubtitles(subtitles(files, in: drive) + inner)
    }

    /// Only the subtitle files in a channel folder's `Subs` or `字幕` subfolders (#8779), listed now. A video
    /// opened from its folder's listing already carries that folder's own subtitle files, so the listing path
    /// never looked in the subfolders: one subtitle beside the episodes hid every one kept in `Subs`. This is
    /// that missing half, on its own so the folder's own files are not offered twice. Same bounds as
    /// `subtitles(beside:)`: exact names, one level down, at most four subfolders, a subfolder that won't list
    /// is skipped. Empty for any other channel.
    public static func subtitlesInSubfolders(beside channel: Channel) async -> [ExternalSubtitle] {
        guard let context = channel.historyContext, context.sourceKey == sourceKey, let drive = drive(key: context.episodeFlag),
              let files = try? await list(drive, folder: context.videoID) else { return [] }
        return await subtitles(inSubfoldersOf: files, in: drive)
    }

    /// The subtitle files beside a video played from a drive's own source (`CloudFilesSource`: Watch Now, Sources, Global
    /// Search), which only names the folder its page is about: none were looked for there (#10164). The line playing is
    /// that folder's own files or one of its subfolders'. A video opened by itself has its folder in its path on a
    /// server; on the other drives it is not known. A media server's folders hold no subtitle files.
    static func subtitles(besideSource context: PlaybackHistoryContext, in drive: CloudFilesDrive,
                          list: (String) async throws -> [CloudFile]) async -> [ExternalSubtitle] {
        guard let entry = CloudFilesSource.Entry(context.videoID) else { return [] }
        var folder = entry.id
        if case .alist(let server) = drive {
            guard !server.isEmby, !server.isPlex, !server.isFnOS else { return [] }
            if !entry.isFolder, entry.id.hasPrefix("/") { folder = (entry.id as NSString).deletingLastPathComponent } else if !entry.isFolder { return [] }
        } else if !entry.isFolder { return [] }
        guard var files = try? await list(folder) else { return [] }
        if entry.isFolder, context.episodeFlag != CloudFilesSource.lineName(entry.name),
           let line = files.first(where: { $0.isFolder && CloudFilesSource.lineName($0.name) == context.episodeFlag }) {
            guard let inner = try? await list(line.id) else { return [] }
            files = inner
        }
        return boundedSubtitles(subtitles(files, in: drive) + (await subtitles(inSubfoldersOf: files, in: drive, list: list)))
    }

    private static func subtitles(inSubfoldersOf files: [CloudFile], in drive: CloudFilesDrive) async -> [ExternalSubtitle] {
        await subtitles(inSubfoldersOf: files, in: drive) { try await list(drive, folder: $0) }
    }

    private static func subtitles(inSubfoldersOf files: [CloudFile], in drive: CloudFilesDrive,
                                  list: (String) async throws -> [CloudFile]) async -> [ExternalSubtitle] {
        var found: [ExternalSubtitle] = []
        for folder in subtitleFolders(files) {
            if let inner = try? await list(folder.id) { found += subtitles(inner, in: drive) }
        }
        return boundedSubtitles(found)
    }

    /// The same file listed twice (a drive naming a subfolder's file as the folder's own) is offered once, and
    /// a season's worth of languages stays bounded however many files the subfolders hold.
    static func boundedSubtitles(_ found: [ExternalSubtitle]) -> [ExternalSubtitle] {
        var seen: Set<URL> = []
        return Array(found.filter { seen.insert($0.url).inserted }.prefix(500))
    }

    /// Where a `tvbox-files:` file's bytes are: the drive's own link for it and the headers that link wants. Unlike
    /// `prepare`, any kind of file, for subtitles beside a video.
    static func source(_ url: URL) async throws -> CloudStreams.Source {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let key = value("drive"), let id = value("id"), let name = value("name") else { throw TVError.invalidURL }
        guard let drive = drive(key: key) else {
            throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files."))
        }
        switch drive {
        case .quark: return try await QuarkFiles.quark.original(id, name: name)
        case .uc: return try await QuarkFiles.uc.original(id, name: name)
        case .pan115: return try await Pan115Files.shared.link(id, name: name)
        case .baidu: return try await BaiduFiles.shared.original(id, name: name)
        case .tianyi: return try await TianyiFiles.shared.link(id, name: name)
        case .pan123: return try await Pan123Files.shared.link(id, name: name)
        case .guangya: return try await GuangyaFiles.shared.link(id, name: name)
        case .yun139: return try await Yun139Files.shared.link(id, name: name)
        case .aliyun: return try await AliyunFiles.shared.link(id, name: name)
        case .xunlei: return try await XunleiFiles.shared.link(id, name: name)
        case .alist(let server) where server.isWebDAV: return try await WebDAV.shared.source(server, path: id, name: name)
        case .alist(let server) where server.isSMB: return try await SMB.shared.source(server, path: id, name: name)
        case .alist(let server) where server.isEmby: return try await Emby.shared.source(server, id: id, name: name)
        case .alist(let server) where server.isFnOS: return try await FnOS.shared.source(server, id: id, name: name)
        case .alist(let server) where server.isPlex: return try await Plex.shared.source(server, id: id, name: name)
        case .alist(let server): return try await AList.shared.link(server, path: id, name: name)
        case .local(let folder): return try await LocalFolders.source(folder, path: id, name: name)
        }
    }

    /// Downloads a cloud file into a temporary folder of its own, under its name: for importing a book from a drive
    /// (#3428). It goes to disk piece by piece, never whole into memory. The size the drive lists is checked first, and
    /// the read stops at the same limit, for a drive that understates it. The caller deletes the file's folder.
    public static func download(_ file: CloudFile, in drive: CloudFilesDrive, limit: Int = NovelLocalBook.Limits.file) async throws -> URL {
        guard file.size <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var components = URLComponents()
        components.scheme = scheme; components.host = "file"
        components.queryItems = [URLQueryItem(name: "drive", value: drive.key),
                                 URLQueryItem(name: "id", value: file.id),
                                 URLQueryItem(name: "name", value: file.name)]
        guard let address = components.url else { throw TVError.invalidURL }
        let resolved = try await source(address)
        var request = URLRequest(url: resolved.url)
        for (name, value) in resolved.headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await save(request, name: file.name, limit: limit)
    }

    static func save(_ request: URLRequest, name: String, limit: Int, session: URLSession = .shared) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("book-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A drive's file name is not trusted as a path.
        let target = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        do {
            let (bytes, response) = try await session.httpBytes(for: request)
            defer { bytes.task.cancel() }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw TVError.http(http.statusCode) }
            guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            let chunk = 256 * 1024
            var buffer = Data(capacity: chunk), written = 0
            for try await byte in bytes {
                buffer.append(byte)
                guard buffer.count == chunk || written + buffer.count > limit else { continue }
                guard written + buffer.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                try output.write(contentsOf: buffer)
                written += buffer.count
                buffer.removeAll(keepingCapacity: true)
            }
            try Task.checkCancellation()
            try output.write(contentsOf: buffer)
            return target
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// The address AVPlayer opens for a `tvbox-files:` address: the file streamed from its drive.
    public static func prepare(_ url: URL) async throws -> URL {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let key = value("drive"), let id = value("id"), let name = value("name") else { throw TVError.invalidURL }
        guard let drive = drive(key: key) else {
            throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files."))
        }
        return try await stream(drive, id: id, name: name)
    }

    /// Whether `url` is a file whose drive may play its own smaller copy when the original comes in too slowly.
    public static func mayPlayCopy(_ url: URL) -> Bool {
        isFile(url) && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "drive" }?.value == CloudFilesDrive.aliyun.key
    }

    /// Asks the drive for its smaller copy of `url`, the original coming in at `speed` bytes a second for a video of
    /// `duration` seconds: true when the original is too slow and the copy is there, and `prepare` then gives it.
    public static func playsCopy(_ url: URL, speed: Double, duration: Double) async -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard mayPlayCopy(url), let id = value("id"), let name = value("name") else { return false }
        return await AliyunFiles.shared.playsCopy(id, name: name, speed: speed, duration: duration)
    }

    /// The address AVPlayer opens for a file of `drive`.
    static func stream(_ drive: CloudFilesDrive, id: String, name: String) async throws -> URL {
        switch drive {
        case .quark: return try await QuarkFiles.quark.stream(id, name: name)
        case .uc: return try await QuarkFiles.uc.stream(id, name: name)
        case .pan115: return try await Pan115Files.shared.stream(id, name: name)
        case .baidu: return try await BaiduFiles.shared.stream(id, name: name)
        case .tianyi: return try await TianyiFiles.shared.stream(id, name: name)
        case .pan123: return try await Pan123Files.shared.stream(id, name: name)
        case .guangya: return try await GuangyaFiles.shared.stream(id, name: name)
        case .yun139: return try await Yun139Files.shared.stream(id, name: name)
        case .aliyun: return try await AliyunFiles.shared.stream(id, name: name)
        case .xunlei: return try await XunleiFiles.shared.stream(id, name: name)
        case .alist(let server) where server.isWebDAV: return try await WebDAV.shared.stream(server, path: id, name: name)
        case .alist(let server) where server.isSMB: return try await SMB.shared.stream(server, path: id, name: name)
        case .alist(let server) where server.isEmby || server.isPlex:
            let url: URL
            if server.isEmby { url = try await Emby.shared.stream(server, id: id, name: name) }
            else { url = try await Plex.shared.stream(server, id: id, name: name) }
            // The player tells the server how far it got, and asks where to resume, by the address it plays.
            MediaServerPlayback.remember(url, MediaServerItem(server: server, id: id))
            return url
        case .alist(let server) where server.isFnOS: return try await FnOS.shared.stream(server, id: id, name: name)
        case .alist(let server): return try await AList.shared.stream(server, path: id, name: name)
        case .local(let folder): return try await LocalFolders.stream(folder, path: id, name: name)
        }
    }
}
