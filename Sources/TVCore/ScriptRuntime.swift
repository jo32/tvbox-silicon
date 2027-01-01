import Foundation
import CryptoKit
import QuickJS

/// Runs TVBox JavaScript sources in-process on QuickJS, the engine Android TVBox uses, so they
/// work on iOS and tvOS where no separate script process can be started. Each source keeps its
/// own runtime on its own large-stack thread; the TVBox environment comes from ScriptAssets.
public actor ScriptRuntime {
    public static let shared = ScriptRuntime()
    public static var available: Bool { ScriptAssets.root != nil }
    private var sessions: [String: ScriptSession] = [:]
    private var recent: [String] = []
    /// The script each session runs, by session key, so `forget` finds them.
    private var scripts: [String: String] = [:]
    /// A local script's modification date and size when its sessions started, by address (#3118).
    private var fingerprints: [String: String] = [:]
    private static let maximumSessions = 10
    /// Calls using each session, by session key. A session in use is never closed to make room: closing it would
    /// cancel its call. A search wider than `maximumSessions` (`SearchWidths`) holds more for a while; they close as
    /// their calls end.
    private var busy: [String: Int] = [:]
    /// Folded into every session key and bumped by `forgetAll`, so a session still answering a call when the
    /// plugin cache is cleared is never handed out again; it closes when that call ends (`retired`).
    private var generation = 0
    private var retired: Set<String> = []
    /// The keys of the sessions set apart (`detach`), by session.
    private var detached: [ObjectIdentifier: String] = [:]

    /// Closes the sessions that run the script at `scriptURL`, so its next request loads the script again. Sessions
    /// are kept by address, not content, except that a local file's session key also folds in its modification date
    /// and size (#3118): the viewer's own file, edited in place (the assistant's `script_write`), kept
    /// running its old code until the app restarted.
    public func forget(scriptURL: URL) {
        let address = scriptURL.absoluteString
        for (key, script) in scripts where script == address {
            sessions.removeValue(forKey: key)?.close()
            recent.removeAll { $0 == key }
            scripts[key] = nil
            retired.remove(key)
        }
    }

    /// Closes every session whose script comes from `root` (`http://host:port`): a development server's files changed.
    public func forget(under root: String) {
        for (key, script) in scripts where script.hasPrefix(root + "/") {
            sessions.removeValue(forKey: key)?.close()
            recent.removeAll { $0 == key }
            scripts[key] = nil
            retired.remove(key)
        }
    }

    /// Closes every idle session, so the next request to any JavaScript source loads its script again: clearing
    /// the plugin cache (`PluginCache`) while sessions kept running the code they started with left an updated
    /// source at the same address serving its old version until the app was killed. A session still answering a
    /// call is not cancelled; the generation bump keeps it from being handed out again, and it closes when the
    /// call ends.
    public func forgetAll() {
        generation += 1
        for key in Array(sessions.keys) {
            recent.removeAll { $0 == key }
            scripts[key] = nil
            if busy[key] == nil {
                sessions.removeValue(forKey: key)?.close()
                retired.remove(key)
            } else {
                retired.insert(key)
            }
        }
        fingerprints.removeAll()
    }

    public func request(site: Site, scriptURL: URL, params: [String: String], http: HTTPClient, origin: URL) async throws -> [String: JSONValue] {
        let started = ContinuousClock.now
        let (key, session) = try await self.session(site: site, scriptURL: scriptURL, origin: origin, http: http)
        var inUse = (key, session)  // its release, whichever session answers
        defer { release(inUse.0, inUse.1) }
        var (envelope, acted) = try await session.ask(params, drives: DriveAccess.call?.payload ?? .object([:]))
        // The spider can keep a promise whose last callback was cancelled with the call that made it: a search left,
        // say. Once QuickJS finds no way to settle it, no later call of the session can answer, so it is retired and
        // closes after its callers finish. A call that did nothing but wait (no request sent, nothing saved) is asked
        // again of a fresh session; any other is never replayed (#8022).
        if envelope["errorCode"]?.string == "stranded_promise" {
            detach(key, session)
            if !acted {
                Diagnostics.shared.record(.info, "script.request", "source=\(site.key) stranded, asked again of a fresh session")
                let fresh = try await self.session(site: site, scriptURL: scriptURL, origin: origin, http: http)
                release(key, session)
                inUse = fresh
                (envelope, _) = try await fresh.1.ask(params, drives: DriveAccess.call?.payload ?? .object([:]))
                if envelope["errorCode"]?.string == "stranded_promise" { detach(fresh.0, fresh.1) }
            }
        }
        DriveAccess.call?.absorb(envelope)
        if let message = PluginFailure.message(envelope) {
            Diagnostics.shared.record(.error, "script.request", PluginFailure.diagnostic(source: site.key, envelope))
            throw TVError.unsupported(message)
        }
        guard let text = envelope["result"]?.string, !text.isEmpty else {
            throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
        }
        Diagnostics.shared.record(.info, "script.request", "source=\(site.key) completed duration=\(started.duration(to: .now)) bytes=\(text.utf8.count)")
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }

    /// The source's ext as the script receives it. The text is also part of the session key, so the same ext must
    /// always give the same text: keys sorted, because a dictionary's order changes from one copy to the next.
    /// A built-in source's ext is built afresh on every request (lang, decodes, cookie), and unsorted it often came
    /// out in another order, so the request started a new session and the script lost what it kept between calls:
    /// Bilibili's following feed lost its next page's cursor and stopped after 20 videos (#3512).
    static func extensionText(site: Site, origin: URL) throws -> String {
        guard let value = try site.pluginExtension(origin: origin) else { return "" }
        if let text = value.string { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// The source's session, counted as in use until `release(key)`.
    private func session(site: Site, scriptURL: URL, origin: URL, http: HTTPClient) async throws -> (String, ScriptSession) {
        var ext = try Self.extensionText(site: site, origin: origin)
        // JavaScript ext names a rule script, resolved like the source's own address. A lite port's ext is
        // its JAR spider's configuration (possibly encrypted text), so it reaches the port unchanged.
        if !ext.isEmpty, !ext.hasPrefix("{"), site.liteScript == nil { ext = (try? WebAddress.resolve(ext, relativeTo: origin).absoluteString) ?? ext }
        // A local file edited in place keeps its address, so its session key would never change
        // (#3118): fold the file's modification date and size into the key, so an edit starts a
        // fresh session instead of running the old code until the app restarts. Remote scripts
        // keep the old key (their address already changes with a new version).
        var fingerprint = ""
        if scriptURL.isFileURL,
           let values = try? scriptURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
           let modified = values.contentModificationDate {
            fingerprint = "\n\(modified.timeIntervalSinceReferenceDate)\n\(values.fileSize ?? 0)"
        }
        let key = PluginChecksum.sha256(Data((scriptURL.absoluteString + "\n" + site.key + "\n" + ext + fingerprint + "\n\(generation)").utf8))
        if let existing = sessions[key] {
            recent.removeAll { $0 == key }; recent.append(key)
            busy[key, default: 0] += 1
            return (key, existing)
        }
        // A local file whose fingerprint changed: every site's session for it runs the old code, so close them like
        // `forget` does. A miss for another site of the same script (one file shared by many sites, each with its
        // own ext) is not an edit, and keeps theirs running.
        if !fingerprint.isEmpty {
            let address = scriptURL.absoluteString
            if let last = fingerprints[address], last != fingerprint { forget(scriptURL: scriptURL) }
            fingerprints[address] = fingerprint
        }
        let profile = ScriptAssets.profiles.appendingPathComponent(PluginChecksum.sha256(Data((site.key + "\n" + origin.absoluteString).utf8)), isDirectory: true)
        let session = try await ScriptSession.start(api: scriptURL.absoluteString, key: site.sourceKey, ext: ext, profile: profile, label: site.key)
        // Another call started the same source meanwhile: one of the two would be lost to `sessions` and never close.
        if let existing = sessions[key] {
            session.close()
            busy[key, default: 0] += 1
            return (key, existing)
        }
        sessions[key] = session
        scripts[key] = scriptURL.absoluteString
        recent.append(key)
        busy[key, default: 0] += 1
        trim()
        return (key, session)
    }

    /// Keeps a session that can't answer any more apart from its key, so the next call starts a fresh one while the
    /// calls still waiting in this one end.
    private func detach(_ key: String, _ session: ScriptSession) {
        guard sessions[key] === session else { return }
        let apart = key + "#" + UUID().uuidString
        detached[ObjectIdentifier(session)] = apart
        sessions[apart] = sessions.removeValue(forKey: key)
        scripts[apart] = scripts.removeValue(forKey: key)
        busy[apart] = busy.removeValue(forKey: key)
        retired.remove(key)
        retired.insert(apart)
        recent.removeAll { $0 == key }
    }

    private func release(_ key: String, _ session: ScriptSession) {
        let key = detached[ObjectIdentifier(session)] ?? key
        let left = busy[key, default: 1] - 1
        busy[key] = left > 0 ? left : nil
        if left <= 0 { detached[ObjectIdentifier(session)] = nil }
        if left <= 0, retired.remove(key) != nil {
            recent.removeAll { $0 == key }
            sessions.removeValue(forKey: key)?.close()
            scripts[key] = nil
        }
        trim()
    }

    /// Closes the least recently used idle sessions past `maximumSessions`.
    private func trim() {
        var index = 0
        while recent.count > Self.maximumSessions, index < recent.count {
            let key = recent[index]
            if busy[key] != nil { index += 1; continue }
            recent.remove(at: index)
            sessions.removeValue(forKey: key)?.close()
            scripts[key] = nil
            retired.remove(key)
        }
    }
}

/// The bundled TVBox script libraries and the prelude.
enum ScriptAssets {
    static let root: URL? = Bundle.module.url(forResource: "ScriptAssets", withExtension: nil)
    static let cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.tvbox.yingxia/Scripts", isDirectory: true)
    static let profiles: URL = cache.appendingPathComponent("Profiles", isDirectory: true)

    // Widely shared drpy2 builds import their helper libraries from a qu.ax mirror that no longer
    // serves them. They are drpy's standard bundled libraries, so load the bundled copies instead.
    static let retiredLibraries = ["cLFE.js": "jsencrypt.js", "kOUW.js": "node-rsa.js", "ucoN.js": "pako.min.js", "XUKQ.js": "模板.js", "wYCz.js": "gbk.js"]

    /// Module resolution as Runtime/ScriptHost/host.mjs `moduleURL`.
    static func resolve(_ specifier: String, from base: String) -> String? {
        if specifier.hasPrefix("lib/") { return "assets://js/" + specifier }
        if specifier.hasPrefix("assets://") || specifier.hasPrefix("http://") || specifier.hasPrefix("https://") { return retired(specifier) ?? specifier }
        guard let parent = URL(string: base), let resolved = URL(string: specifier, relativeTo: parent)?.absoluteString
                ?? specifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap({ URL(string: $0, relativeTo: parent)?.absoluteString }) else { return nil }
        return retired(resolved) ?? resolved
    }
    private static func retired(_ address: String) -> String? {
        guard let range = address.range(of: #"/qu\.ax/(\w+\.js)$"#, options: .regularExpression) else { return nil }
        let name = String(address[range].dropFirst("/qu.ax/".count))
        return retiredLibraries[name].map { "assets://js/lib/" + $0 }
    }
    static func bundled(_ address: String) -> String? {
        guard let root, address.hasPrefix("assets://") else { return nil }
        let relative = String(address.dropFirst("assets://".count)).removingPercentEncoding ?? ""
        let file = root.appendingPathComponent(relative).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/") else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}

/// Script modules downloaded from the network (`ScriptBridge.module`), one file per address. A copy is used for five
/// minutes, then downloaded again. When that fails the copy stands in, however old: module hosts can be out of reach
/// for months on some networks, and the copy keeps the source working. A copy's date is its last download or last use
/// as a stand-in, and the least recent beyond the file and size limits are deleted (#3456).
enum ScriptModuleCache {
    static let fresh: TimeInterval = 300
    static let fileLimit = 300
    static let byteLimit = 64 << 20
    static let folder = ScriptAssets.cache.appendingPathComponent("Modules", isDirectory: true)
    /// The first module a launch loads trims what earlier launches left.
    static let trimmedAtLaunch: Void = trim(folder)

    static func file(for address: String, in folder: URL = folder) -> URL {
        folder.appendingPathComponent(PluginChecksum.sha256(Data(address.utf8)) + ".js")
    }
    /// The stored copy, when it was downloaded less than `age` ago.
    static func source(_ file: URL, within age: TimeInterval, now: Date = Date()) -> String? {
        guard let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now.timeIntervalSince(saved) < age else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }
    /// The stored copy, of any age, standing in for a download that failed. Using it dates it now, so that a module
    /// still in use isn't the first to go when the cache is trimmed; it then also counts as fresh for five minutes,
    /// which spares each load the wait for a host that is out of reach.
    static func fallback(_ file: URL, now: Date = Date()) -> String? {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return source
    }
    static func save(_ source: String, to file: URL) {
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(source.utf8).write(to: file, options: .atomic)
        trim(folder)
    }
    /// Deletes every stored copy (`PluginCache`): the next load of each module downloads it again. Only the
    /// Modules folder goes; the profiles beside it hold the sources' sign-ins and stay.
    static func clear(_ folder: URL = folder) {
        try? FileManager.default.removeItem(at: folder)
    }
    /// Deletes the least recently downloaded or used copies beyond `fileLimit` files or `byteLimit` bytes.
    static func trim(_ folder: URL, fileLimit: Int = fileLimit, byteLimit: Int = byteLimit) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let entries = files.map { file -> (file: URL, saved: Date, size: Int) in
            let values = try? file.resourceValues(forKeys: Set(keys))
            return (file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }.sorted { $0.saved > $1.saved }
        var count = 0, bytes = 0
        for entry in entries {
            if count + 1 > fileLimit || bytes + entry.size > byteLimit {
                try? FileManager.default.removeItem(at: entry.file)
            } else {
                count += 1; bytes += entry.size
            }
        }
    }
}

/// One download of a module at a time: many sources started together (a search) load the same libraries, and each one's
/// own copy of the answer, its text and its JSON at once ran a phone out of memory.
final class ScriptModuleDownloads: @unchecked Sendable {
    static let shared = ScriptModuleDownloads()
    private final class Download { var source: String?; var done = false }
    private let condition = NSCondition()
    private var running: [String: Download] = [:]
    /// How many callers wait for another's download (tests).
    private(set) var waiting = 0

    /// Runs `load`, or waits for the one already running for `address` and returns its source. When that one fails, or was
    /// stopped with the source that began it, the caller loads the module itself. Blocks. Throws when `stopped` says so.
    func source(_ address: String, stopped: () -> Bool, load: () throws -> String) throws -> String {
        condition.lock()
        if let other = running[address] {
            waiting += 1
            while !other.done, !stopped() { condition.wait(until: Date().addingTimeInterval(0.1)) }
            waiting -= 1
            let (done, source) = (other.done, other.source)
            condition.unlock()
            if let source { return source }
            guard done else { throw CancellationError() }
            return try load()
        }
        let mine = Download()
        running[address] = mine
        condition.unlock()
        var source: String?
        defer {
            condition.withLock { mine.source = source; mine.done = true; running[address] = nil; condition.broadcast() }
        }
        let loaded = try load()
        source = loaded
        return loaded
    }
}

/// One QuickJS runtime pinned to one thread. Cancellation retains the native execution fence.
final class ScriptSession: @unchecked Sendable {
    private let thread: ScriptThread
    private let bridge: ScriptBridge
    private var script: OpaquePointer?
    private let stateLock = NSLock()
    private var closed = false
    private var operations: [UUID: (ScriptCancellation, ScriptRequestScope)] = [:]

    private let memoryLimit: Int

    private init(thread: ScriptThread, bridge: ScriptBridge, memoryLimit: Int = ScriptSession.heapLimit) {
        self.thread = thread; self.bridge = bridge; self.memoryLimit = memoryLimit
    }

    static func start(api: String, key: String, ext: String, profile: URL, label: String, source: String? = nil,
                      memoryLimit: Int = ScriptSession.heapLimit) async throws -> ScriptSession {
        try Task.checkCancellation()
        let session = ScriptSession(thread: ScriptThread(label: label), bridge: ScriptBridge(profile: profile, label: label, supplied: source.map { [api: $0] } ?? [:]),
                                    memoryLimit: memoryLimit)
        session.thread.start()
        // The sign-ins the starting call may read: a spider's init() may read `ENV` too.
        let drives = DriveAccess.call?.values ?? [:]
        let failure: String? = await session.perform(seconds: 60, stopped: "The script runtime stopped") { token in
            if let failure = session.boot(token) { return failure }
            let input = (try? String(decoding: JSONSerialization.data(withJSONObject: ["api": api, "key": key, "ext": ext, "drives": drives] as [String: Any]), as: UTF8.self)) ?? "{}"
            guard let envelope = session.evaluate("__tvbox.init(\(input))", seconds: 60, token: token) else { return "The script runtime stopped" }
            if envelope["value"]?.object?["ready"] != nil { return nil }
            return envelope["value"]?.object?["error"]?.string ?? envelope["error"]?.string ?? "The script did not start"
        }
        if Task.isCancelled { session.close(); throw CancellationError() }
        if let failure { session.close(); throw TVError.unsupported(L10n.text("Plugin error: %@", String(failure.prefix(300)))) }
        return session
    }

    static func start(module: String, supplied: [String: String], profile: URL, label: String, extension handler: ScriptHostExtension? = nil) async throws -> ScriptSession {
        try Task.checkCancellation()
        let session = ScriptSession(thread: ScriptThread(label: label), bridge: ScriptBridge(profile: profile, label: label, supplied: supplied, extension: handler))
        session.thread.start()
        let failure: String? = await session.perform(seconds: 60, stopped: "The script runtime stopped") { token in
            if let failure = session.boot(token) { return failure }
            guard let source = ScriptAssets.bundled(module), let script = session.script else { return "The script module is missing from this build" }
            if let error = tv_script_module_cancellable(script, module, source, 30, token.pointer) { defer { free(error) }; return String(cString: error) }
            return nil
        }
        if Task.isCancelled { session.close(); throw CancellationError() }
        if let failure { session.close(); throw TVError.unsupported(L10n.text("Plugin error: %@", String(failure.prefix(300)))) }
        return session
    }

    /// A call that runs out of its time answers as QuickJS's own deadline does ("interrupted: the script did not finish
    /// in time"), which callers read as a timeout ("took too long", MusicProviderError.timeout). It used to answer
    /// "The script operation stopped", the same as a call its caller cancelled, so timeouts were never told apart.
    func evaluate(_ expression: String, within seconds: Double) async -> [String: JSONValue] {
        let stopped: [String: JSONValue] = ["error": .string("The script operation stopped")]
        let late: [String: JSONValue] = ["error": .string("interrupted: the script did not finish in time")]
        return await perform(seconds: seconds, stopped: stopped, timedOut: late) { token in
            self.evaluate(expression, seconds: seconds, token: token) ?? stopped
        }
    }

    /// `stopped` answers a call that was cancelled or whose session closed; `timedOut`, when given, one that ran out of time.
    private func perform<T: Sendable>(seconds: Double, stopped: T, timedOut: T? = nil, _ body: @escaping (ScriptCancellation) -> T) async -> T {
        let token = ScriptCancellation(), scope = ScriptRequestScope()
        let id = UUID()
        guard token.pointer != nil, stateLock.withLock({
            guard !closed else { return false }
            operations[id] = (token, scope); return true
        }) else { return stopped }
        defer { _ = stateLock.withLock { operations.removeValue(forKey: id) } }
        return await withTaskCancellationHandler {
            if Task.isCancelled, token.cancel() { scope.cancel() }
            return await thread.run(stopped: stopped) {
                guard token.isActive else { return stopped }
                // The time allowed starts when the VM takes the call, not while it waits behind the session's
                // other calls (as `tv_script_call` counts it).
                scope.arm(seconds)
                let expiry = DispatchWorkItem { if token.cancel(timedOut: true) { scope.cancel() } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, seconds), execute: expiry)
                defer { expiry.cancel() }
                self.bridge.beginRequest(scope)
                let result = body(token)
                if scope.deadline.timeIntervalSinceNow <= 0 { token.cancel(timedOut: true) }
                let completed = token.finish()
                if !completed { scope.cancel() }
                if let script = self.script {
                    tv_script_operation_finish(script, token.pointer)
                }
                self.bridge.endRequest(scope)
                if completed { return result }
                return token.timedOut ? timedOut ?? stopped : stopped
            }
        } onCancel: { if token.cancel() { scope.cancel() } }
    }

    /// The most JavaScript heap one runtime may hold (#3781). Past it an allocation fails and the script gets an
    /// "out of memory" error, as for any other failure; the app goes on. It is a ceiling, not an allocation, and freed
    /// memory goes back as a call ends, but many runtimes can be alive at once (`ScriptRuntime.maximumSessions` sources,
    /// more while a search asks up to `SearchWidths` of them at once, plus music extensions): the cap follows the device's memory, 1/16 of it between 128 MB (a 2 GB Apple TV
    /// HD) and 256 MB (4 GB and up). Parsing a page with cheerio takes about 100 times the page's size: 128 MB parses a
    /// 1 MB page.
    static let heapLimit = heapLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    static func heapLimit(physicalMemory: UInt64) -> Int {
        Int(min(max(physicalMemory / 16, 128 << 20), 256 << 20))
    }

    private func boot(_ token: ScriptCancellation) -> String? {
        let opaque = Unmanaged.passUnretained(bridge).toOpaque()
        guard let script = tv_script_create(opaque, scriptHost, memoryLimit, 12 << 20) else { return "QuickJS could not start" }
        self.script = script
        guard let prelude = ScriptAssets.bundled("assets://tvbox/prelude.js") else { return "The script prelude is missing from this build" }
        if let error = tv_script_module_cancellable(script, "assets://tvbox/prelude.js", prelude, 60, token.pointer) { defer { free(error) }; return String(cString: error) }
        return nil
    }

    /// `drives`: the sign-ins the source's subscription may read through `ENV` (`DriveAccess`).
    func call(_ params: [String: String], drives: JSONValue = .object([:])) async throws -> [String: JSONValue] {
        try await ask(params, drives: drives).envelope
    }

    /// `acted`: the script sent a request or saved something during the call, so asking again could do it twice.
    func ask(_ params: [String: String], drives: JSONValue) async throws -> (envelope: [String: JSONValue], acted: Bool) {
        try Task.checkCancellation()
        let json = (try? String(decoding: JSONSerialization.data(withJSONObject: params), as: UTF8.self)) ?? "{}"
        let given = (try? String(decoding: JSONEncoder().encode(drives), as: UTF8.self)) ?? "{}"
        let expression = "__tvbox.call(\(json), \(given))"
        let (envelope, acted): ([String: JSONValue], Bool) = await perform(seconds: 60, stopped: (["error": .string("The script operation stopped")], true),
                                                                          timedOut: (["error": .string("interrupted: the script did not finish in time")], true)) { token in
            let reply = self.evaluate(expression, seconds: 60, token: token) ?? ["error": .string("The script operation stopped")]
            return (reply, self.bridge.acted)
        }
        try Task.checkCancellation()
        if let value = envelope["value"]?.object { return (value, acted) }
        let error = envelope["error"]?.string ?? "The script failed"
        // A call that ran out of its time is a slow source, said as such (PluginFailure), not a script error.
        let code = envelope["errorCode"]?.string ?? (error.contains("did not finish in time") ? "source_timeout" : "script_error")
        return (["error": .string(error), "errorCode": .string(code)], acted)
    }

    private func evaluate(_ expression: String, seconds: Double, token: ScriptCancellation) -> [String: JSONValue]? {
        guard let script, let output = tv_script_call_cancellable(script, expression, seconds, token.pointer) else { return nil }
        defer { free(output) }
        let text = String(cString: output)
        if let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) { return envelope }
        return ["error": .string("unreadable script result: " + String(text.prefix(300)))]
    }

    func close() {
        let active: [(ScriptCancellation, ScriptRequestScope)]? = stateLock.withLock {
            guard !closed else { return nil }
            closed = true
            return Array(operations.values)
        }
        guard let active else { return }
        for (token, scope) in active where token.cancel() { scope.cancel() }
        thread.run {
            self.bridge.cancelPending()
            if let script = self.script { tv_script_free(script); self.script = nil }
        } then: { self.thread.cancel() }
    }
}

private final class ScriptCancellation: @unchecked Sendable {
    let pointer: OpaquePointer?
    private let lock = NSLock()
    private enum State { case active, cancelled, finished }
    private var state = State.active
    private var late = false
    init() { pointer = tv_script_cancellation_create() }
    var isActive: Bool { lock.withLock { state == .active } }
    /// Whether the operation was stopped by its deadline rather than by its caller or its session closing.
    var timedOut: Bool { lock.withLock { late } }
    @discardableResult func cancel(timedOut: Bool = false) -> Bool {
        lock.withLock {
            guard state == .active else { return false }
            state = .cancelled
            late = timedOut
            tv_script_cancellation_cancel(pointer)
            return true
        }
    }
    func finish() -> Bool {
        lock.withLock {
            defer { state = .finished }
            return state == .active && !tv_script_cancellation_is_cancelled(pointer)
        }
    }
    deinit { tv_script_cancellation_free(pointer) }
}

/// QuickJS keeps deep native recursion (cheerio, large regular expressions), so each runtime
/// gets a thread with a large stack instead of a dispatch queue worker.
final class ScriptThread: Thread, @unchecked Sendable {
    private let condition = NSCondition()
    private var work: [() -> Void] = []

    init(label: String) {
        super.init()
        name = "script " + label
        stackSize = 16 << 20
    }

    override func main() {
        while !isCancelled {
            condition.lock()
            while work.isEmpty && !isCancelled { condition.wait() }
            let next = work.isEmpty ? nil : work.removeFirst()
            condition.unlock()
            // A pool per job: this thread lives as long as its source's session, and the pool `Thread` gives `main` only
            // drains when it returns. Everything Foundation autoreleased for a job stayed until then, the JSON of every
            // answer `__host` gave the script among it: a JavaScript source's session grew by each page it loaded.
            autoreleasepool { next?() }
        }
    }

    /// A session operation with an explicit stopped result. Close can race an actor's last
    /// session lookup; queued callers must resume when the worker exits, even after close.
    func run<T: Sendable>(stopped: T, _ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            condition.lock()
            if isCancelled {
                condition.unlock(); continuation.resume(returning: stopped)
            } else {
                work.append { continuation.resume(returning: self.isCancelled ? stopped : body()) }
                condition.signal(); condition.unlock()
            }
        }
    }

    func run(_ body: @escaping () -> Void, then finish: @escaping () -> Void) {
        condition.lock()
        if isCancelled { condition.unlock(); return }
        work.append { if !self.isCancelled { body(); finish() } }
        condition.signal(); condition.unlock()
    }

    override func cancel() {
        condition.lock(); super.cancel()
        let queued = work; work.removeAll()
        condition.signal(); condition.unlock()
        // Stop is requested by the final close job on this worker, after freeing the VM.
        // Operations using the stopped overload only resume their continuation here.
        queued.forEach { $0() }
    }
}

/// Native services behind `__host`. Called on the session thread; may block it.
final class ScriptBridge: @unchecked Sendable {
    private let profile: URL
    private let label: String
    private let supplied: [String: String]
    private var preferences: [String: String]
    private var preferencesFile: URL { profile.appendingPathComponent("preferences.json") }
    private let pending = PendingRequests()
    private let handler: ScriptHostExtension?

    private var request: ScriptRequestScope?
    deinit { pending.cancelAll() }
    func beginRequest(_ request: ScriptRequestScope) { self.request = request; acted = false }
    /// Whether the operation under way sent a request of the script's or changed what it keeps. Only on the VM thread.
    private(set) var acted = false
    func endRequest(_ request: ScriptRequestScope) {
        if request.cancelled { request.cancelAndWait(); pending.cancelAllAndWait(); handler?.cancelPending() }
        self.request = nil
    }
    func cancelPending() { request?.cancelAndWait(); pending.cancelAllAndWait(); handler?.cancelPending() }

    init(profile: URL, label: String, supplied: [String: String] = [:], extension handler: ScriptHostExtension? = nil) {
        self.handler = handler
        self.profile = profile
        self.label = label
        self.supplied = supplied
        try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        preferences = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: profile.appendingPathComponent("preferences.json")))) ?? [:]
    }

    func answer(_ operation: String, _ argument: String) throws -> String? {
        switch operation {
        case "log":
            Diagnostics.shared.record(.info, "script.log", "source=\(label) \(argument.prefix(500))")
            DeveloperServer.shared.log(source: label, argument)
            return nil
        case "resolve":
            let parts = argument.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, let resolved = ScriptAssets.resolve(parts[1], from: parts[0]) else { throw ScriptHostError("invalid module specifier") }
            return resolved
        case "module": return try module(argument)
        case "http":
            acted = true
            return try ScriptHTTP.perform(withHostCookies(argument), scope: request)
        // Requests that don't block the script: start one, then poll for its answer from a timer.
        case "httpStart":
            acted = true
            let id = pending.add()
            do {
                let cancel = try ScriptHTTP.start(withHostCookies(argument), scope: request) { [pending] answer in pending.finish(id, answer) }
                pending.setCancel(id, cancel)
            } catch { pending.finish(id, ""); throw error }
            return String(id)
        case "httpPoll": return pending.take(Int(argument) ?? -1)
        case "httpCancel": pending.cancel(Int(argument) ?? -1); return nil
        case "encode": return Data(argument.utf8).base64EncodedString()
        case "decode":
            let request = try JSONDecoder().decode([String: String].self, from: Data(argument.utf8))
            let data = Data(base64Encoded: request["base64"] ?? "") ?? Data()
            return ScriptHTTP.text(data, encoding: request["encoding"] ?? "utf-8")
        case "md5": return Insecure.MD5.hash(data: Data(argument.utf8)).map { String(format: "%02x", $0) }.joined()
        case "crypto": return try ScriptCrypto.run(argument)
        case "url": return try ScriptURL.parse(argument)
        case "local":
            let parts = try JSONDecoder().decode([String].self, from: Data(argument.utf8))
            guard parts.count >= 3 else { throw ScriptHostError("invalid storage request") }
            let key = String(decoding: try JSONSerialization.data(withJSONObject: [parts[1], parts[2]]), as: UTF8.self)
            switch parts[0] {
            case "get": return preferences[key] ?? ""
            case "set": acted = true; preferences[key] = parts.count > 3 ? parts[3] : ""
            default: acted = true; preferences.removeValue(forKey: key)
            }
            if let data = try? JSONEncoder().encode(preferences) { try? data.write(to: preferencesFile, options: .atomic) }
            return nil
        default:
            if let handled = try handler?.answer(operation, argument) { return handled }
            throw ScriptHostError("unsupported host operation \(operation)")
        }
    }

    /// A request with the handler's cookies for its address (an allowed music extension's, `MusicExtensionHost`) in
    /// place of the request's own of the same name, as the TVBox prelude's `withSiteCookies` sends a source's. Unchanged
    /// for every other script, and for a request with `cookies: false`.
    private func withHostCookies(_ argument: String) -> String {
        guard let handler, handler.addsCookies,
              var options = try? JSONDecoder().decode([String: JSONValue].self, from: Data(argument.utf8)),
              let address = options["url"]?.string, let url = try? WebAddress.resolve(address) else { return argument }
        if case .bool(false)? = options["cookies"] { return argument }
        let mine = handler.cookies(for: url)
        guard !mine.isEmpty else { return argument }
        var headers = options["headers"]?.object ?? [:]
        let names = Set(mine.map(\.name))
        let field = headers.keys.first { $0.lowercased() == "cookie" }
        let own = (field.flatMap { headers[$0]?.string } ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !names.contains(($0.split(separator: "=", maxSplits: 1).first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)) }
        if let field { headers.removeValue(forKey: field) }
        headers["Cookie"] = .string((own + mine.map { "\($0.name)=\($0.value)" }).joined(separator: "; "))
        options["headers"] = .object(headers)
        guard let data = try? JSONEncoder().encode(options) else { return argument }
        return String(decoding: data, as: UTF8.self)
    }

    /// Module sources: bundled assets, or downloads kept for five minutes and reused when offline (`ScriptModuleCache`).
    /// A private script is opened here, as it loads; the cache keeps it sealed.
    private func module(_ address: String) throws -> String { try PrivateScript.openIfSealed(storedModule(address)) }

    private func storedModule(_ address: String) throws -> String {
        if let source = supplied[address] { return source }
        // A sandboxed script (a subtitle source) runs the app's modules and its own, nothing fetched or read.
        if handler?.allowsRemoteModules == false, !address.hasPrefix("assets://") { throw ScriptHostError("this script can't load \(address)") }
        if let url = URL(string: address), let data = try ImportedFiles.data(at: url) { return String(decoding: data, as: UTF8.self) }
        if address.hasPrefix("assets://") {
            guard let source = ScriptAssets.bundled(address) else { throw ScriptHostError("no bundled module \(address)") }
            return source
        }
        _ = ScriptModuleCache.trimmedAtLaunch
        let file = ScriptModuleCache.file(for: address)
        // A development server's modules (`yingxia serve`) are always loaded afresh.
        let developing = URL(string: address).map { DeveloperServer.shared.reports($0) } ?? false
        if !developing, let cached = ScriptModuleCache.source(file, within: ScriptModuleCache.fresh) { return cached }
        if developing { return try download(address, to: file) }
        let request = request
        return try ScriptModuleDownloads.shared.source(address, stopped: { request.map { $0.cancelled || $0.deadline.timeIntervalSinceNow <= 0 } ?? false }) {
            // Another source's download can have ended since the look above.
            try ScriptModuleCache.source(file, within: ScriptModuleCache.fresh) ?? download(address, to: file)
        }
    }

    private func download(_ address: String, to file: URL) throws -> String {
        let answer = try JSONDecoder().decode([String: JSONValue].self, from: Data(try ScriptHTTP.perform(String(decoding: JSONSerialization.data(withJSONObject: ["url": address, "timeout": 20000]), as: UTF8.self), scope: request).utf8))
        if let code = answer["code"]?.int, (200..<300).contains(code), let source = answer["content"]?.string, !source.isEmpty {
            ScriptModuleCache.save(source, to: file)
            return source
        }
        if let cached = ScriptModuleCache.fallback(file) {
            Diagnostics.shared.record(.warning, "script.module", "source=\(label) could not refresh a module (HTTP \(answer["code"]?.int ?? 0)); using the stored copy")
            return cached
        }
        throw ScriptHostError("cannot download module \(address) (HTTP \(answer["code"]?.int ?? 0))")
    }
}

