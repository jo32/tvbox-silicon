import Foundation
import os

/// The on-device plugin queue turning a caller away because it is full. That is this device's queue, not the
/// source: the same call works once the calls ahead of it finish.
public enum PluginQueue {
    enum Failure: LocalizedError {
        case busy, timeout

        var errorDescription: String? {
            switch self {
            case .busy: L10n.text("The plugin runtime is busy. Wait for the current source.")
            case .timeout: L10n.text("The source took too long to respond.")
            }
        }
    }

    /// The caller asks again when turned away, so it leaves the queue's room to callers that would show the error.
    @TaskLocal static var asksAgain = false

    public static func isBusy(_ error: Error) -> Bool { error as? Failure == .busy }

    /// Runs `call`, and while the queue turns it away, waits `delays` seconds in turn and calls again. The last call
    /// waits in the queue like any other.
    public static func retrying<T: Sendable>(delays: [Double] = [1, 2, 4, 8], _ call: @Sendable () async throws -> T) async throws -> T {
        for delay in delays {
            do { return try await $asksAgain.withValue(true) { try await call() } } catch where isBusy(error) { try await Task.sleep(for: .seconds(delay)) }
        }
        return try await call()
    }
}

/// Native plugin calls on two lanes. Searches run up to `width` at a time. Everything else (home,
/// detail, playback) is what the viewer is waiting on: it has its own `interactiveWidth` slots
/// and never waits behind a search burst. Java serializes calls per source, so a detail request
/// only waits for a search of the same source. Identical in-flight requests share work;
/// cancelled queued requests are removed before they can enter Java. Running Java is never
/// interrupted, but when its last caller goes away the host hears `cancel`: a call still waiting
/// to open its plugin gives up instead of loading a plugin nobody wants.
final class SerializedPluginWorker: @unchecked Sendable {
    /// Mutable state is only touched under `lock`.
    private final class Work: @unchecked Sendable {
        let resources: String
        let json: String
        let search: Bool
        let id = UUID().uuidString
        let queued = ContinuousClock.now
        var waiters: [UUID: CheckedContinuation<String, Error>] = [:]
        var startHandlers: [UUID: @Sendable () -> Void] = [:]
        var started = false
        init(resources: String, json: String, search: Bool) {
            self.resources = resources; self.json = json; self.search = search
        }
    }
    private let lock = NSLock()
    private let execute: @Sendable (String, String) -> Result<String, Error>
    private let ran = OSAllocatedUnfairLock(initialState: false)
    /// Tells the host a running call lost its callers (resources, request id). The id reaches the
    /// host as the request's `request` field.
    private let abandon: (@Sendable (String, String) -> Void)?
    private let timeout: TimeInterval
    /// A search's limit once the plugin runtime is warm (#2865); nil = `timeout`. Cold startup keeps `timeout`,
    /// which also covers preparing the JVM.
    private let searchTimeout: TimeInterval?
    /// An interactive call's limit once the plugin runtime is warm; nil = `timeout`. The host stops
    /// a spider at its own deadline (150 s at most), so a warm caller need not wait out the cold
    /// startup allowance when Java ignores that deadline.
    private let interactiveTimeout: TimeInterval?
    private let maximumPending: Int
    /// Interactive calls that may wait when their caller won't ask again (`PluginQueue.asksAgain`): a page opened while
    /// a few slow sources hold the slots waits its turn instead of failing at once.
    private let maximumWaiting: Int
    /// Searches at once, read as each call queues or ends, so a changed setting (`SearchWidths`) applies at once.
    private let searchWidth: @Sendable () -> Int
    private var width: Int { max(1, searchWidth()) }
    private let interactiveWidth: Int
    private var pending: [Work] = []
    private var running: [Work] = []

    init(timeout: TimeInterval = 900, searchTimeout: TimeInterval? = nil, interactiveTimeout: TimeInterval? = nil, maximumPending: Int = 2, maximumWaiting: Int? = nil, width: @autoclosure @escaping @Sendable () -> Int = 5,
         interactiveWidth: Int = 2,
         abandon: (@Sendable (String, String) -> Void)? = nil,
         execute: @escaping @Sendable (String, String) -> Result<String, Error>) {
        self.timeout = timeout; self.searchTimeout = searchTimeout; self.interactiveTimeout = interactiveTimeout; self.maximumPending = maximumPending
        self.maximumWaiting = max(maximumPending, maximumWaiting ?? 0)
        self.searchWidth = width; self.interactiveWidth = max(1, interactiveWidth)
        self.abandon = abandon
        self.execute = { [ran] resources, json in
            ran.withLock { $0 = true }
            return execute(resources, json)
        }
    }

