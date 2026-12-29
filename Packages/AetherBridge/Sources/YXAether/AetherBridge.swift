import AetherEngine
import AVFoundation
import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The app's way into AetherEngine (`App/AetherBridging.swift`): one engine per player, fed by the app's byte source,
/// with a view that shows its picture and draws the file's subtitles over it. The app makes it by name
/// (`NSClassFromString("YXAetherBridge")`) after loading this framework, and sees only `AetherBridging`.
@objc(YXAetherBridge) @MainActor
public final class YXAetherBridge: NSObject, AetherBridging {
    private let engine: AetherEngine!
    private let container = AetherContainerView()
    private var subscriptions: Set<AnyCancellable> = []
    private var loading: Task<Void, Never>?
    private var source: AetherByteSource?
    private var muted = false
    private var level: Float = 1
    private var stopped = false
    private var failed = false
    private var ended = false
    private var subtitleDelay = 0.0
    /// The sound is binaural stereo already (`setBinaural`).
    private var binaural = false
    /// What the load read from the file (its video codec).
    private var probe: SourceProbe?
    /// Dolby Vision 7 with a full enhancement layer: whether the load took the dual-layer route (both layers decoded
    /// and composed), from the engine's log; nil until it decides.
    private var dualLayer: Bool?
    /// What the app last asked for, play or pause: the engine's own pauses (the app leaving the screen) don't count.
    private var wantsPlaying = true
    /// The pipeline the engine released in the background is being built again (`restoreAfterBackground`).
    private var restoring = false
    private var lifecycle: [NSObjectProtocol] = []
    public var onEvent: ((String, String) -> Void)?

