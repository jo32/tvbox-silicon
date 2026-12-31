import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// `yingxia serve` (Tools/yingxia-cli): a source developer serves their work from their computer, and the subscription
/// it serves carries `"yingxiaDev": {"token": …, "revision": …}`. While such a subscription is in the app, the app
/// - reloads it when a file changes there (a long poll on `/__yingxia/changes`, `DeveloperServer.changed`), and
/// - sends each call to its sources (method, time, how many items or the error) and their spiders' logs to
///   `/__yingxia/log`, which the developer's terminal prints.
/// Only for servers on this device or the local network: a subscription on the internet never turns it on.
public final class DeveloperServer: @unchecked Sendable {
    public static let shared = DeveloperServer()
    /// Posted on the main queue when a development server's files change; `object` is the subscription's origin URL.
    public static let changed = Notification.Name("YingxiaDeveloperServerChanged")

    private struct Server {
        var origin: URL
        var token: String
        var revision: Int
        var keys: Set<String>
        var watcher: Task<Void, Never>?
        var watcherID: UUID?
    }
    private let lock = NSLock()
    private var servers: [String: Server] = [:]   // by root ("http://192.168.1.20:8686")
    private var sourceRoots: [String: String] = [:] // source key → root, for spider logs that know only the key
    private var pending: [String: [String]] = [:]
    private var flushing: Set<String> = []
    private var device = "device"
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 35
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// The development server a subscription names, if any.
    static func marker(_ subscription: Subscription) -> (token: String, revision: Int)? {
        guard let fields = subscription.raw["yingxiaDev"]?.object, let token = fields["token"]?.string,
              token.count >= 8, token.count <= 64, isLocal(subscription.origin) else { return nil }
        return (token, fields["revision"]?.int ?? 0)
    }
    /// Loopback, link-local and private (RFC 1918, ULA) addresses, and `.local` names.
    static func isLocal(_ url: URL) -> Bool {
        guard url.scheme == "http" || url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host == "::1" { return true }
        if host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") { return host.contains(":") }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }
    static func root(_ url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host() else { return nil }
        return "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)\(url.port.map { ":\($0)" } ?? "")"
    }

    /// Called for every subscription the app keeps: starts (or stops) following its development server.
    @MainActor public func follow(_ subscription: Subscription) {
        guard let root = Self.root(subscription.origin) else { return }
        let marker = Self.marker(subscription)
        let name = Self.deviceName
        let keys = Set(subscription.sites.map(\.key))
        // `send` takes the lock itself, so the hello goes out after it is released.
        let started: Bool = {
            lock.lock()
            defer { lock.unlock() }
            device = name
            guard let marker else {
                if servers[root]?.origin == subscription.origin, let old = servers.removeValue(forKey: root) {
                    old.watcher?.cancel()
                    for key in old.keys where sourceRoots[key] == root { sourceRoots[key] = nil }
                }
                return false
            }
            for key in keys { sourceRoots[key] = root }
            if var known = servers[root], known.token == marker.token {
                known.revision = max(known.revision, marker.revision)
                known.keys = keys
                known.origin = subscription.origin
                // Keeping the subscription again — a manual refresh, an update, or relaunch — starts a fresh
                // watcher, waking one that gave up on an offline server instead of reconnecting forever.
                // The hello only goes out when there was no watcher to replace.
                let restarted = known.watcher == nil
                known.watcher?.cancel()
                startWatcher(root, in: &known)
                servers[root] = known
                return restarted
            }
            servers[root]?.watcher?.cancel()
            var server = Server(origin: subscription.origin, token: marker.token, revision: marker.revision, keys: keys)
            startWatcher(root, in: &server)
            servers[root] = server
            return true
        }()
        if started { send(root, ["kind": "hello", "app": Self.appVersion, "os": Self.osName, "sources": "\(keys.count)"]) }
    }

    /// Whether calls to sources from this origin are reported.
    public func reports(_ origin: URL) -> Bool {
        guard let root = Self.root(origin) else { return false }
        lock.lock(); defer { lock.unlock() }
        return servers[root] != nil
    }

    /// A call to a source: `params` say which (home, category, detail, search, play), `answer` what came back.
    public func call(site: Site, origin: URL, params: [String: String], seconds: Double, answer: [String: JSONValue]?, error: (any Error)?) {
        guard let root = Self.root(origin) else { return }
        lock.lock(); let known = servers[root] != nil; lock.unlock()
        guard known else { return }
        var line: [String: String] = ["kind": "call", "source": site.key, "method": Self.method(params),
                                      "ms": String(Int(seconds * 1000)), "ok": error == nil ? "1" : ""]
        if let error { line["error"] = String(error.localizedDescription.prefix(600)) }
        else if let answer { line["summary"] = Self.summary(answer) }
        send(root, line)
    }

    /// A spider's own log line (`console.log`, `print`), by the source key it ran under.
    public func log(source key: String, _ text: String) {
        lock.lock(); let root = sourceRoots[key]; lock.unlock()
        guard let root else { return }
        send(root, ["kind": "log", "source": key, "text": String(text.prefix(4000))])
    }

    static func method(_ params: [String: String]) -> String {
        if let id = params["play"] { return "play \(id.prefix(60))" }
        if let ids = params["ids"] { return "detail \(ids.prefix(60))" }
        if let words = params["wd"] { return "search \(words.prefix(40))" }
        if let type = params["t"] { return "category \(type.prefix(40)) page \(params["pg"] ?? "1")" }
        if params["filter"] != nil || params.isEmpty { return "home" }
        return params.keys.sorted().joined(separator: ",")
    }
    static func summary(_ answer: [String: JSONValue]) -> String {
        var parts: [String] = []
        if let classes = answer["class"]?.array { parts.append("\(classes.count) categories") }
        if let list = answer["list"]?.array {
            parts.append("\(list.count) items")
            if list.count == 1, let first = list.first?.object, first["vod_play_url"] != nil {
                let lines = (first["vod_play_from"]?.string ?? "").components(separatedBy: "$$$").filter { !$0.isEmpty }
                parts.append("\(lines.count) lines")
            }
        }
        if let url = answer["url"]?.string { parts.append("parse=\(answer["parse"]?.int ?? 0) \(url.prefix(120))") }
        return parts.isEmpty ? answer.keys.sorted().prefix(6).joined(separator: ",") : parts.joined(separator: " · ")
    }

    private func send(_ root: String, _ fields: [String: String]) {
        var fields = fields
        lock.lock(); fields["device"] = device; lock.unlock()
        guard let data = try? JSONSerialization.data(withJSONObject: fields), let line = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        pending[root, default: []].append(line)
        if pending[root]!.count > 500 { pending[root]!.removeFirst(pending[root]!.count - 500) }
        let start = flushing.insert(root).inserted
        lock.unlock()
        if start { Task.detached(priority: .utility) { [weak self] in await self?.flush(root) } }
    }

    private func flush(_ root: String) async {
        while true {
            let (lines, token): ([String], String?) = lock.withLock {
                let lines = pending.removeValue(forKey: root) ?? [], token = servers[root]?.token
                if lines.isEmpty || token == nil { flushing.remove(root) }
                return (lines, token)
            }
            if lines.isEmpty || token == nil { return }
            guard let url = URL(string: root + "/__yingxia/log") else { return }
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.setValue("application/x-ndjson", forHTTPHeaderField: "Content-Type")
            request.setValue(token, forHTTPHeaderField: "X-Yingxia-Token")
            request.httpBody = Data(lines.joined(separator: "\n").utf8)
            _ = try? await BoundedHTTPData.load(request, session: session, maximumBytes: 4_000_000)
        }
    }

    /// Starts `server`'s watcher. Called with `lock` held; the id tells a replaced watcher from the current one,
    /// so an old task waking up cannot clear or duplicate its replacement.
    private func startWatcher(_ root: String, in server: inout Server) {
        let id = UUID()
        server.watcherID = id
        server.watcher = Task.detached(priority: .utility) { [weak self] in await self?.watch(root, id: id) }
    }

    /// How long to wait before reconnecting after `failures` consecutive failures; nil once the watcher should
    /// sleep until `follow` is called again. Ten tries cover a server restarting or the device rejoining Wi-Fi,
    /// without waking every minute for as long as the subscription stays in the app.
    static func retryDelay(afterFailures failures: Int) -> Int? {
        failures >= 10 ? nil : min(60, 2 * failures)
    }

    private func watch(_ root: String, id: UUID) async {
        // However this watcher ends — slept, cancelled, or replaced — it must not leave a dead task in the
        // server entry, or `follow` would see a watcher and never restart it. The id keeps a replaced
        // watcher from clearing its replacement.
        defer {
            lock.withLock {
                if servers[root]?.watcherID == id {
                    servers[root]?.watcher = nil
                    servers[root]?.watcherID = nil
                }
            }
        }
        var failures = 0
        while !Task.isCancelled {
            let server = lock.withLock { servers[root] }
            guard let server, server.watcherID == id, let url = URL(string: root + "/__yingxia/changes?since=\(server.revision)") else { return }
            do {
                var request = URLRequest(url: url, timeoutInterval: 35)
                request.setValue(server.token, forHTTPHeaderField: "X-Yingxia-Token")
                let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 4_000_000)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let revision = object["revision"] as? Int else { throw URLError(.badServerResponse) }
                failures = 0
                let (newer, origin): (Bool, URL?) = lock.withLock {
                    guard servers[root]?.watcherID == id else { return (false, nil) }
                    let newer = servers[root].map { revision > $0.revision } ?? false
                    if newer { servers[root]?.revision = revision }
                    return (newer, servers[root]?.origin)
                }
                if newer, let origin {
                    Diagnostics.shared.record(.info, "developer.reload", "\(root) revision \(revision)")
                    await ScriptRuntime.shared.forget(under: root)
                    await MainActor.run { NotificationCenter.default.post(name: Self.changed, object: origin) }
                }
            } catch {
                if Task.isCancelled { return }
                // The developer stopped `yingxia serve` or left the network: try again, less and less often,
                // then sleep until the subscription is refreshed and `follow` starts a new watcher.
                failures += 1
                guard let delay = Self.retryDelay(afterFailures: failures) else { return }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "Yingxia \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    static var osName: String {
        #if os(tvOS)
        "tvOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #elseif os(iOS)
        "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #else
        "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #endif
    }
    @MainActor static var deviceName: String {
        #if os(tvOS)
        "Apple TV"
        #elseif os(iOS)
        ProcessInfo.processInfo.isiOSAppOnMac ? "Mac" : (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")
        #else
        "Mac"
        #endif
    }
}
