import Foundation

/// What layouts' scripts ask servers for, all pages together. Layouts come from strangers and run again whenever something
/// changes, so the same question is asked once: its answer is kept for a while, also that there was none, and those who ask
/// meanwhile wait for the one under way. New ones go a few at a time and so many a minute; the rest wait in line.
@MainActor public final class LayoutRequests {
    public static let shared = LayoutRequests()
    public struct Busy: LocalizedError {
        public var errorDescription: String? { "The layout asks for too much at once. Ask only for what the page shows." }
    }
    private struct Kept { let value: Result<any Sendable, any Error>, until: Date }
    @MainActor private final class Flight {
        let task: Task<any Sendable, any Error>
        var waiting = 0
        init(_ task: Task<any Sendable, any Error>) { self.task = task }
    }
    private let lanes: Int, most: Int, window: TimeInterval, room: Int
    private var kept: [String: Kept] = [:], order: [String] = []
    private var flights: [String: Flight] = [:]
    private var running = 0, started: [Date] = [], tickets = 0
    private var line: [(id: Int, go: CheckedContinuation<Void, any Error>)] = []
    private var timer: Task<Void, Never>?
    private static let mostKept = 200, missKept: TimeInterval = 20

    /// At most `lanes` at once and `most` in `window` seconds, with `room` more in line.
    public init(lanes: Int = 4, most: Int = 60, window: TimeInterval = 60, room: Int = 100) { self.lanes = lanes; self.most = most; self.window = window; self.room = room }

    /// The answer to `key`, no older than `seconds`. A page that leaves cancels its question, unless another one waits for it too.
    public func ask<Value: Sendable>(_ key: String, for seconds: TimeInterval, _ work: @escaping @MainActor @Sendable () async throws -> Value) async throws -> Value {
        if let known = kept[key], known.until > Date(), let value = try known.value.get() as? Value { return value }
        let flight: Flight
        if let under = flights[key] { flight = under } else {
            flight = Flight(Task { [weak self] in
                try await self?.enter()
                defer { self?.leave() }
                return try await work()
            })
            flights[key] = flight
            Task { [weak self] in
                let result = await flight.task.result
                guard let self, self.flights[key] === flight else { return }
                self.flights[key] = nil
                switch result {
                case .success: self.keep(key, result, for: seconds)
                // Left or refused is no answer: the next one to ask may have it.
                case .failure(let error) where error is CancellationError || error is Busy || (error as? URLError)?.code == .cancelled: break
                case .failure: self.keep(key, result, for: min(seconds, Self.missKept))
                }
            }
        }
        flight.waiting += 1
        let value = try await withTaskCancellationHandler { try await flight.task.value } onCancel: {
            Task { @MainActor [weak self] in
                flight.waiting -= 1
                guard flight.waiting == 0 else { return }
                flight.task.cancel()
                if let self, self.flights[key] === flight { self.flights[key] = nil }
            }
        }
        try Task.checkCancellation()
        guard let value = value as? Value else { throw CancellationError() }
        return value
    }

    private func keep(_ key: String, _ value: Result<any Sendable, any Error>, for seconds: TimeInterval) {
        order.removeAll { $0 == key }; order.append(key)
        kept[key] = Kept(value: value, until: Date().addingTimeInterval(seconds))
        if order.count > Self.mostKept { kept[order.removeFirst()] = nil }
    }

    // MARK: The line

    private func admit() -> Bool {
        let now = Date()
        started.removeAll { now.timeIntervalSince($0) >= window }
        guard running < lanes, started.count < most else { return false }
        running += 1; started.append(now)
        return true
    }
    private func enter() async throws {
        try Task.checkCancellation()
        if line.isEmpty, admit() { return }
        guard line.count < room else { throw Busy() }
        tickets += 1
        let id = tickets
        try await withTaskCancellationHandler { try await wait(id) } onCancel: { Task { @MainActor [weak self] in self?.drop(id) } }
    }
    private func wait(_ id: Int) async throws {
        try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, any Error>) in
            guard !Task.isCancelled else { return go.resume(throwing: CancellationError()) }
            line.append((id: id, go: go))
            move()
        }
    }
    private func drop(_ id: Int) {
        guard let place = line.firstIndex(where: { $0.id == id }) else { return }
        line.remove(at: place).go.resume(throwing: CancellationError())
    }
    private func leave() { running -= 1; move() }
    private func move() {
        while !line.isEmpty, admit() { line.removeFirst().go.resume() }
        guard !line.isEmpty, running < lanes, timer == nil, let first = started.first else { return }
        timer = Task { [weak self, window] in
            try? await Task.sleep(for: .seconds(max(0.01, first.addingTimeInterval(window).timeIntervalSinceNow)))
            self?.timer = nil
            self?.move()
        }
    }
}