/// More host operations for one kind of script (MangaHost): an answer, `.some(nil)` for null, or nil when
/// the operation isn't one of its own.
protocol ScriptHostExtension: AnyObject, Sendable {
    func answer(_ operation: String, _ argument: String) throws -> String??
    /// Called on the VM thread before a cancelled operation or VM close releases its fence.
    func cancelPending()
    /// Whether the script may load modules from the network or the device's files.
    var allowsRemoteModules: Bool { get }
    /// Whether `cookies(for:)` adds cookies to the script's requests.
    var addsCookies: Bool { get }
    /// The cookies the app sends with the script's request to `url`, over the request's own of the same name.
    func cookies(for url: URL) -> [(name: String, value: String)]
}

extension ScriptHostExtension {
    func cancelPending() {}
    var allowsRemoteModules: Bool { true }
    var addsCookies: Bool { false }
    func cookies(for url: URL) -> [(name: String, value: String)] { [] }
}

/// Requests started with `httpStart`, until their answers are taken.
final class PendingRequests: @unchecked Sendable {
    private let lock = NSCondition()
    private var next = 1
    private var answers: [Int: String] = [:]
    private var cancels: [Int: () -> Void] = [:]
    private var active = Set<Int>()
    private var discarded = Set<Int>()

    func add() -> Int { lock.withLock { defer { next += 1 }; active.insert(next); return next } }
    func setCancel(_ id: Int, _ cancel: @escaping () -> Void) {
        let stop = lock.withLock {
            guard active.contains(id) else { return false }
            if discarded.contains(id) { return true }
            cancels[id] = cancel
            return false
        }
        if stop { cancel() }
    }
    func finish(_ id: Int, _ answer: String) {
        lock.withLock {
            cancels[id] = nil; active.remove(id)
            if discarded.remove(id) == nil { answers[id] = answer }
            lock.broadcast()
        }
    }
    func take(_ id: Int) -> String? { lock.withLock { answers.removeValue(forKey: id) } }
    func cancel(_ id: Int) {
        let cancel = lock.withLock {
            answers[id] = nil
            if active.contains(id) { discarded.insert(id) }
            return cancels.removeValue(forKey: id)
        }
        cancel?()
    }
    func cancelAll() {
        let all = lock.withLock {
            defer { cancels = [:]; answers = [:] }
            discarded.formUnion(active)
            return Array(cancels.values)
        }
        all.forEach { $0() }
    }
    func cancelAllAndWait() {
        cancelAll()
        lock.lock()
        while !active.isEmpty { lock.wait() }
        lock.unlock()
    }
}

