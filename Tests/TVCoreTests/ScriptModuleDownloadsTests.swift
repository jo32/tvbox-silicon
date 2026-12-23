import Foundation
import Testing
@testable import TVCore

@Suite struct ScriptModuleDownloadsTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
    /// Its own thread: the calls block.
    private func start(_ downloads: ScriptModuleDownloads, stopped: @escaping @Sendable () -> Bool = { false },
                       load: @escaping @Sendable () throws -> String) -> Task<String?, Never> {
        Task { await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: try? downloads.source("https://example.com/lib.js", stopped: stopped, load: load)) }
        } }
    }

    @Test func sourcesStartedTogetherShareOneDownload() async throws {
        let downloads = ScriptModuleDownloads(), loads = Counter(), gate = DispatchSemaphore(value: 0)
        let first = start(downloads) { loads.add(); gate.wait(); return "lib" }
        try await until { loads.count == 1 }
        let others = (0..<8).map { _ in start(downloads) { loads.add(); return "own" } }
        try await until { downloads.waiting == 8 }
        gate.signal()
        #expect(await first.value == "lib")
        for other in others { #expect(await other.value == "lib") }
        #expect(loads.count == 1)
        // The next one starts afresh.
        #expect(await start(downloads) { "new" }.value == "new")
    }

    @Test func aFailedDownloadLeavesTheOthersTheirOwn() async throws {
        let downloads = ScriptModuleDownloads(), loads = Counter(), gate = DispatchSemaphore(value: 0)
        let first = start(downloads) { loads.add(); gate.wait(); throw CancellationError() }
        try await until { loads.count == 1 }
        let other = start(downloads) { "own" }
        try await until { downloads.waiting == 1 }
        gate.signal()
        #expect(await first.value == nil)
        #expect(await other.value == "own")
    }

    @Test func aStoppedSourceDoesNotWait() async throws {
        let downloads = ScriptModuleDownloads(), loads = Counter(), stop = Counter(), gate = DispatchSemaphore(value: 0)
        let first = start(downloads) { loads.add(); gate.wait(); return "lib" }
        try await until { loads.count == 1 }
        let other = start(downloads, stopped: { stop.count > 0 }) { "own" }
        try await until { downloads.waiting == 1 }
        stop.add()
        #expect(await other.value == nil)
        gate.signal()
        #expect(await first.value == "lib")
    }
}
