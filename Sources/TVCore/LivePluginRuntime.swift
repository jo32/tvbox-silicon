import CryptoKit
import Foundation
import Security
import JavaScriptCore
import zlib

/// What a live plugin's script threw: `Host.makeError(code, message, context)`, or an `LP_PLUGIN_ERROR:` message.
public struct LivePluginError: LocalizedError, Sendable, Equatable {
    /// AUTH_REQUIRED, UPSTREAM, INVALID_ARGS, INVALID_RESPONSE, NOT_FOUND, UNSUPPORTED, ...
    public let code: String
    public let message: String
    public var errorDescription: String? {
        switch code {
        case "AUTH_REQUIRED": L10n.text("Sign in to this platform to see this.")
        case "NOT_LIVE": L10n.text("The streamer isn't live now.")
        case "UNSUPPORTED", "NOT_SUPPORTED": L10n.text("This platform's plugin can't do this.")
        default: message.isEmpty ? code : message
        }
    }

    static func parse(_ text: String) -> LivePluginError {
        if let range = text.range(of: "LP_PLUGIN_ERROR:"),
           let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text[range.upperBound...].utf8)).object {
            let code = json["code"]?.string ?? json["code"]?.double.map { String(Int($0)) } ?? "UNKNOWN"
            return LivePluginError(code: canonical(code), message: json["message"]?.string ?? "")
        }
        let message = text.hasPrefix("Error: ") ? String(text.dropFirst(7)) : text
        let lower = message.lowercased()
        let code = lower.contains("login") || lower.contains("cookie") ? "AUTH_REQUIRED" : lower.contains("timeout") || lower.contains("timed out") ? "TIMEOUT"
            : lower.contains("not found") ? "NOT_FOUND" : "UNKNOWN"
        return LivePluginError(code: code, message: message)
    }

    /// Older codes some plugins still throw, as the canonical ones.
    static func canonical(_ code: String) -> String {
        switch code.uppercased() {
        case "REQUIRES_AUTH", "AUTH", "AUTH_FAILED": "AUTH_REQUIRED"
        case "INVALID_INPUT", "INVALID_STATE": "INVALID_ARGS"
        case "DECODE_FAILED": "PARSE"
        case "OFFLINE", "STREAM_UNAVAILABLE": "NOT_LIVE"
        case "406", "UPSTREAM_RESTRICTED": "BLOCKED"
        case "REQUEST_FAILED": "NETWORK"
        case let other where other == "DEPRECATED" || other.hasPrefix("SIGNING_"): "UNSUPPORTED"
        case let other: other
        }
    }
}

/// Runs installed live plugins (`LivePlugins`) in JavaScriptCore, one context per plugin on its own queue, and
/// gives them the `Host` object AngelLive plugins expect: HTTP, crypto, storage, cookies and time. A plugin is
/// `globalThis.LiveParsePlugin`, whose async methods (`getCategories`, `getRooms`, `getPlayback`, `search`, ...)
/// take one payload object.
public actor LivePluginRuntime {
    public static let shared = LivePluginRuntime()
    private var loaded: [String: LoadedLivePlugin] = [:]
    private var loading: [String: Task<LoadedLivePlugin, Error>] = [:]

    /// Calls `method` with `payload` and returns what its promise resolves to.
    public func call(_ id: String, _ method: String, _ payload: [String: JSONValue] = [:], timeout: Double = 45) async throws -> JSONValue {
        // The app keeps sign-in cookies; these never reach the plugin.
        switch method {
        case "setCookie", "setCredential":
            let credential = payload["credential"]?.object ?? payload
            LivePluginAccounts.setCookie(id, credential["cookie"]?.string)
            return .object(["ok": .bool(true), "managedByHost": .bool(true), "hasCookie": .bool(!LivePluginAccounts.cookie(id).isEmpty)])
        case "clearCookie", "clearCredential":
            LivePluginAccounts.setCookie(id, nil)
            return .object(["ok": .bool(true), "managedByHost": .bool(true), "hasCookie": .bool(false)])
        default: break
        }
        let plugin = try await plugin(id)
        var payload = payload
        // A device-code sign-in (Twitch): the plugin takes its token with each call, not from a cookie.
        if !method.contains("Device"), !method.contains("Danmaku"), let credential = try await deviceCredential(id, plugin: plugin) {
            payload["apiToken"] = credential["accessToken"]
            payload["clientId"] = credential["clientId"]
            payload["credentialKind"] = .string("oauth_device_code")
        }
        return try await plugin.call(method, payload: .object(payload), timeout: timeout)
    }

    private var refreshes: [String: Task<[String: JSONValue]?, Error>] = [:]

    /// The saved device-code credential, renewed first when it is about to run out. A renewal the platform
    /// refuses signs the plugin out.
    private func deviceCredential(_ id: String, plugin: LoadedLivePlugin) async throws -> [String: JSONValue]? {
        guard let credential = LivePluginTokens.credential(id) else { return nil }
        guard (credential["expireAt"]?.double ?? 0) - Date().timeIntervalSince1970 < 300 else { return credential }
        if let task = refreshes[id] { return try await task.value }
        let task = Task { () throws -> [String: JSONValue]? in
            do {
                let reply = try await plugin.call("refreshDeviceCredential", payload: .object(["credential": .object(credential)]), timeout: 30)
                guard let fresh = reply.object?["credential"]?.object, fresh["accessToken"]?.string?.isEmpty == false else { return credential }
                LivePluginTokens.set(id, fresh)
                Diagnostics.shared.record(.info, "plugins", "\(id) device sign-in renewed")
                return fresh
            } catch let error as LivePluginError where error.code == "AUTH_REQUIRED" || error.code == "AUTH_EXPIRED" {
                LivePluginTokens.set(id, nil)
                Diagnostics.shared.record(.warning, "plugins", "\(id) device sign-in ended: \(error.message)")
                return nil
            }
        }
        refreshes[id] = task
        defer { refreshes[id] = nil }
        // The platform being unreachable is not a sign-out: the old token goes with the call.
        return (try? await task.value) ?? credential
    }

    /// Whether the plugin defines `method`.
    public func has(_ id: String, _ method: String) async -> Bool {
        guard let plugin = try? await plugin(id) else { return false }
        return plugin.has(method)
    }

    func unload(_ id: String) {
        loading[id]?.cancel()
        loading[id] = nil
        loaded.removeValue(forKey: id)?.close()
    }

    private func plugin(_ id: String) async throws -> LoadedLivePlugin {
        if let plugin = loaded[id] { return plugin }
        if let task = loading[id] { return try await task.value }
        let task = Task { () throws -> LoadedLivePlugin in
            let folder = try await LivePlugins.shared.files(id)
            return try LoadedLivePlugin(id: id, folder: folder)
        }
        loading[id] = task
        defer { loading[id] = nil }
        let plugin = try await task.value
        loaded[id] = plugin
        return plugin
    }
}

