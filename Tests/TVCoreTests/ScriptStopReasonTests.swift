import Foundation
import Testing
@testable import TVCore

/// A script call that its caller cancelled is no failure of the source's, and one that ran out of time says so: both
/// used to answer "The script operation stopped", which book and comic sources logged as errors by the hundred (a
/// search replaced by the next one cancels every source still answering).
@Suite(.serialized) struct ScriptStopReasonTests {
    private func session() async throws -> (ScriptSession, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = try await ScriptSession.start(api: "https://scripts.example/stop.js", key: "test", ext: "",
                                                    profile: folder.appendingPathComponent("profile"), label: "test",
                                                    source: "export default { home() { return '1'; } };")
        return (session, folder)
    }
    private let spin = "(() => { while (true) {} })()"

    @Test func aCallThatRunsOutOfTimeSaysSo() async throws {
        let (session, folder) = try await session()
        defer { session.close(); try? FileManager.default.removeItem(at: folder) }
        let answer = await session.evaluate(spin, within: 1)
        #expect(answer["error"]?.string?.contains("did not finish in time") == true, "\(answer)")
        // The book runtime reads it as a slow source (and replaces the runtime), not as a stop.
        do { _ = try await NovelRuntime.evaluate(session, spin, seconds: 1); Issue.record("no error") } catch {
            #expect(NovelRuntime.isStuck(error), "\(error)")
        }
        // The session still answers.
        #expect(await session.evaluate("1 + 1", within: 5)["value"]?.int == 2)
    }

    @Test func aCancelledBookOrComicCallIsACancellation() async throws {
        let (session, folder) = try await session()
        defer { session.close(); try? FileManager.default.removeItem(at: folder) }
        let spin = spin
        let book = Task { _ = try await NovelRuntime.evaluate(session, spin, seconds: 30) }
        try await Task.sleep(for: .milliseconds(200))
        book.cancel()
        await #expect(throws: CancellationError.self) { try await book.value }
        let comic = Task { _ = try await MangaRuntime.call(session, spin, seconds: 30) }
        try await Task.sleep(for: .milliseconds(200))
        comic.cancel()
        await #expect(throws: CancellationError.self) { try await comic.value }
        // Still a timeout when nobody cancelled it.
        do { _ = try await MangaRuntime.call(session, spin, seconds: 1); Issue.record("no error") } catch {
            #expect("\(error)".contains("took too long"), "\(error)")
        }
    }
}

/// In the relay's serialized suite: the installed solver is shared by the whole process, so side by side each took the
/// other's away.
extension CloudflareRelayTests {
    @Test func aCloudflareCheckNobodyWaitsForIsNotLoggedAsAnError() async throws {
        let solver = StopSolver()
        CloudflareRelay.install(solver)
        defer { CloudflareRelay.install(nil) }
        let relay = CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json"))
        let host = "stop-\(UUID().uuidString.prefix(8).lowercased()).example"
        let began = Date()
        let waiting = Task { await relay.solve(host: host, url: URL(string: "https://\(host)/")!) }
        while !solver.started { try await Task.sleep(for: .milliseconds(20)) }
        waiting.cancel()
        #expect(await waiting.value == nil)
        var line: LogEntry?
        for _ in 0..<100 where line == nil {
            line = await Diagnostics.shared.snapshot().entries.last { $0.date >= began && $0.message == "check host=\(host) stopped" }
            if line == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(line?.level == .info)
    }
}

private final class StopSolver: CloudflareSolving, @unchecked Sendable {
    private let lock = NSLock()
    private var began = false
    var started: Bool { lock.withLock { began } }
    func solve(url: URL, userAgent: String, present: Bool) async -> CloudflareClearance? {
        lock.withLock { began = true }
        try? await Task.sleep(for: .seconds(30))
        return nil
    }
}
