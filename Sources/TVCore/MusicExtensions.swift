import Foundation

/// Music extensions in the Listenify / XPTV format (for example allfm.js): scripts a listener imports that
/// list charts and playlists (`getConfig`'s library groups), search, and give a song's address (`getSongInfo`).
/// A musicdl Python source offers song search and playback through the same catalog and channel. Yingxia ships
/// no extensions. Listenify uses QuickJS (ScriptAssets/music/prelude.js), musicdl the bundled Python host.
/// Each extension answers one request at a time. Nothing runs until one is imported, and its
/// runtime starts only when the Music page, a search or a song first needs it.
///
/// Their songs, albums and playlists belong to `MusicPlatform.ext`: the ID is the extension's ID and the item's
/// `ext` (which the extension reads back), so the existing collection page, queue, history and favorites work
/// unchanged, and a song plays through `MusicExtensionProvider` like any other channel, probed first.
///
/// An extension may also provide music videos, so a catalog's own MVs come from its source and the app needs
/// no site's endpoints for them. Two optional functions, both answered in the shapes above:
///
/// - `getMusicVideo(argument)` — the MV of one song, or of one listed MV. The argument is
///   `{"ext": <the item's ext, or null>, "song": {"title": …, "artists": […], "album": …, "duration": …,
///   "ids": {"qq": …, "netease": …}}}`: `ext` is set for the extension's own songs and listed MVs, and the
///   song's catalog IDs let an extension answer for a song from another catalog. The answer is
///   `{"url": …, "quality": "720p", "headers": {…}}` (or `urls`/`headers` lists, as `getSongInfo`), or
///   `null` / `{}` when it has no MV for the song.
/// - `getMusicVideos(argument)` — a shelf of MVs, listed by a `getConfig` library group of type `"mv"`
///   (its `ext`, with `page` and `from` added, as the other groups). The answer is
///   `{"list": [{"name": …, "singer": …, "cover": …, "ext": …}]}`; choosing one asks `getMusicVideo`
///   with that item's `ext`.

/// One imported extension.
public struct MusicExtension: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var version: String
    public var author: String
    /// Missing on existing Listenify extensions. Keep the runtime selection when syncing a local file.
    public enum Format: String, Codable, Sendable { case listenify, musicdl }
    public var format: Format?

    static func isMusicDL(_ script: String) -> Bool {
        // Files and backups have no origin URL. Validate the actual subclass in the Python host.
        script.range(of: #"(?m)^[ \t]*class\s+\w+\s*\(\s*(?:\w+\.)*BaseMusicClient\b"#, options: .regularExpression) != nil
    }

    /// The script functions it defines, read when it was imported.
    public var functions: [String]
    /// Where it was imported from, to fetch it again if the system cleared its copy (tvOS keeps files in Caches).
    public var origin: URL?
    public var enabled: Bool
    public var added: Date
    /// The script's SHA-256, which names an extension imported from a file across devices (iCloud sync).
    public var checksum: String?

    public init(id: String = UUID().uuidString, name: String, summary: String = "", version: String = "", author: String = "",
                functions: [String] = [], origin: URL? = nil, enabled: Bool = true, added: Date = Date(), checksum: String? = nil) {
        self.id = id; self.name = name; self.summary = summary; self.version = version; self.author = author
        self.functions = functions; self.origin = origin; self.enabled = enabled; self.added = added; self.checksum = checksum
    }

    public func has(_ function: String) -> Bool { functions.contains(function) }

    /// `@name`, `@description`, `@version` and `@author` from the comment that opens the script.
    static func header(_ script: String) -> [String: String] {
        var fields: [String: String] = [:]
        let text = script.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        // The comment closes after its `/*`: `/*/` doesn't close it, and cutting up to that `*/` would run backwards.
        guard text.hasPrefix("/*"), case let body = text.dropFirst(2), let end = body.range(of: "*/") else { return fields }
        for line in body[..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let content = line.drop { $0 == " " || $0 == "\t" || $0 == "*" || $0 == "!" }
            guard content.hasPrefix("@") else { continue }
            let parts = content.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]), value = String(parts[1].trimmingCharacters(in: .whitespaces).prefix(200))
            if fields[key] == nil, !value.isEmpty { fields[key] = value }
        }
        return fields
    }
}

/// How an extension's item is carried in a catalog ID: the extension's ID, a newline, and the item's `ext` as JSON.
public enum MusicExtensionReference {
    public static func encode(extensionID: String, ext: String) -> String { extensionID + "\n" + ext }
    public static func decode(_ value: String) -> (extensionID: String, ext: String)? {
        guard let newline = value.firstIndex(of: "\n") else { return nil }
        let id = String(value[..<newline])
        return id.isEmpty ? nil : (id, String(value[value.index(after: newline)...]))
    }
}

/// Reading what extensions answer. Every field is optional: these are third-party scripts.
public enum MusicExtensionItems {
    /// One library group from `getConfig`: what it lists and the `ext` to ask for it with.
    public struct Group: Equatable, Sendable {
        public var name: String
        public var type: String
        public var ext: JSONValue
    }

