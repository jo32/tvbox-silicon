import Foundation
import Network
import Testing
@testable import TVCore

/// Script sources search 20 at a time by default and JAR sources 5; each lane can be set on its own.
@Test func searchWidthsDefaultAndSetEachLane() throws {
    let name = "search-widths-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(SearchWidths.width(.python, defaults: defaults) == 20)
    #expect(SearchWidths.width(.javascript, defaults: defaults) == 20)
    #expect(SearchWidths.width(.node, defaults: defaults) == 20)
    #expect(SearchWidths.width(.java, defaults: defaults) == 5)
    #expect(SearchWidths.isDefault(defaults: defaults))
    SearchWidths.set(8, for: .python, defaults: defaults)
    SearchWidths.set(10, for: .java, defaults: defaults)
    #expect(SearchWidths.width(.python, defaults: defaults) == 8)
    #expect(SearchWidths.width(.java, defaults: defaults) == 10)
    #expect(SearchWidths.width(.javascript, defaults: defaults) == 20)
    #expect(!SearchWidths.isDefault(defaults: defaults))
    // Out of range values are kept in it.
    SearchWidths.set(500, for: .node, defaults: defaults)
    #expect(SearchWidths.width(.node, defaults: defaults) == SearchWidths.maximum)
    SearchWidths.set(0, for: .node, defaults: defaults)
    #expect(SearchWidths.width(.node, defaults: defaults) == 1)
    // The default, or nil, removes the setting.
    SearchWidths.set(20, for: .python, defaults: defaults)
    SearchWidths.set(nil, for: .java, defaults: defaults)
    SearchWidths.set(nil, for: .node, defaults: defaults)
    #expect(defaults.object(forKey: SearchWidths.key(.python)) == nil)
    #expect(SearchWidths.isDefault(defaults: defaults))
}