    /// Whether any call went to the host since launch: before the first one there is no runtime, and nothing to ask it.
    var hasRun: Bool { ran.withLock { $0 } }

    func request(resources: String, json: String, search: Bool = false, onStart: (@Sendable () -> Void)? = nil) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock(); continuation.resume(throwing: CancellationError()); return
                }
                // Join before checking queue capacity. A duplicate consumes no slot.
                if let matching = (running + pending).first(where: { !$0.waiters.isEmpty && $0.resources == resources && $0.json == json }) {
                    matching.waiters[id] = continuation
                    let started = matching.started
                    if !started { matching.startHandlers[id] = onStart }
                    lock.unlock()
                    if started { onStart?() }
                    return
                }
                // A search burst may briefly queue a full width.
                let queued = pending.count(where: { $0.search == search })
                let room = search ? maximumPending + width : PluginQueue.asksAgain ? maximumPending : maximumWaiting
                guard queued < room else {
                    let state = "pending=\(pending.count) running=\(running.count)"
                    lock.unlock()
                    Diagnostics.shared.record(.warning, "jar.queue", "rejected busy search=\(search) \(state)")
                    continuation.resume(throwing: PluginQueue.Failure.busy); return
                }
                let work = Work(resources: resources, json: json, search: search)
                work.waiters[id] = continuation; work.startHandlers[id] = onStart; pending.append(work)
                scheduleLocked()
                if pending.last === work {
                    let limit = limit(search: search)
                    DispatchQueue.global().asyncAfter(wallDeadline: .now() + limit) { [weak self, weak work] in
                        if let work { self?.expireQueued(work) }
                    }
                }
                lock.unlock()
            }
        } onCancel: { self.cancel(id) }
    }

    private func cancel(_ id: UUID) {
        lock.lock()
        var waiter: CheckedContinuation<String, Error>?
        var abandoned: Work?
        for work in running where waiter == nil {
            waiter = work.waiters.removeValue(forKey: id)
            work.startHandlers[id] = nil
            if waiter != nil, work.waiters.isEmpty { abandoned = work }
        }
        if waiter == nil {
            for work in pending {
                if let removed = work.waiters.removeValue(forKey: id) { work.startHandlers[id] = nil; waiter = removed; break }
            }
            pending.removeAll { $0.waiters.isEmpty }
            scheduleLocked()
        }
        lock.unlock()
        waiter?.resume(throwing: CancellationError())
        if let abandoned, let abandon {
            Diagnostics.shared.record(.debug, "jar.queue", "abandoned search=\(abandoned.search)")
            DispatchQueue.global(qos: .utility).async { abandon(abandoned.resources, abandoned.id) }
        }
    }

    private func limit(search: Bool) -> TimeInterval {
        guard PluginPreparation.runtimeReady else { return timeout }
        return (search ? searchTimeout : interactiveTimeout) ?? timeout
    }

    /// A timed-out plugin can still occupy its native slot. Bound the wait for a slot too (#8400),
    /// without charging a source that never ran or interrupting one that has since started.
    private func expireQueued(_ work: Work) {
        lock.lock()
        guard let index = pending.firstIndex(where: { $0 === work }) else { lock.unlock(); return }
        pending.remove(at: index)
        lock.unlock()
        for waiter in work.waiters.values { waiter.resume(throwing: PluginQueue.Failure.busy) }
    }

    /// A slow call (first preparation, heavy plugin crypto on the interpreter) is not a stuck
    /// runtime: fail only its callers. It keeps its slot until Java returns, so widths stay honest,
    /// and the host hears `cancel`, which stops the plugin at its next wait.
    private func expire(_ work: Work, after limit: TimeInterval) {
        lock.lock()
        guard running.contains(where: { $0 === work }) else { lock.unlock(); return }
        let waiters = Array(work.waiters.values); work.waiters.removeAll()
        lock.unlock()
        Diagnostics.shared.record(.warning, "jar.timing", "search=\(work.search) timed out after \(Int(limit))s; asked the plugin to stop")
        for waiter in waiters { waiter.resume(throwing: PluginQueue.Failure.timeout) }
        if let abandon { DispatchQueue.global(qos: .utility).async { abandon(work.resources, work.id) } }
    }

    /// A host command that never enters a plugin's request queue (the CDN address behind a drive
    /// proxy, reopening a proxy). Playback needs it at once, so it never waits behind plugin calls.
    func immediate(resources: String, json: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { [execute] in continuation.resume(with: execute(resources, json)) }
            thread.name = "On-device plugins (host command)"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 8 * 1024 * 1024
            thread.start()
        }
    }

    /// Background host work (ahead-of-time conversion, opening a source ahead): its own thread, at utility priority
    /// unless asked otherwise, outside both lanes, so it never takes a slot a viewer's request needs.
    func background(resources: String, json: String, priority: QualityOfService = .utility) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { [execute] in continuation.resume(with: execute(resources, json)) }
            thread.name = "On-device plugins (background)"
            thread.qualityOfService = priority
            thread.stackSize = 8 * 1024 * 1024
            thread.start()
        }
    }

    /// Starts queued work in arrival order within each lane. Call with `lock` held.
    private func scheduleLocked() {
        var searches = running.count(where: \.search)
        var interactive = running.count - searches
        let width = self.width
        var index = 0
        while index < pending.count {
            let next = pending[index]
            guard next.search ? searches < width : interactive < interactiveWidth else { index += 1; continue }
            if next.search { searches += 1 } else { interactive += 1 }
            pending.remove(at: index); running.append(next)
            // Each call gets its own large-stack thread; plugin code recurses deeply.
            let thread = Thread { [self] in perform(next) }
            thread.name = "On-device plugins"
            thread.qualityOfService = .userInitiated
            thread.stackSize = 8 * 1024 * 1024
            thread.start()
        }
    }

    private func perform(_ work: Work) {
        let began = ContinuousClock.now
        lock.lock()
        work.started = true
        let startHandlers = Array(work.startHandlers.values); work.startHandlers.removeAll()
        lock.unlock()
        // Only native execution moves a caller out of the Swift queue, including joined callers.
        for handler in startHandlers { handler() }
        // Host deadlines run 60-150 s; once Java is warm, a plugin ignoring its deadline must not keep its
        // callers waiting the full 900 s (#2865, searches first): they fail and the host hears `cancel` sooner.
        // The slot itself stays taken until Java returns (`expire`). Cold startup still gets the long timeout
        // for JVM preparation.
        let limit = limit(search: work.search)
        let timer = DispatchWorkItem { [self, work] in expire(work, after: limit) }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timer)
        let result = execute(work.resources, abandon == nil ? work.json : Self.tagged(work.json, id: work.id))
        timer.cancel()
        lock.lock()
        running.removeAll { $0 === work }
        let waiters = Array(work.waiters.values); work.waiters.removeAll()
        let concurrent = running.count
        scheduleLocked()
        lock.unlock()
        Diagnostics.shared.record(.debug, "jar.timing", "queue=\(work.queued.duration(to: began)) execution=\(began.duration(to: .now)) callers=\(waiters.count) search=\(work.search) alsoRunning=\(concurrent)")
        for waiter in waiters { waiter.resume(with: result) }
    }

    /// The request with its id as a leading `request` field, so the host can match a later `cancel`.
    static func tagged(_ json: String, id: String) -> String {
        guard json.hasPrefix("{"), json.dropFirst().contains(where: { !$0.isWhitespace && $0 != "}" }) else { return json }
        return "{\"request\":\"\(id)\"," + json.dropFirst()
    }

    // Bounded scheduling metrics, also used to synchronize concurrency tests.
    var scheduling: (pending: Int, callers: Int) {
        lock.lock(); defer { lock.unlock() }
        return (pending.count, running.reduce(0) { $0 + $1.waiters.count } + pending.reduce(0) { $0 + $1.waiters.count })
    }
}
