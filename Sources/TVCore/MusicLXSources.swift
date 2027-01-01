import Foundation

/// LX Music (洛雪音乐) custom sources: scripts a listener imports that turn a catalog song ID into an
/// audio address, as in LX Music's "custom source" setting. Yingxia ships none. Each runs on QuickJS
/// with the `lx` object of LX Music desktop's user API (ScriptAssets/lx/lx.js), and the enabled ones
/// are one more channel, `MusicProviderID.lx`, tried after the subscription's channels. Nothing runs until
/// a source is imported, and a source's runtime starts only when a song first needs it.

/// The comment LX Music reads at the top of a source: `@name`, `@description`, `@version`, `@author`, `@homepage`.
public struct LXSourceInfo: Codable, Hashable, Sendable {
    public var name: String
    public var description: String
    public var version: String
    public var author: String
    public var homepage: String

    public init(name: String, description: String = "", version: String = "", author: String = "", homepage: String = "") {
        self.name = name; self.description = description; self.version = version; self.author = author; self.homepage = homepage
    }

    /// Reads the header comment, which must open the script; LX Music's own length limits apply.
    public init(script: String) {
        var fields: [String: String] = [:]
        let text = script.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        // The comment closes after its `/*`: `/*/` doesn't close it, and cutting up to that `*/` would run backwards.
        if text.hasPrefix("/*"), case let body = text.dropFirst(2), let end = body.range(of: "*/") {
            for line in body[..<end.lowerBound].split(whereSeparator: \.isNewline) {
                let content = line.drop { $0 == " " || $0 == "\t" || $0 == "*" || $0 == "!" }
                guard content.hasPrefix("@") else { continue }
                let parts = content.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard parts.count == 2 else { continue }
                let key = String(parts[0]), value = parts[1].trimmingCharacters(in: .whitespaces)
                if fields[key] == nil, !value.isEmpty { fields[key] = value }
            }
        }
        func field(_ key: String, _ limit: Int) -> String { String((fields[key] ?? "").prefix(limit)) }
        let name = field("name", 24)
        self.init(name: name.isEmpty ? L10n.text("LX Music Source") : name, description: field("description", 36), version: field("version", 36),
                  author: field("author", 56), homepage: field("homepage", 1024))
    }
}

/// LX Music's names for the catalogs. Kugou ("kg") has no catalog here, so its entries are ignored.
public enum LXSourceKey {
    public static func platform(_ key: String) -> MusicPlatform? {
        switch key {
        case "tx": .qq
        case "wy": .netease
        case "kw": .kuwo
        case "mg": .migu
        default: nil
        }
    }

    public static func key(_ platform: MusicPlatform) -> String {
        switch platform {
        case .qq: "tx"
        case .netease: "wy"
        case .kuwo: "kw"
        case .migu: "mg"
        case .ext, .spider, .server, .local, .cloud: ""
        }
    }

    /// The quality a lookup asks for: Hi-Res asks for the 24-bit tier first (#10530), lossless at CD
    /// quality first, as the other channels do; the stream is probed anyway. High and Standard ask
    /// only for a lossy tier the source declared, and a source with none is skipped rather than sent
    /// lossless audio the viewer chose to avoid.
    public static func quality(from declared: [String], for quality: MusicAudioQuality) -> String? {
        if declared.isEmpty {
            switch quality {
            case .hiRes, .lossless, .high: return "320k"
            case .standard: return "128k"
            }
        }
        switch quality {
        case .hiRes: return ["flac24bit", "flac", "320k", "128k"].first(where: declared.contains) ?? "320k"
        case .lossless: return ["flac", "flac24bit", "320k", "128k"].first(where: declared.contains) ?? "320k"
        case .high: return ["320k", "128k"].first(where: declared.contains)
        case .standard: return ["128k"].first(where: declared.contains)
        }
    }

