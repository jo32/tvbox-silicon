import Foundation

/// Listens to a video ahead of the playhead and keeps its generated track up to date. Runs on a thread of its own:
/// never the main thread, and never the cooperative pool, as FFmpeg's network reads and the model block it.
///
/// What it listens to next is the first stretch not yet listened to from just before the playhead, up to `ahead`
/// seconds past it. Playback that goes on keeps the stretch moving; a seek moves it to the new place at once (within
/// one chunk); a stretch listened to before, now or on an earlier play (the cache), is skipped. Once everything up
/// to `ahead` is done it waits for the playhead to move.
public final class SpeechSubtitleGenerator: @unchecked Sendable {
    /// How far past the playhead it listens: the lines are ready well before they are needed, and a paused video
    /// doesn't keep the processor busy for long.
    public static let ahead = 150.0
    /// From this far before the playhead: a line just started when a seek lands is heard whole.
    public static let behind = 1.5
    /// Seconds of sound decoded at a time; also how quickly a seek is noticed.
    static let chunk = 6.0
    /// The track is written to the cache at most this often while it grows.
    static let saveInterval = 20.0

    public enum State: Equatable, Sendable {
        case loading
        /// Listening; `reach` is how far past the playhead the lines are ready.
        case listening(reach: Double)
        /// Everything up to `ahead` (or the end) is done.
        case waiting
        case paused
        case failed(String)
    }

    /// Opens the sound; its argument tells a blocked read that the generator stopped.
    private let openAudio: (@escaping @Sendable () -> Bool) throws -> SpeechAudioSource
    private let makeListener: () throws -> SpeechListening
    private let save: (SpeechTrack) -> Void
    private let condition = NSCondition()
    // Guarded by `condition`.
    private var track: SpeechTrack
    private var playhead = 0.0
    private var stopped = false
    private var paused = false
    private var thread: Thread?

    /// The track grew (on the generator's thread).
    public var changed: @Sendable (SpeechTrack) -> Void = { _ in }
    /// What it is doing (on the generator's thread).
    public var stateChanged: @Sendable (State) -> Void = { _ in }

    public init(track: SpeechTrack, playhead: Double, openAudio: @escaping (@escaping @Sendable () -> Bool) throws -> SpeechAudioSource,
                listener: @escaping () throws -> SpeechListening, save: @escaping (SpeechTrack) -> Void = { _ in }) {
        self.track = track; self.playhead = playhead
        self.openAudio = openAudio; makeListener = listener; self.save = save
    }