struct ScriptHostError: Error { let message: String; init(_ message: String) { self.message = message } }

/// A VM call may synchronously enter HTTP, where the bytecode interrupt cannot run.
/// Keep that transport cancellable and retain the execution fence through its callback.
final class ScriptRequestScope: @unchecked Sendable {
    private let condition = NSCondition()
    private var stopped = false
    private var next = 0
    private var active: [Int: (() -> Void)?] = [:]
    private var end = Date.distantFuture
    var deadline: Date { condition.withLock { end } }
    /// Starts the operation's time, when it begins on the VM thread.
    func arm(_ seconds: Double) { condition.withLock { end = Date().addingTimeInterval(seconds) } }
    var cancelled: Bool { condition.withLock { stopped } }
    func begin() throws -> Int {
        try condition.withLock {
            guard !stopped, end.timeIntervalSinceNow > 0 else { throw CancellationError() }
            defer { next += 1 }
            active[next] = .some(nil)
            return next
        }
    }
    func attach(_ id: Int, cancel: @escaping () -> Void) {
        let stop = condition.withLock {
            guard active.keys.contains(id) else { return false }
            active[id] = cancel
            return stopped
        }
        if stop { cancel() }
    }
    func finish(_ id: Int) { condition.withLock { active.removeValue(forKey: id); condition.broadcast() } }
    func cancel() {
        let cancels = condition.withLock { stopped = true; return active.values.compactMap { $0 } }
        cancels.forEach { $0() }
    }
    func cancelAndWait() {
        cancel()
        condition.lock()
        while !active.isEmpty { condition.wait() }
        condition.unlock()
    }
}