    /// The `musicInfo` an LX source receives, in LX Music's format, from what the catalog listed.
    public static func musicInfo(songID: String, platform: MusicPlatform, track: MusicTrack?) -> [String: JSONValue] {
        var info: [String: JSONValue] = ["source": .string(key(platform)), "songmid": .string(songID)]
        switch platform {
        case .migu:
            // Yingxia's Migu ID is "contentId_copyrightId"; LX sources look songs up by the copyright ID.
            if let ids = MiguMusicCatalog.ids(songID) {
                info["songmid"] = .string(ids.copyright); info["copyrightId"] = .string(ids.copyright); info["contentId"] = .string(ids.content)
            }
        case .qq: info["strMediaMid"] = .string(songID)
        case .kuwo: info["rid"] = .string(songID)
        case .netease, .ext, .spider, .server, .local, .cloud: break
        }
        info["name"] = .string(track?.title ?? "")
        info["singer"] = .string(track?.artists.joined(separator: "、") ?? "")
        info["albumName"] = .string(track?.album ?? "")
        info["img"] = .string(track?.artwork?.absoluteString ?? "")
        if let seconds = track?.duration, seconds > 0 {
            let whole = Int(seconds.rounded())
            info["interval"] = .string(String(format: "%02d:%02d", whole / 60, whole % 60))
        } else { info["interval"] = .string("") }
        info["types"] = .array([]); info["_types"] = .object([:]); info["typeUrl"] = .object([:])
        return info
    }
}

/// One imported source.
public struct LXSource: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var info: LXSourceInfo
    /// The LX catalog keys that answer `musicUrl`, each with the qualities it declared.
    public var sources: [String: [String]]
    /// Where it was imported from, to fetch it again if the system cleared its copy (tvOS keeps files in Caches).
    public var origin: URL?
    public var enabled: Bool
    public var added: Date
    /// The script's SHA-256, which names a source imported from a file across devices (iCloud sync): the same file
    /// imported on two devices is one source. Nil for sources added before it was kept; their file is read instead.
    public var checksum: String?

    public init(id: String = UUID().uuidString, info: LXSourceInfo, sources: [String: [String]], origin: URL?, enabled: Bool = true, added: Date = Date(),
                checksum: String? = nil) {
        self.id = id; self.info = info; self.sources = sources; self.origin = origin; self.enabled = enabled; self.added = added
        self.checksum = checksum
    }

    /// The catalogs it can play, in the app's order.
    public var platforms: [MusicPlatform] { MusicPlatform.allCases.filter { sources[LXSourceKey.key($0)] != nil } }
}

/// The imported sources: a small list in user defaults and each script in a file.
public final class LXSourceLibrary: @unchecked Sendable {
    public static let shared = LXSourceLibrary(folder: LXSourceLibrary.defaultFolder, defaults: .standard)
    /// Posted on the main queue after a source is added, switched on or off, or removed.
    public static let changed = Notification.Name("LXSourcesChanged")
    static var defaultFolder: URL {
        #if os(tvOS)
        // tvOS only permits Caches; a cleared script is fetched again from where it came from.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/LXSources", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/LXSources", directoryHint: .isDirectory)
        #endif
    }
    static let defaultsKey = "musicLXSources"
    /// LX Music refuses larger scripts too.
    static let scriptLimit = 9_000_000

    /// A Listenify extension defines `getSongInfo` as a function. Only a definition counts: an LX source may
    /// merely mention the word, for example in a catalog endpoint such as `getSongInfo.php`.
    private static let listenifyDefinition = try! NSRegularExpression(
        pattern: #"(?:async\s+)?function\s+getSongInfo\s*\(|getSongInfo\s*[:=]\s*(?:async\s*)?(?:\(|function)|(?:async\s+)?getSongInfo\s*\([^)]*\)\s*\{"#)

    /// The text of `data` when it reads as an LX Music source: a script that opens with the comment LX Music reads, naming
    /// the source (published ones all do, obfuscated ones too). A Listenify music extension can open with the same
    /// comment; it defines `getSongInfo`.
    public static func script(in data: Data) -> String? {
        guard data.count <= scriptLimit, let script = String(data: data, encoding: .utf8),
              MusicExtension.header(script)["name"] != nil,
              listenifyDefinition.firstMatch(in: script, range: NSRange(script.startIndex..., in: script)) == nil else { return nil }
        return script
    }

    private let folder: URL
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cached: [LXSource]?
    /// Counts the list's changes, for `save`.
    private var revision = 0

    public init(folder: URL, defaults: UserDefaults) { self.folder = folder; self.defaults = defaults }

    public var sources: [LXSource] {
        lock.withLock {
            if let cached { return cached }
            let loaded = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([LXSource].self, from: $0) } ?? []
            cached = loaded
            return loaded
        }
    }

