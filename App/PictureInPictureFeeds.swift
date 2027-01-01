#if os(iOS)
import AVKit
import CoreImage
import CoreText
import Observation
import TVCore
import UIKit

/// A picture Picture in Picture shows instead of the player's layer (`PictureInPictureSource`): a sample-buffer layer,
/// with the window's play, pause and skip buttons and its time bar wired to the session. AVKit asks from its own
/// threads, so what it reads sits in a locked box.
@MainActor class PictureInPictureFeed: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    weak var session: PlaybackSession?
    /// Told when the window's controls must ask again: played, paused, a new length.
    var onPlaybackChange: (() -> Void)?
    nonisolated let status = Status()

    final class Status: @unchecked Sendable {
        private let lock = NSLock()
        private var storedPaused = false, storedDuration = 0.0
        /// Changed anything.
        func set(paused: Bool, duration: Double) -> Bool {
            lock.withLock {
                defer { storedPaused = paused; storedDuration = duration }
                return paused != storedPaused || duration != storedDuration
            }
        }
        var paused: Bool { lock.withLock { storedPaused } }
        var duration: Double { lock.withLock { storedDuration } }
    }

    init(session: PlaybackSession) {
        self.session = session
        super.init()
    }

    var displayLayer: AVSampleBufferDisplayLayer { preconditionFailure("A feed has a layer") }
    /// What the window shows: this feed's layer, its controls answered here. Nil while there is no picture to show yet.
    var contentSource: AVPictureInPictureController.ContentSource? {
        .init(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
    }
    /// Whether the window's `source` shows this feed's picture already.
    func shows(_ source: AVPictureInPictureController.ContentSource?) -> Bool { source?.sampleBufferDisplayLayer === displayLayer }
    /// Told when the picture's layer changed: the window's source is set again while it is down.
    var onSourceChange: (() -> Void)?
    /// The window is about to open on this feed (or the player's button is about to open it).
    func willStart() {}
    /// The app is leaving and the window may open on its own: as `willStart`, with a picture in the layer on return.
    /// `player` is the layer on screen.
    func leave(showing player: AVPlayerLayer?) { willStart() }
    /// The layer has a picture the window can open on.
    var hasPicture: Bool { true }
    /// The window closed, or never opened.
    func didStop() {}
    /// The window starts on its way back into the app.
    func willStop() {}
    /// Reads play, pause and the length again.
    func playbackChanged() {}

    func report(paused: Bool, duration: Double) {
        if status.set(paused: paused, duration: duration) { onPlaybackChange?() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let session = self.session else { return }
            if session.paused == playing { session.togglePlayback() }
            self.playbackChanged()
        }
    }

    /// A length unknown or endless (a live stream) shows the window's live controls.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        let duration = status.duration
        guard duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
        return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { status.paused }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                               completion completionHandler: @escaping () -> Void) {
        nonisolated(unsafe) let done = completionHandler
        let seconds = skipInterval.seconds
        Task { @MainActor [weak self] in
            if seconds.isFinite { self?.session?.skip(seconds) }
            done()
        }
    }
}

/// Picture in Picture for the mpv engine (#6602): the window shows mpv's own display layer, subtitles from the file
/// included (mpv draws them into its frames on iPhone and iPad). While the window is up the layer gets a clock that
/// follows mpv's position, which mpv stamps its frames with and the window's time bar reads.
@MainActor final class MPVPictureInPictureFeed: PictureInPictureFeed {
    let playback: MPVPlayback
    private var timebase: CMTimebase?
    private var ticks: Task<Void, Never>?

    init(session: PlaybackSession, playback: MPVPlayback) {
        self.playback = playback
        super.init(session: session)
        playback.onStateChange = { [weak self] in self?.playbackChanged() }
        playbackChanged()
    }

    override var displayLayer: AVSampleBufferDisplayLayer { playback.layer }

