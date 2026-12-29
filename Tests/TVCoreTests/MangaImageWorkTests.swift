import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// Image work that finishes only when the test releases it (or its task is cancelled), so nothing here waits on
/// the clock: each test steps the queue itself.
private actor ImageWorkProbe {
    private(set) var starts: [String] = []
    private(set) var priorities: [String: TaskPriority] = [:]
    private(set) var cancellations = 0
    private(set) var active = 0, peak = 0
    private var gates: [String: CheckedContinuation<Bool, Never>] = [:]
    private var released = Set<String>()
    private var waiters: [(starts: Int, cancellations: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// Work that a cancelled task stops.
    func load(_ key: String) async throws -> Data {
        guard await gate(key, cancellable: true) else { throw CancellationError() }
        return Data(key.utf8)
    }
    /// Work that ignores cancellation, as a slow provider hook can: it ends only when released.
    func hold(_ key: String) async { _ = await gate(key, cancellable: false) }

    private func gate(_ key: String, cancellable: Bool) async -> Bool {
        starts.append(key); priorities[key] = Task.currentPriority
        active += 1; peak = max(active, peak); wake()
        let finished: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if released.contains(key) { continuation.resume(returning: true) }
                else if cancellable, Task.isCancelled { continuation.resume(returning: false) }
                else { gates[key] = continuation }
            }
        } onCancel: { if cancellable { Task { await self.open(key, finished: false) } } }
        active -= 1
        if !finished { cancellations += 1 }
        wake()
        return finished
    }

    /// Lets `key`'s work finish, now or whenever it starts.
    func release(_ key: String) { released.insert(key); open(key, finished: true) }
    private func open(_ key: String, finished: Bool) { gates.removeValue(forKey: key)?.resume(returning: finished) }

    /// Returns once this many works have started and this many were cancelled.
    func until(starts: Int = 0, cancellations: Int = 0) async {
        if self.starts.count >= starts, self.cancellations >= cancellations { return }
        await withCheckedContinuation { waiters.append((starts, cancellations, $0)) }
    }
    private func wake() {
        waiters.removeAll { waiter in
            guard starts.count >= waiter.starts, cancellations >= waiter.cancellations else { return false }
            waiter.continuation.resume(); return true
        }
    }
}

/// Lets the work actor take what was just asked of it: waits for the condition itself. A fixed number of yields used
/// to be the limit, and on a loaded Mac the `.utility` prefetch below had not even started by then; after the first
/// turns it now sleeps a moment so lower priorities get a thread, and only a minute without the condition fails.
private func settle(_ condition: () async -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(60)
    var turns = 0
    while !(await condition()), ContinuousClock.now < deadline {
        turns += 1
        if turns < 1_000 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(1)) }
    }
    #expect(await condition())
}

@Test func cancellingOneImageWaiterPreservesTheOther() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let first = Task { try await work.data(key: "same", page: true) { try await probe.load("same") } }
    await probe.until(starts: 1)
    let second = Task { try await work.data(key: "same", page: true) { try await probe.load("same") } }
    await settle { await work.waiters(for: "same") == 2 }
    first.cancel()
    await #expect(throws: CancellationError.self) { _ = try await first.value }
    await settle { await work.waiters(for: "same") == 1 }
    await probe.release("same")
    #expect(try await second.value == Data("same".utf8))
    #expect(await probe.starts == ["same"])
    #expect(await probe.cancellations == 0)
}

@Test func lastImageWaiterCancelsUnderlyingWork() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let only = Task { try await work.data(key: "same", page: false) { try await probe.load("same") } }
    await probe.until(starts: 1)
    only.cancel()
    await #expect(throws: CancellationError.self) { _ = try await only.value }
    await probe.until(cancellations: 1)
    await settle { await work.busySlots == 0 }
}

@Test func imageWorkNeverExceedsSixConcurrentDownloads() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let tasks = (0..<14).map { i in Task(priority: .userInitiated) { try await work.data(key: "\(i)", page: false) { try await probe.load("\(i)") } } }
    await probe.until(starts: 6)
    await settle { await work.queuedCount == 8 }
    #expect(await probe.starts.count == 6)
    // Each finished download lets exactly one more start.
    for done in 0..<14 {
        await probe.release(await probe.starts[done])
        if done + 6 < 14 { await probe.until(starts: done + 7) }
    }
    for task in tasks { _ = try await task.value }
    #expect(await probe.peak == 6)
    #expect(await probe.starts.count == 14)
}

@Test func cancelledFlightCannotClearANewerFlightForTheSameKey() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let old = Task { try await work.data(key: "same", page: true) {
        await probe.hold("old")
        return Data("old".utf8)
    } }
    await probe.until(starts: 1)
    old.cancel()
    await #expect(throws: CancellationError.self) { _ = try await old.value }
    let replacement = Task { try await work.data(key: "same", page: true) { try await probe.load("new") } }
    await probe.until(starts: 2)
    #expect(await work.busySlots == 2)
    // The old flight finishes late, while the replacement is still in flight: it must not answer or drop it.
    await probe.release("old")
    await settle { await work.busySlots == 1 }
    #expect(await work.waiters(for: "same") == 1)
    await probe.release("new")
    #expect(try await replacement.value == Data("new".utf8))
}

@Test func mangaReplacementAndHeadersShareWidthOne() async {
    let probe = ImageWorkProbe(), lane = MangaSearchLane()
    let images = MangaImages(lane: lane) { key, _ in
        await probe.hold(key)
        return [:]
    }
    let old = Task { await images.prepareCovers(source: "old", urls: ["one"], generation: 1, width: 1) }
    await probe.until(starts: 1)
    old.cancel()
    let new = Task {
        guard await lane.acquire(generation: 2, width: 1) else { return }
        await probe.hold("search")
        await lane.release()
    }
    await settle { await lane.waiting == 1 }
    let retry = Task { try? await images.coverRequest(source: "retry", url: "two") }
    await settle { await lane.waiting == 2 }
    await probe.release("old")
    await probe.until(starts: 2)
    #expect(await probe.starts == ["old", "search"])
    await probe.release("search")
    await probe.release("retry")
    _ = await old.value
    await new.value
    _ = await retry.value
    #expect(await probe.peak == 1)
}