    public var enabled: [LXSource] { sources.filter(\.enabled) }

    /// Starts `script`, keeps it when it declares at least one catalog the app searches, and returns it.
    @discardableResult
    public func add(script: String, origin: URL?, runtime: LXSourceRuntime = .shared) async throws -> LXSource {
        try await install(script: script, origin: origin, runtime: runtime, replacing: nil)
    }

    private func install(script: String, origin: URL?, runtime: LXSourceRuntime, replacing target: LXSource?) async throws -> LXSource {
        guard !script.isEmpty, script.utf8.count <= Self.scriptLimit else { throw TVError.unsupported(L10n.text("This file is not an LX Music source.")) }
        // Adding a source again keeps one entry (#1177: people added the same file three times). The same text only turns
        // it back on; a newer text from the address it came from replaces it in its place.
        try Task.checkCancellation()
        let previous = target ?? existing(script: script, origin: origin)
        if let previous, (try? Data(contentsOf: file(previous.id))) == Data(script.utf8) {
            if target == nil, !previous.enabled { setEnabled(previous.id, true) }
            return sources.first { $0.id == previous.id } ?? previous
        }
        let info = LXSourceInfo(script: script)
        var source = LXSource(id: previous?.id ?? UUID().uuidString, info: info, sources: [:], origin: origin ?? previous?.origin,
                              added: previous?.added ?? Date(), checksum: PluginChecksum.sha256(Data(script.utf8)))
        if let previous { await runtime.close(previous.id) }
        try Task.checkCancellation()
        let declared = try await runtime.start(source, script: script)
        source.sources = declared.filter { LXSourceKey.platform($0.key) != nil }
        guard !source.sources.isEmpty else {
            await runtime.close(source.id)
            throw TVError.unsupported(L10n.text("This source plays none of the catalogs Yingxia searches (QQ Music, NetEase Cloud Music, Kuwo, Migu)."))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try update { list in
                try Task.checkCancellation()
                let index = list.firstIndex { $0.id == source.id }
                if let target {
                    // Never resurrect a removal, replace a different origin, or undo a switch made during the fetch.
                    guard let index, list[index].origin == target.origin, list[index].checksum == target.checksum else {
                        throw CancellationError()
                    }
                    source.enabled = list[index].enabled
                }
                try Data(script.utf8).write(to: file(source.id), options: .atomic)
                if let index { list[index] = source } else { list.append(source) }
            }
        } catch {
            await runtime.close(source.id)
            throw error
        }
        if !source.enabled { await runtime.close(source.id) }
        if origin != nil { defaults.set(Date(), forKey: checkKey(source.id)) }
        Diagnostics.shared.record(.info, "music", "lx source added: \(source.sources.keys.sorted().joined(separator: ","))")
        return source
    }