    override func willStart() {
        guard timebase == nil else { return }
        var made: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &made)
        guard let made else { return }
        timebase = made
        sync(force: true)
        playback.layer.controlTimebase = made
        // mpv's position is read four times a second; twice a second is plenty to keep the time bar on it.
        ticks = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.sync(force: false)
            }
        }
    }

    override func didStop() {
        ticks?.cancel(); ticks = nil
        guard timebase != nil else { return }
        timebase = nil
        // Without a clock mpv shows each frame as it comes, as before the window opened.
        playback.layer.controlTimebase = nil
    }

    override func playbackChanged() {
        report(paused: playback.paused, duration: playback.duration)
        sync(force: false)
    }

    /// Puts the clock on mpv's position when it is off by more than a moment (a seek), and on its rate.
    private func sync(force: Bool) {
        guard let timebase else { return }
        let rate = playback.paused || playback.buffering ? 0 : Double(playback.speed)
        let off = abs(CMTimebaseGetTime(timebase).seconds - playback.position)
        guard force || off > 1 || CMTimebaseGetRate(timebase) != rate else { return }
        CMTimebaseSetRateAndAnchorTime(timebase, rate: rate, anchorTime: CMTime(seconds: playback.position, preferredTimescale: 600),
                                       immediateSourceTime: CMClockGetTime(CMClockGetHostTimeClock()))
    }
}

/// Picture in Picture for AetherEngine: the window shows the engine's own picture, AVPlayer's layer on its AVPlayer
/// routes (the file's subtitles as AVPlayer draws them) or its sample-buffer layer on the software route (subtitles
/// drawn into the frames while the window is up). mpv's layer, which the window used before, has nothing in it while
/// AetherEngine plays: every start failed at once (PGPegasusErrorDomain -1003, 12-17). While the window is up the engine
/// is told, so it keeps the picture going with the app away.
@MainActor final class AetherPictureInPictureFeed: PictureInPictureFeed {
    let playback: MPVPlayback

    init(session: PlaybackSession, playback: MPVPlayback) {
        self.playback = playback
        super.init(session: session)
        playback.onStateChange = { [weak self] in self?.playbackChanged() }
        playback.onPictureInPictureChange = { [weak self] in self?.onSourceChange?() }
        playbackChanged()
    }

    override var displayLayer: AVSampleBufferDisplayLayer { playback.layer }

    override var contentSource: AVPictureInPictureController.ContentSource? {
        switch playback.pictureInPictureLayer {
        case let layer as AVPlayerLayer:
            return .init(playerLayer: layer)
        case let layer as AVSampleBufferDisplayLayer:
            let answers = playback.pictureInPictureDelegate as? AVPictureInPictureSampleBufferPlaybackDelegate
            return .init(sampleBufferDisplayLayer: layer, playbackDelegate: answers ?? self)
        default:
            return nil
        }
    }

    override func shows(_ source: AVPictureInPictureController.ContentSource?) -> Bool {
        guard let source, let layer = playback.pictureInPictureLayer else { return false }
        return source.playerLayer === layer || source.sampleBufferDisplayLayer === layer
    }

    override var hasPicture: Bool { playback.started && playback.pictureInPictureLayer != nil }
    override func willStart() { playback.setPictureInPictureActive(true) }
    override func didStop() { playback.setPictureInPictureActive(false) }
    override func playbackChanged() { report(paused: playback.paused, duration: playback.duration) }
}

/// Subtitles the app draws and danmaku in Picture in Picture (#6068, #6506, #2733). The window shows one layer's picture,
/// and the player's layer has neither in it. With such subtitles or comments on, the window's source is this layer
/// instead: while the window is up, and only then, AVPlayer's frames are scaled down (at most 1280x720, on the GPU) and
/// the lines and comments drawn on them, on a queue of its own. With the window down nothing runs, and the layer, over
/// the player's picture, stays empty and clear; it has only had one frame, out of sight (`warm`).
@MainActor final class OverlayPictureInPictureFeed: PictureInPictureFeed {
    private let layer: AVSampleBufferDisplayLayer
    private let painter: OverlayPainter
    var showsDanmaku = false {
        didSet { if showsDanmaku != oldValue, running { watch() } }
    }
    private var running = false
    private var observations: [NSKeyValueObservation] = []
    private var itemObservation: NSKeyValueObservation?
    private var jumps: NSObjectProtocol?
    private var policy: AVPlayerAudiovisualBackgroundPlaybackPolicy?
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var timebase: CMTimebase?
    private var danmakuLoad: String?
    /// The layer has had a frame, or is getting its first (`warm`).
    private var warmed = false