    public override init() {
        Self.installLog()
        // `AetherEngine()` throws only where the platform lacks what it needs: `isReady` is false then, and the app
        // plays the file through AVPlayer instead.
        engine = try? AetherEngine()
        super.init()
        guard let engine else { return }
        engine.bind(view: container.player)
        // The app keeps the audio session itself. On iPhone, iPad and Mac no AVKit player starts the session for the
        // engine's own AVPlayer, so the engine does, right before it plays.
        #if !os(tvOS)
        engine.nativeAudioSessionActivationEnabled = true
        #endif
        // As far as the app's Sync panel moves them, either way (`PlaybackSyncMath.subtitleRange`, #6030).
        engine.maximumSubtitleOffsetSeconds = 30
        #if os(iOS) || os(tvOS)
        // Leaving the app without a floating window (or pausing there) makes the engine release the picture's whole
        // pipeline before the system suspends the app, and it leaves building it again to its host: without that the
        // player came back to a black picture waiting forever (12-17, a 27 GB Quark MKV).
        lifecycle.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // After the engine's own handler, which clears its background flag on the next turn.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.restoreAfterBackground()
            }
        })
        #endif
    }

    public var isReady: Bool { engine != nil }
    public var view: AetherHostView { container }
    public var engineVersion: String { "\(AetherEngine.version)" }

    public func start(_ source: AetherByteSource, name: String, start: Double, options: [String: Any]) {
        self.source = source
        let ext = (name as NSString).pathExtension.lowercased()
        let hint: String? = ["mkv": "matroska", "webm": "matroska", "mka": "matroska"][ext]
        load(.custom(AetherSourceReader(source), formatHint: hint), start: start, options: options)
    }

    /// An HLS stream on the app's loopback, which the engine reads itself (#7119): it picks its own route for it.
    public func startStream(_ url: URL, start: Double, options: [String: Any]) {
        load(.url(url), start: start, options: options)
    }

    private func load(_ media: MediaSource, start: Double, options: [String: Any]) {
        Self.current = self
        var load = LoadOptions()
        load.matchContentEnabled = options["matchContent"] as? Bool ?? false
        load.generatesBackgroundScrubPreviews = false
        // Dolby Vision 7 FEL: both layers composed (the DualLayerDolbyVision component), where the device decodes them
        // in real time; otherwise the engine plays 8.1 with the layer folded into its curves (DolbyVisionFelCurves).
        if options["dolbyVisionFEL"] as? Bool == true {
            load.preferDualLayerDolbyVision = true
            Task.detached(priority: .userInitiated) { _ = await AetherEngine.prewarmDualLayerDolbyVision() }
        }
        load.foldsDolbyVisionFEL = options["dolbyVisionFEL"] as? Bool ?? true
        // TrueHD Atmos, DTS:X and (with both Dolby Vision layers composed) E-AC-3 Atmos: their objects and heights rendered
        // to 7.1.4, which the system plays as spatial audio or sends to an Atmos receiver (Docs/object-audio.md). iOS, tvOS
        // and macOS 26 or later; the engine keeps its channel bridge where it can't.
        if options["objectAudio"] as? Bool == true { load.objectAudioRendering = .render(.l714) }
        // Headphones without the system's Spatial Audio: surround, or the bed rendered above, as binaural stereo.
        binaural = options["binaural"] as? Bool ?? false
        load.audioShaping = AudioShaping(binaural: binaural)
        dualLayer = nil
        observe()
        loading = Task { [weak self] in
            do {
                let probe = try await self?.engine.load(source: media, startPosition: start > 0 ? start : nil, options: load)
                self?.probe = probe
            } catch is CancellationError {
            } catch {
                self?.fail("\(error)")
            }
        }
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        lifecycle.forEach(NotificationCenter.default.removeObserver)
        lifecycle = []
        loading?.cancel(); loading = nil
        subscriptions = []
        engine.stop()
        if Self.current === self { Self.current = nil }
        onEvent = nil
    }

    public func play() {
        wantsPlaying = true
        // A released pipeline has nothing to play: AVPlayer stood still with no item, and the player waited forever.
        if engine.needsForegroundVideoRestore || restoring { return restoreAfterBackground() }
        engine.play()
    }
    public func pause() { wantsPlaying = false; engine.pause() }

    /// Builds the pipeline the engine released in the background again, where it stopped, with the same tracks
    /// (`reloadAtCurrentPosition`), then plays or stays paused as the app last asked.
    private func restoreAfterBackground() {
        guard !stopped, !restoring, engine.needsForegroundVideoRestore else { return }
        #if os(iOS) || os(tvOS)
        // Still away (a remote's play on the Lock Screen): the engine would release it again at once.
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        restoring = true
        send("info", "background restore at=\(Int(engine.clock.currentTime))s playing=\(wantsPlaying)")
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.engine.reloadAtCurrentPosition()
            } catch is CancellationError {
            } catch {
                self.restoring = false
                return self.fail("reload after the background: \(error)")
            }
            self.restoring = false
            guard !self.stopped else { return }
            if self.wantsPlaying { self.engine.play() } else { self.engine.pause() }
            self.send("info", "background restore done at=\(Int(self.engine.clock.currentTime))s state=\(self.engine.state)")
        }
    }
    public func seek(to seconds: Double) {
        ended = false
        Task { await engine.seek(to: seconds) }
    }
    public func setRate(_ rate: Float) { engine.setRate(rate) }
    public func setVolume(_ volume: Float) { level = volume; engine.volume = muted ? 0 : volume }
    public func setMuted(_ muted: Bool) { self.muted = muted; engine.volume = muted ? 0 : level }
    public func setFills(_ fills: Bool) { engine.videoGravity = fills ? .resizeAspectFill : .resizeAspect; container.fills = fills }
    public func setGravity(_ gravity: String) {
        engine.videoGravity = AVLayerVideoGravity(rawValue: gravity)
        container.fills = gravity == AVLayerVideoGravity.resizeAspectFill.rawValue
    }

    public var position: Double { engine.clock.currentTime }
    public var duration: Double { engine.duration.isFinite ? max(0, engine.duration) : 0 }
    public var isPaused: Bool {
        switch engine.state {
        case .paused, .ended, .idle, .error: true
        default: false
        }
    }
    /// Loading, seeking or waiting for data. From the engine's `playbackPhase`, not `state`: `state` turns from
    /// `.seeking` back to `.playing` as soon as a seek is asked for, while the picture lands seconds later on a slow
    /// drive (the engine's `isSeeking`), so a seek showed no wait at all.
    public var isBuffering: Bool {
        switch engine.playbackPhase {
        case .loading, .seeking, .rebuffering, .stalled: true
        default: false
        }
    }
    public var hasPicture: Bool { engine.hasFirstFrameReadyForDisplay }

    public var tracks: [[String: Any]] {
        func entry(_ track: TrackInfo, kind: String, selected: Int?) -> [String: Any] {
            var entry: [String: Any] = ["id": track.id, "kind": kind, "codec": track.codec, "channels": track.channels,
                                        "default": track.isDefault, "forced": track.isForced, "external": track.isExternal,
                                        "image": Self.pictureCodecs.contains(track.codec), "selected": track.id == selected]
            if !track.name.isEmpty { entry["title"] = track.name }
            if let language = track.language { entry["lang"] = language }
            if let profile = track.profile { entry["profile"] = profile }
            if track.isAtmos { entry["profile"] = "Atmos" }
            return entry
        }
        return engine.audioTracks.map { entry($0, kind: "audio", selected: engine.activeAudioTrackIndex) }
            + engine.subtitleTracks.map { entry($0, kind: "sub", selected: engine.activeSubtitleTrackIndex) }
    }
    private static let pictureCodecs: Set<String> = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]

    public func selectAudio(_ id: Int) { engine.selectAudioTrack(index: id) }
    public func selectSubtitle(_ id: Int) {
        if id < 0 { engine.clearSubtitle() } else { engine.selectSubtitleTrack(index: id) }
    }

    public var media: [String: Any] {
        var media: [String: Any] = ["width": Int(engine.sourceVideoWidth), "height": Int(engine.sourceVideoHeight),
                                    "route": engine.videoRoute == .software ? "software" : "native"]
        switch engine.videoFormat {
        case .sdr: media["format"] = "sdr"
        case .hdr10: media["format"] = "hdr10"
        case .hdr10Plus: media["format"] = "hdr10Plus"
        case .dolbyVision: media["format"] = "dolbyVision"
        case .hlg: media["format"] = "hlg"
        }
        if let decoder = engine.activeVideoDecoder { media["decoder"] = decoder }
        if let codec = engine.sourceVideoCodecName ?? probe?.videoCodecName { media["videoCodec"] = codec }
        // Dolby Vision: the source's profile; 7 played as 8.1 ("p81"), or with both layers composed ("dualLayer").
        if let profile = engine.sourceDVProfile { media["dvProfile"] = profile }
        if engine.dolbyVisionConversion == .profile7ToProfile81 { media["dvConversion"] = "p81" }
        if dualLayer == true { media["dvConversion"] = "dualLayer" }
        if let fold = engine.dolbyVisionFoldState { media["dvFold"] = "\(fold)" }
        if let rate = engine.sourceVideoFrameRate ?? probe?.videoFrameRate, rate > 0 { media["frameRate"] = rate }
        if let audio = engine.activeAudioDecoder { media["audioDecoder"] = audio }
        if let track = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) {
            media["audioCodec"] = track.codec
            media["channels"] = track.channels
        }
        return media
    }

    // MARK: Picture in Picture

    /// AVPlayer's layer on the engine's AVPlayer routes, its own sample-buffer layer on the software route; nil before
    /// the load has one. The window must show this picture: a layer of the app's own has nothing in it (-1003).
    public var pictureInPictureLayer: CALayer? {
        if engine.videoRoute != .software, let layer = engine.nativePlayerLayer { return layer }
        return engine.softwarePiPSource?.layer
    }
    /// The software route's answers to the window's controls, on the clock of the frames it hands the layer.
    public var pictureInPicturePlaybackDelegate: AnyObject? {
        #if canImport(AVKit)
        return engine.softwarePiPSource?.playbackDelegate
        #else
        return nil
        #endif
    }
    /// The window opened or closed: while it is up the engine keeps the picture going with the app away.
    public func setPictureInPictureActive(_ active: Bool) {
        guard engine.pictureInPictureActive != active else { return }
        engine.pictureInPictureActive = active
    }

    public func setSubtitleStyle(_ style: [String: Any]) { container.subtitles.look = SubtitleLook(style) }
    public func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = seconds
        engine.setSoftwareSubtitleDelay(seconds)
        container.subtitles.delay = seconds
    }

    /// AE#464: the engine moves the sound on the routes whose timestamps it holds.
    public var canDelayAudio: Bool { engine.videoRoute == .software || engine.videoRoute == .loopback }
    public func setAudioDelay(_ seconds: Double) { engine.setAudioDelay(seconds) }
    public func setBinaural(_ on: Bool) { binaural = on; engine.setAudioShaping(AudioShaping(binaural: on)) }

    public func subtitleLines(from start: Double, to end: Double) -> [[String: Any]] {
        engine.subtitleCues.compactMap { cue -> [String: Any]? in
            guard cue.endTime >= start, cue.startTime <= end else { return nil }
            let text: String
            if case .text(let plain) = cue.body { text = plain }
            else if case .richText(let runs) = cue.body { text = runs.map(\.text).joined() }
            else { return nil }
            return ["start": cue.startTime, "end": cue.endTime, "text": text]
        }
    }

    // MARK: Events

    private func observe() {
        subscriptions = []
        engine.$hasFirstFrameReadyForDisplay.removeDuplicates().sink { [weak self] ready in
            guard ready else { return }
            self?.send("firstFrame")
        }.store(in: &subscriptions)
        engine.$state.sink { [weak self] state in
            guard let self else { return }
            switch state {
            case .ended:
                if !ended { ended = true; send("ended") }
            case .error(let message):
                fail(message)
            default:
                break
            }
        }.store(in: &subscriptions)
        Publishers.CombineLatest4(engine.$audioTracks, engine.$subtitleTracks, engine.$activeAudioTrackIndex, engine.$activeSubtitleTrackIndex)
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.send("tracks") }
            .store(in: &subscriptions)
        // The picture's layer for Picture in Picture comes with the load and changes with the route.
        Publishers.CombineLatest3(engine.$videoRoute.removeDuplicates(), engine.$softwarePiPSource.map { $0 != nil }.removeDuplicates(),
                                  engine.$hasFirstFrameReadyForDisplay.removeDuplicates())
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.send("pictureInPicture") }
            .store(in: &subscriptions)
        // For a video AVPlayer lets the system spatialize stereo too (Spatialize Stereo), which would place binaural sound
        // around the listener a second time. Every rebuild brings a new item; the engine's other route never allows stereo.
        engine.$currentAVPlayerItem.sink { [weak self] item in
            if self?.binaural == true { item?.allowedAudioSpatializationFormats = .multichannel }
        }.store(in: &subscriptions)
        engine.$subtitleCues.sink { [weak self] cues in self?.container.subtitles.cues = cues }.store(in: &subscriptions)
        engine.clock.$sourceTime.sink { [weak self] time in self?.container.subtitles.time = time }.store(in: &subscriptions)
        Publishers.CombineLatest3(engine.$sourceVideoWidth, engine.$sourceVideoHeight, engine.$activeSubtitleTrackIndex)
            .sink { [weak self] width, height, _ in self?.container.subtitles.videoSize = CGSize(width: Int(width), height: Int(height)) }
            .store(in: &subscriptions)
    }

    private func fail(_ message: String) {
        guard !failed, !stopped else { return }
        failed = true
        send("failed", message)
    }

    private func send(_ event: String, _ detail: String = "") { onEvent?(event, detail) }

    // MARK: Log

    /// The engine that plays now, for its log lines.
    private static weak var current: YXAetherBridge?
    private static var logInstalled = false

    /// The engine's errors and warnings go to the app's diagnostics (the rest stays out: it logs a lot).
    private static func installLog() {
        guard !logInstalled else { return }
        logInstalled = true
        EngineLog.handler = { line in
            // Dolby Vision 7's route ("DV P7 dual-layer route: taken (el_type=FEL, ...)" / "not taken (...)"; "no Metal
            // device for the composer, decoding the base layer alone") and the curve fold's lines, kept in the app's log.
            if line.contains("dual-layer") || line.contains("[FelCurves]") {
                let taken = line.contains("dual-layer route: taken") ? true
                    : line.contains("dual-layer route: not taken") || line.contains("base layer alone") ? false : nil
                Task { @MainActor in
                    if let taken { current?.dualLayer = taken }
                    current?.send("log", line)
                }
                return
            }
            // Leaving the app and coming back: what the engine released and kept, for a report of a player that
            // didn't carry on (#597 teardown, #127 grace window, AE#1217 lost port).
            if line.contains("#597") || line.contains("(#127)") || line.contains("AE#1217") || line.contains("background:") {
                Task { @MainActor in current?.send("info", line) }
                return
            }
            // Its warnings, failures and FFmpeg's own lines; not its routine "error=nil" renderer reports.
            let lower = line.lowercased().replacingOccurrences(of: "error=nil", with: "")
            guard lower.contains("error") || lower.contains("warn") || lower.hasPrefix("[ffmpeg]") || lower.contains("fail") else { return }
            Task { @MainActor in current?.send("log", line) }
        }
    }
}