    static func json(_ text: String) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    static func text(_ value: JSONValue) -> String {
        if case .string(let text) = value { return text }
        return (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The items of a `{list: [...]}` answer, or of a bare array.
    public static func list(_ text: String) -> [JSONValue] {
        guard let value = json(text) else { return [] }
        return value["list"]?.array ?? value.array ?? []
    }

    public static func groups(_ config: String) -> [Group] {
        (json(config)?[path: "tabLibrary", "groups"]?.array ?? []).compactMap { group in
            guard let name = group["name"]?.string, !name.isEmpty else { return nil }
            return Group(name: name, type: group["type"]?.string ?? "playlist", ext: group["ext"] ?? .object([:]))
        }
    }

    /// `ext` with more fields (the page, where the list shows), when it is an object.
    static func ext(_ ext: JSONValue, adding fields: [String: JSONValue]) -> String {
        guard var object = ext.object else { return text(ext) }
        for (key, value) in fields { object[key] = value }
        return text(.object(object))
    }

    public static func track(_ item: JSONValue, extensionID: String) -> MusicTrack? {
        guard let title = item["name"]?.string ?? item["title"]?.string, !title.isEmpty else { return nil }
        let artist = item[path: "artist", "name"]?.string ?? item["singer"]?.string ?? item["artist"]?.string ?? ""
        let artists = artist.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var seconds = item["duration"]?.double ?? item["interval"]?.double
        // Some extensions give milliseconds.
        if let value = seconds, value > 36_000 { seconds = value / 1000 }
        let ext = item["ext"] ?? .object([:])
        let album = item[path: "album", "name"]?.string ?? ext["albumName"]?.string
        var track = MusicTrack(platform: .ext, songID: MusicExtensionReference.encode(extensionID: extensionID, ext: text(ext)),
                               title: title, artists: artists, album: album, duration: seconds, artwork: url(item["cover"]))
        // The full reference stays in `ids`; the ID names files and settings, so it stays short.
        track.id = "ext:" + extensionID + ":" + key(item["id"]?.string ?? text(ext))
        return track
    }

    /// An album, playlist or artist card. Opening it asks `getSongs` with its song group's `ext` when it has one
    /// (an artist's 热门歌曲), otherwise with its own.
    public static func collection(_ item: JSONValue, kind: MusicCollection.Kind, extensionID: String) -> MusicCollection? {
        guard let title = item["name"]?.string ?? item["title"]?.string, !title.isEmpty else { return nil }
        let songs = item["groups"]?.array?.first { $0["type"]?.string == "song" }?["ext"] ?? item["ext"] ?? .object([:])
        return MusicCollection(kind: kind, platform: .ext, collectionID: MusicExtensionReference.encode(extensionID: extensionID, ext: text(songs)),
                               title: title, subtitle: item[path: "artist", "name"]?.string ?? item["desc"]?.string,
                               artwork: url(item["cover"] ?? item["avatar"]))
    }

    /// The first usable address `getSongInfo` gave, with the headers to send, if it gave any. An extension
    /// may list a dead or non-HTTP address first (a `file:` path, an empty string, a placeholder) and a
    /// playable one after it, so every candidate is tried in order instead of only the first.
    public static func stream(_ text: String) -> (url: URL, headers: [String: String])? {
        guard let value = json(text) else { return nil }
        let listed = value["urls"]?.array ?? []
        let candidates = listed.isEmpty ? value["url"].map { [$0] } ?? [] : listed
        // A `headers` list runs beside `urls`: the entry at the chosen address's place is its headers.
        let headerList = value["headers"]?.array
        for (index, candidate) in candidates.enumerated() {
            guard let address = candidate.string ?? candidate["url"]?.string, let url = URL(string: address),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil else { continue }
            var headers: [String: String] = [:]
            let fields = headerList.flatMap { index < $0.count ? $0[index] : nil }
                ?? (headerList == nil ? value["headers"] : nil) ?? candidate["headers"]
            for (field, entry) in fields?.object ?? [:] {
                if let text = entry.string, !(field + text).contains(where: \.isNewline) { headers[field] = text }
            }
            return (url, headers)
        }
        return nil
    }

    /// The music video `getMusicVideo` gave, in `getSongInfo`'s shape with an optional `quality`;
    /// nil for `null`, `{}`, or an answer with no playable address.
    public static func musicVideo(_ text: String) -> MusicVideo? {
        guard let stream = stream(text) else { return nil }
        let quality = json(text)?["quality"]?.string.flatMap { $0.isEmpty ? nil : String($0.prefix(16)) }
        return MusicVideo(url: stream.url, quality: quality, headers: stream.headers)
    }

    /// One MV of a `getMusicVideos` list. Its ID carries the extension and the item's `ext`, as a song's does.
    public static func videoListing(_ item: JSONValue, extensionID: String) -> MusicVideoListing? {
        guard let title = item["name"]?.string ?? item["title"]?.string, !title.isEmpty else { return nil }
        let artist = item[path: "artist", "name"]?.string ?? item["singer"]?.string ?? item["artist"]?.string ?? ""
        let ext = item["ext"] ?? .object([:])
        return MusicVideoListing(id: MusicExtensionReference.encode(extensionID: extensionID, ext: text(ext)),
                                 title: title, artist: artist, artwork: url(item["cover"] ?? item["artwork"]))
    }

    private static func url(_ value: JSONValue?) -> URL? {
        guard let text = value?.string, !text.isEmpty, let url = URL(string: text), url.host() != nil else { return nil }
        return url
    }

    /// A short, path-safe key for an item's own ID.
    private static func key(_ id: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        if !id.isEmpty, id.count <= 64, id.unicodeScalars.allSatisfy(safe.contains) { return id }
        return String(PluginChecksum.sha256(Data(id.utf8)).prefix(24))
    }
}

/// Answers an extension's `$lx.request(event, data, options)` through an LX Music source the listener imported.
public protocol MusicExtensionLXBridge: Sendable {
    func request(event: String, data: JSONValue, options: JSONValue) async throws -> JSONValue
}

/// For tests, and for anything that must not reach the LX sources: every request fails with a clear reason.
public struct MusicExtensionNoLX: MusicExtensionLXBridge {
    public init() {}
    public func request(event: String, data: JSONValue, options: JSONValue) async throws -> JSONValue {
        throw TVError.unsupported(L10n.text("This extension plays songs through an LX Music source."))
    }
}

// MARK: - Library

/// The imported extensions: a small list in user defaults and each script in a file.
public final class MusicExtensionLibrary: @unchecked Sendable {
    public static let shared = MusicExtensionLibrary(folder: MusicExtensionLibrary.defaultFolder, defaults: .standard)
    static var defaultFolder: URL {
        #if os(tvOS)
        // tvOS only permits Caches; a cleared script is fetched again from where it came from.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MusicExtensions", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/MusicExtensions", directoryHint: .isDirectory)
        #endif
    }
    static let defaultsKey = "musicExtensions"
    /// Posted on the main queue after an extension is added, switched on or off, or removed.
    public static let changed = Notification.Name("MusicExtensionsChanged")
    static let scriptLimit = 5_000_000

    private let folder: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cached: [MusicExtension]?
    /// Counts the list's changes, for `save`.
    private var revision = 0

    public init(folder: URL, defaults: UserDefaults) { self.folder = folder; self.defaults = defaults }

    public var extensions: [MusicExtension] {
        lock.withLock {
            if let cached { return cached }
            let loaded = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([MusicExtension].self, from: $0) } ?? []
            cached = loaded
            return loaded
        }
    }

    public var enabled: [MusicExtension] { extensions.filter(\.enabled) }

    /// The text of `data` when it reads as a music extension: a musicdl Python source (a
    /// `BaseMusicClient` subclass), or a Listenify script defining `getSongInfo` — the very
    /// definition the LX sniffer excludes, so the two never claim the same script. Adding it
    /// still starts it and refuses it when it does not answer as an extension.
    public static func script(in data: Data) -> String? {
        guard data.count <= scriptLimit, let script = String(data: data, encoding: .utf8) else { return nil }
        if MusicExtension.isMusicDL(script) { return script }
        return LXSourceLibrary.definesSongInfo(script) ? script : nil
    }
    public func item(_ id: String) -> MusicExtension? { extensions.first { $0.id == id } }

    /// Starts `script`, keeps it when it is a music extension (it lists or searches, and gives songs' addresses),
    /// and returns it.
    @discardableResult
    public func add(script: String, origin: URL?, fileName: String? = nil, runtime: MusicExtensionRuntime = .shared) async throws -> MusicExtension {
        try await install(script: script, origin: origin, fileName: fileName, runtime: runtime, replacing: nil)
    }

    private func install(script: String, origin: URL?, fileName: String? = nil, runtime: MusicExtensionRuntime, replacing target: MusicExtension?) async throws -> MusicExtension {
        guard !script.isEmpty, script.utf8.count <= Self.scriptLimit else { throw TVError.unsupported(L10n.text("This file is not a music extension.")) }
        // Adding an extension again keeps one entry: the same text only turns it back on; a newer text from the address it
        // came from replaces it in its place.
        let previous = target ?? existing(script: script, origin: origin)
        if let previous, (try? Data(contentsOf: file(previous.id))) == Data(script.utf8) {
            if target == nil, !previous.enabled { setEnabled(previous.id, true) }
            return extensions.first { $0.id == previous.id } ?? previous
        }
        let header = MusicExtension.header(script)
        // A picked file has no origin: its name says a `.py` is Python (as an addressed one does) and names it when
        // the script's header doesn't, instead of every file extension being "Music Extension".
        let fileStem = fileName.map { ($0 as NSString).deletingPathExtension }.flatMap { $0.isEmpty ? nil : $0 }
        var item = MusicExtension(id: previous?.id ?? UUID().uuidString, name: header["name"] ?? target?.name ?? fileStem ?? L10n.text("Music Extension"),
                                  summary: header["description"] ?? "", version: header["version"] ?? "", author: header["author"] ?? "",
                                  origin: origin ?? previous?.origin, added: previous?.added ?? Date(),
                                  checksum: PluginChecksum.sha256(Data(script.utf8)))
        if let previous { await runtime.close(previous.id) }
        if MusicExtension.isMusicDL(script) {
            item.format = .musicdl
            item.name = try await runtime.describeMusicDL(item, script: script)
            item.summary = "musicdl · Python"
            item.functions = ["search", "getSongInfo"]
        } else {
            guard origin?.pathExtension.lowercased() != "py", (fileName as NSString?)?.pathExtension.lowercased() != "py" else {
                throw TVError.unsupported(L10n.text("This file is not a music extension."))
            }
            item.functions = try await runtime.start(item, script: script)
        }
        guard item.has("getSongInfo"), item.has("getConfig") || item.has("search") else {
            await runtime.close(item.id)
            throw TVError.unsupported(L10n.text("This file is not a music extension."))
        }
        // Calling getConfig can ask for access to variables and cookies. An update keeps the old name instead.
        if target == nil, header["name"] == nil, item.has("getConfig"),
           let config = try? await runtime.call(item, "getConfig", "{}", seconds: 10), let name = MusicExtensionItems.json(config)?["name"]?.string, !name.isEmpty {
            item.name = String(name.prefix(60))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try update { list in
                try Task.checkCancellation()
                let index = list.firstIndex { $0.id == item.id }
                if let target {
                    // Never resurrect a removal, replace a different origin, or undo a switch made during the fetch.
                    guard let index, list[index].origin == target.origin, list[index].checksum == target.checksum else {
                        throw CancellationError()
                    }
                    item.enabled = list[index].enabled
                }
                try Data(script.utf8).write(to: file(item.id), options: .atomic)
                if let index { list[index] = item } else { list.append(item) }
            }
        } catch {
            await runtime.close(item.id)
            throw error
        }
        if !item.enabled { await runtime.close(item.id) }
        if origin != nil { defaults.set(Date(), forKey: checkKey(item.id)) }
        Diagnostics.shared.record(.info, "music", "extension added: \(item.functions.joined(separator: ","))")
        return item
    }

    public func setEnabled(_ id: String, _ enabled: Bool) {
        update { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].enabled = enabled }
        }
        if !enabled { Task { await MusicExtensionRuntime.shared.close(id) } }
    }

    public func remove(_ id: String) {
        defaults.removeObject(forKey: checkKey(id))
        update { $0.removeAll { $0.id == id } }
        try? FileManager.default.removeItem(at: file(id))
        Task { await MusicExtensionRuntime.shared.close(id) }
        Task { await MusicExtensionAccess.shared.forget(id) }
    }

    @discardableResult
    public func update(_ id: String, runtime: MusicExtensionRuntime = .shared,
                       transport: MusicTransport = URLSessionMusicTransport()) async throws -> (item: MusicExtension, changed: Bool) {
        guard let current = extensions.first(where: { $0.id == id }), let origin = SourceSync.fetchable(current.origin) else {
            throw TVError.unsupported(L10n.text("This source was imported from a file, so there is no address to update it from."))
        }
        let script = try await Self.download(origin, transport: transport)
        try Task.checkCancellation()
        if (try? Data(contentsOf: file(id))) == Data(script.utf8) {
            defaults.set(Date(), forKey: checkKey(id))
            return (current, false)
        }
        return (try await install(script: script, origin: origin, runtime: runtime, replacing: current), true)
    }

    private func checkKey(_ id: String) -> String { Self.defaultsKey + ".checked." + id }

    public func refreshAll(_ mode: SubscriptionAutoUpdate = .onLaunch,
                           transport: MusicTransport = URLSessionMusicTransport()) async -> [SourceRefresh.Failure] {
        var failures: [SourceRefresh.Failure] = []
        for current in extensions {
            if Task.isCancelled { break }
            guard SourceRefresh.due(mode, address: current.origin, defaults: defaults, key: checkKey(current.id), installed: current.added) else { continue }
            do { try await update(current.id, transport: transport) }
            catch {
                if let failure = SourceRefresh.failure(.musicExtension, item: current.id, name: current.name, error) { failures.append(failure) }
            }
        }
        return failures
    }

    /// The script, fetched again from its origin when the system cleared the copy.
    func script(for item: MusicExtension) async throws -> String {
        if let data = try? Data(contentsOf: file(item.id)) { return String(decoding: data, as: UTF8.self) }
        guard let origin = item.origin else { throw MusicProviderError.noResource }
        let script = try await Self.download(origin)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(script.utf8).write(to: file(item.id), options: .atomic)
        return script
    }

    /// An extension's text from an HTTP or HTTPS address.
    public static func download(_ url: URL, transport: MusicTransport = URLSessionMusicTransport()) async throws -> String {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { throw TVError.invalidURL }
        let file = url.host() == "github.com" ? GitHubMirrors.gitHubFile(url) ?? url : url
        let response = try await MusicHTTP.withTimeout(30) { try await transport.send(MusicHTTP.request(file, timeout: 30), limit: scriptLimit + 1) }
        guard (200..<300).contains(response.status) else { throw TVError.http(response.status) }
        guard response.body.count <= scriptLimit, let text = String(data: response.body, encoding: .utf8), !text.isEmpty else {
            throw TVError.unsupported(L10n.text("This file is not a music extension."))
        }
        return text
    }

    // The historical cache filename is shared with sync and backups. Only format selects a runtime.
    func file(_ id: String) -> URL { folder.appending(path: id + ".js") }

    /// The extension `script` was already added as: the same text, or a script fetched from the same address.
    func existing(script: String, origin: URL?) -> MusicExtension? {
        let text = Data(script.utf8)
        return extensions.first { item in
            (origin != nil && item.origin == origin) || (try? Data(contentsOf: file(item.id))) == text
        }
    }

    /// Writes the list to the settings without holding `lock`, as `LXSourceLibrary.save` does and for the same reason.
    private func save() {
        var written: Int
        repeat {
            let (list, current) = lock.withLock { (cached ?? [], revision) }
            written = current
            if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: Self.defaultsKey) }
        } while lock.withLock { revision } != written
    }

    func update(_ change: (inout [MusicExtension]) throws -> Void) rethrows {
        try lock.withLock {
            var list = cached ?? defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([MusicExtension].self, from: $0) } ?? []
            try change(&list)
            cached = list
            revision += 1
        }
        save()
        // iCloud sync uploads the change.
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
}