    override init(session: PlaybackSession) {
        let layer = AVSampleBufferDisplayLayer()
        self.layer = layer
        painter = OverlayPainter(renderer: layer.sampleBufferRenderer)
        super.init(session: session)
        layer.videoGravity = .resizeAspect
        let player = session.player
        // Cheap and always on: the window must know whether the video plays before it opens.
        observations = [
            player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor [weak self] in self?.playbackChanged() } },
            player.observe(\.rate) { [weak self] player, _ in
                let rate = Double(player.rate)
                Task { @MainActor [weak self] in self?.painter.setRate(rate) }
            },
            player.observe(\.currentItem) { [weak self] _, _ in Task { @MainActor [weak self] in self?.itemChanged() } },
        ]
        itemChanged()
    }

    override var displayLayer: AVSampleBufferDisplayLayer { layer }
    /// Empty and clear until `willStart`; the painter's first frame follows within a tick (33 ms).
    override var hasPicture: Bool { painter.drewFrame }

    override func playbackChanged() {
        guard let player = session?.player else { return }
        let duration = player.currentItem?.duration.seconds ?? 0
        report(paused: player.timeControlStatus == .paused, duration: duration.isFinite ? max(0, duration) : 0)
    }

    private func itemChanged() {
        let item = session?.player.currentItem
        itemObservation = item?.observe(\.duration) { [weak self] _, _ in Task { @MainActor [weak self] in self?.playbackChanged() } }
        playbackChanged()
        if running { follow(item) }
    }

    /// iOS opens the window on a layer that never had a frame nearly twice as late (1.65 s after the app leaves instead
    /// of 0.87 s in the simulator), and on iPhones the first try after a video opened did nothing while the next one worked
    /// (#8864, #9076). So the layer gets the frame on screen once, unseen, and is emptied again: nothing keeps running.
    func warm(from screen: @escaping @MainActor () -> AVPlayerLayer?) {
        guard !warmed else { return }
        warmed = true
        Task { [weak self] in
            // A slow source's first picture can take a while.
            for _ in 0..<120 {
                guard let self, !running else { return }
                if let shown = screen()?.displayedPixelBuffer(), let time = session?.player.currentTime() {
                    setHidden(true)
                    painter.warm(with: shown, at: time)
                    break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !running else { return }
            painter.stop()
            layer.flushAndRemoveImage()
            try? await Task.sleep(for: .milliseconds(300))
            if !running { setHidden(false) }
        }
    }

    override func willStart() {
        guard !running, let session else { return }
        running = true
        setHidden(false)
        let player = session.player
        // AVPlayer keeps decoding in the background only for its own layer's window; this window shows another layer.
        policy = player.audiovisualBackgroundPlaybackPolicy
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        follow(player.currentItem)
        jumps = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let item, item === self.item else { return }
                self.painter.jumped(to: item.currentTime().seconds)
            }
        }
        painter.setRate(Double(player.rate))
        watch()
        painter.start()
        Diagnostics.shared.record(.info, "player", "Picture in Picture overlays on danmaku=\(showsDanmaku)")
    }

    /// The window opens within a tenth of a second of the app leaving, and an output only just added to the item has no
    /// frame by then: iOS refused the window and it took two or three tries (#8359, #8636). The frame on screen goes
    /// first, and the video follows.
    override func leave(showing player: AVPlayerLayer?) {
        willStart()
        guard running, !painter.drewFrame, let item = session?.player.currentItem else { return }
        guard let shown = player?.displayedPixelBuffer() else {
            Diagnostics.shared.record(.info, "player", "Picture in Picture has no frame on screen to open on")
            return
        }
        painter.open(on: shown, at: item.currentTime())
    }

    /// While the window is up iOS puts a large Picture in Picture symbol in this layer, and fades it out only once the
    /// window has landed: it flashed over the video (#8859). iOS fades what the layer showed before the window closed, so
    /// it has to be out of sight by then. Nothing is lost, the player's own picture is under it.
    override func willStop() { setHidden(true) }

    private func setHidden(_ hidden: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = hidden ? 0 : 1
        CATransaction.commit()
    }

    override func didStop() {
        guard running else { return }
        running = false
        // Back once the fade (0.3 s) is over: the layer is empty then, and ready for the next window.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !running else { return }
            setHidden(false)
        }
        painter.stop()
        follow(nil)
        if let jumps { NotificationCenter.default.removeObserver(jumps); self.jumps = nil }
        if let policy, let player = session?.player { player.audiovisualBackgroundPlaybackPolicy = policy }
        policy = nil
        layer.flushAndRemoveImage()
    }

    /// Takes the frames of `item` (nil: none).
    private func follow(_ item: AVPlayerItem?) {
        if let old = self.item, let output { old.keepingPlace { old.remove(output) } }
        self.item = item
        output = nil
        painter.setOutput(nil)
        guard let item else { return }
        // The decoder's own 8-bit 4:2:0, as the video enhancer asks for; scaled and turned into RGB once, small.
        let made = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ])
        item.keepingPlace { item.add(made) }
        output = made
        // The layer's clock is the item's: frames carry the item's time, pause and seek with it, and the window's time
        // bar reads it. One clock for the feed, pointed at each item in turn.
        if let source = item.timebase {
            if timebase == nil {
                var made: CMTimebase?
                CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &made)
                timebase = made
            }
            if let timebase {
                CMTimebaseSetSourceTimebase(timebase, source)
                let now = CMTimebaseGetTime(source)
                CMTimebaseSetRateAndAnchorTime(timebase, rate: 1, anchorTime: now, immediateSourceTime: now)
                if layer.controlTimebase !== timebase { layer.controlTimebase = timebase }
            }
        }
        painter.setOutput(made, timed: layer.controlTimebase != nil)
    }

    /// Hands the painter what to draw now, and again whenever it changes.
    private func watch() {
        guard running, let session else { return }
        let overlays = withObservationTracking {
            read(session)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.watch() }
        }
        painter.set(overlays)
    }

    private func read(_ session: PlaybackSession) -> OverlayPainter.Overlays {
        var overlays = OverlayPainter.Overlays()
        overlays.lines = session.secondarySubtitles.lines + session.subtitles.lines
        overlays.style = session.subtitles.style
        overlays.styled = session.subtitles.styled.frame
        guard showsDanmaku else { return overlays }
        let comments = session.danmaku
        guard !comments.isEmpty else { return overlays }
        let defaults = UserDefaults.standard
        let filter = DanmakuFilter(colors: defaults.object(forKey: DanmakuFilter.colorsKey) as? Bool ?? true,
                                   words: DanmakuFilter.words(defaults.string(forKey: DanmakuFilter.wordsKey) ?? ""),
                                   density: (defaults.object(forKey: DanmakuDensity.key) as? Int).flatMap(DanmakuDensity.init) ?? .standard,
                                   script: defaults.string(forKey: DanmakuStyle.scriptKey).flatMap(NovelScript.init) ?? DanmakuStyle.standardScript)
        // As the player's own comments load them (`DanmakuLayerView`): again only for a new track, more comments or a filter.
        let revision = "\(session.danmakuRevision)|\(filter.colors)|\(filter.density.rawValue)|\(filter.script.rawValue)|\(DanmakuFilter.stored(filter.words))"
        let load = "\(revision)|\(comments.count)"
        if load != danmakuLoad {
            danmakuLoad = load
            painter.engine.load(filter.apply(comments), revision: revision)
        }
        overlays.danmaku = OverlayPainter.DanmakuLook(
            area: (defaults.object(forKey: DanmakuArea.key) as? Int).flatMap(DanmakuArea.init) ?? .standard,
            textScale: DanmakuStyle.textScale(defaults.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize),
            spacing: defaults.object(forKey: DanmakuStyle.spacingKey) as? Double ?? DanmakuStyle.standardSpacing,
            speed: defaults.object(forKey: DanmakuStyle.speedKey) as? Double ?? DanmakuStyle.standardSpeed,
            scroll: defaults.object(forKey: DanmakuStyle.scrollKey) as? Bool ?? true,
            top: defaults.object(forKey: DanmakuStyle.topKey) as? Bool ?? true,
            bottom: defaults.object(forKey: DanmakuStyle.bottomKey) as? Bool ?? true,
            opacity: session.danmakuOpacity)
        return overlays
    }
}