/// AetherEngine's byte reader over the app's source: the engine's demuxer thread reads synchronously, so each read
/// waits for the app's asynchronous one; `cancel` ends a wait at once. Each cursor (the engine asks for more for its
/// subtitle and preview readers) reads the same source at its own offset.
final class AetherSourceReader: IOReader, @unchecked Sendable {
    private let source: AetherByteSource
    private let lock = NSLock()
    private var offset: Int64 = 0
    private var waiting: (ticket: Int, done: DispatchSemaphore, outcome: Outcome)?
    private static let largestRead = 1 << 20
    private static let sizeQuery: Int32 = 0x10000 // AVSEEK_SIZE

    private final class Outcome: @unchecked Sendable {
        let lock = NSLock()
        var data: Data?
        var finished = false
        var cancelled = false
    }

    init(_ source: AetherByteSource) { self.source = source }

    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
        guard let buffer, size > 0 else { return 0 }
        let start = lock.withLock { offset }
        let length = source.length
        if length > 0, start >= length { return 0 }
        let wanted = min(Int(size), Self.largestRead)
        let outcome = Outcome(), done = DispatchSemaphore(value: 0)
        let ticket = source.read(at: start, count: wanted) { data in
            let first = outcome.lock.withLock { () -> Bool in
                guard !outcome.finished else { return false }
                outcome.finished = true
                outcome.data = data
                return true
            }
            if first { done.signal() }
        }
        lock.withLock { waiting = (ticket, done, outcome) }
        done.wait()
        lock.withLock { waiting = nil }
        guard let data = outcome.lock.withLock({ outcome.cancelled ? nil : outcome.data }) else { return -5 } // AVERROR(EIO)
        let count = min(data.count, wanted)
        guard count > 0 else { return 0 }
        data.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { UnsafeMutableRawPointer(buffer).copyMemory(from: base, byteCount: count) }
        }
        lock.withLock { offset = start + Int64(count) }
        return Int32(count)
    }

    func seek(offset target: Int64, whence: Int32) -> Int64 {
        let length = source.length
        if whence & Self.sizeQuery != 0 { return length > 0 ? length : -1 }
        return lock.withLock {
            let next: Int64
            switch whence & 3 {
            case 0: next = target              // SEEK_SET
            case 1: next = offset + target     // SEEK_CUR
            case 2:                            // SEEK_END
                guard length > 0 else { return -1 }
                next = length + target
            default: return -1
            }
            guard next >= 0, length <= 0 || next <= length else { return -1 }
            offset = next
            return next
        }
    }

    func close() { cancel() }

    func cancel() {
        guard let waiting = lock.withLock({ waiting }) else { return }
        let first = waiting.outcome.lock.withLock { () -> Bool in
            guard !waiting.outcome.finished else { return false }
            waiting.outcome.finished = true
            waiting.outcome.cancelled = true
            return true
        }
        source.cancelRead(waiting.ticket)
        if first { waiting.done.signal() }
    }

    func makeIndependentReader() -> IOReader? { AetherSourceReader(source) }

    var discImageProbeEnabled: Bool { false }
}