    public func setEnabled(_ id: String, _ enabled: Bool) {
        update { list in
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].enabled = enabled }
        }
        if !enabled { Task { await LXSourceRuntime.shared.close(id) } }
    }

    /// The source `script` was already added as: the same text, or a script fetched from the same address.
    func existing(script: String, origin: URL?) -> LXSource? {
        let text = Data(script.utf8)
        return sources.first { source in
            (origin != nil && source.origin == origin) || (try? Data(contentsOf: file(source.id))) == text
        }
    }

    /// Asked first from the next song on (#1537): sources are asked in the list's order.
    public func moveToTop(_ id: String) {
        update { list in
            guard let index = list.firstIndex(where: { $0.id == id }), index > 0 else { return }
            list.insert(list.remove(at: index), at: 0)
        }
        // The play order is the one order: the LX sources there trade places to match.
        if self === LXSourceLibrary.shared { MusicSearchOrder.followLX(sources.map(\.id)) }
    }

    public func remove(_ id: String) {
        defaults.removeObject(forKey: checkKey(id))
        update { $0.removeAll { $0.id == id } }
        try? FileManager.default.removeItem(at: file(id))
        Task { await LXSourceRuntime.shared.close(id) }
    }

    /// Fetches the source's script again from its address and replaces it in place (#1436): the version, the catalogs
    /// it covers, and the runtime all come from the newer text. A source with no address (imported from a file) has
    /// nothing to fetch, so it cannot be updated. `changed` is false when the address still serves the same text.
    @discardableResult
    public func update(_ id: String, runtime: LXSourceRuntime = .shared,
                       transport: MusicTransport = URLSessionMusicTransport()) async throws -> (source: LXSource, changed: Bool) {
        guard let current = sources.first(where: { $0.id == id }), let origin = SourceSync.fetchable(current.origin) else {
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
        for current in sources {
            if Task.isCancelled { break }
            guard SourceRefresh.due(mode, address: current.origin, defaults: defaults, key: checkKey(current.id), installed: current.added) else { continue }
            do { try await update(current.id, transport: transport) }
            catch {
                if let failure = SourceRefresh.failure(.lxSource, item: current.id, name: current.info.name, error) { failures.append(failure) }
            }
        }
        return failures
    }

    /// The script, fetched again from its origin when the system cleared the copy.
    func script(for source: LXSource) async throws -> String {
        if let data = try? Data(contentsOf: file(source.id)) { return String(decoding: data, as: UTF8.self) }
        guard let origin = source.origin else { throw MusicProviderError.noResource }
        let script = try await Self.download(origin)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(script.utf8).write(to: file(source.id), options: .atomic)
        return script
    }

    /// A source's text from an HTTP or HTTPS address.
    public static func download(_ url: URL, transport: MusicTransport = URLSessionMusicTransport()) async throws -> String {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { throw TVError.invalidURL }
        let response = try await MusicHTTP.withTimeout(30) { try await transport.send(MusicHTTP.request(url, timeout: 30), limit: scriptLimit + 1) }
        guard (200..<300).contains(response.status) else { throw TVError.http(response.status) }
        guard response.body.count <= scriptLimit, let text = String(data: response.body, encoding: .utf8), !text.isEmpty else {
            throw TVError.unsupported(L10n.text("This file is not an LX Music source."))
        }
        return text
    }

    func file(_ id: String) -> URL { folder.appending(path: id + ".js") }

    /// Writes the list to the settings without holding `lock`: a settings write off the main thread can wait for the
    /// main thread, and the main thread waits for `lock` in `sources`. iOS ended the app, stuck there as it left the
    /// screen (6ef31df9719e). When the list changed meanwhile, it is written again, so the newest one stays.
    private func save() {
        var written: Int
        repeat {
            let (list, current) = lock.withLock { (cached ?? [], revision) }
            written = current
            if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: Self.defaultsKey) }
        } while lock.withLock { revision } != written
    }

    func update(_ change: (inout [LXSource]) throws -> Void) rethrows {
        try lock.withLock {
            var list = cached ?? defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([LXSource].self, from: $0) } ?? []
            try change(&list)
            cached = list
            revision += 1
        }
        save()
        // Settings › Subscriptions lists the sources too.
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
}

