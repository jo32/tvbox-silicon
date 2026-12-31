#if os(iOS) || os(tvOS)
import CFNetwork
import Foundation

/// CatPawOpen (猫源) sources on iPhone, iPad and Apple TV. The app embeds nodejs-mobile (`Scripts/fetch-node-mobile.sh`)
/// and starts it once, the first time such a source is used: Node can't start twice in a process. It runs
/// `NodeHost/main.mjs`, the iOS twin of the Mac host's CatPawOpen mode, which starts each bundle once and
/// answers on a loopback port with a per-launch token.
public actor EmbeddedNodeHost {
    public static let shared = EmbeddedNodeHost()
    /// Only builds that embedded `Scripts/fetch-node-mobile.sh`'s output have Node.
    public static let available: Bool = {
        guard let frameworks = Bundle.main.privateFrameworksURL,
              Bundle.main.url(forResource: "main", withExtension: "mjs", subdirectory: "NodeHost") != nil else { return false }
        return FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("NodeMobile.framework/NodeMobile").path)
    }()
    private struct Control: Decodable { var port: Int?; var token: String?; var error: String? }
    private var control: Task<Control, Error>?
    private var relistening: Task<Control, Error>?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 150
        // Every call goes to the one loopback host. The default six connections per host would queue Global Search's
        // Node lane (`SearchWidths`, up to 30 wide) together with the page's own detail or play calls.
        configuration.httpMaximumConnectionsPerHost = SearchWidths.maximum + 4
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()
    // Completion and cancellation must remain reachable when every data connection is occupied.
    private let sourceControlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    public func request(site: Site, bundleURL: URL, params: [String: String], http: HTTPClient, origin: URL) async throws -> [String: JSONValue] {
        guard Self.available else {
            throw TVError.unsupported(L10n.text("This device can't run CatPawOpen sources."))
        }
        async let settings = PluginDownloads.shared.settings(beside: bundleURL, http: http)
        let (data, md5) = try await PluginDownloads.shared.plugin(at: bundleURL, http: http)
        let settingsData = await settings
        try Task.checkCancellation()
        // Each address runs its own copy and settings: Node keeps a started bundle for the app's lifetime.
        let key = PluginChecksum.sha256(Data((bundleURL.absoluteString + "\n" + origin.absoluteString).utf8))
        let root = Self.storageRoot
        PreparedPlugins.shared.use(key)
        let bundle = root.appendingPathComponent("Bundles/" + key + "-" + md5 + ".js")
        try FileManager.default.createDirectory(at: bundle.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: bundle.path) { try data.write(to: bundle, options: .atomic) }
        var settingsPath = ""
        if let settingsData {
            let file = root.appendingPathComponent("Bundles/" + key + "-" + PluginChecksum.sha256(settingsData) + ".config.js")
            if !FileManager.default.fileExists(atPath: file.path) { try settingsData.write(to: file, options: .atomic) }
            settingsPath = file.path
        }
        var params = params
        if let path = site.raw["catPawOpen"]?.string { params["catPawOpen"] = path }
        let operationID = UUID().uuidString
        let input: [String: JSONValue] = [
            "operationId": .string(operationID),
            "bundle": .string(bundle.path), "api": .string(bundleURL.absoluteString),
            // Empty when the app couldn't have them: Node then asks for them itself.
            "settings": .string(settingsPath),
            "profile": .string(root.appendingPathComponent("Profiles/" + key).path),
            // Saved Quark/UC/Baidu sign-ins, which bundles with a config center take as their own.
            "cloudAccounts": .string(LentSubscriptions.shared.contains(origin) ? "" : CloudDriveAccounts.pluginFileURL.path),
            "proxy": Self.systemProxy(), "params": .object(params.mapValues(JSONValue.string)),
            // The drive sign-ins this source's subscription may read through `ENV` (worker.mjs).
            "drives": DriveAccess.call?.payload ?? .object([:]),
        ]
        let body = try JSONEncoder().encode(input)
        let kind = EmbeddedJarHost.kind(params)
        let started = ContinuousClock.now
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) node \(kind) begin")
        let control = try await self.start()
        let envelope: [String: JSONValue]
        do {
            let answer = try await sendSource(body, to: control, operationID: operationID)
            envelope = try JSONDecoder().decode([String: JSONValue].self, from: answer)
            DriveAccess.call?.absorb(envelope)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            Diagnostics.shared.record(.error, "jar.request", "source=\(site.key) node \(kind) failed duration=\(started.duration(to: .now)) error=\(error.localizedDescription)")
            throw error
        }
        if let message = PluginFailure.message(envelope) {
            Diagnostics.shared.record(.error, "jar.request", "source=\(site.key) node \(kind) failed duration=\(started.duration(to: .now)) error=\(message)")
            throw TVError.unsupported(message)
        }
        guard let text = envelope["result"]?.string, !text.isEmpty else {
            throw TVError.unsupported(L10n.text("The plugin returned no content. Try another source."))
        }
        Diagnostics.shared.record(.info, "jar.request", "source=\(site.key) node \(kind) complete duration=\(started.duration(to: .now)) bytes=\(text.utf8.count)")
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }

    #if os(tvOS)
    /// The host checks both the active worker's profile and its current port before opening a phone session.
    public func openPanel(client: CatalogClient, page: URL, host: String, id: UUID) async throws -> URL {
        let bundle = try client.site.scriptURL(origin: client.origin)
        let key = PluginChecksum.sha256(Data((bundle.absoluteString + "\n" + client.origin.absoluteString).utf8))
        let body = try JSONEncoder().encode([
            "openPanel": id.uuidString, "page": page.absoluteString, "host": host,
            "profile": Self.storageRoot.appendingPathComponent("Profiles/" + key).path
        ])
        let answer = try await send(body, to: start(), controlOnly: true)
        guard let address = try JSONDecoder().decode([String: JSONValue].self, from: answer)["result"]?.string,
              let url = URL(string: address) else { throw URLError(.cannotConnectToHost) }
        return url
    }

    public func closePanel(id: UUID) async {
        guard let current = try? await control?.value,
              let body = try? JSONEncoder().encode(["closePanel": id.uuidString]) else { return }
        _ = try? await send(body, to: current, controlOnly: true)
    }
    #endif

    /// A bundle's media proxy address at the port the bundle listens on now. iOS takes back a suspended app's listening
    /// sockets and Node then listens again on new ports, so an episode that was playing when the screen went off can't
    /// reach its address any more (#485). Nil when the address is still current, or Node can't say.
    public func relocate(_ url: URL) async -> URL? {
        guard Self.available, let control = try? await start(),
              let body = try? JSONEncoder().encode(["relocate": url.absoluteString]) else { return nil }
        let answer: Data
        do { answer = try await send(body, to: control) }
        catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            guard let fresh = try? await relisten(after: control), let data = try? await send(body, to: fresh) else { return nil }
            answer = data
        } catch { return nil }
        guard let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: answer),
              let address = envelope["result"]?.string, let moved = URL(string: address), moved.port != url.port else { return nil }
        Diagnostics.shared.record(.info, "node.start", "media proxy moved from port \(url.port ?? 0) to \(moved.port ?? 0)")
        return moved
    }

    /// Ends the bundle behind a media proxy address when it has run for `age` or longer, so that its next call starts it
    /// afresh without the drive links it kept (`CatPawOpen.forgetLinks`). True when it was ended.
    public func restart(behind url: URL, olderThan age: TimeInterval) async -> Bool {
        guard Self.available, let control = try? await start(),
              let body = try? JSONEncoder().encode(["restartBehind": JSONValue.string(url.absoluteString), "olderThan": .number(age * 1000)]),
              let answer = try? await send(body, to: control),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: answer) else { return false }
        return envelope["result"] == .bool(true)
    }

    /// Ends every bundle with no call under way and nothing playing through its server (main.mjs `trimIdle`); each one's
    /// next call starts it again. For an app that has left the screen (BackgroundMemory): each bundle's worker keeps a
    /// heap of its own while the app is suspended. Never starts Node.
    public func releaseIdle() async {
        guard let control, let current = try? await control.value, current.port != nil,
              let body = try? JSONEncoder().encode(["trim": true]),
              let answer = try? await send(body, to: current, controlOnly: true),
              let envelope = try? JSONDecoder().decode([String: JSONValue].self, from: answer),
              case .number(let ended)? = envelope["result"], ended > 0 else { return }
        Diagnostics.shared.record(.info, "node.start", "ended \(Int(ended)) idle bundle(s) in the background")
    }

    private func send(_ body: Data, to control: Control, controlOnly: Bool = false) async throws -> Data {
        guard let port = control.port, let token = control.token else {
            throw TVError.unsupported(control.error ?? L10n.text("The CatPawOpen runtime stopped. Quit and reopen the app to use these sources."))
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/call")!, timeoutInterval: controlOnly ? 5 : 150)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "x-yingxia-token")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = body
        return try await BoundedHTTPData.load(request, session: controlOnly ? sourceControlSession : session, maximumBytes: 256_000_000).0
    }

    /// A cancelled URLSession task closes its socket before Node necessarily exits its handler. Retain the caller
    /// until Node acknowledges every handler's actual completion. Detached cleanup doesn't inherit cancellation.
    private func sendSource(_ body: Data, to control: Control, operationID: String) async throws -> Data {
        try Task.checkCancellation()
        // A failed Node launch cannot have accepted an operation.
        guard control.port != nil, control.token != nil else { return try await send(body, to: control) }
        return try await withTaskCancellationHandler {
            do {
                let answer: Data
                do { answer = try await send(body, to: control) }
                catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
                    try Task.checkCancellation()
                    // iOS takes back a suspended app's listening sockets. Reuse the ID: a POST already accepted by
                    // Node must not run a second time when its HTTP response was lost.
                    answer = try await send(body, to: try await relisten(after: control))
                }
                await Task.detached { await self.waitForSourceCompletion(operationID, control: control, cancel: false) }.value
                try Task.checkCancellation()
                return answer
            } catch {
                await Task.detached { await self.waitForSourceCompletion(operationID, control: control, cancel: true) }.value
                throw error
            }
        } onCancel: {
            // Node hears the cancel at once; the caller's own `catch` above waits for the handler to settle. This waited
            // too, so every cancelled call had two waiters asking Node, each to the 15 s limit.
            Task.detached { await self.cancelSource(operationID, control: control) }
        }
    }

    /// Tells Node to cancel the operation, without waiting for its handler.
    private func cancelSource(_ id: String, control: Control) async {
        guard let body = try? JSONEncoder().encode(["sourceOperation": "cancel", "operationId": id]) else { return }
        _ = try? await send(body, to: control, controlOnly: true)
    }

    private func waitForSourceCompletion(_ id: String, control: Control, cancel: Bool) async {
        let input = ["sourceOperation": cancel ? "cancel" : "status", "operationId": id]
        guard var body = try? JSONEncoder().encode(input) else { return }
        var current = control
        // Node keeps its own lease on the worker until the handler settles or the worker exits. A handler that never
        // settles, or a worker stuck in source code, must not hold the caller (and a cancelled search) forever.
        let deadline = ContinuousClock.now + .seconds(15)
        // An answered call's page waits for this, so it asks every 100 ms. A cancelled one is waited on only by its search's
        // bookkeeping, and bundle code can't be stopped: leaving a search with 11 CatPaw calls under way asked Node about
        // 200 times a second for 15 s, over a quarter of a core after the viewer had left. Its asks back off to once a second.
        var pause = Duration.milliseconds(100)
        while true {
            do {
                let answer = try await send(body, to: current, controlOnly: true)
                let envelope = try JSONDecoder().decode([String: JSONValue].self, from: answer)
                if envelope["completed"] == .bool(true) { return }
                if envelope["known"] == .bool(false),
                   let fence = try? JSONEncoder().encode(["sourceOperation": "cancel", "operationId": id]) {
                    // Completed IDs have a finite retention window. If a status poll misses it, establish a
                    // cancellation fence before accepting that no operation remains.
                    body = fence
                }
            } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
                if let fresh = try? await relisten(after: current), fresh.port != nil { current = fresh }
            } catch {
                // A transport failure says nothing about a still-running worker. Keep the caller's lease.
            }
            // launch() writes this error only after node_start returns. A stopped runtime cannot retain work.
            let file = Self.storageRoot.appendingPathComponent("control.json")
            if let data = try? Data(contentsOf: file),
               let stopped = try? JSONDecoder().decode(Control.self, from: data), stopped.error != nil { return }
            if ContinuousClock.now >= deadline {
                Diagnostics.shared.record(.warning, "jar.request", "node operation \(id) still running after 15 s; not waiting longer")
                return
            }
            try? await Task.sleep(for: pause)
            if cancel { pause = min(pause * 2, .seconds(1)) }
        }
    }

    /// Starts Node at most once; a failed start stays failed until the app relaunches.
    private func start() async throws -> Control {
        if let control { return try await control.value }
        let task = Task.detached { try await Self.launch() }
        control = task
        return try await task.value
    }

    /// The control port found refusing: requests that fail together share one relisten.
    private func relisten(after stale: Control) async throws -> Control {
        if let current = try await control?.value, current.port != stale.port { return current }
        let task = relistening ?? Task.detached { try await Self.relisten(from: stale) }
        relistening = task
        defer { relistening = nil }
        let fresh = try await task.value
        control = Task { fresh }
        return fresh
    }

    private static func relisten(from stale: Control) async throws -> Control {
        let file = storageRoot.appendingPathComponent("control.json")
        func current() -> Control? {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Control.self, from: $0) }
        }
        if let control = current(), control.port != stale.port { return control }
        Diagnostics.shared.record(.warning, "node.start", "port \(stale.port ?? 0) refused; asking Node to listen again")
        let handle = try FileHandle(forWritingTo: relistenFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if let control = current(), control.port != stale.port {
                Diagnostics.shared.record(.info, "node.start", "listening again on port \(control.port ?? 0)")
                return control
            }
        }
        Diagnostics.shared.record(.error, "node.start", "Node did not listen again within 5 s")
        return Control(error: L10n.text("The CatPawOpen runtime stopped. Quit and reopen the app to use these sources."))
    }

    /// The HTTP proxy set in Settings > Wi-Fi, which Node's and Python's own sockets would bypass. A proxy set by a PAC
    /// file isn't followed; a VPN-style proxy app needs nothing, since iOS routes their sockets through it.
    static func systemProxy() -> JSONValue {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return .null }
        for scheme in ["HTTPS", "HTTP"] {
            guard settings[scheme + "Enable"] as? Int == 1, let host = settings[scheme + "Proxy"] as? String, !host.isEmpty,
                  let port = settings[scheme + "Port"] as? Int else { continue }
            let exceptions = (settings["ExceptionsList"] as? [String] ?? []).map(JSONValue.string)
            return .object(["host": .string(host), "port": .number(Double(port)), "exceptions": .array(exceptions)])
        }
        return .null
    }

    private static func launch() async throws -> Control {
        typealias NodeStart = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        guard let main = Bundle.main.url(forResource: "main", withExtension: "mjs", subdirectory: "NodeHost"),
              let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("NodeMobile.framework/NodeMobile"),
              let handle = dlopen(library.path, RTLD_NOW), let symbol = dlsym(handle, "node_start") else {
            let reason = dlerror().map { String(cString: $0) } ?? "missing files"
            Diagnostics.shared.record(.error, "node.start", reason)
            return Control(error: L10n.text("This device can't run CatPawOpen sources."))
        }
        let nodeStart = unsafeBitCast(symbol, to: NodeStart.self)
        let file = storageRoot.appendingPathComponent("control.json")
        try? FileManager.default.removeItem(at: file)
        // Node watches this file; it has to exist first.
        FileManager.default.createFile(atPath: relistenFile.path, contents: nil)
        // Node 26 decrypts RSA PKCS#1 v1.5 (瓜子 signs in with it) through OpenSSL's implicit rejection, so it
        // needs no --security-revert, which it would refuse as an unknown CVE.
        let arguments = ["node", main.path, file.path, relistenFile.path]
        let thread = Thread {
            // node_start expects its arguments in one contiguous block that lives as long as Node.
            let strings = arguments.map { Array($0.utf8CString) }
            let block = UnsafeMutablePointer<CChar>.allocate(capacity: strings.reduce(0) { $0 + $1.count })
            var argv: [UnsafeMutablePointer<CChar>?] = []
            var offset = 0
            for string in strings {
                (block + offset).initialize(from: string, count: string.count)
                argv.append(block + offset)
                offset += string.count
            }
            argv.append(nil)
            let status = argv.withUnsafeMutableBufferPointer { nodeStart(Int32(arguments.count), $0.baseAddress) }
            Diagnostics.shared.record(.error, "node.start", "Node exited with status \(status)")
            let stopped = ["error": L10n.text("The CatPawOpen runtime stopped. Quit and reopen the app to use these sources.")]
            try? JSONEncoder().encode(stopped).write(to: file, options: .atomic)
        }
        thread.name = "nodejs"
        thread.stackSize = 2 << 20
        thread.start()
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let data = try? Data(contentsOf: file), let control = try? JSONDecoder().decode(Control.self, from: data) {
                Diagnostics.shared.record(.info, "node.start", control.error == nil ? "ready" : "stopped")
                return control
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Diagnostics.shared.record(.error, "node.start", "Node did not start within 30 s")
        return Control(error: L10n.text("The CatPawOpen runtime stopped. Quit and reopen the app to use these sources."))
    }

    private static let relistenFile = storageRoot.appendingPathComponent("relisten")

    /// Bundles download again on demand, but profiles hold their settings (sign-ins among them), so they stay
    /// out of purgeable Caches. Apple TV apps can only write to Caches.
    static let storageRoot: URL = {
        let manager = FileManager.default
        #if os(tvOS)
        let directory = FileManager.SearchPathDirectory.cachesDirectory
        #else
        let directory = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        let root = manager.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia/EmbeddedNode", isDirectory: true)
        try? manager.createDirectory(at: root, withIntermediateDirectories: true)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        // Node looks for the nearest package.json above a bundle, out of the app's own folder if there is none before: one
        // up there that iOS won't let the app read failed every bundle ("Cannot read package config"). An empty one here
        // ends the search, as on the Mac (`LocalJarHost`); it sets no module type.
        let packageFile = root.appendingPathComponent("package.json")
        if !manager.fileExists(atPath: packageFile.path) { try? Data("{}\n".utf8).write(to: packageFile) }
        return root
    }()
}
#endif
