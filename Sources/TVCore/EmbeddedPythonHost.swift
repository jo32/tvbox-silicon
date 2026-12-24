#if os(iOS) || os(tvOS)
import Foundation

@_silgen_name("TVPythonRequest")
private func pythonRequest(_ resources: UnsafePointer<CChar>, _ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

/// Python sources on iOS and tvOS. One CPython embedded in the app (`ApplePython.c`) runs the same
/// `host.py` and `base/` as the Mac's sandboxed Python process. Each source keeps its own spider,
/// profile and media proxy; a spider answers one request at a time, and sources run side by side.
/// A cancelled or overdue request stops where the source waits on the host: an HTTP call through requests or
/// its own `time.sleep` (Runtime/PythonHost/cancellation.py). Other code runs to its end; the worker keeps the
/// execution slot until Python returns.
public actor EmbeddedPythonHost {
    public static let shared = EmbeddedPythonHost()
    /// Only builds that embedded `Scripts/build-apple-python.sh`'s output have Python.
    public static let available: Bool = {
        guard let frameworks = Bundle.main.privateFrameworksURL,
              Bundle.main.url(forResource: "host", withExtension: "py", subdirectory: "PythonHost") != nil else { return false }
        return FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Python.framework/Python").path)
    }()
    private let worker = SerializedPluginWorker(timeout: 150, maximumWaiting: 12, width: SearchWidths.width(.python), abandon: { resources, id in
        let json = "{\"command\":\"cancel\",\"request\":\"\(id)\"}"
        resources.withCString { resources in
            json.withCString { json in
                if let output = pythonRequest(resources, json) { free(output) }
            }
        }
    }) { resources, json in
        resources.withCString { resources in
            json.withCString { json in
                guard let output = pythonRequest(resources, json) else {
                    return .failure(TVError.unsupported("The Python runtime returned no response."))
                }
                defer { free(output) }
                return .success(String(cString: output))
            }
        }
    }

    /// Whether a source or music channel asked Python for something since the app started: Python runs then.
    private var used = false

    public func request(site: Site, scriptURL: URL, params: [String: String], http: HTTPClient, origin: URL) async throws -> [String: JSONValue] {
        guard Self.available, let resources = Bundle.main.resourcePath else {
            throw TVError.unsupported(L10n.text("This source requires a Python runtime, which is not available on this platform."))
        }
        used = true
        let data = try await PluginDownloads.shared.data(at: scriptURL, http: http)
        try PluginDownloads.refuseWebPageScript(data)
        // A private script's source goes to the host in the request, never to a file (PrivateScript).
        let opened = PrivateScript.header(of: data) == nil ? nil : try PrivateScript.open(String(decoding: data, as: UTF8.self))
        try Task.checkCancellation()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let profileKey = try Self.profileKey(site: site, scriptURL: scriptURL, origin: origin)
        let digest = PluginChecksum.sha256(data)
        // A changed script at the same address is a new session; its profile (spider cache) stays.
        let session = profileKey + "-" + digest
        // The script and session folder stay for this run, as a jar's do; clearing takes them at the next launch,
        // since the embedded interpreter can't restart.
        PreparedPlugins.shared.use(digest)
        let root = Self.storageRoot
        let script = root.appendingPathComponent("Scripts/" + digest + ".py")
        let job = root.appendingPathComponent("Sessions/" + session, isDirectory: true)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        if opened == nil, !FileManager.default.fileExists(atPath: script.path) { try data.write(to: script, options: .atomic) }
        var ext = ""
        if let value = try site.pluginExtension(origin: origin) { ext = try value.string ?? String(decoding: encoder.encode(value), as: UTF8.self) }
        // A legacy `py_` source's ext is the script itself; the host then reads `?extend=` from it.
        if site.api.hasPrefix("py_") { ext = "" }
        // Cloudflare's check: the app fetches for the spider once a site shows it (CloudflareRelay).
        let cloudflare = await CloudflareRelay.shared.settings()
        var input: [String: JSONValue] = [
            "session": .string(session), "script": .string(script.path), "cache": .string(job.path),
            "profile": .string(root.appendingPathComponent("Profiles/" + profileKey).path),
            // The drive sign-ins this source's subscription may read (`self.env`, `self.cloudDrive`), never the accounts file.
            "drives": DriveAccess.call?.payload ?? .object([:]),
            "api": .string(scriptURL.absoluteString), "key": .string(site.sourceKey), "ext": .string(ext),
            "params": .object(params.mapValues(JSONValue.string)), "proxy": EmbeddedNodeHost.systemProxy(),
            "timeoutSeconds": .number(140), "cloudflare": cloudflare,
        ]
        if let opened { input["source"] = .string(opened) }
        let json = String(decoding: try encoder.encode(input), as: UTF8.self)
        let kind = EmbeddedJarHost.kind(params)
        let started = ContinuousClock.now
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) python \(kind) begin")
        let response = try await worker.request(resources: resources, json: json, search: params["wd"] != nil)
        try Task.checkCancellation()
        let envelope = try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
        DriveAccess.call?.absorb(envelope)
        if let message = PluginFailure.message(envelope) {
            Diagnostics.shared.record(.error, "jar.request", "source=\(site.key) python \(kind) failed duration=\(started.duration(to: .now)) error=\(message)")
            throw TVError.unsupported(message)
        }
        guard let text = envelope["result"]?.string, !text.isEmpty else {
            throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
        }
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) python \(kind) complete duration=\(started.duration(to: .now)) bytes=\(text.utf8.count)")
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }

    /// Music uses the same bounded worker, request IDs and cooperative cancellation as spiders.
    func requestMusic(_ input: [String: JSONValue], search: Bool) async throws -> [String: JSONValue] {
        try await requestGeneric(input, search: search)
    }

    /// A comic spider (`ComicPythonHost`) too: it names its own session, profile and script,
    /// and its calls are the TVBox params a video spider answers.
    func requestManga(_ input: [String: JSONValue], search: Bool) async throws -> [String: JSONValue] {
        try await requestGeneric(input, search: search)
    }

    private func requestGeneric(_ input: [String: JSONValue], search: Bool) async throws -> [String: JSONValue] {
        guard Self.available, let resources = Bundle.main.resourcePath else {
            throw TVError.unsupported(L10n.text("This source requires a Python runtime, which is not available on this platform."))
        }
        used = true
        var input = input
        input["proxy"] = EmbeddedNodeHost.systemProxy()
        input["cloudflare"] = await CloudflareRelay.shared.settings()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(input), as: UTF8.self)
        let response = try await worker.request(resources: resources, json: json, search: search)
        try Task.checkCancellation()
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8))
    }

    /// What names a source's profile, and begins the name of its session in the host.
    static func profileKey(site: Site, scriptURL: URL, origin: URL) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let identity = Data((scriptURL.absoluteString + "\n" + site.key + "\n" + site.api + "\n" + origin.absoluteString).utf8) + (try encoder.encode(site.raw))
        return PluginChecksum.sha256(identity)
    }

    /// Closes every source with no request under way and nothing played through its proxy in the last five minutes
    /// (host.py `trim`); each one's next request opens it again, its profile kept. For an app that has left the screen
    /// (BackgroundMemory): each source keeps its spider, its modules and the last response its proxy sent (up to 512 MB)
    /// in the app's one interpreter while the app is suspended. Never starts Python.
    public func releaseIdle() async {
        guard used, let resources = Bundle.main.resourcePath,
              let response = try? await worker.immediate(resources: resources, json: #"{"command":"trim"}"#),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8)),
              case .number(let closed)? = envelope["result"], closed > 0 else { return }
        Diagnostics.shared.record(.info, "python", "closed \(Int(closed)) idle source(s) in the background")
    }

    /// Closes the source's spider when no request uses it, so that its next request opens it afresh and its script runs
    /// again from the top. For a script that keeps a local server of its own: iOS and tvOS take a suspended app's
    /// listening sockets, and the script goes on answering with the dead server's address (#5538). The profile (what the
    /// spider cached, its sign-ins) stays. True when a spider was closed.
    public func restart(site: Site, scriptURL: URL, origin: URL) async -> Bool {
        guard let profile = try? Self.profileKey(site: site, scriptURL: scriptURL, origin: origin) else { return false }
        return await restart(profile: profile)
    }

    func restart(profile: String) async -> Bool {
        guard Self.available, let resources = Bundle.main.resourcePath,
              let input = try? JSONEncoder().encode(["command": "restart", "profile": profile]),
              let response = try? await worker.immediate(resources: resources, json: String(decoding: input, as: UTF8.self)),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: Data(response.utf8)) else { return false }
        return envelope["result"] == .bool(true)
    }

    /// Scripts download again on demand, but profiles hold what spiders cache (sign-ins among it),
    /// so iOS keeps them out of purgeable Caches. tvOS only permits Caches.
    static let storageRoot: URL = {
        let manager = FileManager.default
        #if os(iOS)
        let root = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/EmbeddedPython", isDirectory: true)
        try? manager.createDirectory(at: root, withIntermediateDirectories: true)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        return root
        #else
        return manager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/EmbeddedPython", isDirectory: true)
        #endif
    }()
}
#endif
