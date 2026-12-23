import Foundation
import CoreGraphics

/// One independent continuation per reader; only the final departure cancels shared work. Cancelled
/// workers retain their slot until they actually finish, so a quick re-request cannot exceed the cap.
/// Work nobody is looking at yet — chapter downloads and pre-cache at `.utility`, reader prefetch at
/// `.medium`/`.utility` — may take at most `backgroundSlots` of the six, so a page or cover on screen
/// (its view's task, `.userInitiated`) always has a slot to start in instead of waiting behind two
/// downloading chapters and the prefetched pages around it, as prefetching already leaves a decode
/// place free (`MangaDecodeGate`).
actor MangaImageWork {
    private struct Flight {
        let id: UUID
        let page: Bool
        /// The most urgent waiter's: a page on screen (its view's task) goes before prefetched pages (`.utility`).
        var priority: TaskPriority { waiters.values.lazy.map(\.priority).max() ?? .background }
        let operation: @Sendable () async throws -> Data
        var task: Task<Void, Never>?
        var waiters: [UUID: (priority: TaskPriority, continuation: CheckedContinuation<Data, Error>)]
    }
    private var pending: [String: Flight] = [:]
    private var queue: [(key: String, id: UUID)] = []
    private var running = 0
    /// Joining a running download never frees its slot. Only queued work can be promoted.
    private var runningBackground: Set<UUID> = []
    static let slots = 6
    /// The most slots downloads and prefetch may hold at once; the rest are kept for on-screen work.
    static let backgroundSlots = 4

    func data(key: String, page: Bool, operation: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        let waiter = UUID(), priority = Task.currentPriority
        return try await withTaskCancellationHandler {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if var flight = pending[key] {
                    flight.waiters[waiter] = (priority, continuation)
                    pending[key] = flight
                    drain()
                } else {
                    let id = UUID()
                    pending[key] = Flight(id: id, page: page, operation: operation, waiters: [waiter: (priority, continuation)])
                    queue.append((key, id))
                    drain()
                }
            }
            try Task.checkCancellation()
            return data
        } onCancel: { Task { await self.cancel(key, waiter: waiter) } }
    }

    /// For tests: how many callers wait on `key`, what waits for a slot, and how many slots are taken.
    func waiters(for key: String) -> Int { pending[key]?.waiters.count ?? 0 }
    func isQueued(_ key: String) -> Bool { queue.contains { $0.key == key } }
    var queuedCount: Int { queue.count }
    var busySlots: Int { running }

    private func cancel(_ key: String, waiter: UUID) {
        guard var flight = pending[key], let (_, continuation) = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            pending[key] = nil
            queue.removeAll { $0.id == flight.id }
            flight.task?.cancel()
        } else {
            pending[key] = flight
            if flight.task != nil, flight.priority <= .medium { runningBackground.insert(flight.id) }
        }
    }

    private func drain() {
        while running < Self.slots, !queue.isEmpty {
            // The most urgent first; at one priority, reader pages before covers, then in the order asked.
            // Background work past its cap is passed over, so on-screen work behind it still starts.
            var best: Int?
            for index in queue.indices {
                guard let flight = pending[queue[index].key], flight.id == queue[index].id else { continue }
                if flight.priority <= .medium, runningBackground.count >= Self.backgroundSlots { continue }
                guard let chosen = best.flatMap({ pending[queue[$0].key] }) else { best = index; continue }
                if (flight.priority.rawValue, flight.page ? 1 : 0) > (chosen.priority.rawValue, chosen.page ? 1 : 0) { best = index }
            }
            guard let best else { return }
            let next = queue.remove(at: best)
            guard var flight = pending[next.key], flight.id == next.id else { continue }
            running += 1
            if flight.priority <= .medium { runningBackground.insert(flight.id) }
            let operation = flight.operation
            flight.task = Task.detached(priority: flight.priority) {
                let result: Result<Data, Error>
                do { try Task.checkCancellation(); result = .success(try await operation()) }
                catch { result = .failure(error) }
                await self.finish(next.key, id: next.id, result: result)
            }
            pending[next.key] = flight
        }
    }

    private func finish(_ key: String, id: UUID, result: Result<Data, Error>) {
        running -= 1
        defer { drain() }
        // Cancelled work may outlive its last waiter and even a replacement with the same key.
        runningBackground.remove(id)
        guard let flight = pending[key], flight.id == id else { return }
        pending[key] = nil
        for (_, continuation) in flight.waiters.values { continuation.resume(with: result) }
    }
}

struct MangaImageRequest: Hashable, Sendable {
    let source: String
    let url: String
    let page: Bool
    let comic: String?
    let chapter: String?
    /// The installed source's revision when the image was asked for, and the profile
    /// that asked (`MangaSources.profileScope`): the bytes a source answers with are
    /// its revision's work — its unscrambling, its headers — and, for a Komga
    /// server, its profile's account's.
    let revision: String
    let scope: String
    var maximumBytes: Int { page ? 64 << 20 : 8 << 20 }
    /// The cache's key: page or cover, then who asked, under which revision of the
    /// source, for which address. It used to be the address under the source alone,
    /// so an image kept before a source update fixed its unscrambling or headers
    /// was hit for good — the reading cache has no expiry, only its size trim —
    /// and two profiles holding the same source (one Komga server, two accounts)
    /// were handed each other's pictures. Files kept under the old key are simply
    /// never named again; the index's sweep and trim reclaim them.
    var key: String { (page ? "page\n" : "cover\n") + scope + "\n" + source + "\n" + revision + "\n" + url }
}

