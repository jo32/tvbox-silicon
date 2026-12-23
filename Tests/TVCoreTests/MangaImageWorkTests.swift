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

@Test func queuedReaderPageStartsBeforeQueuedCovers() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let running = (0..<6).map { i in Task(priority: .userInitiated) { try await work.data(key: "running\(i)", page: false) { try await probe.load("running\(i)") } } }
    await probe.until(starts: 6)
    let cover = Task { try await work.data(key: "cover", page: false) { try await probe.load("cover") } }
    await settle { await work.isQueued("cover") }
    let page = Task { try await work.data(key: "page", page: true) { try await probe.load("page") } }
    await settle { await work.isQueued("page") }
    await probe.release("running0")
    await probe.until(starts: 7)
    #expect(await probe.starts.last == "page")
    for key in ["running1", "running2", "running3", "running4", "running5", "page", "cover"] { await probe.release(key) }
    for task in running + [cover, page] { _ = try await task.value }
    #expect(await probe.starts.last == "cover")
}

@Test func onScreenImageGoesFirstAndKeepsItsPriority() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let running = (0..<6).map { i in Task(priority: .userInitiated) { try await work.data(key: "running\(i)", page: true) { try await probe.load("running\(i)") } } }
    await probe.until(starts: 6)
    // The reader prefetches at .utility; a page on screen asks from its view's task.
    let prefetch = Task(priority: .utility) { try await work.data(key: "prefetch", page: true) { try await probe.load("prefetch") } }
    await settle { await work.isQueued("prefetch") }
    let shown = Task(priority: .userInitiated) { try await work.data(key: "shown", page: true) { try await probe.load("shown") } }
    await settle { await work.isQueued("shown") }
    await probe.release("running0")
    await probe.until(starts: 7)
    #expect(await probe.starts.last == "shown")
    for key in ["running1", "running2", "running3", "running4", "running5", "shown", "prefetch"] { await probe.release(key) }
    for task in running + [prefetch, shown] { _ = try await task.value }
    #expect(await probe.priorities["shown"] == .userInitiated)
    #expect(await probe.priorities["prefetch"] == .utility)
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

@Test func cancelledQueuedImageNeverStarts() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let running = (0..<6).map { i in Task(priority: .userInitiated) { try await work.data(key: "running\(i)", page: false) { try await probe.load("running\(i)") } } }
    await probe.until(starts: 6)
    let queued = Task { try await work.data(key: "queued", page: true) { try await probe.load("queued") } }
    await settle { await work.isQueued("queued") }
    queued.cancel()
    await #expect(throws: CancellationError.self) { _ = try await queued.value }
    await settle { await !work.isQueued("queued") }
    for i in 0..<6 { await probe.release("running\(i)") }
    for task in running { _ = try await task.value }
    await settle { await work.busySlots == 0 }
    #expect(await !probe.starts.contains("queued"))
}

@Test func imageCacheKeysFollowRevisionAndProfile() {
    // The key names who asked and under which revision of the source, not the
    // address under the source alone: a source update that fixes its
    // unscrambling or headers must not be handed the old revision's picture
    // for good, and two profiles holding the same source (one Komga server,
    // two accounts) must not be handed each other's.
    let page = MangaImageRequest(source: "s", url: "u", page: true, comic: "c", chapter: "1",
                                 revision: "r1", scope: "main")
    let cover = MangaImageRequest(source: "s", url: "u", page: false, comic: nil, chapter: nil,
                                  revision: "r1", scope: "main")
    #expect(page.key == "page\nmain\ns\nr1\nu")
    #expect(cover.key == "cover\nmain\ns\nr1\nu")
    #expect(MangaImageRequest(source: "s", url: "u", page: true, comic: "c", chapter: "2",
                              revision: "r1", scope: "main").key == page.key)
    #expect(MangaImageRequest(source: "s", url: "u", page: true, comic: "c", chapter: "1",
                              revision: "r2", scope: "main").key != page.key)
    #expect(MangaImageRequest(source: "s", url: "u", page: true, comic: "c", chapter: "1",
                              revision: "r1", scope: "other").key != page.key)
    #expect(MangaImageRequest(source: "s", url: "u", page: false, comic: nil, chapter: nil,
                              revision: "r2", scope: "main").key != cover.key)
    #expect(MangaImageRequest(source: "s", url: "u", page: false, comic: nil, chapter: nil,
                              revision: "r1", scope: "other").key != cover.key)
    #expect(page.maximumBytes == 64 << 20)
    #expect(cover.maximumBytes == 8 << 20)
}