/// The engine's picture with the file's subtitles over it.
final class AetherContainerView: AetherHostView {
    let player = AetherPlayerView(frame: .zero)
    let subtitles = AetherSubtitleLayer()
    var fills = false { didSet { subtitles.fills = fills } }

    init() {
        super.init(frame: .zero)
        #if canImport(UIKit)
        backgroundColor = .black
        isUserInteractionEnabled = false
        layer.addSublayer(subtitles)
        #else
        wantsLayer = true
        layer?.backgroundColor = .black
        #endif
        addSubview(player)
        #if !canImport(UIKit)
        layer?.addSublayer(subtitles)
        #endif
    }

    required init?(coder: NSCoder) { fatalError() }

    #if canImport(UIKit)
    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }
    #else
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        place()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        player.frame = bounds
        subtitles.frame = bounds
        subtitles.zPosition = 10
        subtitles.refresh()
        CATransaction.commit()
    }
}

/// How the subtitles look (`AetherBridging.setSubtitleStyle`).
struct SubtitleLook {
    /// The letters' height, as a share of the picture's.
    var height = 0.055
    var lift = 0.06
    var color = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    var background: CGColor?
    var bold = false
    var italic = false

    init() {}
    init(_ style: [String: Any]) {
        if let height = style["height"] as? Double, height > 0 { self.height = min(height, 0.3) }
        if let lift = style["lift"] as? Double { self.lift = min(0.9, max(0, lift)) }
        func color(_ key: String) -> CGColor? {
            guard let parts = style[key] as? [Double], parts.count == 4 else { return nil }
            return CGColor(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
        }
        if let text = color("color") { self.color = text }
        background = color("background").flatMap { $0.alpha > 0 ? $0 : nil }
        bold = style["bold"] as? Bool ?? false
        italic = style["italic"] as? Bool ?? false
    }
}

/// Draws the cues showing at the engine's clock: text centred above the bottom, pictures (PGS, DVD) where the
/// source placed them over the picture.
final class AetherSubtitleLayer: CALayer {
    var cues: [SubtitleCue] = [] { didSet { refresh() } }
    var time = 0.0 { didSet { refresh() } }
    var delay = 0.0 { didSet { refresh() } }
    var look = SubtitleLook() { didSet { shown = []; refresh() } }
    var videoSize = CGSize.zero { didSet { if videoSize != oldValue { shown = []; refresh() } } }
    var fills = false { didSet { shown = []; refresh() } }
    private var shown: [Int] = []
    private var lastSize = CGSize.zero