// MARK: - Runtime

protocol MusicPythonServing: Sendable {
    func request(id: String, script: String, function: String, argument: String, seconds: Double) async throws -> String
    func close(id: String) async
}

extension MusicPythonHost: MusicPythonServing {}

/// The extensions' runtimes, started on first use and kept for the next request.
public actor MusicExtensionRuntime {
    public static let shared = MusicExtensionRuntime()
    private var sessions: [String: MusicExtensionSession] = [:]
    private var recent: [String] = []
    private let library: MusicExtensionLibrary
    private let lx: any MusicExtensionLXBridge
    private let python: any MusicPythonServing
    private let access: MusicExtensionAccess
    private var pythonIDs = Set<String>()
    static let maximumSessions = 3

    public init(library: MusicExtensionLibrary = .shared, lx: any MusicExtensionLXBridge = MusicExtensionLX()) {
        self.library = library; self.lx = lx; self.python = MusicPythonHost.shared; self.access = .shared
    }

    init(library: MusicExtensionLibrary, lx: any MusicExtensionLXBridge, access: MusicExtensionAccess) {
        self.library = library; self.lx = lx; self.python = MusicPythonHost.shared; self.access = access
    }

    init(library: MusicExtensionLibrary, python: any MusicPythonServing) {
        self.library = library; self.lx = MusicExtensionNoLX(); self.python = python; self.access = .shared
    }

    func describeMusicDL(_ item: MusicExtension, script: String) async throws -> String {
        let reply = try await python.request(id: item.id, script: script, function: "describe", argument: "{}", seconds: 30)
        guard let name = MusicExtensionItems.json(reply)?["name"]?.string, !name.isEmpty else {
            await python.close(id: item.id)
            throw TVError.unsupported(L10n.text("This file is not a music extension."))
        }
        pythonIDs.insert(item.id)
        return String(name.prefix(100))
    }

    /// Runs `script` and answers the functions it defines.
    func start(_ item: MusicExtension, script: String) async throws -> [String] {
        await close(item.id)
        let profile = ScriptAssets.profiles.appendingPathComponent("music-" + item.id, isDirectory: true)
        let (session, functions) = try await MusicExtensionSession.start(script: script, profile: profile, label: "music " + item.name,
                                                                          grant: await access.grant(for: item.id))
        keep(session, for: item.id)
        return functions
    }

    /// Calls `function` with `argument` (JSON text) and returns what it answered (JSON text). An LX Music request
    /// the function made is answered and the function called again.
    public func call(_ item: MusicExtension, _ function: String, _ argument: String, seconds: Double) async throws -> String {
        if item.format == .musicdl {
            let script = try await library.script(for: item)
            pythonIDs.insert(item.id)
            return try await python.request(id: item.id, script: script, function: function, argument: argument, seconds: seconds)
        }
        // The viewer's Source Variables and cookies go only to an extension they allowed (MusicExtensionAccess). One that
        // asked for them unanswered brings up the question; after an Allow the call runs again with them.
        let grant = await access.grant(for: item.id)
        var asked = Set<String>(), hosts = Set<String>()
        let outcome: Result<String, Error>
        do { outcome = .success(try await run(item, function, argument, seconds: seconds, grant: grant, asked: &asked, hosts: &hosts)) }
        catch { outcome = .failure(error) }
        if grant.isEmpty, await access.askIfNeeded(id: item.id, name: item.name, keys: asked, hosts: hosts) {
            var more = Set<String>(), others = Set<String>()
            return try await run(item, function, argument, seconds: seconds, grant: await access.grant(for: item.id), asked: &more, hosts: &others)
        }
        return try outcome.get()
    }

    private func run(_ item: MusicExtension, _ function: String, _ argument: String, seconds: Double, grant: MusicExtensionGrant,
                     asked: inout Set<String>, hosts: inout Set<String>) async throws -> String {
        let session = try await session(for: item, grant: grant)
        var answered = 0
        var lxFailure: Error?
        while true {
            let reply = await session.call(function, argument, seconds: seconds, grant: grant)
            for case .string(let key) in reply["envAsked"]?.array ?? [] { asked.insert(key) }
            hosts.formUnion(session.askedHosts())
            if let request = reply["lx"]?.object, let key = request["key"]?.string, answered < 2 {
                answered += 1
                do {
                    let value = try await lx.request(event: request["event"]?.string ?? "", data: request["data"] ?? .null, options: request["options"] ?? .null)
                    await session.answer(key, value: value, error: nil)
                } catch {
                    lxFailure = error
                    await session.answer(key, value: .null, error: error.localizedDescription)
                }
                continue
            }
            if let result = reply["result"]?.string { return result }
            // The LX source's own reason says more than the extension's echo of it.
            if let lxFailure { throw lxFailure }
            let message = reply["error"]?.string ?? ""
            if message.contains("interrupted") { throw MusicProviderError.timeout }
            // The script's own message can hold its API's address or key: it goes to the listener, not the log.
            Diagnostics.shared.record(.warning, "music", "extension \(function) failed")
            throw TVError.unsupported(L10n.text("The music extension failed: %@", String(message.prefix(200))))
        }
    }

    func close(_ id: String) async {
        closeJavaScript(id)
        if pythonIDs.remove(id) != nil { await python.close(id: id) }
    }

    private func closeJavaScript(_ id: String) {
        sessions.removeValue(forKey: id)?.close()
        recent.removeAll { $0 == id }
    }

    /// The extension's runtime, started again when what the viewer allows it changed since it started: values its
    /// top-level code read stay only as long as the viewer allows them.
    private func session(for item: MusicExtension, grant: MusicExtensionGrant) async throws -> MusicExtensionSession {
        if let running = sessions[item.id], running.grant != grant { closeJavaScript(item.id) }
        if let running = sessions[item.id] {
            recent.removeAll { $0 == item.id }; recent.append(item.id)
            return running
        }
        let script = try await library.script(for: item)
        // Another call may have started it meanwhile.
        if let running = sessions[item.id], running.grant == grant { return running }
        _ = try await start(item, script: script)
        guard let started = sessions[item.id] else { throw MusicProviderError.noResource }
        return started
    }

    private func keep(_ session: MusicExtensionSession, for id: String) {
        sessions[id] = session
        recent.append(id)
        while recent.count > Self.maximumSessions { closeJavaScript(recent[0]) }
    }
}