private final class WidthBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int
    init(_ value: Int) { self.value = value }
    var width: Int { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

private final class HeldCalls: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false
    private var calls: [String] = []
    func execute(_ value: String) -> Result<String, Error> {
        condition.lock(); calls.append(value)
        while !released { condition.wait() }
        condition.unlock()
        return .success(value)
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    var count: Int { condition.lock(); defer { condition.unlock() }; return calls.count }
}

/// The Python and Java hosts read their search width as calls arrive, so a changed setting applies without a restart.
@Test func pluginWorkerFollowsAChangedSearchWidth() async throws {
    let held = HeldCalls(); defer { held.release() }
    let box = WidthBox(1)
    let worker = SerializedPluginWorker(width: box.width) { _, json in held.execute(json) }
    let first = Task { try await worker.request(resources: "app", json: "search-1", search: true) }
    let second = Task { try await worker.request(resources: "app", json: "search-2", search: true) }
    try await waitUntil { worker.scheduling.pending == 1 && held.count == 1 }
    box.width = 3
    let third = Task { try await worker.request(resources: "app", json: "search-3", search: true) }
    try await waitUntil { held.count == 3 }
    #expect(worker.scheduling.pending == 0)
    held.release()
    #expect(try await first.value == "search-1")
    #expect(try await second.value == "search-2")
    #expect(try await third.value == "search-3")
}

private func waitUntil(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while !predicate() {
        guard ContinuousClock.now < deadline else { throw TVError.unsupported("Scheduling test timed out") }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// A spider whose every call waits a while, like a search waiting on its site.
private let slowSpider = #"""
export default {
    async init(ext) {},
    async home() {
        await new Promise(resolve => setTimeout(resolve, 1500));
        return JSON.stringify({ class: [], list: [{ vod_id: '1', vod_name: 'answer' }] });
    }
};
"""#

/// Serves the slow spider to every request: QuickJS loads scripts over HTTP only.
private final class ScriptServer: @unchecked Sendable {
    private let listener: NWListener
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/slow.js")! }
    private init(_ listener: NWListener) { self.listener = listener }
    static func start(_ body: String) async throws -> ScriptServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "search.width.script")
        let response = Data(("HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body).utf8)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: response, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Flag: @unchecked Sendable { var done = false }
            let flag = Flag()
            listener.stateUpdateHandler = { state in
                guard !flag.done else { return }
                if case .ready = state { flag.done = true; continuation.resume() }
                if case .failed(let error) = state { flag.done = true; continuation.resume(throwing: error) }
            }
            listener.start(queue: queue)
        }
        return ScriptServer(listener)
    }
    func stop() { listener.cancel() }
}

/// QuickJS keeps ten sessions; a search wider than that (20 by default) used to close the oldest while its call still
/// ran, and that source failed with "The script runtime stopped". Sessions in use now stay open until their call ends.
@Test func quickJSSessionsInUseOutlastTheSessionCap() async throws {
    let server = try await ScriptServer.start(slowSpider)
    defer { server.stop() }
    let script = server.url, origin = server.url.deletingLastPathComponent()
    let runtime = ScriptRuntime()
    let answered = await withTaskGroup(of: String?.self) { group in
        for index in 0..<14 {
            group.addTask {
                let site = Site(key: "slow\(index)", name: "slow \(index)", type: 3, api: script.absoluteString, raw: [:])
                do {
                    let page = try await runtime.request(site: site, scriptURL: script, params: [:], http: HTTPClient(), origin: origin)
                    return page["list"]?.array?.first?.object?["vod_name"]?.string
                } catch { return "failed: \(error.localizedDescription)" }
            }
        }
        var answers: [String?] = []
        for await answer in group { answers.append(answer) }
        return answers
    }
    #expect(answered.count == 14)
    #expect(answered.allSatisfy { $0 == "answer" }, "\(answered)")
}

/// A spider that counts its calls and takes a while over each: the count says whether a session survived (it keeps
/// counting) or started afresh (back to 1), and the wait leaves a call running while `forget` lands.
private let countingSpider = #"""
let calls = 0;
export default {
    async init(ext) {},
    async home() {
        await new Promise(resolve => setTimeout(resolve, 800));
        calls += 1;
        return JSON.stringify({ class: [], list: [{ vod_id: '1', vod_name: String(calls) }] });
    }
};
"""#

/// Allowing a drive sign-in restarts the source that asked for it, by script address: every other site sharing that
/// script file (a drpy engine serves dozens) had its session closed too, cancelling calls still running on it, such
/// as a global search. The restart now closes only the asking site's sessions, and a session with a call running is
/// retired instead of closed — the call finishes, and the next request starts afresh.
@Test func forgettingOneSiteSparesTheOtherSitesOnItsScript() async throws {
    let server = try await ScriptServer.start(countingSpider)
    defer { server.stop() }
    let script = server.url, origin = server.url.deletingLastPathComponent()
    let runtime = ScriptRuntime()
    func calls(_ key: String) async throws -> String? {
        try await countingCalls(runtime, script: script, origin: origin, key: key)
    }
    #expect(try await calls("asking") == "1")
    #expect(try await calls("asking") == "2")
    #expect(try await calls("bystander") == "1")
    // The bystander's call is running when the asking site restarts: it answers, and its session keeps counting.
    let running = Task { try await countingCalls(runtime, script: script, origin: origin, key: "bystander") }
    try await Task.sleep(for: .milliseconds(250))
    await runtime.forget(siteKey: "asking", scriptURL: script)
    #expect(try await running.value == "2")
    #expect(try await calls("asking") == "1")
    #expect(try await calls("bystander") == "3")
    // The asking site's own call running at the restart finishes too, and the next call starts afresh rather than
    // reusing the retired session.
    let own = Task { try await countingCalls(runtime, script: script, origin: origin, key: "asking") }
    try await Task.sleep(for: .milliseconds(250))
    await runtime.forget(siteKey: "asking", scriptURL: script)
    #expect(try await own.value == "2")
    #expect(try await calls("asking") == "1")
    // The script-wide forget (an edited local file, a development server) spares running calls the same way.
    let wide = Task { try await countingCalls(runtime, script: script, origin: origin, key: "bystander") }
    try await Task.sleep(for: .milliseconds(250))
    await runtime.forget(scriptURL: script)
    #expect(try await wide.value == "4")
    #expect(try await calls("bystander") == "1")
}

private func countingCalls(_ runtime: ScriptRuntime, script: URL, origin: URL, key: String) async throws -> String? {
    let site = Site(key: key, name: key, type: 3, api: script.absoluteString, raw: [:])
    let page = try await runtime.request(site: site, scriptURL: script, params: [:], http: HTTPClient(), origin: origin)
    return page["list"]?.array?.first?.object?["vod_name"]?.string
}