/// The sources' QuickJS runtimes, started on first use and kept for the next song.
public actor LXSourceRuntime {
    public static let shared = LXSourceRuntime()
    private var sessions: [String: ScriptSession] = [:]
    private var recent: [String] = []
    private var lookups: [String: Int] = [:]
    private var speculative: Set<String> = []
    static let maximumSessions = 3
    /// A lookup's share of the resolver's eight seconds per channel.
    static let lookupSeconds: Double = 7.5

    public init() {}

    /// Runs `script` and answers what its `inited` event declared: LX catalog key → qualities.
    func start(_ source: LXSource, script: String, idleOnly: Bool = false) async throws -> [String: [String]] {
        if idleOnly {
            guard canStartWithoutEviction(source.id) else { throw LXLookupBusy() }
        } else {
            close(source.id)
        }
        let info = String(decoding: (try? JSONEncoder().encode(source.info)) ?? Data("{}".utf8), as: UTF8.self)
        let profile = ScriptAssets.profiles.appendingPathComponent("lx-" + source.id, isDirectory: true)
        let session = try await ScriptSession.start(module: "assets://lx/lx.js", supplied: ["lx://script": script, "lx://info": info],
                                                    profile: profile, label: "lx " + source.info.name)
        let envelope = await session.evaluate("__lx.load()", within: 20)
        guard let sources = envelope["value"]?["sources"]?.object else {
            session.close()
            let reason = envelope["value"]?["error"]?.string ?? envelope["error"]?.string ?? ""
            throw TVError.unsupported(L10n.text("The LX Music source did not start: %@", String(reason.prefix(200))))
        }
        // Other lookups may have taken the free slots while the script started.
        if idleOnly, !canStartWithoutEviction(source.id) {
            session.close()
            throw LXLookupBusy()
        }
        keep(session, for: source.id)
        return sources.mapValues { $0.array?.compactMap(\.string) ?? [] }
    }

    /// The address `source` gives for one song.
    func musicURL(_ source: LXSource, library: LXSourceLibrary, key: String, quality: String, musicInfo: [String: JSONValue],
                  idleOnly: Bool = false, admit: (@Sendable () async throws -> Void)? = nil) async throws -> URL {
        // A speculative lookup only takes an idle script. A regular lookup for the same script waits until it is
        // done, so one script is never started twice at once.
        if idleOnly {
            guard lookups[source.id] == nil,
                  sessions[source.id] != nil || canStartWithoutEviction(source.id) else { throw LXLookupBusy() }
            speculative.insert(source.id)
        } else {
            while speculative.contains(source.id) { try await Task.sleep(for: .milliseconds(25)) }
        }
        lookups[source.id, default: 0] += 1
        defer {
            let left = (lookups[source.id] ?? 1) - 1
            lookups[source.id] = left > 0 ? left : nil
            if idleOnly { speculative.remove(source.id) }
        }
        try Task.checkCancellation()
        try await admit?()
        try Task.checkCancellation()
        let session: ScriptSession
        if let running = sessions[source.id] {
            session = running
            recent.removeAll { $0 == source.id }; recent.append(source.id)
        } else {
            _ = try await start(source, script: try await library.script(for: source), idleOnly: idleOnly)
            guard let started = sessions[source.id] else { throw MusicProviderError.noResource }
            session = started
        }
        let input: JSONValue = .object(["source": .string(key), "quality": .string(quality), "musicInfo": .object(musicInfo)])
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        let envelope = await session.evaluate("__lx.musicUrl(\(json))", within: Self.lookupSeconds)
        try Task.checkCancellation()
        if let address = envelope["value"]?["url"]?.string, let url = URL(string: address), url.host() != nil { return url }
        // The script's own message can hold its API's address or key, so it is not passed on.
        if envelope["error"]?.string?.contains("interrupted") == true { throw MusicProviderError.timeout }
        throw MusicProviderError.noResource
    }

    func close(_ id: String) {
        sessions.removeValue(forKey: id)?.close()
        recent.removeAll { $0 == id }
    }

    private func canStartWithoutEviction(_ id: String) -> Bool {
        sessions[id] == nil && recent.count < Self.maximumSessions
    }

    private func keep(_ session: ScriptSession, for id: String) {
        sessions[id] = session
        recent.append(id)
        while recent.count > Self.maximumSessions { close(recent[0]) }
    }
}

private struct LXLookupBusy: Error {}

/// The enabled LX sources as one channel: each source that covers the catalog is asked in turn.
public struct LXMusicProvider: MusicStreamAlternatives {
    /// `.lx` for the sources together; `lx:<id>` for one source placed on its own in the play order (`MusicSearchOrder`).
    public let id: MusicProviderID
    public let platforms: Set<MusicPlatform>
    let sources: [LXSource]
    let library: LXSourceLibrary
    let runtime: LXSourceRuntime
    let health: MusicHealth

