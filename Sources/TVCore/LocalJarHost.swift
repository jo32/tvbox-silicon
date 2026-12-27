#if os(macOS)
import Foundation
import CryptoKit

/// Each source owns a bounded, reusable JVM session. Requests to a session are serialized.
public actor LocalJarHost {
    public static let shared = LocalJarHost()
    // Bundle resources are fixed for the process lifetime; views query these while rendering.
    public static let available: Bool = Bundle.main.resourceURL.map { FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("JavaHost/jre/bin/java").path) } ?? false
    public static let scriptAvailable: Bool = Bundle.main.resourceURL.map { FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("ScriptHost/node").path) } ?? false
    public static let pythonAvailable: Bool = Bundle.main.resourceURL.map { FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("PythonHost/python/bin/python3").path) } ?? false
    static func available(_ runtime: SourceRuntime) -> Bool {
        switch runtime {
        case .javascript: scriptAvailable
        case .python: pythonAvailable
        case .jar: available
        case .api, .unsupported: false
        }
    }
    private final class Entry {
        let task: Task<LocalJarProcess, Error>
        let sourceKey: String
        let catPawOpen: Bool
        let created = Date()
        /// The ports of the media proxy addresses a CatPawOpen bundle's plays answered.
        var proxyPorts: Set<Int> = []
        var ready = false
        var lastUse = Date()
        var active = 0
        init(_ task: Task<LocalJarProcess, Error>, sourceKey: String, catPawOpen: Bool) {
            self.task = task; self.sourceKey = sourceKey; self.catPawOpen = catPawOpen
        }
    }
    private var sessions: [String: Entry] = [:]

    init() {
        // A refreshed TV token is seeded when a JAR session starts; retire idle sessions so the next call picks it up.
        Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: QuarkTV.tokensChanged) {
                await LocalJarHost.shared.retireIdleSessions()
            }
        }
    }

    private func retireIdleSessions() {
        for (key, entry) in sessions where entry.active == 0 {
            // Never interrupt a session still serving media; it will pick up the token when it next starts.
            if let process = try? await entry.task.value, process.hasRecentMediaActivity { continue }
            sessions.removeValue(forKey: key)
            let retired = entry.task
            Task { if let process = try? await retired.value { process.stop() } }
        }
    }

    /// Snapshot only: do not wait for a still-starting process when ordering search.
    public func reusableSourceKeys() -> Set<String> {
        Set(sessions.values.filter { $0.ready && Date().timeIntervalSince($0.lastUse) < 300 }.map(\.sourceKey))
    }

    public func request(site: Site, jarURL: URL, params: [String: String], http: HTTPClient, scriptOrigin: URL? = nil, configurationOrigin: URL? = nil, progress: PluginPreparation? = nil) async throws -> [String: JSONValue] {
        let trace = String(UUID().uuidString.prefix(8))
        let started = ContinuousClock.now
        let context = "request=\(trace) source=\(site.key)"
        Diagnostics.shared.record(.info, "jar.request", "\(context) begin operation=\(params["ac"] ?? "home")")
        // A script origin selects the source's script runtime; without one this hosts a JAR.
        let runtime: SourceRuntime = scriptOrigin == nil ? .jar : site.runtime
        let script = runtime != .jar
        guard let resources = Bundle.main.resourceURL, Self.available(runtime) else {
            Diagnostics.shared.record(.error, "jar.runtime", "\(context) runtime unavailable")
            throw TVError.unsupported(L10n.text("The local JAR runtime is not installed."))
        }
        let pluginData: Data?
        let pluginMD5: String?
        if script { pluginData = nil; pluginMD5 = nil }
        else {
            let plugin = try await PluginDownloads.shared.plugin(at: jarURL, http: http) { stage, received, expected in
                progress?.report(stage, received: received, expected: expected)
            }
            pluginData = plugin.data; pluginMD5 = plugin.md5
            try Task.checkCancellation()
            progress?.report(.verifying)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let configuration = try encoder.encode(site.raw)
        // A CatPawOpen bundle serves all its sources from one process, so each request names its source.
        let catPawOpen = site.raw["catPawOpen"]?.string
        var params = params
        if let catPawOpen { params["catPawOpen"] = catPawOpen }
        let identity = catPawOpen != nil ? Data((jarURL.absoluteString + "\n" + (scriptOrigin?.absoluteString ?? "")).utf8)
            : Data((jarURL.absoluteString + "\n" + site.key + "\n" + site.api + "\n" + ((scriptOrigin ?? configurationOrigin)?.absoluteString ?? "")).utf8) + configuration
        let profileKey = PluginChecksum.sha256(identity)
        let key = profileKey + (pluginMD5.map { "-" + $0 } ?? "")
        // Evict only idle sources. An in-flight request must not be killed by navigation elsewhere.
        for (other, entry) in sessions.sorted(by: { $0.value.lastUse < $1.value.lastUse }) where other != key && entry.active == 0 {
            if let process = try? await entry.task.value, process.hasRecentMediaActivity { continue }
            if sessions.count >= 3 || Date().timeIntervalSince(entry.lastUse) > 300 {
                sessions.removeValue(forKey: other)
                let retired = entry.task
                Task { if let process = try? await retired.value { process.stop() } }
            }
        }
        if let existing = sessions[key], existing.active == 0,
           let process = try? await existing.task.value, !process.isRunning { sessions.removeValue(forKey: key) }
        let entry: Entry
        if let existing = sessions[key] { entry = existing }
        else {
            let task = Task {
                let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/JarHost", isDirectory: true)
                let job = root.appendingPathComponent("Sessions/" + UUID().uuidString, isDirectory: true)
                // Marked before the folder exists, so clearing the plugin cache never takes a starting session's.
                JarHostSessions.started(job)
                try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
                // Node looks for the nearest package.json above a script, up to the home folder, which
                // the sandbox cuts off: a package.json there failed every script with "operation not
                // permitted". An empty one here ends the search inside the cache (it sets no module type).
                let packageFile = root.appendingPathComponent("package.json")
                if !FileManager.default.fileExists(atPath: packageFile.path) { try? Data("{}\n".utf8).write(to: packageFile) }
                do {
                    Diagnostics.shared.record(.info, "jar.download", "\(context) downloading host=\(jarURL.host ?? "local")")
                    let data: Data
                    if let pluginData { data = pluginData }
                    else { data = try await PluginDownloads.shared.data(at: jarURL, http: http) }
                    if runtime == .python { try PluginDownloads.refuseWebPageScript(data) }
                    if runtime == .jar { try EmbeddedJarHost.refuseNonArchive(data) }
                    // A private script runs from a session file that its host deletes as it reads it (PrivateScript).
                    let sealed = script && catPawOpen == nil && PrivateScript.header(of: data) != nil
                    let contents = sealed ? Data(try PrivateScript.open(String(decoding: data, as: UTF8.self)).utf8) : data
                    Diagnostics.shared.record(.info, "jar.download", "\(context) downloaded bytes=\(data.count)")
                    try Task.checkCancellation()
                    let jar = job.appendingPathComponent(runtime == .python ? "plugin.py" : runtime == .javascript ? "plugin.js" : "plugin.jar")
                    try contents.write(to: jar)
                    var ext: String
                    if let value = try site.pluginExtension(origin: scriptOrigin ?? configurationOrigin) { ext = try value.string ?? String(data: encoder.encode(value), encoding: .utf8) ?? "" } else { ext = "" }
                    // JavaScript ext names a rule script. Python ext is the spider's own string, except that a
                    // legacy `py_` source's ext is the script itself; the host then reads `?extend=` from it.
                    if runtime == .python, site.api.hasPrefix("py_") { ext = "" }
                    if runtime == .javascript, let scriptOrigin, !ext.isEmpty, !ext.hasPrefix("{") { ext = (try? WebAddress.resolve(ext, relativeTo: scriptOrigin).absoluteString) ?? ext }
                    var input: [String: Any] = ["script": jar.path, "jar": jar.path, "cache": job.path, "conversionCache": root.appendingPathComponent("Converted", isDirectory: true).path, "profile": root.appendingPathComponent("Profiles/" + profileKey).path, "api": script ? jarURL.absoluteString : site.api, "key": site.sourceKey, "ext": ext, "subscription": configurationOrigin?.absoluteString ?? "", "catPawOpen": catPawOpen != nil]
                    // JAR sources and CatPaw bundles keep taking the saved sign-ins from the file, as they always have.
                    // Python and JavaScript sources get only those their subscription may read (`DriveAccess`).
                    let sharesAccounts = runtime == .jar || catPawOpen != nil
                    if sharesAccounts {
                        input["cloudAccounts"] = CloudDriveAccounts.pluginFileURL.path
                        // If a granted plugin refreshed its TV token itself, adopt it before handing out this session's
                        // copy; the partner rotates refresh_token, so two stale copies would sign the device out.
                        let tvBox = root.appendingPathComponent("Profiles/" + profileKey).appendingPathComponent("external/TVBox")
                        for (service, name) in [(QuarkTV.Service.uc, "uc_token.txt"), (.quark, "quark_token.txt")] {
                            if let text = try? String(contentsOf: tvBox.appendingPathComponent(name), encoding: .utf8) {
                                _ = QuarkTV.adoptOAuthJSON(service, text)
                            }
                        }
                        // Only the TV tokens this subscription was explicitly allowed to receive.
                        if let origin = scriptOrigin ?? configurationOrigin,
                           case .object(let values) = await DriveAccess.shared.begin(config: origin).payload {
                            let granted = values.compactMapValues { if case .string(let text) = $0 { text } else { nil } }
                                .filter { $0.key == "uc_tv_token" || $0.key == "quark_tv_token" }
                            if !granted.isEmpty { input["tvTokens"] = granted }
                        }
                    }
                    // The starting call's sign-ins, for a spider that reads them in init().
                    else { input["drives"] = DriveAccess.call?.values ?? [:] }
                    if sealed { input["scriptEphemeral"] = true }
                    if catPawOpen != nil, let settings = await PluginDownloads.shared.settings(beside: jarURL, http: http) {
                        let file = job.appendingPathComponent("index.config.js")
                        try settings.write(to: file)
                        input["settings"] = file.path
                    }
                    // Cloudflare's check: the app fetches for the spider once a site shows it (CloudflareRelay).
                    if runtime == .python, case .object(let relay) = await CloudflareRelay.shared.settings(),
                       let port = relay["port"]?.int, let token = relay["token"]?.string {
                        input["cloudflare"] = ["port": port, "token": token]
                    }
                    let request = job.appendingPathComponent("request.json")
                    try JSONSerialization.data(withJSONObject: input).write(to: request)
                    let host = resources.appendingPathComponent(runtime == .python ? "PythonHost" : script ? "ScriptHost" : "JavaHost")
                    return try LocalJarProcess(host: host, job: job, request: request, cacheRoot: root, profile: root.appendingPathComponent("Profiles/" + profileKey), context: "source=\(site.key) session=\(job.lastPathComponent)", runtime: runtime, accounts: sharesAccounts, concurrent: catPawOpen != nil)
                } catch { try? FileManager.default.removeItem(at: job); JarHostSessions.ended(job); throw error }
            }
            entry = Entry(task, sourceKey: site.key, catPawOpen: catPawOpen != nil); sessions[key] = entry
        }
        entry.active += 1; entry.lastUse = Date()
        defer { entry.active -= 1; entry.lastUse = Date() }
        do {
            let process = try await entry.task.value
            progress?.report(entry.ready ? .loading : .preparing)
            let monitor = progress?.observe(process.preparationURL)
            defer { monitor?.cancel() }
            try Task.checkCancellation()
            var envelope = try await process.request(params, trace: trace, drives: DriveAccess.call?.payload)
            DriveAccess.call?.absorb(envelope)
            entry.ready = true
            // NewCz's upstream cookie challenge is intermittent. Retry at most once,
            // retaining the cookie/profile instead of starting another empty process.
            if site.api == "csp_NewCzGuard", envelope["errorCode"]?.string == "source_http", envelope["status"]?.int == 403 {
                Diagnostics.shared.record(.warning, "jar.retry", "\(context) HTTP 403 retry=1")
                try await Task.sleep(for: .milliseconds(300))
                envelope = try await process.request(params, trace: trace, drives: DriveAccess.call?.payload)
            }
            try Task.checkCancellation()
            if let error = Self.errorMessage(envelope) { throw TVError.unsupported(error) }
            guard let text = envelope["result"]?.string, !text.isEmpty, let payload = text.data(using: .utf8) else {
                throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
            }
            let result = try JSONDecoder().decode([String: JSONValue].self, from: payload)
            if entry.catPawOpen, params["play"] != nil, let port = result["url"]?.string.flatMap(URL.init(string:)).flatMap({ CatPawOpen.isMediaProxy($0) ? $0.port : nil }) {
                entry.proxyPorts.insert(port)
            }
            Diagnostics.shared.record(.info, "jar.request", "\(context) complete duration=\(started.duration(to: .now)) bytes=\(payload.count)")
            return result
        } catch {
            Diagnostics.shared.record(error is CancellationError ? .info : .error, "jar.request", "\(context) failed duration=\(started.duration(to: .now)) error=\(error.localizedDescription)")
            if sessions[key] === entry {
                if let process = try? await entry.task.value {
                    if !process.isRunning { sessions.removeValue(forKey: key) }
                } else { sessions.removeValue(forKey: key) }
            }
            throw error
        }
    }

    /// Stops the CatPawOpen bundle behind a media proxy address when it has run for `age` or longer, so that its next
    /// call starts it afresh without the drive links it kept (`CatPawOpen.forgetLinks`). True when it was stopped.
    public func restartCatPawOpen(behind url: URL, olderThan age: TimeInterval) -> Bool {
        guard let port = url.port,
              let found = sessions.first(where: { $0.value.catPawOpen && $0.value.proxyPorts.contains(port) }),
              found.value.active == 0, Date().timeIntervalSince(found.value.created) >= age else { return false }
        sessions.removeValue(forKey: found.key)
        let retired = found.value.task
        Task { if let process = try? await retired.value { process.stop() } }
        return true
    }

    /// Stops a Python or JavaScript source's idle process, so that its next call starts it afresh: its subscription was
    /// just allowed a drive sign-in that its spider may have looked for in init() (`DriveAccess`).
    public func close(sourceKey: String) {
        for (key, entry) in sessions where entry.sourceKey == sourceKey && !entry.catPawOpen && entry.active == 0 {
            sessions.removeValue(forKey: key)
            let retired = entry.task
            Task { if let process = try? await retired.value { process.stop() } }
        }
    }

    public func reloadCloudAccounts() async {
        let old = sessions.values.map(\.task)
        sessions.removeAll()
        for task in old { if let process = try? await task.value { process.stop() } }
    }

    static func errorMessage(_ envelope: [String: JSONValue], language: String? = nil) -> String? {
        PluginFailure.message(envelope, language: language)
    }
}