/// Upscales comic pages, one at a time (a page's feature maps take a few hundred MB, and the GPU does one at a time
/// anyway). A page waits for its models to download, shown as it is meanwhile.
public actor MangaEnhancementQueue {
    public enum Stage: Sendable { case original, smoothed, upscaled }
    public typealias Output = (image: CGImage, stage: Stage)

    private let currentTag: @MainActor @Sendable () -> String
    private let process: @Sendable (CGImage, CGFloat, String, Stage) async -> Output?

    public init(currentTag: @escaping @MainActor @Sendable () -> String,
                process: @escaping @Sendable (CGImage, CGFloat, String, Stage) async -> Output?) {
        self.currentTag = currentTag
        self.process = process
    }

    /// A run is the picture at one width under one choice of upscaler and denoise (`cacheTag`): the same picture
    /// wanted at another width, or after the choice changed, is another run, never a join of the old one — joining
    /// it would hand back a page made with the old settings to be cached under the new ones.
    private struct Key: Hashable {
        let picture: ObjectIdentifier
        let width: CGFloat
        let tag: String
        let stage: Stage
    }

    /// One caller waiting for a run, and whether it is the page on screen. Foreground is tracked per waiter, not
    /// per run: a run the page on screen joined and then turned past is a prefetch again once that waiter goes,
    /// however long the pages upscaled ahead keep waiting for it.
    private struct Waiter {
        let foreground: Bool
        let continuation: CheckedContinuation<Output?, Never>
    }

    private final class Job {
        let image: CGImage
        var waiters: [UUID: Waiter] = [:]
        /// Whether anyone still waiting for this run is the page on screen.
        var foreground: Bool { waiters.values.contains { $0.foreground } }
        init(image: CGImage) { self.image = image }
    }

    /// Every run queued or on the GPU, by key: a page turned to while it is being upscaled ahead waits for that
    /// run rather than starting another.
    private var jobs: [Key: Job] = [:]
    /// Queued keys in the order they will run: foreground first, then the order they were asked for.
    private var queue: [Key] = []
    private var active: Key?

    var queuedWidths: [CGFloat] { queue.map(\.width) }

    public func enhance(_ image: CGImage, width: CGFloat, tag: String, stage: Stage = .original, foreground: Bool = false) async -> Output? {
        guard !Task.isCancelled, width > 0, stage != .upscaled else { return nil }
        let key = Key(picture: ObjectIdentifier(image), width: width, tag: tag, stage: stage)
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let job = jobs[key] {
                    let wasForeground = job.foreground
                    job.waiters[waiter] = Waiter(foreground: foreground, continuation: continuation)
                    if foreground, !wasForeground { place(key) }
                } else {
                    let job = Job(image: image)
                    job.waiters[waiter] = Waiter(foreground: foreground, continuation: continuation)
                    jobs[key] = job
                    queue.append(key)
                    place(key)
                    trimQueue()
                    pump()
                }
            }
        } onCancel: {
            Task { await self.abandon(key, waiter) }
        }
    }

    /// A waiter gone (the page turned past, the reader closed): it stops waiting, and a queued run nobody waits
    /// for is dropped before it starts. The run on the GPU keeps its place; its result is discarded.
    private func abandon(_ key: Key, _ waiter: UUID) {
        guard let job = jobs[key], let gone = job.waiters.removeValue(forKey: waiter) else { return }
        gone.continuation.resume(returning: nil)
        if job.waiters.isEmpty {
            if key != active {
                jobs[key] = nil
                queue.removeAll { $0 == key }
            }
        } else if gone.foreground, !job.foreground {
            // The page on screen turned past it: what is left waiting is prefetching, so it goes back behind
            // the pages on screen instead of keeping the place it was lifted to.
            place(key)
        }
    }

    /// A queued run's place: behind the runs the page on screen is waiting for, ahead of the pages upscaled
    /// ahead — or, with nobody on screen waiting for it, behind those too. A run whose foreground waiter has
    /// gone is placed again by `abandon`, so the queue always matches who is still waiting.
    private func place(_ key: Key) {
        guard queue.contains(key), let job = jobs[key] else { return }
        queue.removeAll { $0 == key }
        if job.foreground, let index = queue.firstIndex(where: { jobs[$0]?.foreground == false }) {
            queue.insert(key, at: index)
        } else {
            queue.append(key)
        }
    }

    /// At most eight runs wait: turning pages fast asks for more pages ahead than will ever be shown, and the
    /// oldest of those is dropped (its waiters get the page as it is) instead of delaying the page on screen.
    /// The limit holds even when every queued run is the page on screen — spreads and fast turns ask for more
    /// of those than will ever be shown too — and then the oldest of them is the one displaced.
    private func trimQueue() {
        while queue.count > 8 {
            let index = queue.firstIndex(where: { jobs[$0]?.foreground == false }) ?? queue.startIndex
            let key = queue.remove(at: index)
            jobs.removeValue(forKey: key)?.waiters.values.forEach { $0.continuation.resume(returning: nil) }
        }
    }

    private func pump() {
        guard active == nil, !queue.isEmpty else { return }
        let key = queue.removeFirst()
        guard let job = jobs[key] else { return pump() }
        active = key
        let image = job.image
        Task(priority: job.foreground ? .userInitiated : .medium) {
            let result = await process(image, key.width, key.tag, key.stage)
            let current = await currentTag()
            finish(key, key.tag == current ? result : nil)
        }
    }

    private func finish(_ key: Key, _ result: Output?) {
        active = nil
        jobs.removeValue(forKey: key)?.waiters.values.forEach { $0.continuation.resume(returning: result) }
        pump()
    }
}