/// One extension's QuickJS runtime (ScriptSession's own thread): the TVBox prelude, the music prelude, then the script.
final class MusicExtensionSession: @unchecked Sendable {
    private let session: ScriptSession
    private let host: MusicExtensionHost
    /// What the viewer allowed the extension when it started.
    let grant: MusicExtensionGrant
    private init(_ session: ScriptSession, host: MusicExtensionHost, grant: MusicExtensionGrant) {
        self.session = session; self.host = host; self.grant = grant
    }

    static func start(script source: String, profile: URL, label: String, config: String = "{}",
                      grant: MusicExtensionGrant = MusicExtensionGrant()) async throws -> (MusicExtensionSession, [String]) {
        let host = MusicExtensionHost()
        let session = try await ScriptSession.start(module: "assets://music/prelude.js", supplied: ["music://extension": source], profile: profile,
                                                    label: label, extension: host)
        host.begin(grant.cookies)
        let envelope = await session.evaluate("__music.load(\(literal(config)), \(grant.payload))", within: 30)
        guard let functions = envelope["value"]?["functions"]?.array else {
            session.close()
            let reason = envelope["error"]?.string ?? "The script did not start"
            throw TVError.unsupported(L10n.text("The music extension failed: %@", String(reason.prefix(200))))
        }
        return (MusicExtensionSession(session, host: host, grant: grant), functions.compactMap(\.string))
    }

