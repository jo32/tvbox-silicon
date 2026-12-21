import Foundation

/// Owns one successor lookup, shared by background preparation and a foreground Next request. Queue and preference
/// changes cancel it; a revision also rejects providers that finish after cancellation. Failed speculation is bounded
/// and never skips a song: foreground playback still uses its normal resolver and recovery path.
@MainActor public final class MusicNextPreparation {
    public init() {}
    public private(set) var prepared: MusicPreparedSelection?
    public private(set) var quality: MusicQualityPreference?
    private var trackID: String?
    private var task: Task<MusicPreparedSelection?, Never>?
    private var revision = UUID()
    private var attempts = 0
    private var retryAt = Date.distantPast

    public func contains(_ trackID: String) -> Bool {
        self.trackID == trackID && (task != nil || prepared != nil)
    }

    public func prepare(for trackID: String, quality: MusicQualityPreference? = nil, now: Date = Date(),
                        load: @escaping @Sendable () async throws -> MusicPreparedSelection,
                        ready: @escaping @MainActor (MusicPreparedSelection) -> Void = { _ in }) {
        if self.trackID != trackID || self.quality != quality || prepared.map({ !$0.usable(for: trackID, now: now) }) == true { cancel() }
        guard task == nil, prepared == nil, attempts < 3, now >= retryAt else { return }
        self.quality = quality
        self.trackID = trackID
        attempts += 1
        let request = revision
        task = Task { [weak self] in
            let found = try? await load()
            guard let self, self.revision == request, !Task.isCancelled else { return nil }
            self.task = nil
            guard let found, found.usable(for: trackID) else {
                self.retryAt = Date().addingTimeInterval(5 * Double(self.attempts))
                return nil
            }
            self.prepared = found
            ready(found)
            return found
        }
    }

    /// Promote the existing request when Next arrives before it finishes. Cancelling the foreground request also
    /// cancels the network work it is waiting on; a different queue's request can never be consumed here.
    public func take(for trackID: String) async -> MusicPreparedSelection? {
        guard self.trackID == trackID else { return nil }
        let request = revision
        let found: MusicPreparedSelection?
        if let prepared { found = prepared }
        else if let task {
            found = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        } else { found = nil }
        guard revision == request else { return nil }
        cancel()
        guard !Task.isCancelled, let found, found.usable(for: trackID) else { return nil }
        return found
    }

    public func cancel() {
        revision = UUID()
        task?.cancel(); task = nil
        prepared = nil; trackID = nil; quality = nil
        attempts = 0; retryAt = .distantPast
    }
}