/// The C callback behind `__host`; errors become JavaScript exceptions.
private let scriptHost: TVScriptHost = { opaque, operation, argument in
    guard let opaque, let operation else { return nil }
    let bridge = Unmanaged<ScriptBridge>.fromOpaque(opaque).takeUnretainedValue()
    // Its own pool: one script call can ask the host hundreds of times (a page's requests), and each answer's
    // autoreleased JSON would otherwise stay until the call ends.
    return autoreleasepool {
        let answer: String?
        do { answer = try bridge.answer(String(cString: operation), argument.map { String(cString: $0) } ?? "") }
        catch let error as ScriptHostError { answer = "\u{1}" + error.message }
        catch { answer = "\u{1}" + error.localizedDescription }
        guard let answer else { return nil }
        return strdup(answer)
    }
}

/// Synchronous HTTP for scripts, which call `req` without awaiting. Runs on a session thread.
enum ScriptHTTP {
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    /// The default jar, built like a named one below: one ephemeral configuration, so both sessions share
    /// its cookie store. Two configurations would each have a store of their own, and a cookie a
    /// redirect-following request was set would be missing from the next redirect-stopping one (and back).
    /// This does not separate sources from each other — unnamed requests still share this one jar, so one
    /// source's cookies can still reach another's requests to the same host; `jar` is the way to isolate.
    private static let configuration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        return configuration
    }()
    static let following = URLSession(configuration: configuration)
    static let stopping = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)

    /// Cookie jars a script names (`jar`): requests naming the same jar share its cookies and no others, so a
    /// sign-in's cookies neither leak into a source's other requests nor pick theirs up. In memory only.
    final class Jars: @unchecked Sendable {
        struct Jar { let following: URLSession; let stopping: URLSession; let storage: HTTPCookieStorage? }
        static let shared = Jars()
        static let limit = 8
        private let lock = NSLock()
        private var jars: [String: Jar] = [:]
        private var order: [String] = []

        func jar(_ name: String) -> Jar {
            lock.withLock {
                if let jar = jars[name] { return jar }
                // An ephemeral configuration has a cookie store of its own, which both sessions share.
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpCookieAcceptPolicy = .always
                let jar = Jar(following: URLSession(configuration: configuration),
                              stopping: URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil),
                              storage: configuration.httpCookieStorage)
                jars[name] = jar; order.append(name)
                while order.count > Self.limit {
                    let old = jars.removeValue(forKey: order.removeFirst())
                    old?.following.invalidateAndCancel(); old?.stopping.invalidateAndCancel()
                }
                return jar
            }
        }
    }
    typealias Reply = (Data?, URLResponse?, Error?)

    /// The largest answer a script may have. It is held several times over on its way into the script, so one that asked
    /// for a whole video filled the memory and closed the app.
    static let answerLimit = 32 << 20

    /// Watches what a request has received: a task with a completion handler gives its bytes only once it has them all.
    private final class SizeWatch: @unchecked Sendable {
        private let lock = NSLock()
        private var watching: NSKeyValueObservation?
        private var ended = false, passed = false
        func follow(_ task: URLSessionTask, limit: Int) {
            let observation = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
                guard let self, task.countOfBytesReceived > Int64(limit) else { return }
                lock.withLock { passed = true }
                task.cancel()
            }
            let late = lock.withLock { if !ended { watching = observation }; return ended }
            if late { observation.invalidate() }
        }
        /// The request is over; whether it was stopped for its size.
        func end() -> Bool {
            let (observation, passed) = lock.withLock { ended = true; defer { watching = nil }; return (watching, self.passed) }
            observation?.invalidate()
            return passed
        }
    }

    /// A request whose answer is given up once it passes `limit` bytes. Not started yet.
    static func task(_ session: URLSession, _ request: URLRequest, limit: Int = answerLimit, finish: @escaping @Sendable (Reply) -> Void) -> URLSessionDataTask {
        let watch = SizeWatch()
        let task = session.dataTask(with: request) { data, response, error in
            guard watch.end() || (data?.count ?? 0) > limit else { return finish((data, response, error)) }
            Diagnostics.shared.record(.warning, "script", "answer over \(limit >> 20) MB given up host=\(request.url?.host() ?? "")")
            finish((nil, response, URLError(.dataLengthExceedsMaximum)))
        }
        watch.follow(task, limit: limit)
        return task
    }

    /// Starts one try, and another each time `hedge` seconds pass without an answer or a try fails, up to
    /// `racers` tries. The first HTTP answer below 500 wins and the other tries are cancelled; when none
    /// wins, the last failure is returned. `start` begins a try and returns how to cancel it. Blocks.
    static func race(racers: Int, hedge: TimeInterval, start: (@escaping @Sendable (Reply) -> Void) -> (() -> Void)) -> Reply {
        final class State: @unchecked Sendable { let lock = NSLock(); var winner: Reply?; var last: Reply?; var running = 0 }
        let state = State(), signal = DispatchSemaphore(value: 0)
        var cancels: [() -> Void] = []
        func launch() {
            state.lock.withLock { state.running += 1 }
            cancels.append(start { reply in
                state.lock.withLock {
                    state.running -= 1
                    let status = (reply.1 as? HTTPURLResponse)?.statusCode ?? 0
                    if reply.2 == nil, (1..<500).contains(status), state.winner == nil { state.winner = reply } else { state.last = reply }
                }
                signal.signal()
            })
        }
        launch()
        while true {
            _ = signal.wait(timeout: .now() + hedge)
            let (won, running) = state.lock.withLock { (state.winner != nil, state.running) }
            if won { break }
            // Here the wait timed out or a try failed: both start the next try.
            if cancels.count < racers { launch() } else if running == 0 { break }
        }
        cancels.forEach { $0() }
        return state.lock.withLock { state.winner ?? state.last ?? (nil, nil, URLError(.unknown)) }
    }

    static func perform(_ json: String, scope: ScriptRequestScope? = nil) throws -> String {
        let options = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let (prepared, stopsRedirects) = try prepare(options)
        let request: URLRequest = {
            var value = prepared
            if let scope { value.timeoutInterval = min(value.timeoutInterval, max(0.05, scope.deadline.timeIntervalSinceNow)) }
            return value
        }()
        let jar = options["jar"]?.string.flatMap { $0.isEmpty || $0.count > 80 ? nil : Jars.shared.jar($0) }
        let racers = jar == nil ? min(4, max(1, options["racers"]?.int ?? 1)) : 1
        let result: Reply
        if racers > 1 {
            let hedge = Double(options["hedge"]?.int ?? 0) / 1000
            result = race(racers: racers, hedge: hedge > 0 ? hedge : 2.5) { finish in
                // Each try gets its own connection: a stalled HTTP/2 connection must not carry the next one.
                let session = URLSession(configuration: .ephemeral, delegate: stopsRedirects ? Redirects() : nil, delegateQueue: nil)
                do {
                    let id = try scope?.begin()
                    let task = Self.task(session, request) { reply in
                        defer { if let id { scope?.finish(id) }; session.finishTasksAndInvalidate() }
                        finish(reply)
                    }
                    if let id { scope?.attach(id, cancel: { task.cancel() }) }
                    task.resume()
                    return { session.invalidateAndCancel() }
                } catch { session.invalidateAndCancel(); finish((nil, nil, error)); return {} }
            }
        } else {
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: Reply = (nil, nil, nil)
            let session = stopsRedirects ? jar?.stopping ?? stopping : jar?.following ?? following
            let id = try scope?.begin()
            let task = Self.task(session, request) { answer in
                defer { if let id { scope?.finish(id) } }
                reply = answer; semaphore.signal()
            }
            if let id { scope?.attach(id, cancel: { task.cancel() }) }
            task.resume()
            semaphore.wait()
            result = reply
        }
        return try answer(result, request: request, options: options, cookies: jar?.storage)
    }

    /// Starts a request without waiting for it (`httpStart`): `finish` gets the same answer `perform` returns.
    /// Returns how to cancel it.
    static func start(_ json: String, scope: ScriptRequestScope? = nil, finish: @escaping @Sendable (String) -> Void) throws -> () -> Void {
        let options = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let (prepared, stopsRedirects) = try prepare(options)
        let request: URLRequest = {
            var value = prepared
            if let scope { value.timeoutInterval = min(value.timeoutInterval, max(0.05, scope.deadline.timeIntervalSinceNow)) }
            return value
        }()
        let id = try scope?.begin()
        let task = Self.task(stopsRedirects ? stopping : following, request) { reply in
            defer { if let id { scope?.finish(id) } }
            finish((try? answer(reply, request: request, options: options)) ?? #"{"code":0,"content":"","failed":"Network request failed"}"#)
        }
        if let id { scope?.attach(id, cancel: { task.cancel() }) }
        task.resume()
        return { task.cancel() }
    }

    private static func prepare(_ options: [String: JSONValue]) throws -> (URLRequest, stopsRedirects: Bool) {
        guard let address = options["url"]?.string, let url = try? WebAddress.resolve(address) else { throw ScriptHostError("Only HTTP and HTTPS script requests are supported") }
        var request = URLRequest(url: url, timeoutInterval: min(30, max(1, Double(options["timeout"]?.int ?? 20000) / 1000)))
        let method = (options["method"]?.string ?? "GET").uppercased()
        request.httpMethod = method == "HEADER" ? "HEAD" : method
        var headers = options["headers"]?.object?.compactMapValues(\.string) ?? [:]
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) { headers["User-Agent"] = "Mozilla/5.0" }
        for (field, value) in headers where !(field + value).contains(where: \.isNewline) { request.setValue(value, forHTTPHeaderField: field) }
        if method != "GET", method != "HEAD" {
            // `bodyBase64` carries binary request bodies (for example protobuf) that a string would corrupt.
            if let encoded = options["bodyBase64"]?.string { request.httpBody = Data(base64Encoded: encoded) ?? Data() }
            else if let body = options["body"]?.string { request.httpBody = Data(body.utf8) }
        }
        // `cookies: false`: only the request's own Cookie header goes, and nothing the answer sets is kept.
        if case .bool(false)? = options["cookies"] { request.httpShouldHandleCookies = false }
        let stopsRedirects = options["redirect"].map { if case .bool(false) = $0 { return true } else { return false } } == true
        return (request, stopsRedirects)
    }

    private static func answer(_ result: Reply, request: URLRequest, options: [String: JSONValue], cookies: HTTPCookieStorage? = nil) throws -> String {
        let url = request.url!
        let host = url.host ?? ""
        var answer: [String: Any] = ["url": (result.1?.url ?? url).absoluteString, "host": host]
        if let cookies {
            // The jar's live cookies for the answered address, or for the one the script asks about.
            let about = options["cookiesFor"]?.string.flatMap { try? WebAddress.resolve($0) } ?? result.1?.url ?? url
            var fields: [String: String] = [:]
            for cookie in cookies.cookies(for: about) ?? [] where !cookie.value.isEmpty && (cookie.expiresDate.map { $0 > Date() } ?? true) { fields[cookie.name] = cookie.value }
            answer["cookies"] = fields
        }
        if let error = result.2 {
            answer["code"] = 0; answer["content"] = ""; answer["failed"] = "Network request to \(host) failed: \(error.localizedDescription)"
        } else {
            let response = result.1 as? HTTPURLResponse
            let data = result.0 ?? Data()
            answer["code"] = response?.statusCode ?? 0
            var fields: [String: String] = [:]
            for (field, value) in response?.allHeaderFields ?? [:] { fields[String(describing: field).lowercased()] = String(describing: value) }
            answer["headers"] = fields
            if options["binary"].map({ if case .bool(true) = $0 { return true } else { return false } }) == true { answer["base64"] = data.base64EncodedString() }
            else { answer["content"] = text(data, encoding: options["encoding"]?.string ?? "utf-8") }
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    }

    /// Text in the requested encoding, including GBK/GB2312/GB18030 and Big5 used by Chinese sites.
    static func text(_ data: Data, encoding name: String) -> String {
        let label = name.lowercased()
        if label == "utf-8" || label == "utf8" || label.isEmpty { return String(decoding: data, as: UTF8.self) }
        let cf = CFStringConvertIANACharSetNameToEncoding(label as CFString)
        if cf != kCFStringEncodingInvalidId {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// WHATWG-style URL parts for the prelude's URL class.
enum ScriptURL {
    static func parse(_ json: String) throws -> String {
        let request = try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        let href = request["href"]?.string ?? ""
        let base = request["base"]?.string.flatMap { URL(string: $0) ?? $0.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) }
        func make(_ text: String) -> URL? { URL(string: text, relativeTo: base) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0, relativeTo: base) } }
        guard let url = make(href)?.absoluteURL, let scheme = url.scheme, base != nil || url.host != nil || scheme == "data" || scheme == "assets" else { throw ScriptHostError("Invalid URL: \(href)") }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        let hostname = components?.host ?? ""
        let port = components?.port.map(String.init) ?? ""
        let host = port.isEmpty ? hostname : hostname + ":" + port
        let path = components?.percentEncodedPath ?? ""
        let pathname = path.isEmpty && (scheme == "http" || scheme == "https") ? "/" : path
        let search = components?.percentEncodedQuery.map { $0.isEmpty ? "" : "?" + $0 } ?? ""
        let hash = components?.percentEncodedFragment.map { $0.isEmpty ? "" : "#" + $0 } ?? ""
        let credentials = (components?.percentEncodedUser ?? "").isEmpty ? "" : (components?.percentEncodedUser ?? "") + ((components?.percentEncodedPassword).map { ":" + $0 } ?? "") + "@"
        let normalized = hostname.isEmpty && scheme != "http" && scheme != "https" ? url.absoluteString : scheme + "://" + credentials + host + pathname + search + hash
        let parts: [String: String] = ["href": normalized, "protocol": scheme + ":", "username": components?.percentEncodedUser ?? "", "password": components?.percentEncodedPassword ?? "",
                                       "host": host, "hostname": hostname, "port": port, "pathname": pathname, "search": search, "hash": hash,
                                       "origin": hostname.isEmpty ? "null" : scheme + "://" + host]
        return String(decoding: try JSONSerialization.data(withJSONObject: parts), as: UTF8.self)
    }
}