    /// `{"result": json, "lx": request?}` or `{"error": message, "lx": request?}`, with `envAsked` (the `ENV` keys it
    /// read without a value). `grant`: what the viewer allows it now.
    func call(_ function: String, _ argument: String, seconds: Double, grant: MusicExtensionGrant = MusicExtensionGrant()) async -> [String: JSONValue] {
        host.begin(grant.cookies)
        let reply = await session.evaluate("__music.call(\(Self.literal(function)), \(Self.literal(argument)), \(grant.payload))", within: seconds)
        if let value = reply["value"]?.object { return value }
        return ["error": .string(reply["error"]?.string ?? "The script failed")]
    }

    func answer(_ key: String, value: JSONValue, error: String?) async {
        let json = String(decoding: (try? JSONEncoder().encode(value)) ?? Data("null".utf8), as: UTF8.self)
        _ = await session.evaluate("__music.answer(\(Self.literal(key)), \(json), \(error.map(Self.literal) ?? "null"))", within: 5)
    }

    /// The hosts its requests went to since the last call began.
    func askedHosts() -> Set<String> { host.askedHosts() }

    func close() { session.close() }

    /// A JavaScript string literal.
    static func literal(_ text: String) -> String {
        (try? JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}

/// `$lx.request('musicUrl', {type, musicInfo}, {source})` answered by the LX Music sources the listener imported
/// (MusicLXSources.swift): each enabled source that covers the catalog is asked in turn.
public struct MusicExtensionLX: MusicExtensionLXBridge {
    let library: LXSourceLibrary
    let runtime: LXSourceRuntime
    public init(library: LXSourceLibrary = .shared, runtime: LXSourceRuntime = .shared) { self.library = library; self.runtime = runtime }

    public func request(event: String, data: JSONValue, options: JSONValue) async throws -> JSONValue {
        guard event == "musicUrl" else { throw TVError.unsupported(L10n.text("This extension asks an LX Music source for something Yingxia doesn't support.")) }
        let enabled = library.enabled
        guard !enabled.isEmpty else { throw TVError.unsupported(L10n.text("This extension plays songs through an LX Music source. Add one in Music Settings.")) }
        let key = options["source"]?.string ?? data[path: "musicInfo", "source"]?.string ?? ""
        let sources = enabled.filter { $0.sources[key] != nil }
        guard !sources.isEmpty else { throw TVError.unsupported(L10n.text("None of your LX Music sources plays this song's catalog.")) }
        let musicInfo = data["musicInfo"]?.object ?? [:]
        var failure: Error = MusicProviderError.noResource
        for source in sources {
            try Task.checkCancellation()
            let declared = source.sources[key] ?? []
            let quality = data["type"]?.string.flatMap { declared.contains($0) ? $0 : nil }
                ?? LXSourceKey.quality(from: declared, for: .lossless) ?? "320k"
            do {
                return .string(try await runtime.musicURL(source, library: library, key: key, quality: quality, musicInfo: musicInfo).absoluteString)
            } catch { failure = error }
        }
        throw failure
    }
}

// MARK: - Catalog and channel

/// The enabled extensions as one catalog: search, their library groups as Music page shelves, and the songs
/// of what they list.
public struct MusicExtensionCatalog: MusicCatalogSource, MusicCollectionSource, MusicBrowseSource {
    public let platform = MusicPlatform.ext
    let library: MusicExtensionLibrary
    let runtime: MusicExtensionRuntime
    /// One extension alone (#9161): searching just it, from its own page, instead of every enabled
    /// extension at once. Nil asks them all, as Music search does.
    let only: String?
    /// Pages of a list read when it opens: extensions answer about 20 songs a page.
    static let pages = 5
    static let seconds: Double = 20

    public init(library: MusicExtensionLibrary = .shared, runtime: MusicExtensionRuntime = .shared, only: String? = nil) {
        self.library = library; self.runtime = runtime; self.only = only
    }

    /// With none imported there is nothing to show, and that is no failure.
    public var mayBeEmpty: Bool { true }

    public func search(_ query: String, page: Int) async throws -> [MusicTrack] {
        try await each("search") { item in try await songs(item, query: query, page: page) }
    }

    /// One extension's songs for `query`; none from one that can't search.
    func songs(_ item: MusicExtension, query: String, page: Int = 1) async throws -> [MusicTrack] {
        guard item.has("search") else { return [] }
        let answer = try await runtime.call(item, "search", MusicExtensionItems.text(.object(["text": .string(query), "type": .string("song"), "page": .number(Double(page))])), seconds: Self.seconds)
        return MusicExtensionItems.list(answer).compactMap { MusicExtensionItems.track($0, extensionID: item.id) }
    }

    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        try await each("search") { item in
            guard item.format != .musicdl else { return [] }
            let argument: JSONValue = .object(["text": .string(query), "type": .string(kind.rawValue), "page": .number(Double(page))])
            let answer = try await runtime.call(item, "search", MusicExtensionItems.text(argument), seconds: Self.seconds)
            return MusicExtensionItems.list(answer).compactMap { MusicExtensionItems.collection($0, kind: kind, extensionID: item.id) }
        }
    }

    public func tracks(of collection: MusicCollection) async throws -> [MusicTrack] {
        guard let reference = MusicExtensionReference.decode(collection.collectionID), let item = library.item(reference.extensionID) else {
            throw MusicProviderError.noResource
        }
        let ext = MusicExtensionItems.json(reference.ext) ?? .string(reference.ext)
        var tracks: [MusicTrack] = [], seen = Set<String>()
        for page in 1...Self.pages {
            let answer = try await runtime.call(item, "getSongs", MusicExtensionItems.ext(ext, adding: ["page": .number(Double(page))]), seconds: Self.seconds)
            let found = MusicExtensionItems.list(answer).compactMap { MusicExtensionItems.track($0, extensionID: item.id) }.filter { seen.insert($0.id).inserted }
            tracks += found
            // A list that ignores the page answers the same songs again; a string `ext` has no page to turn.
            guard !found.isEmpty, ext.object != nil, tracks.count < MusicCollections.trackLimit else { break }
        }
        return tracks
    }

    /// One shelf per library group of each enabled extension, after the built-in ones, named with the extension.
    public func browseSections() async throws -> [MusicBrowseSection] {
        let items = library.enabled.filter { $0.has("getConfig") }
        guard !items.isEmpty else { return [] }
        let answers = await withTaskGroup(of: (Int, [MusicBrowseSection]).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask { (index, (try? await self.sections(item)) ?? []) }
            }
            var answers: [Int: [MusicBrowseSection]] = [:]
            for await (index, sections) in group { answers[index] = sections }
            return answers
        }
        let sections = items.indices.flatMap { answers[$0] ?? [] }
        if sections.isEmpty { throw MusicProviderError.noResource }
        return sections
    }