@Test func downloadsAndPrefetchLeaveSlotsForThePageOnScreen() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    // Two chapters caching at once ask for eight pages at .utility, and the reader prefetches around
    // the page being read: together they used to take all six slots, and turning to a page nobody had
    // prefetched waited for a download to finish.
    let downloads = (0..<8).map { i in Task(priority: .utility) { try await work.data(key: "download\(i)", page: true) { try await probe.load("download\(i)") } } }
    await probe.until(starts: MangaImageWork.backgroundSlots)
    await settle { await work.queuedCount == 8 - MangaImageWork.backgroundSlots }
    #expect(await probe.starts.count == MangaImageWork.backgroundSlots)
    let shown = Task(priority: .userInitiated) { try await work.data(key: "shown", page: true) { try await probe.load("shown") } }
    await probe.until(starts: MangaImageWork.backgroundSlots + 1)
    #expect(await probe.starts.last == "shown")
    // The kept slots are for on-screen work only: the queued downloads still wait.
    await settle { await work.queuedCount == 8 - MangaImageWork.backgroundSlots }
    for key in await probe.starts { await probe.release(key) }
    for i in 0..<8 { await probe.release("download\(i)") }
    await probe.release("shown")
    for task in downloads { _ = try await task.value }
    _ = try await shown.value
    #expect(await probe.starts.count == 9)
}

@Test func pageOnScreenJoiningAQueuedDownloadStartsItInAKeptSlot() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let downloads = (0..<5).map { i in Task(priority: .utility) { try await work.data(key: "download\(i)", page: true) { try await probe.load("download\(i)") } } }
    await probe.until(starts: MangaImageWork.backgroundSlots)
    await settle { await work.queuedCount == 1 }
    let started = await probe.starts
    let queued = (0..<5).map { "download\($0)" }.first { !started.contains($0) }!
    // Turning to the queued page: the same flight, now asked for on screen, starts without waiting
    // for a running download to finish, and is not fetched twice.
    let shown = Task(priority: .userInitiated) { try await work.data(key: queued, page: true) { try await probe.load("again") } }
    await probe.until(starts: MangaImageWork.backgroundSlots + 1)
    #expect(await probe.starts.last == queued)
    #expect(await probe.priorities[queued] == .userInitiated)
    for i in 0..<5 { await probe.release("download\(i)") }
    for task in downloads { _ = try await task.value }
    #expect(try await shown.value == Data(queued.utf8))
    #expect(await !probe.starts.contains("again"))
}

@Test func cancelledDownloadHoldsItsBackgroundSlotUntilItFinishes() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let slow = Task(priority: .utility) {
        try await work.data(key: "slow", page: true) { await probe.hold("slow"); return Data() }
    }
    await probe.until(starts: 1)
    let downloads = (0..<4).map { i in
        Task(priority: .utility) { try await work.data(key: "\(i)", page: true) { try await probe.load("\(i)") } }
    }
    await probe.until(starts: 4)
    await settle { await work.queuedCount == 1 }
    slow.cancel()
    await #expect(throws: CancellationError.self) { _ = try await slow.value }
    let shown = Task(priority: .userInitiated) { try await work.data(key: "shown", page: true) { try await probe.load("shown") } }
    await probe.until(starts: 5)
    #expect(await work.queuedCount == 1)
    #expect(await probe.starts.last == "shown")
    await probe.release("slow")
    await probe.release("shown")
    for i in 0..<4 { await probe.release("\(i)") }
    for task in downloads + [shown] { _ = try await task.value }
}

@Test func mangaCoverWaitsForDelayedRewrite() async throws {
    let probe = ImageWorkProbe()
    let images = MangaImages(lane: MangaSearchLane()) { _, urls in
        await probe.hold("rewrite")
        return [urls[0]: ("https://example.org/real", [:], false)]
    }
    let token = images.expectCoverPreparation(source: "s", urls: ["raw"])
    async let cover = images.coverRequest(source: "s", url: "raw")
    let batch = Task {
        defer { images.finishCoverPreparation(source: "s", token: token) }
        await images.prepareCovers(source: "s", urls: ["raw"])
    }
    await probe.until(starts: 1)
    await probe.release("rewrite")
    await batch.value
    let answer = try await cover
    #expect(answer.url == "https://example.org/real")
    #expect(await probe.starts == ["rewrite"])
}

