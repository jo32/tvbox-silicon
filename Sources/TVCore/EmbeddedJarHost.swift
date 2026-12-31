#if os(iOS) || os(tvOS) || os(macOS)
import Foundation
import CryptoKit

#if !os(macOS)
@_silgen_name("TVAppleRuntimeRequest")
private func nativePluginRequest(_ resources: UnsafePointer<CChar>, _ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("TVAppleRuntimeTrimIfStarted")
private func nativePluginTrimIfStarted(_ resources: UnsafePointer<CChar>)
@_silgen_name("TVAppleRuntimeRecoverListenersIfStarted")
private func nativePluginRecoverListenersIfStarted(_ resources: UnsafePointer<CChar>)
#endif

/// One JVM per app, shared by every plugin source: sources from one archive share a runtime
/// (Init and native guards load once). Calls run on large-stack worker threads: searches up to
/// `searchWidth` at once, and home, detail and playback on their own slots beside them.
/// iOS and tvOS embed the JVM and call it over JNI. macOS runs the same Java host in one
/// long-lived desktop JVM (`PluginProcess`), which has a JIT and needs no embedding.
public actor EmbeddedJarHost {
    public static let shared = EmbeddedJarHost()
    /// Plugin searches at once: the Java lane of `SearchWidths`, 5 unless the viewer changed it.
    public static var searchWidth: Int { SearchWidths.width(.java) }
    public static var available: Bool {
        #if os(macOS)
        PluginProcess.available
        #else
        bundled
        #endif
    }
    #if !os(macOS)
    /// Looked up once: it ships with the app. A search asks for every source, on the main thread, and looking on disk
    /// hundreds of times froze the screen for a second.
    private static let bundled = Bundle.main.url(forResource: "host", withExtension: "jar", subdirectory: "JavaHost") != nil
    #endif
    #if os(macOS)
    private let worker = SerializedPluginWorker(searchTimeout: 90, interactiveTimeout: 180, maximumWaiting: 12, width: EmbeddedJarHost.searchWidth, abandon: { resources, id in
        _ = PluginProcess.shared.call(resources: resources, json: EmbeddedJarHost.cancelCommand(id))
    }) { resources, json in
        PluginProcess.shared.call(resources: resources, json: json)
    }
    /// New cloud-drive cookies apply to spiders created afterwards; restart so every source rereads them.
    public func reloadCloudAccounts() { PluginProcess.shared.restart() }
    #else
    private let worker = SerializedPluginWorker(searchTimeout: 90, interactiveTimeout: 180, maximumWaiting: 12, width: EmbeddedJarHost.searchWidth, abandon: { resources, id in
        resources.withCString { resources in
            EmbeddedJarHost.cancelCommand(id).withCString { command in free(nativePluginRequest(resources, command)) }
        }
    }) { resources, json in
        resources.withCString { resources in
            json.withCString { json in
                guard let output = nativePluginRequest(resources, json) else {
                    return .failure(TVError.unsupported("The plugin runtime returned no response."))
                }
                defer { free(output) }
                return .success(String(cString: output))
            }
        }
    }
    #endif
    /// Closes the idle plugin runtimes and sources and gives their memory back, as a memory warning does, when the
    /// runtime is running; it doesn't start one. Anything serving a request or a playback proxy stays. For an app
    /// leaving the screen: a suspended app hears no memory warnings, and iOS reclaims the largest suspended apps first.
    /// Blocks until done. The Mac's runtime is a process of its own.
    public nonisolated static func releaseIdle() {
        #if !os(macOS)
        guard available, let resources = Bundle.main.resourcePath else { return }
        resources.withCString { nativePluginTrimIfStarted($0) }
        #endif
    }

    /// Rebuilds plugin and host proxy listeners after the app returns to the foreground, when the
    /// runtime is already running. Suspension can invalidate the sockets without stopping the JVM.
    public nonisolated static func recoverListenersIfStarted() {
        #if !os(macOS)
        guard available, let resources = Bundle.main.resourcePath else { return }
        resources.withCString { nativePluginRecoverListenersIfStarted($0) }
        #endif
    }

    /// Abandons a running request: if it is still waiting to open its plugin, it stops waiting.
    static func cancelCommand(_ id: String) -> String { "{\"command\":\"cancel\",\"request\":\"\(id)\"}" }

    /// A plugin's loopback address for a cloud-drive file (`/drive/`) or its own media proxy (`/media`).
    public static func isPluginProxy(_ url: URL) -> Bool {
        url.scheme == "http" && url.host == "127.0.0.1" && (url.path.contains("/drive/") || url.path.hasSuffix("/media"))
    }
    /// Which plugin proxy route an address uses (`drive` or `media do=<value>`), for diagnostics without the file's identity.
    public static func proxyRoute(_ url: URL) -> String {
        if url.path.contains("/drive/") { return "drive" }
        let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "do" })?.value
        return "media do=\(action ?? "-")"
    }

    /// Reopens a plugin's loopback listener after suspension, including retries of a cached URL.
    public func recoverProxy(_ url: URL) async throws -> URL {
        guard Self.isPluginProxy(url), Self.available, let resources = Bundle.main.resourcePath else { return url }
        let input = ["command": "recoverProxy", "url": url.absoluteString]
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        let response = try await worker.immediate(resources: resources, json: json)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        if let error = envelope["error"]?.string { throw TVError.unsupported(error) }
        guard let address = envelope["result"]?.string else { return url }
        return try WebAddress.resolve(address)
    }

    /// The CDN address and headers behind a plugin's cloud-drive or media proxy address, or nil
    /// when the plugin did not reveal them. The app then streams the file itself (`CloudStreams`).
    public func directMedia(_ url: URL) async -> CloudStreams.Source? {
        guard Self.isPluginProxy(url),
              Self.available, let resources = Bundle.main.resourcePath,
              let input = try? JSONEncoder().encode(["command": "directMedia", "url": url.absoluteString]),
              let response = try? await worker.immediate(resources: resources, json: String(decoding: input, as: UTF8.self)),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8)),
              case .object(let media)? = envelope["result"],
              let address = media["url"]?.string, let direct = URL(string: address), direct.scheme == "https" || direct.scheme == "http",
              case .number(let length)? = media["length"], length > 0 else { return nil }
        var headers: [String: String] = [:]
        if case .object(let values)? = media["headers"] { for (name, value) in values { headers[name] = value.string } }
        return CloudStreams.Source(url: direct, headers: headers, length: Int(length), name: url.lastPathComponent)
    }

    /// The connections a source declared (`thread`) when it wrapped this link in its own Go proxy (#10081), or nil for
    /// every other link. Asked only once a plugin ran: any command starts the runtime, about 50 MB, and every video
    /// that opens comes through here.
    public func revealedDirect(_ url: URL) async -> Int? {
        guard worker.hasRun, ["http", "https"].contains(url.scheme), !Self.isPluginProxy(url),
              Self.available, let resources = Bundle.main.resourcePath,
              let input = try? JSONEncoder().encode(["command": "revealedDirect", "url": url.absoluteString]),
              let response = try? await worker.immediate(resources: resources, json: String(decoding: input, as: UTF8.self)),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8)),
              case .number(let thread)? = envelope["result"], thread > 1 else { return nil }
        return Int(min(thread, 64))
    }

    /// The file behind a revealed CDN link, with its length, asked with the channel's headers. Nil for a link that
    /// answers no byte ranges and for a playlist: both open the way they always did.
    public static func probeDirect(_ url: URL, headers: [String: String]) async -> CloudStreams.Source? {
        await probeDirect(url, headers: headers, configuration: RangeConnection.configuration)
    }

    static func probeDirect(_ url: URL, headers: [String: String], configuration: URLSessionConfiguration) async -> CloudStreams.Source? {
        guard let connection = try? await RangeConnection.open(url, headers: headers, from: 0, through: 15,
                                                               configuration: configuration, counter: CloudCounter()) else { return nil }
        defer { connection.close() }
        guard connection.length > 0, let head = try? await connection.read(at: 0, count: 16, readThrough: 0),
              !String(decoding: head, as: UTF8.self).contains("#EXT") else { return nil }
        return CloudStreams.Source(url: url, headers: headers, length: Int(connection.length), name: url.lastPathComponent)
    }

    /// One call with a caller-built input, for a plugin kind that is not a TVBox site (a
    /// Tachiyomi extension source, `TachiyomiHost`): the same worker lanes and envelope as a
    /// site request, answering the envelope's result string. The caller names its session,
    /// runtime, archive and profile in `input` and sets its own `deadline`.
    public func request(input: [String: JSONValue], search: Bool = false) async throws -> String {
        guard Self.available, let resources = Bundle.main.resourcePath else { throw TVError.unsupported("The on-device plugin runtime is missing from this build.") }
        PluginConversionAhead.requestStarted()
        defer { PluginConversionAhead.requestEnded() }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(input), as: UTF8.self)
        let response = try await worker.request(resources: resources, json: json, search: search)
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        if let login = CloudDriveLoginRequired(envelope: envelope) { throw login }
        if let message = PluginFailure.message(envelope) {
            if let name = envelope["error"]?.string.flatMap(PluginClassMissing.className(in:)) {
                throw PluginClassMissing(className: name, message: message)
            }
            if PluginFailure.inPlugin(envelope) { throw PluginIncompatible(message: message) }
            throw TVError.unsupported(message)
        }
        guard let result = envelope["result"]?.string else { throw TVError.unsupported("The plugin returned no content.") }
        PluginPreparation.runtimeReady = true
        return result
    }

    /// Starts the plugin runtime and opens the source (its spider's init) without asking it anything, on its own
    /// thread outside the request lanes (`PluginWarmUp`). A request for the source meanwhile waits for this opening
    /// instead of starting its own.
    public func warm(site: Site, jarURL: URL, http: HTTPClient, configurationOrigin: URL) async throws {
        _ = try await request(site: site, jarURL: jarURL, params: [Self.warmParameter: "true"], http: http, configurationOrigin: configurationOrigin)
    }
    static let warmParameter = "_warm"

    public func request(site: Site, jarURL: URL, params: [String: String], http: HTTPClient, configurationOrigin: URL, progress: PluginPreparation? = nil) async throws -> [String: JSONValue] {
        guard Self.available, let resources = Bundle.main.resourcePath else { throw TVError.unsupported("The on-device plugin runtime is missing from this build.") }
        // Ahead-of-time conversion waits until requests have been quiet for a while.
        PluginConversionAhead.requestStarted()
        defer { PluginConversionAhead.requestEnded() }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let identity = Data((jarURL.absoluteString + site.key + configurationOrigin.absoluteString).utf8) + (try encoder.encode(site.raw))
        let profileKey = PluginChecksum.sha256(identity)
        let root = Self.storageRoot
        // Revalidate even when a session exists: a changed JAR at the same URL
        // gets a new session, while unchanged bytes retain their conversion cache.
        let data = try await PluginDownloads.shared.data(at: jarURL, http: http) { stage, received, expected in
            progress?.report(stage, received: received, expected: expected)
        }
        try Task.checkCancellation()
        try Self.refuseNonArchive(data)
        progress?.report(.verifying)
        let (digest, jar) = try Self.store(data)
        let key = profileKey + "-" + digest
        let job = root.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        let value = try site.pluginExtension(origin: configurationOrigin)
        let ext = try value?.string ?? value.map { String(decoding: try encoder.encode($0), as: UTF8.self) } ?? ""
        // Preserve existing account/preferences location when adding content-based session identity.
        // Sources from the same archive share one runtime: its Init and native guard load once.
        // A friend's, lent for one room (`LentSubscriptions`), runs in one of its own and gets none of the viewer's sign-ins.
        let lent = LentSubscriptions.shared.contains(configurationOrigin), runtimeID = lent ? digest + "-room" : digest
        let runtime = root.appendingPathComponent("Runtimes", isDirectory: true).appendingPathComponent(runtimeID, isDirectory: true)
        var input: [String: JSONValue] = ["session": .string(key), "runtime": .string(runtimeID), "runtimeCache": .string(runtime.path), "jar": .string(jar.path), "cache": .string(job.path), "conversionCache": .string(root.appendingPathComponent("Converted").path), "profile": .string(root.appendingPathComponent(profileKey).appendingPathComponent("profile").path), "api": .string(site.api), "key": .string(site.sourceKey), "ext": .string(ext)]
        // Plugins read the loaded subscription from the host app's database (see HostDatabase.java).
        input["subscription"] = .string(configurationOrigin.absoluteString)
        // Saved Quark/UC sign-ins; the spider reads them when it is created.
        if !lent { input["cloudAccounts"] = .string(CloudDriveAccounts.pluginFileURL.path) }
        #if !os(macOS)
        // The embedded JVM cannot restart, so a new sign-in opens a fresh session for the source.
        var accounts = CloudDriveAccounts.revision
        #else
        var accounts = ""
        #endif
        // The UC TV and Quark TV sign-ins this subscription may use (#10496); allowed, renewed or taken back, they open
        // a fresh session too.
        let shared = await TVTokenShare.prepare(profile: runtime.appendingPathComponent("profile"),
                                                allowed: await DriveAccess.shared.allowedTV(config: configurationOrigin),
                                                elsewhere: await DriveAccess.shared.allowedTV())
        if !shared.tokens.isEmpty { input["tvTokens"] = .object(shared.tokens.mapValues(JSONValue.string)) }
        accounts += shared.revision
        if !accounts.isEmpty { input["session"] = .string(key + "-" + accounts) }
        progress?.report(.queued)
        let monitor = progress?.observe(job.appendingPathComponent("preparation-progress.json"))
        defer { monitor?.cancel() }
        input["params"] = .object(params.mapValues(JSONValue.string))
        let kind = Self.kind(params)
        // Once the spider starts on it, the host stops a request at its deadline: plugins wait for
        // Android sign-ins that never come here, and the source takes one request at a time.
        input["deadline"] = .number(Self.deadline(kind))
        let json = String(decoding: try encoder.encode(input), as: UTF8.self)
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) \(kind)\(params["flag"].map { " flag=\($0)" } ?? "") begin")
        // A drive line may wait for the plugin's own sign-in code to be scanned: the app shows it meanwhile.
        let signIn = params["wd"] == nil && kind != "warm" ? PluginSignIn.watch(folder: job, source: site.name) : nil
        var response: String
        do {
            if kind == "warm" {
                // At a request's own priority, though nobody waits on it yet: threads the spider starts in its init
                // inherit it for good, and a viewer opening the source meanwhile waits for this opening. At utility,
                // a tap during it still waited up to 9 s, as long as without the warm-up.
                response = try await worker.background(resources: resources, json: json, priority: .userInitiated)
            } else {
                response = try await worker.request(resources: resources, json: json, search: params["wd"] != nil) {
                    progress?.report(PluginPreparation.runtimeReady ? .loading : .preparing)
                }
            }
            await signIn?.end()
        } catch {
            await signIn?.end()
            throw error
        }
        PluginPreparation.runtimeReady = true
        // A Baidu or Aliyun sign-in only this plugin had becomes the app's, for every source.
        if !lent { Self.adoptPluginAccounts(in: job) }
        var envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        // NewCz's upstream cookie challenge is intermittent. Retry once; the spider keeps its cookie.
        if site.api == "csp_NewCzGuard", envelope["errorCode"]?.string == "source_http", envelope["status"]?.int == 403 {
            Diagnostics.shared.record(.warning, "jar.retry", "source=\(site.key) HTTP 403 retry=1")
            try await Task.sleep(for: .milliseconds(300))
            progress?.report(.queued)
            response = try await worker.request(resources: resources, json: json, search: params["wd"] != nil) {
                progress?.report(.loading)
            }
            envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        }
        if let login = CloudDriveLoginRequired(envelope: envelope) { throw login }
        if let message = PluginFailure.message(envelope) {
            Diagnostics.shared.record(.error, "jar.request", PluginFailure.diagnostic(source: site.key, envelope, archive: digest))
            if let name = envelope["error"]?.string.flatMap(PluginClassMissing.className(in:)) {
                throw PluginClassMissing(className: name, message: message)
            }
            if PluginFailure.inPlugin(envelope) { throw PluginIncompatible(message: message) }
            throw TVError.unsupported(message)
        }
        guard let result = envelope["result"]?.string else { throw TVError.unsupported("The plugin returned no content.") }
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) \(kind) completed bytes=\(result.utf8.count)")
        let answer = try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))
        // An empty page from a source that recently had content is a failure the plugin swallowed.
        if let age = PluginAnswers.shared.record(source: SourceHealth.key(site, origin: configurationOrigin), params: params, answer: answer) {
            Diagnostics.shared.record(.error, "jar.empty", "source=\(site.key) \(kind) answered empty after answering with content\nlastContent=\(Int(age / 3600))h ago archive=\(digest.prefix(12))")
        }
        return answer
    }

    /// Dead or blocked plugin hosts answer with a web page; the archive reader would only say "zip END header not found".
    static func refuseNonArchive(_ data: Data) throws {
        let start = String(decoding: data.prefix(256), as: UTF8.self).lowercased()
        if start.contains("<!doctype") || start.contains("<html") {
            throw PluginIncompatible(message: L10n.text("The plugin download returned a web page instead of a plugin. Its host may be offline."))
        }
        // An error text or a download cut short. `PluginIncompatible`, so another archive of the subscription is tried.
        if !PluginDownloads.isArchive(data) {
            throw PluginIncompatible(message: L10n.text("The plugin download isn't a plugin package. Its host may be offline."))
        }
    }

    /// The archives `store` already read back and checked in this run, by their file's path. A request for any source of
    /// an archive stores it again, and each time read the whole file back and hashed it a second time. Once the file has
    /// matched, it is trusted for as long as it is still there with the same size and modification date: the file is named
    /// by its content's digest and only ever written whole, atomically, so any other change shows in one of the two.
    private final class VerifiedArchives: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String: Date] = [:]
        private func modified(_ jar: URL, size: Int) -> Date? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: jar.path),
                  (attributes[.size] as? NSNumber)?.intValue == size else { return nil }
            return attributes[.modificationDate] as? Date
        }
        func contains(_ jar: URL, size: Int) -> Bool {
            guard let date = modified(jar, size: size) else { return false }
            return lock.withLock { seen[jar.path] == date }
        }
        func note(_ jar: URL, size: Int) {
            guard let date = modified(jar, size: size) else { return }
            lock.withLock { seen[jar.path] = date }
        }
    }
    private static let verifiedArchives = VerifiedArchives()

    /// Keeps a downloaded archive as Jars/<SHA-256>.jar, where the host reads it.
    static func store(_ data: Data, in root: URL = storageRoot) throws -> (digest: String, file: URL) {
        let digest = PluginChecksum.sha256(data)
        PreparedPlugins.shared.use(digest)
        let archives = root.appendingPathComponent("Jars", isDirectory: true)
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        let jar = archives.appendingPathComponent(digest + ".jar")
        if !verifiedArchives.contains(jar, size: data.count) {
            if (try? Data(contentsOf: jar)).map(PluginChecksum.sha256) != digest {
                try data.write(to: jar, options: .atomic)
            }
            verifiedArchives.note(jar, size: data.count)
        }
        return (digest, jar)
    }

    /// One batch of ahead-of-time conversion (see `PluginConversionAhead` and `ConvertAhead.java`).
    struct ConversionBatch: Sendable {
        var digest: String
        /// The archive was already prepared for this build (`isDone`), so nothing ran.
        var skipped = false
        var converted = 0, reused = 0, planned = 0, next = 0
        var done = false
        /// Why the batch ended before `batch` classes: "busy" (a plugin request or stream), "memory", or empty.
        var stopped = ""
    }

    /// Converts up to `batch` more of the archive's likely classes, from position `from`, on a
    /// utility-priority thread outside the request lanes. Opens no plugin and runs none of its code.
    func convertAhead(jarURL: URL, spiders: [String], from: Int, limit: Int, batch: Int, http: HTTPClient,
                      isDone: @Sendable (String) -> Bool) async throws -> ConversionBatch {
        guard Self.available, let resources = Bundle.main.resourcePath else { throw TVError.unsupported("The on-device plugin runtime is missing from this build.") }
        let data = try await PluginDownloads.shared.data(at: jarURL, http: http)
        try Self.refuseNonArchive(data)
        let (digest, jar) = try Self.store(data)
        if isDone(digest) { return ConversionBatch(digest: digest, skipped: true) }
        let input: [String: JSONValue] = [
            "command": .string("convertAhead"), "jar": .string(jar.path),
            "conversionCache": .string(Self.storageRoot.appendingPathComponent("Converted").path),
            "spiders": .array(spiders.map(JSONValue.string)), "from": .number(Double(from)),
            "limit": .number(Double(limit)), "batch": .number(Double(batch)),
        ]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        conversionAheadRan = true
        let response = try await worker.background(resources: resources, json: String(decoding: try encoder.encode(input), as: UTF8.self))
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        guard case .object(let result)? = envelope["result"] else { throw TVError.unsupported(envelope["error"]?.string ?? "The plugin runtime returned no response.") }
        return ConversionBatch(digest: digest, converted: result["converted"]?.int ?? 0, reused: result["reused"]?.int ?? 0,
                               planned: result["planned"]?.int ?? 0, next: result["next"]?.int ?? from,
                               done: result["done"] == .bool(true), stopped: result["stopped"]?.string ?? "")
    }

    /// A `convertAhead` batch went to the runtime since the last release, so it may hold an archive's index.
    private var conversionAheadRan = false

    /// Drops the index of the archive ahead-of-time conversion was working on; true when the command went to the runtime.
    /// Only after a batch ran: any command starts the runtime, so a launch whose archives were all prepared already (or
    /// whose archive downloads failed) started the JVM, about 50 MB and seconds of CPU, only to release nothing, a
    /// minute after launch while the viewer browsed.
    @discardableResult func releaseConversionAhead() async -> Bool {
        guard conversionAheadRan else { return false }
        conversionAheadRan = false
        guard Self.available, let resources = Bundle.main.resourcePath else { return false }
        _ = try? await worker.background(resources: resources, json: "{\"command\":\"convertAhead\",\"action\":\"release\"}")
        return true
    }

    static func adoptPluginAccounts(in folder: URL) {
        let file = folder.appendingPathComponent("plugin-accounts.json")
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        if let offered = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { CloudDriveAccounts.adopt(offered) }
    }

    /// Signs every source's plugin out of a drive: FTY keeps Baidu in `mybd_cookie` and Aliyun in `ali_*`.
    public static func forgetPluginSignIns(_ names: [String]) {
        let manager = FileManager.default
        for folder in (try? manager.contentsOfDirectory(at: storageRoot, includingPropertiesForKeys: nil)) ?? [] {
            let files = folder.appendingPathComponent("profile/files", isDirectory: true)
            for name in names { try? manager.removeItem(at: files.appendingPathComponent(name)) }
        }
    }

    static func kind(_ params: [String: String]) -> String {
        params[warmParameter] != nil ? "warm" : params["proxy"] != nil ? "proxy" : params["spiderAction"] != nil ? "action" : params["spiderUI"] != nil ? "window" : params["catLogin"] != nil ? "sign-in" : params["catDanmaku"] != nil ? "danmaku" : params["play"] != nil ? "play" : params["ids"] != nil ? "detail" : params["wd"] != nil ? "search" : params["t"] != nil ? "category" : "home"
    }

    /// Seconds a spider may work on a request. Generous: drive sources list many shares for a
    /// detail page, and a line resolves in seconds when it works at all.
    static func deadline(_ kind: String) -> Double {
        switch kind {
        case "play": 90
        case "search", "proxy": 60
        default: 150
        }
    }

    /// Converted classes take minutes to regenerate, so iOS and macOS keep them out of purgeable
    /// Caches. tvOS only permits Caches; there a purge means preparing the plugin again.
    /// The Mac's sandboxed plugin process is granted this folder (see `PluginProcess.start`).
    static let storageRoot: URL = {
        let manager = FileManager.default
        let cached = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/EmbeddedPlugins", isDirectory: true)
        #if os(iOS) || os(macOS)
        var root = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/EmbeddedPlugins", isDirectory: true)
        if !manager.fileExists(atPath: root.path) {
            try? manager.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: cached.path) { try? manager.moveItem(at: cached, to: root) }
        }
        try? manager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        return root
        #else
        return cached
        #endif
    }()
}

#endif