    public init?(sources: [LXSource], id: MusicProviderID = .lx, library: LXSourceLibrary = .shared, runtime: LXSourceRuntime = .shared,
                 health: MusicHealth = .shared) {
        guard !sources.isEmpty else { return nil }
        self.id = id
        self.sources = sources; self.library = library; self.runtime = runtime; self.health = health
        platforms = Set(sources.flatMap(\.platforms))
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        try await resolve(songID, platform: platform, track: nil, quality: quality)
    }

    public func resolve(_ songID: String, platform: MusicPlatform, track: MusicTrack?, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        try await resolve(songID, platform: platform, track: track, quality: quality, skipping: [])
    }

    /// The first address a source gives, leaving out the sources named in `skipping` (by `upstream`).
    func resolve(_ songID: String, platform: MusicPlatform, track: MusicTrack?, quality: MusicAudioQuality,
                 skipping: Set<String>) async throws -> ResolvedMusicStream {
        let key = LXSourceKey.key(platform)
        let info = LXSourceKey.musicInfo(songID: songID, platform: platform, track: track)
        var failure = MusicProviderError.noResource
        for source in await ordered(for: platform) where !skipping.contains(Self.upstream(source)) {
            guard let declared = source.sources[key],
                  let tier = LXSourceKey.quality(from: declared, for: quality) else { continue }
            do {
                return try await address(source, platform: platform, key: key, tier: tier, info: info)
            } catch {
                failure = MusicProviderError(error)
                if case .rateLimited = failure { throw failure }
                if failure == .cancelled { throw failure }
            }
        }
        throw failure
    }

    private func address(_ source: LXSource, platform: MusicPlatform, key: String, tier: String, info: [String: JSONValue],
                         idleOnly: Bool = false, race: Bool = false) async throws -> ResolvedMusicStream {
        let healthKey = Self.healthKey(source, platform), started = Date()
        do {
            let url = try await runtime.musicURL(source, library: library, key: key, quality: tier, musicInfo: info,
                                                 idleOnly: idleOnly) { try await health.admit(MusicProviderID.lxSource(source.id).rawValue) }
            await health.record(healthKey, error: nil)
            return ResolvedMusicStream(url: url, claimedQuality: tier, upstream: Self.upstream(source))
        } catch let busy as LXLookupBusy {
            throw busy
        } catch {
            let failure = MusicProviderError(error)
            if case .rateLimited = failure { throw failure }
            // Losing a race is not a failure. Asked in turn, a source still thinking when the channel's time ran out
            // timed out, and the sources after it never got a turn.
            let slow = !race && failure == .cancelled && Date().timeIntervalSince(started) >= Self.slowAnswer
            await health.record(healthKey, error: slow ? .timeout : failure)
            throw failure
        }
    }

    private struct PlaybackLookup: Sendable {
        let platform: MusicPlatform
        let key: String
        let info: [String: JSONValue]
        var deadline: Date
        let verify: @Sendable (ResolvedMusicStream) async throws -> MusicProbeResult
    }

    private struct SourceTier: Sendable {
        let source: LXSource
        let tier: String
        var declaresLossless: Bool { tier == "flac" || tier == "flac24bit" }

        func supports(_ quality: MusicAudioQuality) -> Bool {
            switch quality {
            case .hiRes: tier == "flac24bit"
            case .lossless: declaresLossless
            case .high: tier == "320k"
            case .standard: tier == "128k"
            }
        }
    }

    private enum PlaybackReply: Sendable {
        case playable(MusicStreamCache.Entry)
        case failed(MusicProviderError, hasAddress: Bool)
    }

    private enum PlaybackEvent: Sendable {
        case delayElapsed
        case reply(Int, PlaybackReply?)
    }