/// A live plugin's `Host.storage`: short values in the app's preferences, as before, and long ones in a file of their own.
/// tvOS stops an app whose preferences pass about 1 MB in all, and some plugins keep a whole channel list there (an
/// M3U of over 1 MB): saving it stopped the Apple TV app as Live TV listed that plugin's channels, and since the
/// preferences stayed that big, every launch after it at the app's first save of anything (#8059, #8064).
public struct LivePluginStorage {
    static let prefix = "livePluginStorage."
    /// The longest value kept in the preferences, and the most one plugin keeps there in all.
    static let valueLimit = 2 * 1024
    static let totalLimit = 16 * 1024
    let defaults: UserDefaults
    let key: String
    /// The plugin's own folder for long values, one file per name.
    let folder: URL

    init(id: String, defaults: UserDefaults = .standard, folder: URL? = nil) {
        self.defaults = defaults
        key = Self.prefix + id
        // The device's, whichever profile is open (#10320).
        self.folder = folder ?? LivePlugins.main.folder.deletingLastPathComponent()
            .appending(path: "LivePluginStorage", directoryHint: .isDirectory).appending(path: id, directoryHint: .isDirectory)
    }

    func get(_ name: String) -> String? {
        if let value = defaults.dictionary(forKey: key)?[name] as? String { return value }
        return try? String(contentsOf: file(name), encoding: .utf8)
    }