    /// A music source's own MV for `track`: every enabled extension that defines `getMusicVideo` is asked in
    /// turn — the track's own extension first, with its `ext` — and the first address given wins. Nil when
    /// none provides one, which is no failure: the built-in lookup still runs.
    public func video(for track: MusicTrack) async throws -> MusicVideo? {
        let items = library.enabled.filter { $0.has("getMusicVideo") }
        guard !items.isEmpty else { return nil }
        let own = track.ids[.ext].flatMap(MusicExtensionReference.decode)
        let ordered = items.sorted { ($0.id == own?.extensionID ? 0 : 1) < ($1.id == own?.extensionID ? 0 : 1) }
        var failure: Error?
        for item in ordered {
            let ext = own?.extensionID == item.id ? MusicExtensionItems.json(own?.ext ?? "") : nil
            do { if let video = try await video(item, ext: ext, track: track) { return video } }
            catch { failure = error }
        }
        if let failure { throw failure }
        return nil
    }

    /// The newest MVs the enabled extensions list: each one's `getConfig` group of type `"mv"`, asked with
    /// `getMusicVideos`. Empty when none lists any.
    public func latestVideos(limit: Int = 20) async -> [MusicVideoListing] {
        var listings: [MusicVideoListing] = []
        for item in library.enabled where item.has("getConfig") && item.has("getMusicVideos") {
            guard let config = try? await runtime.call(item, "getConfig", "{}", seconds: Self.seconds) else { continue }
            for group in MusicExtensionItems.groups(config) where group.type == "mv" {
                let argument = MusicExtensionItems.ext(group.ext, adding: ["page": .number(1), "from": .string("index")])
                guard let answer = try? await runtime.call(item, "getMusicVideos", argument, seconds: Self.seconds) else { continue }
                listings += MusicExtensionItems.list(answer).compactMap { MusicExtensionItems.videoListing($0, extensionID: item.id) }
            }
            if listings.count >= limit { break }
        }
        return Array(listings.prefix(limit))
    }