    /// The same recording in another catalog, asked early: one idle lossless source at a time. A busy script is
    /// skipped and spends no request budget. Only verified, complete lossless audio is returned.
    func resolveForParallelCatalog(_ songID: String, platform: MusicPlatform, track: MusicTrack, deadline: Date,
                                   verify: @escaping @Sendable (ResolvedMusicStream) async throws -> MusicProbeResult) async throws -> MusicStreamCache.Entry? {
        try Task.checkCancellation()
        let key = LXSourceKey.key(platform)
        let lookup = PlaybackLookup(platform: platform, key: key,
                                    info: LXSourceKey.musicInfo(songID: songID, platform: platform, track: track), deadline: deadline, verify: verify)
        for source in sources where source.enabled {
            try Task.checkCancellation()
            guard let declared = source.sources[key], let tier = LXSourceKey.quality(from: declared, for: .lossless) else { continue }
            let option = SourceTier(source: source, tier: tier)
            guard option.declaresLossless, !(await health.failing(Self.healthKey(source, platform))) else { continue }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            let reply: PlaybackReply?
            do {
                reply = try await MusicHTTP.withTimeout(remaining) {
                    await playbackReply(option, lookup: lookup, idleOnly: true, racing: true)
                }
            } catch {
                try Task.checkCancellation()
                return nil
            }
            try Task.checkCancellation()
            guard let reply else { continue }
            guard case .playable(let verified) = reply, deadline > Date(),
                  verified.probe.format.isLossless, verified.probe.completeness == .complete else { return nil }
            return verified
        }
        return nil
    }

    /// Ask one other source early only when both support the requested tier. Lower tiers
    /// remain eligible for ordinary fallback if the preferred source fails.
    func resolveForForegroundPlayback(_ songID: String, platform: MusicPlatform, track: MusicTrack, deadline: Date,
                                      quality: MusicAudioQuality = .lossless, fallbackSignal: AsyncStream<Void>? = nil,
                                      verify: @escaping @Sendable (ResolvedMusicStream) async throws -> MusicProbeResult) async throws -> MusicStreamCache.Entry? {
        let key = LXSourceKey.key(platform)
        let options = await ordered(for: platform).compactMap { source -> SourceTier? in
            guard source.enabled, let declared = source.sources[key],
                  let tier = LXSourceKey.quality(from: declared, for: quality) else { return nil }
            return SourceTier(source: source, tier: tier)
        }
        guard options.count >= 2, options[0].supports(quality), options[1].supports(quality),
              options[0].source.id != options[1].source.id,
              !(await health.failing(Self.healthKey(options[0].source, platform))),
              !(await health.failing(Self.healthKey(options[1].source, platform))) else { return nil }
        let lookup = PlaybackLookup(platform: platform, key: key,
                                    info: LXSourceKey.musicInfo(songID: songID, platform: platform, track: track), deadline: deadline, verify: verify)
        let initialAddressDeadline = min(deadline, Date().addingTimeInterval(8))
        let firstTwo = await firstPlaybackReplies(options[0], fallback: options[1], lookup: lookup, quality: quality,
                                                  fallbackSignal: fallbackSignal)
        var failure = MusicProviderError.noResource
        var unplayable: MusicProviderError?
        for (index, option) in options.enumerated() {
            try Task.checkCancellation()
            // The second source verified first: it plays without waiting for the first.
            if index == 0, firstTwo[0] == nil, case .playable(let verified)? = firstTwo[1] { return verified }
            let reply: PlaybackReply?
            if let early = firstTwo[index] { reply = early }
            else {
                var sequential = lookup
                if unplayable == nil { sequential.deadline = initialAddressDeadline }
                reply = await playbackReply(option, lookup: sequential)
            }
            guard let reply else { continue }
            switch reply {
            case .playable(let verified): return verified
            case .failed(let error, let hasAddress):
                if hasAddress { unplayable = error }
                else { failure = error }
                if error == .cancelled { throw error }
                if case .rateLimited = error { throw unplayable ?? error }
            }
        }
        throw unplayable ?? failure
    }

    private static let foregroundFallbackDelay: Duration = .milliseconds(1_250)

    /// A script can return a different tier than it advertised. Only preempt a pending
    /// source when the probe confirms the requested quality and the entire recording.
    private static func canPreempt(_ probe: MusicProbeResult, quality: MusicAudioQuality) -> Bool {
        guard probe.completeness == .complete else { return false }
        let format = probe.format
        if quality == .hiRes { return format.isHiRes }
        if quality == .lossless { return format.isLossless }
        guard !format.isLossless, format.codec != .unknown, let bitrate = format.bitrate else { return false }
        return quality == .high ? bitrate >= 320 : (1...128).contains(bitrate)
    }