    /// Nil removes it.
    func set(_ name: String, _ value: String?) {
        var stored = defaults.dictionary(forKey: key) ?? [:]
        let before = stored.count
        stored.removeValue(forKey: name)
        try? FileManager.default.removeItem(at: file(name))
        if let value {
            if value.utf8.count <= Self.valueLimit, Self.size(stored) + name.utf8.count + value.utf8.count <= Self.totalLimit {
                stored[name] = value
            } else {
                write(value, name)
            }
        }
        // Not written when the value went to a file and nothing changed here.
        guard stored.count != before || stored[name] != nil else { return }
        if stored.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(stored, forKey: key) }
    }

    /// At launch, before anything saves a preference: moves the long values earlier versions kept in the preferences to
    /// their files. On an Apple TV whose preferences are already too big, saving any value is refused and stops the app,
    /// so each plugin's entry is removed first, the biggest first, and only then its short values saved again. The
    /// system may still refuse saves until it has written the smaller preferences, which can cost one more stop; the
    /// launch after it starts normally (#8059, #8064).
    public static func moveLongValuesAtLaunch() {
        moveLongValues(in: .standard)
    }

    /// Which preferences are the biggest, for the diagnostic log, once they pass half of what tvOS allows: the report of
    /// an Apple TV stopped for them (06942bea9d2e) says only that they were too big. Names and sizes, never values.
    public static func recordLargePreferences(in defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        guard let domain, let note = largePreferences(defaults.persistentDomain(forName: domain) ?? [:]) else { return }
        Diagnostics.shared.record(.warning, "preferences", note)
    }

    static func largePreferences(_ values: [String: Any], over limit: Int = 512 * 1024) -> String? {
        let sizes = values.map { key, value in
            (key: key, size: (try? PropertyListSerialization.data(fromPropertyList: [key: value], format: .binary, options: 0).count) ?? 0)
        }
        let total = sizes.reduce(0) { $0 + $1.size }
        guard total > limit else { return nil }
        let biggest = sizes.sorted { $0.size > $1.size }.prefix(8).map { "\(Diagnostics.redact(String($0.key.prefix(48))))=\($0.size)" }
        return "\(total) bytes in all; " + biggest.joined(separator: " ")
    }

    static func moveLongValues(in defaults: UserDefaults, folder: ((String) -> URL)? = nil) {
        var changed: [(key: String, kept: [String: Any], size: Int)] = [], bytes = 0
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let stored = value as? [String: Any] else { continue }
            let id = String(key.dropFirst(prefix.count))
            let storage = LivePluginStorage(id: id, defaults: defaults, folder: folder?(id))
            var kept = stored
            for (name, value) in stored {
                guard let text = value as? String, text.utf8.count > valueLimit else { continue }
                storage.write(text, name)
                kept.removeValue(forKey: name)
                bytes += text.utf8.count
            }
            guard kept.count != stored.count else { continue }
            changed.append((key, kept, size(stored)))
        }
        guard !changed.isEmpty else { return }
        for entry in changed.sorted(by: { $0.size > $1.size }) { defaults.removeObject(forKey: entry.key) }
        for entry in changed where !entry.kept.isEmpty { defaults.set(entry.kept, forKey: entry.key) }
        Diagnostics.shared.record(.warning, "plugins", "moved \(bytes) bytes of plugin storage out of the preferences")
    }

    fileprivate func write(_ value: String, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file(name), options: .atomic)
        } catch {
            Diagnostics.shared.record(.warning, "plugins", "\(key) \(value.utf8.count) bytes not saved: \(error.localizedDescription)")
        }
    }

    private func file(_ name: String) -> URL {
        folder.appending(path: SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    private static func size(_ stored: [String: Any]) -> Int {
        stored.reduce(0) { $0 + $1.key.utf8.count + (($1.value as? String)?.utf8.count ?? 0) }
    }
}

/// One plugin's JavaScript context. Everything that touches it runs on `queue`.
final class LoadedLivePlugin: @unchecked Sendable {
    let id: String
    private let queue: DispatchQueue
    private let context: JSContext
    private let storage: LivePluginStorage
    private var calls: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextCall = 1
    private var closed = false
    private let network: URLSession
    /// Hosts that get the sign-in cookie (`authMode: "platform_cookie"`): `loginFlow.cookieDomains` and its login page's.
    private let cookieDomains: [String]
    /// A cookie sent even when signed out (`sessionMigration.defaultCookie`, SOOP's `AbroadChk=OK`).
    private let defaultCookie: String
    /// `Host.ws` sockets the plugin has open, by session ID. Touched on `queue`.
    private var sockets: [String: URLSessionWebSocketTask] = [:]

    private let inspecting: Bool

    init(id: String, folder: URL, inspecting: Bool = false) throws {
        self.inspecting = inspecting
        self.id = id
        queue = DispatchQueue(label: "tvbox.liveplugin.\(id)")
        storage = LivePluginStorage(id: id)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        network = URLSession(configuration: configuration, delegate: LivePluginRedirects.shared, delegateQueue: nil)
        guard let context = JSContext() else { throw TVError.unsupported("JavaScriptCore") }
        self.context = context
        let manifestData = try Data(contentsOf: folder.appending(path: "manifest.json"))
        guard let manifest = try JSONDecoder().decode(JSONValue.self, from: manifestData).object else { throw LivePlugins.Failure.noManifest }
        let scripts = (manifest["preloadScripts"]?.array ?? []).compactMap(\.string) + [manifest["entry"]?.string ?? "index.js"]
        let flow = manifest["loginFlow"]?.object ?? [:]
        var domains = (flow["cookieDomains"]?.array ?? []).compactMap { $0.string?.lowercased() }
        if let login = flow["loginURL"]?.string.flatMap(URL.init(string:))?.host()?.lowercased() { domains.append(login) }
        cookieDomains = domains.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
        defaultCookie = manifest["sessionMigration"]?.object?["defaultCookie"]?.string ?? ""
        var failure: Error?
        queue.sync {
            context.name = "LivePlugin \(id)"
            // Inspection needs the default handler, which leaves the thrown exception on the context.
            if !inspecting {
                context.exceptionHandler = { [id] _, exception in
                    Diagnostics.shared.record(.warning, "plugins", "\(id) uncaught \(exception?.toString() ?? "-")")
                }
            }
            install()
            context.evaluateScript(Self.prelude, withSourceURL: URL(string: "yingxia://host.js"))
            for name in scripts {
                guard SubtitleArchive.safe(name), let source = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else {
                    failure = TVError.unsupported(L10n.text("The plugin %@ is missing its script %@.", id, name)); return
                }
                context.exception = nil
                context.evaluateScript(source, withSourceURL: URL(string: "plugin://\(id)/\(name)"))
                if let exception = context.exception {
                    failure = LivePluginError.parse(exception.toString() ?? ""); return
                }
            }
            if context.objectForKeyedSubscript("LiveParsePlugin")?.isObject != true {
                failure = TVError.unsupported(L10n.text("The plugin %@ defines no LiveParsePlugin.", id))
            } else if let version = context.evaluateScript("LiveParsePlugin.apiVersion"), !version.isUndefined, version.toInt32() != 1 {
                failure = TVError.unsupported(L10n.text("The plugin %@ needs a newer version of Yingxia.", id))
            }
        }
        if let failure { throw failure }
    }

    func close() {
        queue.async { [self] in
            closed = true
            let pending = calls; calls = [:]
            pending.values.forEach { $0.resume(throwing: CancellationError()) }
            sockets.values.forEach { $0.cancel(with: .goingAway, reason: nil) }
            sockets = [:]
            // Not invalidated here: a request the script asked for just before may still be on its way to the session,
            // and a task made in an invalidated one raises an exception that ends the app.
            network.getAllTasks { $0.forEach { $0.cancel() } }
        }
    }

    deinit { network.invalidateAndCancel() }

    private var isClosed: Bool { queue.sync { closed } }

    func has(_ method: String) -> Bool {
        queue.sync { context.evaluateScript("typeof LiveParsePlugin[\(Self.literal(method))] === 'function'")?.toBool() ?? false }
    }

    func call(_ method: String, payload: JSONValue, timeout: Double) async throws -> JSONValue {
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask { try await self.start(method, json: json) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw LivePluginError(code: "TIMEOUT", message: L10n.text("The platform took too long to answer."))
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func start(_ method: String, json: String) async throws -> JSONValue {
        let id = queue.sync { () -> Int in nextCall += 1; return nextCall }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                queue.async { [self] in
                    guard !closed else { return continuation.resume(throwing: CancellationError()) }
                    calls[id] = continuation
                    context.exception = nil
                    context.objectForKeyedSubscript("__yxInvoke")?.call(withArguments: [id, method, json])
                    if let exception = context.exception, let pending = calls.removeValue(forKey: id) {
                        pending.resume(throwing: LivePluginError.parse(exception.toString() ?? ""))
                    }
                }
            }
        } onCancel: { [self] in
            queue.async { [self] in calls.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    // MARK: Host functions (called on `queue`)

    private func install() {
        let finish: @convention(block) (Int, Bool, String) -> Void = { [weak self] id, ok, payload in
            guard let self, let continuation = self.calls.removeValue(forKey: id) else { return }
            if ok {
                let value = (try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8))) ?? .null
                continuation.resume(returning: value)
            } else {
                continuation.resume(throwing: LivePluginError.parse(payload))
            }
        }
        context.setObject(finish, forKeyedSubscript: "__yxFinish" as NSString)

        let sync: @convention(block) (String, String) -> String = { [weak self] name, json in
            guard let self else { return "null" }
            let args = (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))?.array ?? []
            return self.syncCall(name, args)
        }
        context.setObject(sync, forKeyedSubscript: "__yxSync" as NSString)

        let async: @convention(block) (String, String, Int) -> Void = { [weak self] name, json, ticket in
            guard let self else { return }
            guard !self.inspecting else { return }
            let args = (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))?.array ?? []
            Task { [self] in
                let result: (Bool, String)
                do { result = (true, try await self.asyncCall(name, args)) }
                catch let error as LivePluginError { result = (false, "LP_PLUGIN_ERROR:" + Self.errorJSON(error.code, error.message)) }
                catch { result = (false, "LP_PLUGIN_ERROR:" + Self.errorJSON("NETWORK", Diagnostics.describe(error))) }
                self.queue.async { [self] in
                    guard !closed else { return }
                    context.objectForKeyedSubscript("__yxSettle")?.call(withArguments: [ticket, result.0, result.1])
                }
            }
        }
        context.setObject(async, forKeyedSubscript: "__yxAsync" as NSString)

        let log: @convention(block) (String, String) -> Void = { [id] level, text in
            Diagnostics.shared.record(level == "error" ? .warning : .debug, "plugins", "\(id): \(text.prefix(600))")
        }
        context.setObject(log, forKeyedSubscript: "__yxLog" as NSString)
    }

    private func syncCall(_ name: String, _ args: [JSONValue]) -> String {
        func string(_ index: Int) -> String { index < args.count ? args[index].string ?? args[index].double.map { String($0) } ?? "" : "" }
        func encode(_ value: JSONValue) -> String { String(decoding: (try? JSONEncoder().encode(value)) ?? Data("null".utf8), as: UTF8.self) }
        switch name {
        case "md5": return encode(.string(Insecure.MD5.hash(data: Data(string(0).utf8)).map { String(format: "%02x", $0) }.joined()))
        case "sha1": return encode(.string(Insecure.SHA1.hash(data: Data(string(0).utf8)).map { String(format: "%02x", $0) }.joined()))
        case "sha256": return encode(.string(SHA256.hash(data: Data(string(0).utf8)).map { String(format: "%02x", $0) }.joined()))
        case "hmacSha256":
            let mac = HMAC<SHA256>.authenticationCode(for: Data(string(0).utf8), using: SymmetricKey(data: Data(string(1).utf8)))
            return encode(.string(Data(mac).map { String(format: "%02x", $0) }.joined()))
        case "base64Encode": return encode(.string(Data(string(0).utf8).base64EncodedString()))
        case "base64Decode":
            let text = string(0).removingPercentEncoding ?? string(0)
            guard let data = Data(base64Encoded: Self.padded(text)), let decoded = String(data: data, encoding: .utf8) else { return encode(.string("")) }
            return encode(.string(decoded))
        case "storageGet":
            return encode(storage.get(string(0)).map(JSONValue.string) ?? .null)
        case "storageSet":
            guard !inspecting else { return "null" }
            if args.count > 1, case .null = args[1] { storage.set(string(0), nil) } else { storage.set(string(0), string(1)) }
            return "null"
        case "cookieHeader":
            // Only the plugin's own platform.
            let asked = string(0)
            return encode(.string(asked.isEmpty || asked == id ? cookie() : ""))
        case "seedCookies":
            guard !inspecting else { return "null" }
            // [transaction, {name: value}, {domain}]
            guard args.count > 1, let values = args[1].object else { return encode(.object(["ok": .bool(false)])) }
            let domain = args.count > 2 ? args[2].object?["domain"]?.string ?? "" : ""
            let ok = LivePluginLoginJars.shared.seed(string(0), plugin: id, values: values.compactMapValues(\.string), domain: domain)
            return encode(.object(["ok": .bool(ok)]))
        case "transactionCookies":
            // [transaction, host or URL]
            guard LivePluginLoginJars.shared.isOpen(string(0), plugin: id) else { return encode(.string("")) }
            let host = URL(string: string(1))?.host() ?? string(1)
            return encode(.string(LivePluginLoginJars.shared.header(string(0), host: host, over: "")))
        case "inflate":
            // [base64, "zlib" | "gzip" | "raw"] -> base64
            guard let data = Data(base64Encoded: Self.padded(string(0))), let out = Self.inflate(data, format: string(1)) else { return "null" }
            return encode(.string(out.base64EncodedString()))
        default:
            return "null"
        }
    }

    func asyncCall(_ name: String, _ args: [JSONValue]) async throws -> String {
        switch name {
        case "http":
            guard let options = args.first?.object else { throw LivePluginError(code: "INVALID_ARGS", message: "request options") }
            return try await http(options)
        case "wsOpen":
            guard let options = args.first?.object else { throw LivePluginError(code: "INVALID_ARGS", message: "socket options") }
            return try await openSocket(options)
        case "wsSend":
            guard args.count > 1, let name = args[0].string, let frame = args[1].object,
                  let socket = queue.sync(execute: { sockets[name] }) else { throw LivePluginError(code: "INVALID_ARGS", message: "socket") }
            do {
                if let base64 = frame["bytesBase64"]?.string, let data = Data(base64Encoded: Self.padded(base64)) { try await socket.send(.data(data)) }
                else { try await socket.send(.string(frame["text"]?.string ?? "")) }
            } catch { throw LivePluginError(code: "NETWORK", message: error.localizedDescription) }
            return "{\"ok\":true}"
        case "wsClose":
            if let name = args.first?.string, let socket = queue.sync(execute: { sockets.removeValue(forKey: name) }) {
                let code = args.count > 1 ? args[1].object?["code"]?.double.flatMap { URLSessionWebSocketTask.CloseCode(rawValue: Int($0)) } : nil
                socket.cancel(with: code ?? .normalClosure, reason: (args.count > 1 ? args[1].object?["reason"]?.string : nil).map { Data($0.utf8) })
            }
            return "{\"ok\":true}"
        default:
            throw LivePluginError(code: "UNSUPPORTED", message: "host \(name)")
        }
    }

    /// `Host.ws.open({url, headers, protocols, timeoutMs})`: answers `{sessionId}` once the handshake is done.
    /// What arrives then goes to the script's `__yxSocket(sessionId, event)`. At most four at a time.
    private func openSocket(_ options: [String: JSONValue]) async throws -> String {
        guard let url = options["url"]?.string.flatMap(URL.init(string:)), url.scheme?.lowercased() == "wss" else {
            throw LivePluginError(code: "INVALID_ARGS", message: "socket url")
        }
        guard !isClosed else { throw CancellationError() }
        guard queue.sync(execute: { sockets.count }) < 4 else { throw LivePluginError(code: "UNSUPPORTED", message: "too many sockets") }
        var request = URLRequest(url: url)
        for (key, value) in options["headers"]?.object ?? [:] where key.lowercased() != "cookie" {
            if let text = value.string { request.setValue(text, forHTTPHeaderField: key) }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil { request.setValue(Self.browserAgent, forHTTPHeaderField: "User-Agent") }
        let protocols = (options["protocols"]?.array ?? []).compactMap(\.string)
        let socket = protocols.isEmpty ? network.webSocketTask(with: request) : {
            request.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
            return network.webSocketTask(with: request)
        }()
        let opening = SocketOpening()
        socket.delegate = opening
        socket.resume()
        do { try await opening.wait(seconds: min(60, max(1, (options["timeoutMs"]?.double ?? 30000) / 1000))) }
        catch {
            socket.cancel(with: .goingAway, reason: nil)
            throw LivePluginError(code: (error as? URLError)?.code == .timedOut ? "TIMEOUT" : "NETWORK", message: error.localizedDescription)
        }
        let name = UUID().uuidString.lowercased()
        guard queue.sync(execute: { () -> Bool in if closed { return false }; sockets[name] = socket; return true }) else {
            socket.cancel(with: .goingAway, reason: nil)
            throw CancellationError()
        }
        // Reading starts once the script has its session: the settle below runs first on `queue`.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            var last: [String: JSONValue] = ["type": .string("closed"), "code": .number(1000), "reason": .string("")]
            while true {
                var event: [String: JSONValue]
                do {
                    switch try await socket.receive() {
                    case .string(let text): event = ["type": .string("text"), "text": .string(text)]
                    case .data(let data): event = ["type": .string("binary"), "bytesBase64": .string(data.base64EncodedString())]
                    @unknown default: continue
                    }
                } catch {
                    if socket.closeCode != .invalid {
                        last["code"] = .number(Double(socket.closeCode.rawValue))
                        last["reason"] = .string(socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? "")
                    } else { last["reason"] = .string(error.localizedDescription) }
                    break
                }
                guard let self, self.deliver(name, event) else { return }
            }
            guard let self else { return }
            _ = self.deliver(name, last)
            self.queue.async { self.sockets[name] = nil }
        }
        return "{\"sessionId\":\(Self.literal(name))}"
    }

    /// Hands a socket event to the script; false once the socket is gone.
    private func deliver(_ name: String, _ event: [String: JSONValue]) -> Bool {
        let json = String(decoding: (try? JSONEncoder().encode(JSONValue.object(event))) ?? Data("{}".utf8), as: UTF8.self)
        return queue.sync {
            guard !closed, sockets[name] != nil else { return false }
            context.objectForKeyedSubscript("__yxSocket")?.call(withArguments: [name, json])
            return true
        }
    }

    /// `Host.http.request(options)`: `{url, method, headers, body | bodyBase64, timeout}` answered with
    /// `{status, statusCode, headers, url, bodyText, bodyBase64}`.
    private func http(_ outer: [String: JSONValue]) async throws -> String {
        // Also `{platformId, authMode, request: {url, method, ...}}`.
        var options = outer
        if let inner = outer["request"]?.object { options.merge(inner) { _, new in new } }
        guard let address = options["url"]?.string, let url = URL(string: address) ?? URL(string: address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw LivePluginError(code: "INVALID_ARGS", message: "url \(options["url"]?.string ?? "-")")
        }
        var request = URLRequest(url: url)
        request.httpMethod = (options["method"]?.string ?? "GET").uppercased()
        let inner = outer["request"]?.object ?? [:]
        let seconds = inner["timeoutMs"]?.double.map { $0 / 1000 } ?? inner["timeout"]?.double ?? outer["timeoutMs"]?.double.map { $0 / 1000 } ?? outer["timeout"]?.double ?? 20
        request.timeoutInterval = min(120, max(0.1, seconds))
        var headers: [String: String] = [:]
        for (key, value) in options["headers"]?.object ?? [:] { if let text = value.string ?? value.double.map({ String(format: "%g", $0) }) { headers[key] = text } }
        let signedIn = Self.usesAccount(options)
        // A QR sign-in in progress: its own cookie jar, sent to and filled from the sites it talks to.
        var transaction: String?
        if options["authMode"]?.string == "login_transaction" {
            guard let name = options["transactionId"]?.string, LivePluginLoginJars.shared.isOpen(name, plugin: id),
                  url.scheme?.lowercased() == "https" else {
                throw LivePluginError(code: "INVALID_ARGS", message: "login transaction")
            }
            transaction = name
        }
        if signedIn {
            // The app's cookie, and only to the platform's own sites over HTTPS.
            headers = headers.filter { !["cookie", "authorization"].contains($0.key.lowercased()) }
            let host = url.host()?.lowercased() ?? ""
            let own = cookieDomains.isEmpty || cookieDomains.contains { host == $0 || host.hasSuffix("." + $0) }
            guard url.scheme?.lowercased() == "https", own else {
                throw LivePluginError(code: "UNSUPPORTED", message: "platform cookie refused for \(host)")
            }
            let cookie = cookie()
            if !cookie.isEmpty { headers["Cookie"] = cookie }
        }
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) { headers["User-Agent"] = Self.browserAgent }
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let base64 = options["bodyBase64"]?.string { request.httpBody = Data(base64Encoded: Self.padded(base64)) }
        else if let body = options["body"] {
            switch body {
            case .string(let text): request.httpBody = Data(text.utf8)
            case .null: break
            default: request.httpBody = try JSONEncoder().encode(body)
            }
        }
        let manual = options["followRedirects"].map({ if case .bool(false) = $0 { true } else { false } }) == true
            || options["redirect"]?.string == "manual"
        if manual, transaction == nil { LivePluginRedirects.shared.refuse(request) }
        var data = Data(), response = URLResponse()
        var hops = 0
        while true {
            guard !isClosed else { throw CancellationError() }
            if let transaction {
                // The plugin's own Cookie header, with the jar's cookies over it.
                let key = request.allHTTPHeaderFields?.keys.first { $0.lowercased() == "cookie" }
                let merged = LivePluginLoginJars.shared.header(transaction, host: request.url?.host() ?? "", over: key.flatMap { request.value(forHTTPHeaderField: $0) } ?? "")
                request.setValue(merged.isEmpty ? nil : merged, forHTTPHeaderField: "Cookie")
            }
            do {
                // Redirects are walked here, so each hop's cookies reach the jar.
                (data, response) = try await transaction == nil ? BoundedHTTPData.load(request, session: network, maximumBytes: 32_000_000) : BoundedHTTPData.load(request, session: network, maximumBytes: 32_000_000, delegate: LivePluginStay.shared)
            }
            catch let error as URLError where error.code == .timedOut { throw LivePluginError(code: "TIMEOUT", message: error.localizedDescription) }
            catch { throw LivePluginError(code: "NETWORK", message: error.localizedDescription) }
            guard let transaction, let reply = response as? HTTPURLResponse, let from = request.url else { break }
            let fields = reply.allHeaderFields.reduce(into: [String: String]()) { if let key = $1.key as? String, let value = $1.value as? String { $0[key] = value } }
            LivePluginLoginJars.shared.store(transaction, HTTPCookie.cookies(withResponseHeaderFields: fields, for: from))
            guard !manual, [301, 302, 303, 307, 308].contains(reply.statusCode), hops < 8,
                  let next = reply.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: from)?.absoluteURL }),
                  next.scheme?.lowercased() == "https" else { break }
            hops += 1
            var following = URLRequest(url: next)
            following.timeoutInterval = request.timeoutInterval
            let keeps = reply.statusCode == 307 || reply.statusCode == 308
            following.httpMethod = keeps ? request.httpMethod : "GET"
            if keeps { following.httpBody = request.httpBody }
            for (name, value) in request.allHTTPHeaderFields ?? [:] where keeps || !["content-type", "content-length"].contains(name.lowercased()) {
                following.setValue(value, forHTTPHeaderField: name)
            }
            request = following
        }
        guard let http = response as? HTTPURLResponse else { throw LivePluginError(code: "INVALID_RESPONSE", message: "no HTTP response") }
        var fields: [String: JSONValue] = [:]
        var cookies: [JSONValue] = []
        for (key, value) in http.allHeaderFields {
            guard let key = key as? String, let value = value as? String else { continue }
            if key.lowercased() == "set-cookie" {
                if signedIn { continue }
                cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": value], for: http.url ?? url).map {
                    .string("\($0.name)=\($0.value); Path=\($0.path); Domain=\($0.domain)")
                }
            }
            // Plugins look names up as the server sent them and in lower case.
            fields[key] = .string(value)
            fields[key.lowercased()] = .string(value)
        }
        var reply: [String: JSONValue] = [
            "status": .number(Double(http.statusCode)), "statusCode": .number(Double(http.statusCode)),
            "headers": .object(fields), "url": .string(http.url?.absoluteString ?? address), "setCookies": .array(cookies),
            "bodyText": String(data: data, encoding: .utf8).map(JSONValue.string) ?? .null,
        ]
        if data.count <= 8 << 20 { reply["bodyBase64"] = .string(data.base64EncodedString()) }
        return String(decoding: try JSONEncoder().encode(JSONValue.object(reply)), as: UTF8.self)
    }

    /// Requests that ask for the platform's sign-in cookie (`authMode: "platform_cookie"`).
    private static func usesAccount(_ options: [String: JSONValue]) -> Bool {
        let mode = options["authMode"]?.string ?? ""
        return mode == "platform_cookie" || mode == "cookie"
    }

    static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    /// The sign-in cookie with the plugin's default one.
    private func cookie() -> String {
        [defaultCookie, LivePluginAccounts.cookie(id)].filter { !$0.isEmpty }.joined(separator: "; ")
    }

    static func errorJSON(_ code: String, _ message: String) -> String {
        String(decoding: (try? JSONEncoder().encode(JSONValue.object(["code": .string(code), "message": .string(message)]))) ?? Data(), as: UTF8.self)
    }

    static func padded(_ base64: String) -> String {
        var text = base64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").filter { !$0.isWhitespace }
        while text.count % 4 != 0 { text += "=" }
        return text
    }

    static func literal(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(JSONValue.string(text))) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    /// zlib, gzip or raw deflate.
    static func inflate(_ data: Data, format: String) -> Data? {
        var stream = z_stream()
        let bits: Int32 = format == "gzip" ? 31 : format == "raw" ? -15 : 15 + 32
        guard inflateInit2_(&stream, bits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data()
        var input = data
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        var status: Int32 = Z_OK
        input.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(raw.count)
            repeat {
                buffer.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(chunk)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    output.append(out.baseAddress!, count: chunk - Int(stream.avail_out))
                }
            } while status == Z_OK && output.count < 64 << 20
        }
        return status == Z_STREAM_END || (status == Z_BUF_ERROR && !output.isEmpty) ? output : nil
    }

    /// The `Host` object, `atob`/`btoa` and the bare `window`/`document`/`navigator` AngelLive gives plugins,
    /// in JavaScript over the `__yx*` functions above. No timers, `fetch` or `URL`: plugins pick code paths by what exists.
    static let prelude = #"""
    (function () {
      const g = globalThis;
      // What AngelLive gives plugins, no more: they choose their code paths by what exists.
      g.document = {}; g.window = {};
      g.navigator = { userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36' };
      const sync = (name, ...args) => JSON.parse(__yxSync(name, JSON.stringify(args)));
      const tickets = new Map(); let nextTicket = 1;
      g.__yxSettle = function (ticket, ok, payload) {
        const entry = tickets.get(ticket); if (!entry) return; tickets.delete(ticket);
        if (ok) entry.resolve(JSON.parse(payload)); else entry.reject(new Error(payload));
      };
      const later = (name, ...args) => new Promise((resolve, reject) => {
        const ticket = nextTicket++; tickets.set(ticket, { resolve, reject });
        __yxAsync(name, JSON.stringify(args), ticket);
      });
      const fmt = (a) => a.map((x) => typeof x === 'string' ? x : (() => { try { return JSON.stringify(x); } catch (_) { return String(x); } })()).join(' ');
      g.console = { log: (...a) => __yxLog('log', fmt(a)), info: (...a) => __yxLog('log', fmt(a)), debug: (...a) => __yxLog('log', fmt(a)), warn: (...a) => __yxLog('warn', fmt(a)), error: (...a) => __yxLog('error', fmt(a)) };

      const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      g.btoa = function (s) { s = String(s); let out = ''; for (let i = 0; i < s.length; i += 3) { const a = s.charCodeAt(i), b = s.charCodeAt(i + 1), c = s.charCodeAt(i + 2); if (a > 255 || b > 255 || c > 255) throw new Error('InvalidCharacterError'); const n = (a << 16) | ((b || 0) << 8) | (c || 0); out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] + (i + 1 < s.length ? B64[(n >> 6) & 63] : '=') + (i + 2 < s.length ? B64[n & 63] : '='); } return out; };
      g.atob = function (s) { s = String(s).replace(/[\s=]/g, '').replace(/-/g, '+').replace(/_/g, '/'); let out = '', bits = 0, value = 0; for (let i = 0; i < s.length; i++) { const v = B64.indexOf(s[i]); if (v < 0) continue; value = (value << 6) | v; bits += 6; if (bits >= 8) { bits -= 8; out += String.fromCharCode((value >> bits) & 255); } } return out; };

      const sockets = new Map();
      g.__yxSocket = function (id, json) {
        const entry = sockets.get(id); if (!entry) return;
        const event = JSON.parse(json);
        if (event.type === 'closed') sockets.delete(id);
        if (entry.cb) { try { entry.cb(event); } catch (e) { __yxLog('warn', 'socket handler: ' + e); } } else entry.queue.push(event);
      };

      function makeError(code, message, context) {
        const error = new Error('LP_PLUGIN_ERROR:' + JSON.stringify({ code: String(code || 'UNKNOWN'), message: String(message || ''), context: context || {} }));
        error.code = String(code || 'UNKNOWN'); error.context = context || {};
        return error;
      }
      g.Host = {
        apiVersion: 1,
        platform: 'yingxia',
        capabilities: { mediaTransform: 0, dualStream: false, loginTransaction: true, loginChallengeProtocol: 2, loginChallengePush: false,
                        loginChallengeBootstrap: false, credentialExposure: true, webSocketPlatformCookie: false },
        makeError,
        raise(code, message, context) { throw makeError(code, message, context); },
        http: { request: (options) => later('http', options || {}) },
        crypto: {
          md5: (s) => sync('md5', String(s)),
          sha1: (s) => sync('sha1', String(s)),
          sha256: (s) => sync('sha256', String(s)),
          hmacSha256: (s, key) => sync('hmacSha256', String(s), String(key)),
          base64Encode: (s) => sync('base64Encode', String(s)),
          base64Decode: (s) => sync('base64Decode', String(s)),
        },
        time: { nowMillis: () => Date.now(), now: () => Date.now() },
        storage: { get: (k) => sync('storageGet', String(k)), set: (k, v) => sync('storageSet', String(k), v === undefined || v === null ? null : String(v)), remove: (k) => sync('storageSet', String(k), null) },
        session: {
          getCookieHeader: (id) => sync('cookieHeader', id === undefined || id === null ? '' : String(id)),
          getTransactionCookieHeader: (tx, scope) => Promise.resolve(sync('transactionCookies', String(tx || ''), scope == null ? '' : typeof scope === 'string' ? scope : String(scope.url || scope.domain || scope.host || ''))),
          seedTransactionCookies: (tx, cookies, options) => Promise.resolve(sync('seedCookies', String(tx || ''), cookies || {}, options || {})),
        },
        ws: {
          open: (options) => later('wsOpen', options || {}).then((made) => {
            const id = made.sessionId, entry = { cb: null, queue: [{ type: 'open' }] };
            sockets.set(id, entry);
            return {
              sessionId: id,
              onMessage(cb) { entry.cb = cb; const waiting = entry.queue; entry.queue = []; waiting.forEach((e) => { try { cb(e); } catch (_) {} }); },
              send: (frame) => later('wsSend', id, frame || {}),
              close: (how) => { sockets.delete(id); return later('wsClose', id, how || {}); },
            };
          }),
        },
        runtime: {
          inflateZlib: (b64) => sync('inflate', String(b64), 'zlib'),
          inflateGzip: (b64) => sync('inflate', String(b64), 'gzip'),
          decompressGzip: (b64) => sync('inflate', String(b64), 'gzip'),
          loadBuiltinScript: () => false,
        },
      };

      g.__yxInvoke = function (ticket, method, json) {
        const plugin = g.LiveParsePlugin;
        const fn = plugin && plugin[method];
        if (typeof fn !== 'function') { __yxFinish(ticket, false, 'LP_PLUGIN_ERROR:' + JSON.stringify({ code: 'UNSUPPORTED', message: method })); return; }
        let result;
        try { result = fn.call(plugin, JSON.parse(json)); }
        catch (e) { __yxFinish(ticket, false, String((e && e.message) || e)); return; }
        Promise.resolve(result).then(
          (value) => { let text; try { text = JSON.stringify(value === undefined ? null : value); } catch (e) { __yxFinish(ticket, false, String(e)); return; } __yxFinish(ticket, true, text); },
          (e) => __yxFinish(ticket, false, String((e && e.message) || e)));
      };
    })();
    """#
}

/// Refuses redirects for requests that asked not to follow them; follows the rest.
final class LivePluginRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = LivePluginRedirects()
    private let lock = NSLock()
    private var refused = Set<URL>()

    func refuse(_ request: URLRequest) { if let url = request.url { lock.withLock { _ = refused.insert(url) } } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let stop = task.originalRequest?.url.map { url in lock.withLock { refused.remove(url) != nil } } ?? false
        completionHandler(stop ? nil : request)
    }
}

/// Leaves a redirect unfollowed, for requests whose redirects the runtime walks itself.
final class LivePluginStay: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = LivePluginStay()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The cookies of QR sign-ins in progress (`authMode: "login_transaction"`), one jar per sign-in, in memory only.
/// Only the app opens a jar; a plugin reaches only its own.
final class LivePluginLoginJars: @unchecked Sendable {
    static let shared = LivePluginLoginJars()
    struct Cookie { let name: String; var value: String; let domain: String }
    private let lock = NSLock()
    private var jars: [String: (plugin: String, cookies: [Cookie])] = [:]

    func open(_ id: String, plugin: String) { lock.withLock { jars[id] = (plugin, []) } }
    func close(_ id: String) { lock.withLock { jars[id] = nil } }
    func isOpen(_ id: String, plugin: String) -> Bool { lock.withLock { jars[id]?.plugin == plugin } }
    func cookies(_ id: String) -> [Cookie] { lock.withLock { jars[id]?.cookies ?? [] } }

    private func put(_ id: String, _ cookie: Cookie) {
        guard var jar = jars[id] else { return }
        jar.cookies.removeAll { $0.name == cookie.name && $0.domain == cookie.domain }
        if !cookie.value.isEmpty { jar.cookies.append(cookie) }
        jars[id] = jar
    }

    func store(_ id: String, _ cookies: [HTTPCookie]) {
        lock.withLock {
            for cookie in cookies {
                let gone = cookie.expiresDate.map { $0 < Date() } ?? false
                put(id, Cookie(name: cookie.name, value: gone ? "" : cookie.value, domain: Self.bare(cookie.domain)))
            }
        }
    }

    func seed(_ id: String, plugin: String, values: [String: String], domain: String) -> Bool {
        lock.withLock {
            guard jars[id]?.plugin == plugin, !Self.bare(domain).isEmpty else { return false }
            for (name, value) in values { put(id, Cookie(name: name, value: value, domain: Self.bare(domain))) }
            return true
        }
    }

    /// The `Cookie` header for `host`: `base` (a header the plugin set) with the jar's cookies over it.
    func header(_ id: String, host: String, over base: String) -> String {
        let host = host.lowercased()
        var names: [String] = [], values: [String: String] = [:]
        func set(_ name: String, _ value: String) { if values.updateValue(value, forKey: name) == nil { names.append(name) } }
        for pair in base.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { set(parts[0], parts[1]) }
        }
        for cookie in cookies(id) where host.isEmpty || host == cookie.domain || host.hasSuffix("." + cookie.domain) { set(cookie.name, cookie.value) }
        return names.map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "; ")
    }

    static func bare(_ domain: String) -> String { domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
}

/// The sign-in cookies plugins send for their platform (`authMode: "platform_cookie"`, `Host.session`).
/// The platforms' sign-in cookies, in the Keychain, one item per plugin. Plugins never see them unless they ask
/// with `Host.session.getCookieHeader` or a `platform_cookie` request to the platform's own sites.
public enum LivePluginAccounts {
    public static let changed = Notification.Name("LivePluginAccounts.changed")
    static let service = "com.tvbox.yingxia.live-plugin-cookies"
    nonisolated(unsafe) private static var cache: [String: String] = [:]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var revisions: [String: UInt64] = [:]

    /// An opaque, process-local generation for sign-in observations, never a credential or its hash.
    public static func revision(_ id: String) -> UInt64 { lock.withLock { revisions[id, default: 0] } }

    static func invalidate(_ id: String) {
        lock.withLock { revisions[id, default: 0] &+= 1 }
    }

    /// Missing only when both Keychain items are absent, not when reading either failed.
    static func confirmedMissing(_ id: String) -> Bool {
        Keychain.copyMatching(base(id) as CFDictionary, nil) == errSecItemNotFound
            && LivePluginTokens.confirmedMissing(id) && !isSignedIn(id)
    }

    public static func cookie(_ id: String) -> String {
        if let cached = lock.withLock({ cache[id] }) { return cached }
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        let value = status == errSecSuccess ? (result as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "" : ""
        lock.withLock { cache[id] = value }
        return value
    }

    public static func isSignedIn(_ id: String) -> Bool { !cookie(id).isEmpty || LivePluginTokens.credential(id) != nil }

    /// Forgets the cookie and a device-code sign-in.
    public static func signOut(_ id: String) {
        if LivePluginTokens.credential(id) != nil {
            LivePluginTokens.set(id, nil, notify: false)
            Task { if await LivePluginRuntime.shared.has(id, "resetDeviceAuth") { _ = try? await LivePluginRuntime.shared.call(id, "resetDeviceAuth", [:], timeout: 10) } }
        }
        setCookie(id, nil)
    }

    public static func setCookie(_ id: String, _ cookie: String?) {
        invalidate(id)
        let value = cookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Keychain.delete(base(id) as CFDictionary)
        if !value.isEmpty {
            var item = base(id)
            item[kSecValueData as String] = Data(value.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = Keychain.add(item as CFDictionary, nil)
            if status != errSecSuccess { Diagnostics.shared.record(.warning, "plugins", "keychain save failed status=\(status)") }
        }
        lock.withLock { cache[id] = value }
        invalidate(id)
        NotificationCenter.default.post(name: changed, object: id)
    }

    private static func base(_ id: String) -> [String: Any] {
        // On the Mac this is the login keychain: the data-protection one needs an entitlement Debug builds lack.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }
}

/// Device-code sign-ins (`credentialKinds: oauth_device_code`): the access and refresh tokens the plugin handed
/// over, in the Keychain, one item per plugin. They go back to that plugin only, in its calls' payloads.
public enum LivePluginTokens {
    static let service = "com.tvbox.yingxia.live-plugin-tokens"
    nonisolated(unsafe) private static var cache: [String: [String: JSONValue]?] = [:]
    private static let lock = NSLock()

    public static func credential(_ id: String) -> [String: JSONValue]? {
        if let cached = lock.withLock({ cache[id] }) { return cached }
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let value = Keychain.copyMatching(query as CFDictionary, &result) == errSecSuccess
            ? (result as? Data).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0).object } : nil
        lock.withLock { cache[id] = .some(value) }
        return value
    }

    static func confirmedMissing(_ id: String) -> Bool {
        Keychain.copyMatching(base(id) as CFDictionary, nil) == errSecItemNotFound
    }

    static func set(_ id: String, _ credential: [String: JSONValue]?, notify: Bool = true) {
        LivePluginAccounts.invalidate(id)
        Keychain.delete(base(id) as CFDictionary)
        if let credential, let data = try? JSONEncoder().encode(JSONValue.object(credential)) {
            var item = base(id)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = Keychain.add(item as CFDictionary, nil)
            if status != errSecSuccess { Diagnostics.shared.record(.warning, "plugins", "keychain save failed status=\(status)") }
        }
        lock.withLock { cache[id] = .some(credential) }
        LivePluginAccounts.invalidate(id)
        if notify { NotificationCenter.default.post(name: LivePluginAccounts.changed, object: id) }
    }

    private static func base(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }
}

/// How a plugin signs in on its platform's web page (`loginFlow` in its manifest, kind `webview`).
public struct LivePluginLoginFlow: Sendable {
    public let page: URL
    public let userAgent: String?
    /// Sites whose cookies make up the sign-in.
    public let domains: [String]
    /// Cookies that appear once signed in.
    public let signals: [String]
    /// What a pasted cookie must hold, in the plugin's words.
    public let hint: String?

    init?(_ json: [String: JSONValue]) {
        guard let page = json["loginURL"]?.string.flatMap(URL.init(string:)) else { return nil }
        self.page = page
        userAgent = json["userAgent"]?.string
        var domains = (json["cookieDomains"]?.array ?? []).compactMap { $0.string?.lowercased() }
        if let host = page.host()?.lowercased() { domains.append(host) }
        self.domains = domains.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
        signals = (json["authSignalCookies"]?.array ?? []).compactMap(\.string)
        hint = json["requiredCookieHint"]?.string
    }

    /// The `Cookie` header of the platform's cookies, once they show a sign-in.
    public func header(from cookies: [HTTPCookie]) -> String? {
        let own = own(cookies)
        guard signals.isEmpty ? !own.isEmpty : own.contains(where: { signals.contains($0.name) && !$0.value.isEmpty }) else { return nil }
        var seen = Set<String>()
        return own.filter { seen.insert($0.name).inserted }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// The cookies that tell a sign-in, with their values: the same while nobody has signed in on the page, whatever else
    /// the page keeps setting. All of the platform's cookies when the plugin names none.
    public func signature(of cookies: [HTTPCookie]) -> String {
        own(cookies).filter { signals.isEmpty || signals.contains($0.name) }
            .map { "\($0.domain)|\($0.path)|\($0.name)=\($0.value)" }.sorted().joined(separator: "\n")
    }

    private func own(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domains.contains { domain == $0 || domain.hasSuffix("." + $0) || $0.hasSuffix("." + domain) }
        }
    }
}

extension LivePlugins {
    /// The plugin's web sign-in, when it has one.
    public func loginFlow(_ id: String) async -> LivePluginLoginFlow? {
        guard let folder = try? await files(id), let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONDecoder().decode(JSONValue.self, from: data).object,
              let flow = manifest["loginFlow"]?.object else { return nil }
        return LivePluginLoginFlow(flow)
    }

    /// Whether the plugin can sign in here: on its platform's page, by QR code or by device code. A plugin
    /// whose platform doesn't need an account can still have one (Douyu, for better picture).
    public func offersSignIn(_ id: String) async -> Bool {
        if await loginFlow(id) != nil { return true }
        if await qrLogin(id) != nil { return true }
        return await signsInByDeviceCode(id)
    }

    /// A user-requested list status. Unknown/auth/network errors do not become proof of expiration.
    /// This leaves the sign-in flow's existing validation policy untouched.
    public func checkSignInEvidence(_ id: String) async -> LivePluginSignInEvidence {
        let revision = LivePluginAccounts.revision(id)
        let result: LivePluginSignInEvidence
        if LivePluginAccounts.confirmedMissing(id) {
            result = .missing
        } else if LivePluginAccounts.isSignedIn(id), await LivePluginRuntime.shared.has(id, "validateCredential") {
            do {
                let reply = try await LivePluginRuntime.shared.call(id, "validateCredential", ["credentialAvailable": .bool(true)], timeout: 20)
                result = LivePluginSignInEvidence.interpret(reply.object ?? [:])
            } catch { result = .unknown }
        } else {
            result = .unknown
        }
        guard !Task.isCancelled, LivePluginAccounts.revision(id) == revision else { return .unknown }
        return result
    }

    /// Saves a new sign-in's cookie, unless the plugin says it doesn't sign in: then the one before it stays. A plugin that
    /// can't tell keeps it.
    public func keepSignIn(_ id: String, cookie: String) async -> Bool {
        let before = LivePluginAccounts.cookie(id)
        LivePluginAccounts.setCookie(id, cookie)
        guard await checkSignIn(id) == false else { return true }
        LivePluginAccounts.setCookie(id, before.isEmpty ? nil : before)
        return false
    }

    /// Asks the plugin whether the saved cookie still signs in (`validateCredential`); nil when it can't tell.
    public func checkSignIn(_ id: String) async -> Bool? {
        guard LivePluginAccounts.isSignedIn(id), await LivePluginRuntime.shared.has(id, "validateCredential") else { return nil }
        do {
            let reply = try await LivePluginRuntime.shared.call(id, "validateCredential", ["credentialAvailable": .bool(true)], timeout: 20)
            let object = reply.object ?? [:]
            for key in ["valid", "isValid", "ok", "loggedIn", "isLoggedIn"] { if case .bool(let flag)? = object[key] { return flag } }
            switch object["state"]?.string?.lowercased() {
            case "valid": return true
            case "expired", "invalid", "missing": return false
            default: break
            }
            if let status = object["status"]?.string?.lowercased() { return ["valid", "ok", "logged_in", "active"].contains(status) }
            return nil
        } catch let error as LivePluginError where error.code == "AUTH_REQUIRED" || error.code == "AUTH_EXPIRED" {
            return false
        } catch { return nil }
    }
}

/// What a deliberate check actually established. The presence of a credential is not validation.
public enum LivePluginSignInEvidence: Equatable, Sendable {
    case missing, valid, expired, unknown

    static func interpret(_ object: [String: JSONValue]) -> Self {
        // Generic `ok` can merely mean the request succeeded. Only accept sign-in-specific flags or known states.
        var answers: [Self] = []
        for key in ["valid", "isValid", "loggedIn", "isLoggedIn"] {
            if case .bool(let valid)? = object[key] { answers.append(valid ? .valid : .expired) }
        }
        for key in ["state", "status"] {
            switch object[key]?.string?.lowercased() {
            case "valid", "logged_in", "active": answers.append(.valid)
            case "expired", "invalid", "missing": answers.append(.expired)
            default: break
            }
        }
        guard let first = answers.first, answers.allSatisfy({ $0 == first }) else { return .unknown }
        return first
    }
}