    public func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Yingxia speech subtitles"
        thread.qualityOfService = .utility
        // ONNX Runtime's kernels want more than a secondary thread's default 512 KB.
        thread.stackSize = 8 << 20
        self.thread = thread
        thread.start()
    }

    /// Where playback is, in seconds; called by the player's clock.
    public func setPlayhead(_ seconds: Double) {
        guard seconds.isFinite else { return }
        condition.withLock { playhead = max(0, seconds); condition.broadcast() }
    }

    /// Holds still (the app went to the background) until `resume`.
    public func pause() { condition.withLock { paused = true } }
    public func resume() { condition.withLock { paused = false; condition.broadcast() } }

    /// Stops for good, as soon as the current chunk is done; the model is freed with the thread.
    public func stop() { condition.withLock { stopped = true; condition.broadcast() } }

    public var isStopped: Bool { condition.withLock { stopped } }

    // MARK: The generator's thread

    private func run() {
        stateChanged(.loading)
        let audio: SpeechAudioSource, listener: SpeechListening
        do {
            audio = try openAudio { [weak self] in self?.isStopped ?? true }
            listener = try makeListener()
        } catch {
            if !isStopped { stateChanged(.failed(error.localizedDescription)) }
            Diagnostics.shared.record(.warning, "speechsubs", "start failed: \(Diagnostics.describe(error))")
            return
        }
        defer { audio.close() }
        if let duration = audio.duration { condition.withLock { track.duration = duration } }
        var position: Double?
        var failures = 0
        var lastSave = Date(), unsaved = false
        var lastState: State?
        var wasComplete = condition.withLock { track.isComplete }
        // Stretches heard with nothing said since the last `changed`: told once listening catches up, for the status.
        var quiet = false
        func report(_ state: State) {
            guard state != lastState else { return }
            lastState = state
            stateChanged(state)
        }
        func keep(_ utterances: [SpeechUtterance], covering range: ClosedRange<Double>?) {
            let snapshot: SpeechTrack = condition.withLock {
                for utterance in utterances { track.add(utterance) }
                if let range { track.coverage.insert(range) }
                return track
            }
            // New lines, or the last stretch heard (the track is whole now, though nothing new was said).
            if !utterances.isEmpty || snapshot.isComplete != wasComplete { changed(snapshot); quiet = false } else if range != nil { quiet = true }
            wasComplete = snapshot.isComplete
            unsaved = unsaved || !utterances.isEmpty || range != nil
            if unsaved, Date().timeIntervalSince(lastSave) > Self.saveInterval { save(snapshot); lastSave = Date(); unsaved = false }
        }
        while true {
            let (head, gap, isPaused, isStopped): (Double, Range<Double>?, Bool, Bool) = condition.withLock {
                (playhead, track.coverage.gap(from: max(0, playhead - Self.behind), within: Self.ahead + Self.behind, duration: track.duration), paused, stopped)
            }
            if isStopped { break }
            if isPaused {
                report(.paused)
                condition.withLock { if paused && !stopped { condition.wait(until: Date() + 1) } }
                continue
            }
            guard let gap else {
                // All of it is done for now. The detector keeps an utterance it is still hearing: listening goes on from
                // here once the playhead moves, or it ends with a flush when listening moves elsewhere.
                if quiet { changed(condition.withLock { track }); quiet = false }
                report(.waiting)
                // Kept now: the app may be closed while it waits.
                if unsaved { save(condition.withLock { track }); lastSave = Date(); unsaved = false }
                condition.withLock { if !stopped { condition.wait(until: Date() + 1) } }
                continue
            }
            do {
                if position.map({ abs($0 - gap.lowerBound) > 0.25 }) ?? true {
                    // Somewhere else: the utterance being heard ends, and the sound is read from the new place.
                    if position != nil { keep(listener.flush(), covering: nil) }
                    try audio.seek(to: gap.lowerBound)
                    listener.reset(at: gap.lowerBound)
                    position = gap.lowerBound
                    Diagnostics.shared.record(.debug, "speechsubs", "listen from=\(Int(gap.lowerBound))s head=\(Int(head))s")
                }
                guard let chunk = try audio.read(seconds: min(Self.chunk, max(0.5, gap.upperBound - (position ?? gap.lowerBound)))) else {
                    // The sound ended: the video is listened to up to its end.
                    let end = max(position ?? gap.lowerBound, gap.lowerBound)
                    condition.withLock { if track.duration == nil || track.duration! > end { track.duration = end } }
                    keep(listener.flush(), covering: gap.lowerBound...max(end, gap.lowerBound + 0.1))
                    position = nil
                    continue
                }
                failures = 0
                let from = position ?? chunk.start
                let heard = listener.accept(chunk)
                position = chunk.end
                keep(heard, covering: min(from, chunk.start)...chunk.end)
                report(.listening(reach: max(0, chunk.end - head)))
            } catch {
                if isStopped { break }
                failures += 1
                Diagnostics.shared.record(.warning, "speechsubs", "read failed run=\(failures): \(Diagnostics.describe(error))")
                position = nil
                guard failures < 4 else { report(.failed(error.localizedDescription)); break }
                condition.withLock { if !stopped { condition.wait(until: Date() + Double(failures * 2)) } }
            }
        }
        if unsaved { save(condition.withLock { track }) }
    }
}