    private func firstPlaybackReplies(_ first: SourceTier, fallback: SourceTier, lookup: PlaybackLookup,
                                      quality: MusicAudioQuality, fallbackSignal: AsyncStream<Void>?) async -> [Int: PlaybackReply] {
        await withTaskGroup(of: PlaybackEvent.self) { group in
            group.addTask { .reply(0, await playbackReply(first, lookup: lookup, racing: true)) }
            group.addTask {
                if let fallbackSignal {
                    var signal = fallbackSignal.makeAsyncIterator()
                    _ = await signal.next()
                } else {
                    try? await Task.sleep(for: Self.foregroundFallbackDelay)
                }
                return .delayElapsed
            }
            var replies: [Int: PlaybackReply] = [:]
            var startedFallback = false
            for await event in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                switch event {
                case .delayElapsed:
                    guard lookup.deadline.timeIntervalSinceNow > 1 else { continue }
                    startedFallback = true
                    group.addTask { .reply(1, await playbackReply(fallback, lookup: lookup, idleOnly: true, racing: true)) }
                case .reply(let index, let reply):
                    if index == 0 {
                        // A playable primary never has to wait for a bitrate estimate from a backup.
                        if case .playable(let verified)? = reply,
                           !startedFallback || (quality != .lossless && quality != .hiRes) || Self.canPreempt(verified.probe, quality: quality) {
                            group.cancelAll()
                            return [0: .playable(verified)]
                        }
                        if !startedFallback { group.cancelAll(); return [0: reply].compactMapValues { $0 } }
                    } else if case .playable(let verified)? = reply, Self.canPreempt(verified.probe, quality: quality) {
                        group.cancelAll()
                        return [1: .playable(verified)]
                    }
                    replies[index] = reply
                }
            }
            return replies
        }
    }

    private func playbackReply(_ option: SourceTier, lookup: PlaybackLookup, idleOnly: Bool = false, racing: Bool = false) async -> PlaybackReply? {
        // The source records its own errors. Keep those separate from the outer deadline:
        // a race that actually times out still counts, but a cancelled runner-up does not.
        let timeout = min(8, lookup.deadline.timeIntervalSinceNow)
        let result: Result<ResolvedMusicStream, Error>
        do {
            result = try await MusicHTTP.withTimeout(timeout) {
                do {
                    return .success(try await address(option.source, platform: lookup.platform, key: lookup.key, tier: option.tier,
                                                      info: lookup.info, idleOnly: idleOnly, race: racing))
                } catch { return .failure(error) }
            }
        } catch {
            let failure = MusicProviderError(error)
            if racing, !Task.isCancelled, failure == .timeout, timeout >= Self.slowAnswer {
                await health.record(Self.healthKey(option.source, lookup.platform), error: .timeout)
            }
            return .failed(failure, hasAddress: false)
        }
        var hasAddress = false
        do {
            let stream = try result.get()
            hasAddress = true
            let probe = try await lookup.verify(stream)
            return .playable(.init(stream: stream, probe: probe))
        } catch is LXLookupBusy {
            return nil
        } catch {
            return .failed(MusicProviderError(error), hasAddress: hasAddress)
        }
    }

    public static func upstream(_ source: LXSource) -> String { "lx:" + source.info.name }

    /// One source's own record for one catalog, so a source that keeps failing or timing out is asked after the others
    /// for a while (#1374), as a channel is: two failures in a row start a cooldown of a minute that doubles up to
    /// half an hour, and its first answer clears it.
    public static func healthKey(_ source: LXSource, _ platform: MusicPlatform) -> String {
        MusicHealth.key(upstream(source), platform, .resolve)
    }
    /// A source cut off after this long was the slow one, not the listener skipping.
    static let slowAnswer: TimeInterval = 6

    /// The sources in the listener's order, those cooling down after the others.
    func ordered(for platform: MusicPlatform) async -> [LXSource] {
        var ready: [LXSource] = [], cooling: [LXSource] = []
        for source in sources {
            if await health.failing(Self.healthKey(source, platform)) { cooling.append(source) } else { ready.append(source) }
        }
        return ready + cooling
    }
}