    /// A listed MV's playable address, from the extension that listed it.
    public func video(for listing: MusicVideoListing) async -> MusicVideo? {
        guard let reference = MusicExtensionReference.decode(listing.id),
              let item = library.item(reference.extensionID), item.enabled, item.has("getMusicVideo") else { return nil }
        let track = MusicTrack(platform: .ext, songID: listing.id, title: listing.title,
                               artists: listing.artist.isEmpty ? [] : [listing.artist], artwork: listing.artwork)
        return try? await video(item, ext: MusicExtensionItems.json(reference.ext), track: track)
    }

    private func video(_ item: MusicExtension, ext: JSONValue?, track: MusicTrack) async throws -> MusicVideo? {
        var song: [String: JSONValue] = ["title": .string(track.title),
                                         "artists": .array(track.artists.map(JSONValue.string)),
                                         "ids": .object(track.ids.reduce(into: [:]) { $0[$1.key.rawValue] = .string($1.value) })]
        if let album = track.album { song["album"] = .string(album) }
        if let duration = track.duration { song["duration"] = .number(duration) }
        let argument = MusicExtensionItems.text(.object(["ext": ext ?? .null, "song": .object(song)]))
        return MusicExtensionItems.musicVideo(try await runtime.call(item, "getMusicVideo", argument, seconds: Self.seconds))
    }