/// The serial queue owns the process's input and lifetime; atomic response files avoid pipe buffering/deadlock.
final class LocalJarProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe.toPluginHost()
    private let queue = DispatchQueue(label: "tvbox.jar-session")
    private let job: URL
    private let output = Pipe()
    private let context: String
    private let capturedOutput: DiagnosticOutput
    private var timer: DispatchSourceTimer?
    private var lastUse = Date()
    /// When the host last answered a call: a timed-out call stops a host only if nothing else came back meanwhile.
    private var lastAnswer = Date.distantPast
    /// The host answers several calls at once (a CatPawOpen bundle), so one slow call does not mean it is stuck.
    private let concurrent: Bool
    private let timeout: TimeInterval
    private let startupTimeout: TimeInterval
    var isRunning: Bool { process.isRunning }
    var preparationURL: URL { job.appendingPathComponent("preparation-progress.json") }
    var hasRecentMediaActivity: Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: job.appendingPathComponent("proxy-active").path),
              let date = attributes[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(date) < 300
    }
    /// The host's proxy is answering a request right now (`proxy-serving`, written by `host.py` while a
    /// request is under way): retiring the process would cut that answer and kill the port its covers
    /// and pages were handed out on.
    var isServingProxy: Bool {
        FileManager.default.fileExists(atPath: job.appendingPathComponent("proxy-serving").path)
    }

    init(host: URL, job: URL, request: URL, cacheRoot: URL, profile: URL, context: String, timeout: TimeInterval = 60, runtime: SourceRuntime = .jar, accounts: Bool = true, concurrent: Bool = false) throws {
        self.job = job; self.context = context; self.timeout = timeout; self.concurrent = concurrent
        self.startupTimeout = runtime == .jar ? max(timeout, 180) : timeout
        let capturedOutput = DiagnosticOutput(context: context)
        self.capturedOutput = capturedOutput
        process.executableURL = host.appendingPathComponent("jre/bin/java")
        process.arguments = ["--add-opens", "java.base/java.lang=ALL-UNNAMED", "--add-opens", "java.base/sun.net.www.protocol.jar=ALL-UNNAMED", "-Dorg.slf4j.simpleLogger.defaultLogLevel=error", "-cp", host.appendingPathComponent("host.jar").path + ":" + host.appendingPathComponent("lib/*").path, "tvbox.runtime.NativeProbe", "--serve", request.path]
        if runtime == .javascript {
            process.executableURL = host.appendingPathComponent("node")
            process.arguments = ["--no-warnings", "--experimental-vm-modules", host.appendingPathComponent("host.mjs").path, "--serve", request.path]
        } else if runtime == .python {
            // -I ignores user site-packages and PYTHON* variables; -B keeps the signed bundle unmodified.
            process.executableURL = host.appendingPathComponent("python/bin/python3")
            process.arguments = ["-I", "-B", "-u", host.appendingPathComponent("host.py").path, "--serve", request.path]
        }
        // Keep every runtime's temp files inside this session (the only writable area under the
        // sandbox); Java's tmpdir is a JVM property rather than an env var.
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = job.path
        process.environment = environment
        if runtime == .jar { process.arguments?.insert("-Djava.io.tmpdir=\(job.path)", at: 0) }
        // Confine the child to the kernel Seatbelt sandbox (no-op on fallback). macOS only.
        if let executable = process.executableURL {
            let confined = SpiderSandbox.wrap(executable: executable, arguments: process.arguments ?? [], host: host, cacheRoot: cacheRoot, job: job, profile: profile, accounts: accounts)
            process.executableURL = confined.executable
            process.arguments = confined.arguments
        }
        process.currentDirectoryURL = job
        process.standardInput = input; process.standardOutput = output; process.standardError = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            capturedOutput.accept(data, end: data.isEmpty)
            if data.isEmpty { handle.readabilityHandler = nil }
        }
        process.terminationHandler = { process in
            PluginChildren.shared.ended(process.processIdentifier)
            Diagnostics.shared.record(process.terminationStatus == 0 ? .info : .warning, "jar.process", "\(context) exited status=\(process.terminationStatus) reason=\(process.terminationReason.rawValue)")
        }
        do { try process.run() }
        catch { output.fileHandleForReading.readabilityHandler = nil; throw error }
        PluginChildren.shared.started(process)
        Diagnostics.shared.record(.info, "jar.process", "\(context) started pid=\(process.processIdentifier)")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 60, repeating: 60)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isServingProxy, !self.hasRecentMediaActivity, Date().timeIntervalSince(self.lastUse) > 300 else { return }
            self.shutdown()
        }
        self.timer = timer; timer.resume()
    }

    /// `drives`: the sign-ins the source's subscription may read through `ENV` (`DriveAccess`).
    func request(_ params: [String: String], trace: String, drives: JSONValue? = nil, cancelled: (@Sendable () -> Bool)? = nil) async throws -> [String: JSONValue] {
        if concurrent { return try await requestAlongside(params, trace: trace, drives: drives) }
        // A script source's host answers one call at a time: each call waits its turn on the queue, so that its timeout
        // counts only its own answer.
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                // A cancelled queued music call must leave the running session alone.
                if cancelled?() == true { continuation.resume(throwing: CancellationError()); return }
                self.lastUse = Date()
                defer {
                    self.lastUse = Date()
                }
                do {
                    let ready = try self.waitFor(self.job.appendingPathComponent("ready.json"), deadline: Date().addingTimeInterval(self.startupTimeout), cancelled: cancelled)
                    if ready["error"] != nil { continuation.resume(returning: ready); self.shutdown(); return }
                    let response = try self.send(params, trace: trace, drives: drives)
                    let value = try self.waitFor(response, deadline: Date().addingTimeInterval(self.timeout), cancelled: cancelled)
                    try? FileManager.default.removeItem(at: response)
                    continuation.resume(returning: value)
                } catch {
                    self.shutdown(); continuation.resume(throwing: error)
                }
            }
        }
    }

    /// A CatPawOpen bundle answers many of its sources at once (Global Search's Node lane, `SearchWidths`): its calls go
    /// out as they come and are awaited side by side. Waiting on the queue kept a whole bundle's search to one source at
    /// a time: 90 sources took two minutes.
    private func requestAlongside(_ params: [String: String], trace: String, drives: JSONValue?) async throws -> [String: JSONValue] {
        let began = Date()
        queue.sync { lastUse = began }
        defer { queue.sync { lastUse = Date() } }
        do {
            let ready = try await answer(at: job.appendingPathComponent("ready.json"), deadline: began.addingTimeInterval(startupTimeout))
            if ready["error"] != nil { await shutDown(); return ready }
            let response = try queue.sync { try send(params, trace: trace, drives: drives) }
            let value = try await answer(at: response, deadline: Date().addingTimeInterval(timeout))
            try? FileManager.default.removeItem(at: response)
            queue.sync { lastAnswer = Date() }
            return value
        } catch is CancellationError {
            // The bundle finishes the call and nobody reads its answer; it goes on serving the others.
            throw CancellationError()
        } catch {
            // A bundle that answered nothing else since this call began is stuck (or gone): stop it, so the next call
            // starts it afresh. One still answering its other calls is only waiting on this source's slow site, and
            // stopping it would fail every search it is running.
            if !process.isRunning || queue.sync(execute: { lastAnswer < began }) { await shutDown() }
            throw error
        }
    }

    /// Writes one command to the host (on the queue); the file its answer will be.
    private func send(_ params: [String: String], trace: String, drives: JSONValue?) throws -> URL {
        let id = UUID().uuidString
        Diagnostics.shared.record(.info, "jar.command", "\(context) request=\(trace) command=\(id)")
        let given = drives.flatMap { try? JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? [String: Any]()
        let command: [String: Any] = ["id": id, "params": params, "drives": given]
        var data = try JSONSerialization.data(withJSONObject: command); data.append(0x0A)
        do { try input.fileHandleForWriting.write(contentsOf: data) }
        catch { throw TVError.unsupported(L10n.text("The plugin stopped unexpectedly. Retry this source.")) }
        return job.appendingPathComponent("responses/" + id + ".json")
    }

    private func shutDown() async {
        await withCheckedContinuation { continuation in queue.async { self.shutdown(); continuation.resume() } }
    }

    private func waitFor(_ url: URL, deadline: Date, cancelled: (@Sendable () -> Bool)?) throws -> [String: JSONValue] {
        while Date() < deadline {
            if cancelled?() == true { throw CancellationError() }
            if let value = try arrived(url) { return value }
            usleep(50_000)
        }
        throw timedOut(url)
    }

    private func answer(at url: URL, deadline: Date) async throws -> [String: JSONValue] {
        while Date() < deadline {
            if let value = try arrived(url) { return value }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw timedOut(url)
    }

    private func arrived(_ url: URL) throws -> [String: JSONValue]? {
        if FileManager.default.fileExists(atPath: url.path) { return try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url)) }
        guard process.isRunning else { throw TVError.unsupported(L10n.text("The plugin stopped unexpectedly. Retry this source.")) }
        return nil
    }

    private func timedOut(_ url: URL) -> Error {
        let startup = url.lastPathComponent == "ready.json"
        Diagnostics.shared.record(.error, "jar.timeout", "\(context) timeout seconds=\(startup ? startupTimeout : timeout) stage=\(startup ? "startup" : "response")")
        if startup { return TVError.unsupported(L10n.text("The plugin took too long to initialize. Retry or choose another source.")) }
        return TVError.unsupported(L10n.text("The plugin request timed out after 60 seconds. Retry or choose another source."))
    }
    func stop() { queue.async { self.shutdown() } }
    private func shutdown() {
        timer?.cancel(); timer = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            for _ in 0..<10 where process.isRunning { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        output.fileHandleForReading.readabilityHandler = nil
        capturedOutput.accept(Data(), end: true)
        try? output.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? FileManager.default.removeItem(at: job)
        JarHostSessions.ended(job)
    }
    deinit {
        timer?.cancel()
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        // Its folder is a leftover from here on: the plugin cache may clear it.
        JarHostSessions.ended(job)
        output.fileHandleForReading.readabilityHandler = nil
        capturedOutput.accept(Data(), end: true)
        try? output.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }
}

/// The session folders of plugin processes that are starting or running (`LocalJarHost`); every other folder under
/// JarHost/Sessions was left behind when the app quit or a process went away without its shutdown, and `PluginCache`
/// clears those. Plugin profiles (Profiles) and prepared classes (Converted) are not sessions and are never touched.
enum JarHostSessions {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: Set<String> = []

    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/JarHost/Sessions", isDirectory: true)
    }

    static func started(_ job: URL) { lock.withLock { _ = live.insert(job.standardizedFileURL.path) } }
    static func ended(_ job: URL) { lock.withLock { _ = live.remove(job.standardizedFileURL.path) } }

    /// The session folders no starting or running process owns.
    static func leftovers(in root: URL = root) -> [URL] {
        lock.withLock { unowned(in: root) }
    }

    /// Deletes the leftovers; holds the lock throughout, so a session starting meanwhile waits and keeps its folder.
    static func removeLeftovers(in root: URL = root) {
        lock.withLock { for folder in unowned(in: root) { try? FileManager.default.removeItem(at: folder) } }
    }

    private static func unowned(in root: URL) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { !live.contains($0.standardizedFileURL.path) }
    }
}
#endif