/// Draws `OverlayPictureInPictureFeed`'s frames on a queue of its own, thirty times a second at most: a new video frame,
/// scaled, with the subtitle lines and comments due at its time. A paused video is drawn again only when the lines change.
private final class OverlayPainter: @unchecked Sendable {
    struct DanmakuLook: Equatable {
        var area: DanmakuArea
        var textScale, spacing, speed: Double
        var scroll, top, bottom: Bool
        var opacity: Double
    }
    struct Overlays: Equatable {
        var lines: [String] = []
        var style = SubtitleStyle()
        var styled: StyledSubtitleFrame?
        var danmaku: DanmakuLook?
    }

    /// The window is a fraction of the screen, and its picture is scaled down to it: text at the player's size, with the player's
    /// thin edge, was hard to read there (#10415).
    let engine = DanmakuEngine(outline: 10)
    private static let danmakuScale = 1.25
    /// The layer's renderer, which takes frames from any thread.
    private let renderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "com.tvbox.yingxia.pip-overlays", qos: .userInitiated)
    private let lock = NSLock()
    // Under `lock`.
    private var output: AVPlayerItemVideoOutput?
    private var timed = false
    private var overlays = Overlays()
    private var changed = false
    private var rate = 1.0
    private var flushes = false
    /// A frame went to the layer since `start`.
    private var drew = false
    // On `queue` only.
    private var timer: DispatchSourceTimer?
    private var last: CVPixelBuffer?
    /// `last` at the window's size, without anything drawn on it: what the comments move over between the video's frames.
    private var clean: (source: CVPixelBuffer, picture: CVPixelBuffer)?
    /// Comments were on the last frame drawn.
    private var moving = false
    /// The host time the last tick prepared, and the item time of the last frame drawn.
    private var prepared = 0.0
    private var drawn = CMTime.invalid
    /// The comments' own frame rate. Drawn only on the video's frames, 24 or 25 a second, they stuttered (#10274, #10349).
    private static let step = 1.0 / 60
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var format: CMVideoFormatDescription?
    private var text: (key: String, origin: CGPoint, outline: CTFrame, fill: CTFrame)?
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private let dolbyVision = DolbyVisionFrames()
    private let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    func setOutput(_ output: AVPlayerItemVideoOutput?, timed: Bool = false) {
        lock.withLock { self.output = output; self.timed = timed; flushes = true }
    }

    func set(_ overlays: Overlays) {
        lock.withLock {
            guard overlays != self.overlays else { return }
            self.overlays = overlays
            changed = true
        }
    }

    func setRate(_ rate: Double) { lock.withLock { self.rate = rate } }

    /// A seek: the comments start again from there, and frames queued for the old place go.
    func jumped(to time: Double) {
        engine.jumped(to: time)
        lock.withLock { flushes = true; changed = true }
    }

    func start() {
        lock.withLock { drew = false }
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Self.step, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Puts a first frame in the layer before returning.
    func open(on source: CVPixelBuffer, at time: CMTime) {
        nonisolated(unsafe) let source = source
        queue.sync {
            guard !drewFrame else { return }
            // Flushed here, or the next tick would drop this frame before it shows.
            if lock.withLock({ defer { flushes = false }; return flushes }) { renderer.flush() }
            draw(source, at: time, immediately: true)
        }
    }

    /// One frame for a layer that never had one (`OverlayPictureInPictureFeed.warm`). It doesn't count as a picture to
    /// open the window on: it is taken away again.
    func warm(with source: CVPixelBuffer, at time: CMTime) {
        nonisolated(unsafe) let source = source
        queue.async { [self] in
            guard !drewFrame, timer == nil else { return }
            draw(source, at: time, immediately: true)
            lock.withLock { drew = false }
        }
    }

    /// The layer has had a frame since `start`: a window can open on it.
    var drewFrame: Bool { lock.withLock { drew } }

    /// The layer sits over the player's own picture. A tick already drawing when the window closed enqueued its frame
    /// after the main thread's `flushAndRemoveImage`, and that frame stayed on top for good: back from the window, the
    /// picture stood still under moving comments while the sound played on (#7377). The layer is cleared again here,
    /// on the painter's queue, once the last tick is done.
    func stop() {
        lock.withLock { drew = false }
        queue.async { [self] in
            timer?.cancel(); timer = nil
            last = nil; clean = nil; moving = false; prepared = 0; drawn = .invalid; pool = nil; poolSize = .zero; format = nil; text = nil
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            lock.withLock { drew = false }
        }
    }

    private func tick() {
        let (output, timed, flushes) = lock.withLock { () -> (AVPlayerItemVideoOutput?, Bool, Bool) in
            defer { self.flushes = false }
            return (self.output, self.timed, self.flushes)
        }
        if flushes { renderer.flush(); drawn = .invalid }
        guard let output else { return }
        // A little ahead of now, so a frame is in the layer before its time comes. The times are even steps whatever the
        // timer's own unevenness, so the comments move evenly; a late tick makes up for one it missed.
        let ahead = CACurrentMediaTime() + 0.03
        if ahead - prepared > Self.step * 3 { prepared = ahead - Self.step }
        while prepared + Self.step <= ahead {
            prepared += Self.step
            prepare(output, at: output.itemTime(forHostTime: prepared), timed: timed)
        }
    }

    private func prepare(_ output: AVPlayerItemVideoOutput, at time: CMTime, timed: Bool) {
        var shown = CMTime.invalid
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) {
            last = buffer
            lock.withLock { changed = false }
            // With comments the frame before this one can be later than the video frame's own time.
            draw(buffer, at: shown.isValid && !(drawn.isValid && shown <= drawn) ? shown : time, immediately: !timed)
        } else if let last, lock.withLock({ defer { changed = false }; return changed }) {
            // Paused, or between frames: new lines show on the frame already there.
            draw(last, at: time, immediately: true)
        } else if let last, moving, time.isValid, !drawn.isValid || time > drawn {
            // Between the video's frames the comments move on. Paused or stalled, the time stands still and nothing is drawn.
            draw(last, at: time, immediately: !timed)
        }
    }

    private func draw(_ source: CVPixelBuffer, at time: CMTime, immediately: Bool) {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let size = PictureInPictureFrame.size(width: width, height: height)
        guard size.width > 0, let target = buffer(size) else { return }
        func scale(into picture: CVPixelBuffer) {
            let image = (dolbyVision.image(source) ?? CIImage(cvPixelBuffer: source))
                .transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height)))
            context.render(image, to: picture, bounds: CGRect(origin: .zero, size: size), colorSpace: space)
        }
        if moving {
            // Scaled once for each video frame, then only copied for the comments' frames.
            if clean?.source !== source || clean.map({ CVPixelBufferGetWidth($0.picture) != Int(size.width) || CVPixelBufferGetHeight($0.picture) != Int(size.height) }) ?? true {
                guard let picture = buffer(size) else { return }
                scale(into: picture)
                clean = (source, picture)
            }
            if let picture = clean?.picture { copy(picture, to: target) }
        } else {
            clean = nil
            scale(into: target)
        }
        drawn = time
        paint(target, size: size, time: time.seconds)
        enqueue(target, at: time, immediately: immediately)
    }

    /// Copies one picture of the pool to another.
    private func copy(_ picture: CVPixelBuffer, to target: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(picture, .readOnly); CVPixelBufferLockBaseAddress(target, [])
        defer { CVPixelBufferUnlockBaseAddress(target, []); CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let from = CVPixelBufferGetBaseAddress(picture), let to = CVPixelBufferGetBaseAddress(target) else { return }
        let row = CVPixelBufferGetBytesPerRow(picture), targetRow = CVPixelBufferGetBytesPerRow(target)
        for y in 0..<min(CVPixelBufferGetHeight(picture), CVPixelBufferGetHeight(target)) {
            memcpy(to + y * targetRow, from + y * row, min(row, targetRow))
        }
    }

    private func buffer(_ size: CGSize) -> CVPixelBuffer? {
        if pool == nil || poolSize != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            var made: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
            pool = made; poolSize = size; format = nil
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    /// The comments, then the subtitles over them, as the player stacks them.
    private func paint(_ target: CVPixelBuffer, size: CGSize, time: Double) {
        let (overlays, rate) = lock.withLock { (self.overlays, self.rate) }
        moving = false
        guard overlays.danmaku != nil || overlays.styled?.image != nil || !overlays.lines.isEmpty else { return }
        CVPixelBufferLockBaseAddress(target, [])
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(target), width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(target), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        // Core Graphics counts up from the bottom; the comments and the subtitle picture are placed from the top.
        func flipped(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height) }
        if let look = overlays.danmaku, time.isFinite {
            let sprites = engine.frame(time: time, size: size, scale: 1, area: look.area, textScale: look.textScale * Self.danmakuScale, spacing: look.spacing,
                                       speed: look.speed, scroll: look.scroll, top: look.top, bottom: look.bottom, rate: rate)
            moving = !sprites.isEmpty
            context.setAlpha(look.opacity)
            for sprite in sprites {
                // On whole rows of pixels, or each line of text is smeared over two. Sideways it stays exact, for even movement.
                var frame = sprite.frame
                frame.origin.y = frame.origin.y.rounded()
                context.draw(sprite.image, in: flipped(frame))
            }
            context.setAlpha(1)
        }
        if let styled = overlays.styled, let image = styled.image {
            context.draw(image, in: flipped(PictureInPictureFrame.place(styled.rect, canvas: styled.size, in: size)))
        }
        if !overlays.lines.isEmpty { drawLines(overlays.lines, style: overlays.style, in: context, size: size) }
    }

    /// The lines centred near the bottom, in the Subtitle Style's size and colour, with a dark edge to read on any picture.
    private func drawLines(_ lines: [String], style: SubtitleStyle, in context: CGContext, size: CGSize) {
        let style = style.effectiveTextStyle
        let key = "\(lines)|\(size)|\(style.size)|\(style.foregroundRGBA)|\(style.outlineColor)"
        if text?.key != key {
            let fontSize = max(12, size.height * CGFloat(style.size) / 100)
            let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
            var alignment = CTTextAlignment.center
            let paragraph = withUnsafeBytes(of: &alignment) { pointer in
                var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer.baseAddress!)
                return CTParagraphStyleCreate(&setting, 1)
            }
            func color(_ rgba: SubtitleStyle.RGBA) -> CGColor {
                CGColor(srgbRed: rgba.red, green: rgba.green, blue: rgba.blue, alpha: rgba.alpha)
            }
            let text = lines.joined(separator: "\n")
            let fill = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(style.foregroundRGBA),
            ])
            let outline = NSMutableAttributedString(attributedString: fill)
            outline.addAttributes([
                NSAttributedString.Key(kCTStrokeColorAttributeName as String): color(style.outlineColor),
                NSAttributedString.Key(kCTStrokeWidthAttributeName as String): 16,
            ], range: NSRange(location: 0, length: outline.length))
            let width = size.width * 0.9
            let setter = CTFramesetterCreateWithAttributedString(fill)
            let fits = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: size.height), nil)
            let rect = CGRect(x: (size.width - width) / 2, y: size.height * 0.06, width: width, height: min(size.height * 0.9, ceil(fits.height) + 2))
            let path = CGPath(rect: rect, transform: nil)
            self.text = (key, rect.origin,
                         CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(outline), CFRange(), path, nil),
                         CTFramesetterCreateFrame(setter, CFRange(), path, nil))
        }
        guard let text else { return }
        context.setLineJoin(.round)
        CTFrameDraw(text.outline, context)
        CTFrameDraw(text.fill, context)
    }

    private func enqueue(_ buffer: CVPixelBuffer, at time: CMTime, immediately: Bool) {
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
            format = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if immediately, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
        lock.withLock { drew = true }
    }
}
#endif