    /// `named` puts the extension's name before each shelf's title, for a page that shows several.
    func sections(_ item: MusicExtension, named: Bool = true) async throws -> [MusicBrowseSection] {
        let groups = MusicExtensionItems.groups(try await runtime.call(item, "getConfig", "{}", seconds: Self.seconds))
        var sections: [MusicBrowseSection] = []
        // One group after another: the extension's runtime does one thing at a time anyway.
        for (index, group) in groups.enumerated() {
            let argument = MusicExtensionItems.ext(group.ext, adding: ["page": .number(1), "from": .string("index")])
            let collections: [MusicCollection]
            switch group.type {
            case "mv":
                // Music videos have their own shelf on the Music page, not a collection here.
                continue
            case "song":
                // A list of songs shows as one card that opens it.
                guard item.has("getSongs"), let answer = try? await runtime.call(item, "getSongs", argument, seconds: Self.seconds),
                      let first = MusicExtensionItems.list(answer).first else { continue }
                collections = [MusicCollection(kind: .playlist, platform: .ext,
                                               collectionID: MusicExtensionReference.encode(extensionID: item.id, ext: MusicExtensionItems.text(group.ext)),
                                               title: group.name, subtitle: item.name, artwork: MusicExtensionItems.track(first, extensionID: item.id)?.artwork)]
            default:
                let function = group.type == "album" ? "getAlbums" : group.type == "artist" ? "getArtists" : "getPlaylists"
                guard item.has(function), let answer = try? await runtime.call(item, function, argument, seconds: Self.seconds) else { continue }
                collections = MusicExtensionItems.list(answer).prefix(MusicBrowse.shelfSize).compactMap {
                    MusicExtensionItems.collection($0, kind: group.type == "album" ? .album : .playlist, extensionID: item.id)
                }
            }
            guard !collections.isEmpty else { continue }
            sections.append(MusicBrowseSection(id: "ext:\(item.id):\(index)", title: (named ? item.name + " · " : "") + group.name, collections: collections))
        }
        return sections
    }

    /// `body` for every enabled extension that has `function`, side by side, results in the library's order.
    /// Throws only when every one failed.
    private func each<T: Sendable>(_ function: String, _ body: @escaping @Sendable (MusicExtension) async throws -> [T]) async throws -> [T] {
        let items = library.enabled.filter { $0.has(function) && (only == nil || $0.id == only) }
        guard !items.isEmpty else { return [] }
        var answers: [Int: [T]] = [:], failure: Error?
        await withTaskGroup(of: (Int, Result<[T], Error>).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask {
                    do { return (index, .success(try await body(item))) } catch { return (index, .failure(error)) }
                }
            }
            for await (index, result) in group {
                switch result {
                case .success(let list): answers[index] = list
                case .failure(let error): failure = failure ?? error
                }
            }
        }
        if answers.isEmpty, let failure { throw MusicProviderError(failure) }
        return items.indices.flatMap { answers[$0] ?? [] }
    }
}

/// The enabled extensions as a channel: a song from an extension plays from the address its `getSongInfo` gives.
public struct MusicExtensionProvider: MusicStreamProvider {
    public let id = MusicProviderID.extension
    public let platforms: Set<MusicPlatform> = [.ext]
    let library: MusicExtensionLibrary
    let runtime: MusicExtensionRuntime
    /// Within the resolver's eight seconds per channel.
    static let seconds: Double = 7.5

    public init?(library: MusicExtensionLibrary = .shared, runtime: MusicExtensionRuntime = .shared) {
        guard !library.enabled.isEmpty else { return nil }
        self.library = library; self.runtime = runtime
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        // The extension decides what its getSongInfo answer holds; probing tells what it really is.
        guard let reference = MusicExtensionReference.decode(songID), let item = library.item(reference.extensionID), item.enabled else {
            throw MusicProviderError.noResource
        }
        let answer = try await runtime.call(item, "getSongInfo", reference.ext, seconds: Self.seconds)
        guard let stream = MusicExtensionItems.stream(answer) else { throw MusicProviderError.noResource }
        return ResolvedMusicStream(url: stream.url, headers: stream.headers, upstream: "ext:" + item.name)
    }
}