    override init() {
        super.init()
        #if !canImport(UIKit)
        // The host view is flipped, so this undoes it: text and pictures draw upright, frames go through `placed`.
        isGeometryFlipped = true
        #endif
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let now = time - delay
        let showing = cues.filter { $0.startTime <= now && now < $0.endTime }
        let ids = showing.map(\.id)
        guard ids != shown || bounds.size != lastSize else { return }
        shown = ids; lastSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sublayers?.forEach { $0.removeFromSuperlayer() }
        let picture = pictureRect()
        var lines: [NSAttributedString] = []
        for cue in showing {
            switch cue.body {
            case .text(let text): lines.append(attributed(size: fontSize(picture), [(text, nil, false, false)]))
            case .richText(let runs):
                lines.append(attributed(size: fontSize(picture), runs.map { ($0.text, $0.color.map { (c: SubtitleColor) -> CGColor in CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1) }, $0.isBold, $0.isItalic) }))
            case .image(let image):
                let layer = CALayer()
                layer.contents = image.cgImage
                layer.contentsGravity = .resize
                layer.frame = placed(CGRect(x: picture.minX + image.position.minX * picture.width,
                                            y: picture.minY + image.position.minY * picture.height,
                                            width: image.position.width * picture.width, height: image.position.height * picture.height))
                addSublayer(layer)
            }
        }
        if !lines.isEmpty { addText(lines, in: picture) }
        CATransaction.commit()
    }