@Test func mangaCoverFailureCanRetryWithoutCachingTheRawAddress() async throws {
    let probe = ImageWorkProbe()
    await probe.release("ask")
    let images = MangaImages(lane: MangaSearchLane()) { _, urls in
        await probe.hold("ask")
        return await probe.starts.count == 1 ? [:] : [urls[0]: ("https://example.org/retry", [:], false)]
    }
    await #expect(throws: URLError.self) { try await images.coverRequest(source: "s", url: "raw") }
    let answer = try await images.coverRequest(source: "s", url: "raw")
    #expect(answer.url == "https://example.org/retry")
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

@MainActor private final class EnhancementSettings {
    var tag = "smooth"
}

@MainActor @Test func mangaEnhancementBoundsNineForegroundJobsAndDiscardsChangedSettings() async throws {
    let probe = ImageWorkProbe(), settings = EnhancementSettings()
    let picture = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage())
    let queue = MangaEnhancementQueue(currentTag: { settings.tag }) { image, width, _, _ in
        if width == 1 { await probe.hold("scaling") }
        return (image, .upscaled)
    }
    let active = Task { await queue.enhance(picture, width: 1, tag: "smooth") }
    await probe.until(starts: 1)
    var jobs: [Task<MangaEnhancementQueue.Output?, Never>] = []
    for width in 2...10 {
        jobs.append(Task { await queue.enhance(picture, width: CGFloat(width), tag: "sharp", foreground: true) })
        await settle { @Sendable in await queue.queuedWidths.last == CGFloat(width) }
    }
    #expect(await queue.queuedWidths == (3...10).map { CGFloat($0) })
    settings.tag = "sharp"
    await probe.release("scaling")
    #expect(await active.value == nil)
    #expect(await jobs[0].value == nil)
    for job in jobs.dropFirst() { #expect(await job.value?.image === picture) }
}

@Test func mangaEnhancementCancelledPromotionRestoresPrefetchPriority() async throws {
    let probe = ImageWorkProbe()
    let picture = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage())
    let queue = MangaEnhancementQueue(currentTag: { "smooth" }) { image, width, _, _ in
        if width == 1 { await probe.hold("scaling") }
        return (image, .upscaled)
    }
    let active = Task { await queue.enhance(picture, width: 1, tag: "smooth") }
    await probe.until(starts: 1)
    let first = Task { await queue.enhance(picture, width: 2, tag: "smooth") }
    await settle { await queue.queuedWidths == [2] }
    let second = Task { await queue.enhance(picture, width: 3, tag: "smooth") }
    await settle { await queue.queuedWidths == [2, 3] }
    let visible = Task { await queue.enhance(picture, width: 3, tag: "smooth", foreground: true) }
    await settle { await queue.queuedWidths == [3, 2] }
    visible.cancel()
    #expect(await visible.value == nil)
    #expect(await queue.queuedWidths == [2, 3])
    await probe.release("scaling")
    for job in [active, first, second] { #expect(await job.value?.image === picture) }
}

@Test func visibleReadersJoiningAndLeavingDoNotFreeDownloadSlots() async throws {
    let work = MangaImageWork(), probe = ImageWorkProbe()
    let downloads = (0..<6).map { i in
        Task(priority: .utility) { try await work.data(key: "\(i)", page: true) { try await probe.load("\(i)") } }
    }
    await probe.until(starts: 4)
    await settle { await work.queuedCount == 2 }
    let keys = await probe.starts.prefix(2)
    let readers = keys.map { key in
        Task(priority: .userInitiated) { try await work.data(key: key, page: true) { Data() } }
    }
    for key in keys { await settle { await work.waiters(for: key) == 2 } }
    for reader in readers { reader.cancel(); _ = await reader.result }
    #expect(await work.busySlots == 4)
    #expect(await work.queuedCount == 2)
    for i in 0..<6 { await probe.release("\(i)") }
    for download in downloads { _ = try await download.value }
}

@Test func smoothedPagesCanRetryOnlyTheUpscale() async throws {
    let picture = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage())
    let queue = MangaEnhancementQueue(currentTag: { "both" }) { image, _, _, stage in
        (image, stage == .original ? .smoothed : .upscaled)
    }
    let first = try #require(await queue.enhance(picture, width: 100, tag: "both"))
    #expect(first.stage == .smoothed)
    let retry = try #require(await queue.enhance(first.image, width: 100, tag: "both", stage: first.stage))
    #expect(retry.stage == .upscaled)
    #expect(await queue.enhance(retry.image, width: 100, tag: "both", stage: retry.stage) == nil)
}