    private func fontSize(_ picture: CGRect) -> CGFloat { max(12, picture.height * look.height) }

    private func attributed(size: CGFloat, _ runs: [(String, CGColor?, Bool, Bool)]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (text, color, runBold, runItalic) in runs {
            let bold = runBold || look.bold, italic = runItalic || look.italic
            #if canImport(UIKit)
            var font = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .semibold)
            if italic, let descriptor = font.fontDescriptor.withSymbolicTraits(.traitItalic) { font = UIFont(descriptor: descriptor, size: size) }
            #else
            var font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .semibold)
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            #endif
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            result.append(NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: color ?? look.color, .paragraphStyle: paragraph,
            ]))
        }
        return result
    }

    private func addText(_ lines: [NSAttributedString], in picture: CGRect) {
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(line)
        }
        let width = bounds.width * 0.9
        let measured = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let height = ceil(measured.height) + 4
        let bottom = min(bounds.maxY, picture.maxY) - bounds.height * look.lift
        let layer = CATextLayer()
        layer.string = text
        layer.isWrapped = true
        layer.alignmentMode = .center
        layer.contentsScale = contentsScale > 1 ? contentsScale : 2
        layer.frame = placed(CGRect(x: (bounds.width - width) / 2, y: bottom - height, width: width, height: height))
        layer.shadowColor = CGColor(gray: 0, alpha: 1)
        layer.shadowOpacity = 1
        layer.shadowRadius = 2
        layer.shadowOffset = .zero
        if let background = look.background {
            let plate = CALayer()
            plate.backgroundColor = background
            plate.cornerRadius = 4
            let plateWidth = min(width, ceil(measured.width) + 16)
            plate.frame = placed(CGRect(x: (bounds.width - plateWidth) / 2, y: bottom - height - 2, width: plateWidth, height: height + 4))
            addSublayer(plate)
            layer.shadowOpacity = 0
        }
        addSublayer(layer)
    }

    /// `rect`, worked out from the top left, in this layer's own coordinates: on the Mac they may start at the bottom
    /// left (the layer's contents aren't flipped there), where text and pictures still draw upright.
    private func placed(_ rect: CGRect) -> CGRect {
        #if canImport(UIKit)
        return rect
        #else
        guard !contentsAreFlipped() else { return rect }
        return CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        #endif
    }

    /// Where the picture shows in the view: fitted (or filled) at the video's shape.
    private func pictureRect() -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = fills ? max(bounds.width / videoSize.width, bounds.height / videoSize.height)
                          : min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}
