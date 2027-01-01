import AVFoundation
#if os(tvOS)
import AVKit
#endif
import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The second player engine (`Docs/mpv-player-plan.md`): a file whose picture the repackager would convert from HDR
/// to SDR (a screen AVPlayer shows no HDR on) plays in libmpv instead. Its AVFoundation output hands the system the
/// HDR frames with their colour tags, and the system maps them to SDR at full size, with nothing encoded again.
///
/// `PlaybackSession` owns one while such a file plays (`mpv`) and routes play, pause, seeks, speed and volume to it;
/// the views show `MPVSurface` in place of the AVPlayer picture.
///
/// The same slot plays AetherEngine (`engine == .aether`, Player Engine set to AetherEngine, `Docs/aether-engine.md`):
/// the YXAether framework (`AetherBridging`) reads the same source and shows its picture in `engineView`, and
/// everything the session and the views use here (position, tracks, the Apple TV stand-in) works the same.
@MainActor @Observable
final class MPVPlayback {
    let layer = AVSampleBufferDisplayLayer()
    /// The engine that plays: `.mpv` or `.aether`.
    let engine: PlayerEngine
    /// AetherEngine's picture, with the file's subtitles over it, shown over `layer`; nil while mpv plays.
    var engineView: AetherHostView? { aether?.view }
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var paused = false
    @ObservationIgnored private var layerObservers: [NSObjectProtocol] = []
    /// Waiting for data (`paused-for-cache`), or for the first frame.
    private(set) var buffering = true
    /// Media-time ranges mpv reports as seekable from its demuxer cache. AetherEngine exposes no equivalent.
    private(set) var bufferedRanges: [Range<Double>] = []
    /// The first frame is on its way to the screen.
    private(set) var started = false
    /// The decoder and colours, for the info panel: "videotoolbox · bt.2020 pq".
    private(set) var summary = ""
    /// What the player's tags show while mpv plays (`PlaybackInfoSampler`), read once the first frame is out.
    struct Media: Equatable {
        var width = 0, height = 0
        var frameRate: Double?
        /// FFmpeg's names: "hevc", "eac3".
        var videoCodec: String?, audioCodec: String?
        /// mpv's: "pq", "hlg", "bt.1886".
        var gamma: String?
        var hardware = false
        var channels: Int?
        var sampleRate: Double?
        var fileSize: Int64?
        /// Dolby Vision (`PlaybackInfo`): the profile the picture plays as, the source's when it plays otherwise
        /// (7 as 8.1, or its base layer alone), profile 7's enhancement layer, and both of its layers composed.
        var dolbyVisionProfile: Int?, droppedDolbyVisionProfile: Int?
        var dolbyVisionLayer: String?
        var dolbyVisionComposed = false
    }
    private(set) var media = Media()
    /// The file's tracks (`track-list`), with mpv's current picks marked `selected`.
    private(set) var tracks: [MPVTrack] = []
    var audioTracks: [MPVTrack] { tracks.filter { $0.kind == .audio } }
    var subtitleTracks: [MPVTrack] { tracks.filter { $0.kind == .sub } }
    var selectedAudio: Int? { audioTracks.first(where: \.selected)?.id }
    var selectedSubtitle: Int? { subtitleTracks.first(where: \.selected)?.id }
    /// Called when the file's tracks are first known, and again if subtitle tracks arrive later (#7713):
    /// the session puts back the remembered picks.
    @ObservationIgnored var onTracks: (() -> Void)?
    /// The clock subtitles the app draws itself follow (a file added beside the video): called twenty times a
    /// second with the position while set, as AVPlayer's periodic observer does.
    @ObservationIgnored var subtitleClock: ((Double) -> Void)?
    /// Told of every seek, with its target (the Apple TV stand-in follows: `MPVStandInSync`).
    @ObservationIgnored var onSeek: ((Double) -> Void)?
    @ObservationIgnored var onFirstFrame: (() -> Void)?
    /// Told when it plays, pauses, waits, seeks or learns its length: Picture in Picture's controls and clock follow
    /// (`MPVPictureInPictureFeed`).
    @ObservationIgnored var onStateChange: (() -> Void)?
    /// The speed it plays at, for Picture in Picture's clock.
    @ObservationIgnored private(set) var speed: Float = 1
    @ObservationIgnored var onEnd: (() -> Void)?
    /// Told when AetherEngine's picture for Picture in Picture changes (`AetherPictureInPictureFeed`).
    @ObservationIgnored var onPictureInPictureChange: (() -> Void)?
    /// The file's bytes, for the wait's words: how many came so far and from where (nil for a file on this device).
    @ObservationIgnored private var source: RemuxSource?
    var transfer: (received: Int64, host: String?)? { source?.transfer }
    /// The file's size, for the speed it needs: its bytes over its length in seconds.
    var fileLength: Int64 { source?.length ?? 0 }
    @ObservationIgnored var onFailure: ((String) -> Void)?
    /// Dolby Vision 7's two layers are more than this device decodes (`DolbyVisionFEL.giveUp`).
    @ObservationIgnored var onLayersFailure: (() -> Void)?
    @ObservationIgnored private var player: MPVPlayer?
    @ObservationIgnored private var clock: Task<Void, Never>?
    /// When the last sync sample was logged (`sampleSync`).
    @ObservationIgnored private var syncSampled = Date.distantPast
    @ObservationIgnored private let opened = Date()
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var seekStarted: Date?
    /// Frames mpv dropped, as the clock last read it: `stop` must not wait for the core.
    @ObservationIgnored private var dropped: Int64 = -1
    /// Settings › Subtitle Style changing while the file plays (`applySubtitleStyle`).
    @ObservationIgnored private var styleObserver: NSObjectProtocol?
    @ObservationIgnored private var aether: AetherBridging?
    /// Headphones coming and going while AetherEngine plays (`followHeadphones`), and the wait for the output to settle.
    @ObservationIgnored private var routeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var routeSettling: Task<Void, Never>?
    @ObservationIgnored private var binaural = false
    @ObservationIgnored private var aetherSource: AetherRemuxSource?
    /// The views fill or fit the picture through `layer.videoGravity` (Apple TV): AetherEngine's picture follows it.
    @ObservationIgnored private var gravityObservation: NSKeyValueObservation?
    /// When play or pause was last asked for: until AetherEngine has acted on it, its own state is older.
    @ObservationIgnored private var steered = Date.distantPast
    /// A seek AetherEngine was asked for while playing, until its picture moves on from where it landed (`settling`).
    @ObservationIgnored private var landing: (since: Date, at: Double?)?

    init(engine: PlayerEngine = .mpv) { self.engine = engine == .aether ? .aether : .mpv }

    /// The file's Dolby Vision as the repackager read it, set before `start`: mpv plays only the base layer of profile
    /// 7 and 8 (its picture goes out as HDR10), and neither engine tells profile 7's FEL from its MEL.
    @ObservationIgnored var dolbyVision: DolbyVisionSource?

    /// Whether files the repackager would convert to SDR play in mpv. `-qaEngine av` keeps them on AVPlayer, to compare.
    static var enabled: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "qaEngine") == "av" { return false }
        #endif
        return PlayerEngine.effective != .avPlayer
    }

    /// `-qaEngine mpv`: every file the repackager opens plays in mpv, whatever its picture, for QA.
    static var forced: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "qaEngine") == "mpv" { return true }
        #endif
        return [.mpv, .aether].contains(PlayerEngine.effective)
    }

    /// What an engine plays: a file's bytes, which the repackager handed over (`Remux.handOff`), or an HLS stream it
    /// reads itself (#7119). The stream's address is on this device's loopback (the episode's `HLSProxy`, the
    /// repackager's, a download's): those send the source's headers and cookies with every request, and mpv's FFmpeg
    /// has no TLS of its own (`Scripts/build-apple-ffmpeg.sh`).
    enum Input {
        /// `name` is the file's name; its extension hints at the format.
        case file(RemuxSource, name: String)
        case stream(URL)

        var isStream: Bool { if case .stream = self { true } else { false } }

        /// The file's source is closed by the player when it stops, or here when it never starts.
        func close() { if case .file(let source, _) = self { Task { await source.close() } } }
    }

    /// Starts playing `input` from `start` seconds.
    func start(_ input: Input, start: Double?, speed: Float, volume: Float, muted: Bool) throws {
        bufferedRanges = []
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        if case .file(let source, _) = input { self.source = source }
        if engine == .aether { return try startAether(input, start: start, speed: speed, volume: volume, muted: muted) }
        let player = MPVPlayer(layer: layer)
        player.onEvent = { [weak self] event in Task { @MainActor in self?.handle(event) } }
        do { try player.start(logLevel: MPVPlayer.traces ? "v" : "info") } catch {
            input.close()
            throw error
        }
        self.player = player
        self.speed = speed
        player.setProperty("speed", String(speed))
        player.setProperty("volume", String(Int((volume * 100).rounded())))
        player.setProperty("mute", muted ? "yes" : "no")
        applySubtitleStyle()
        styleObserver = NotificationCenter.default.addObserver(forName: SubtitleStyle.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySubtitleStyle() }
        }
        watchLayer()
        for flag in ["pause", "paused-for-cache", "eof-reached"] { player.observe(flag, flag: true) }
        player.observe("duration")
        player.observeText("track-list")
        player.observeText("sub-text")
        switch input {
        case .file(let source, let name):
            Diagnostics.shared.record(.info, "mpv", "load api=\(MPVPlayer.clientAPI) start=\(Int(start ?? 0))s length=\(source.length)")
            player.load(source, name: name, start: start)
        case .stream(let url):
            Diagnostics.shared.record(.info, "mpv", "load api=\(MPVPlayer.clientAPI) start=\(Int(start ?? 0))s stream=\(url.pathExtension)")
            player.load(url, start: start)
        }
        // The position, four times a second: observing `time-pos` would wake every view on each frame.
        clock = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Twenty times a second while subtitles follow it; the views' position only every quarter second.
                let fast = self.subtitleClock != nil
                ticks += 1
                // Not before the first frame: a read waits for mpv's core, which may be waiting for the main thread.
                if self.started, let player = self.player {
                    // Keep the rest on the existing quarter-second cadence, even while subtitle clocks run at 20 Hz.
                    let full = !fast || ticks % 5 == 0
                    let sought = self.seekStarted
                    let now = await player.read { player in
                        (time: player.double("time-pos"), cache: full ? player.string("demuxer-cache-state") : nil,
                         dropped: full ? player.int("frame-drop-count") : nil)
                    }
                    // Stopped, or another file, while waiting for the answer.
                    guard !Task.isCancelled, self.player === player else { return }
                    // A seek that began or ended meanwhile: this is the time before it.
                    if let time = now.time, time.isFinite, self.seekStarted == sought {
                        if full { self.position = max(0, time) }
                        self.subtitleClock?(max(0, time))
                    }
                    if full {
                        if let dropped = now.dropped { self.dropped = dropped }
                        // Set only when it changed: an @Observable property notifies on every set, equal or not.
                        let ranges = PlaybackBuffer.mpvRanges(now.cache, duration: self.duration)
                        if ranges != self.bufferedRanges { self.bufferedRanges = ranges }
                    }
                }
                if MPVPlayer.traces, ticks % (fast ? 100 : 20) == 0 { Diagnostics.shared.record(.debug, "mpv", "clock at=\(Int(self.position)) buffering=\(self.buffering)") }
                self.sampleSync()
                try? await Task.sleep(for: .milliseconds(fast ? 50 : 250))
            }
        }
    }

    /// A sync sample a minute while playing (#10387, #10619): both reports drift apart over time and
    /// recover on reopening, and the log held nothing between load and stop to say whether the engine's
    /// own audio/video offset moved, frames were dropped to catch up, or neither. mpv reports that
    /// offset (`avsync`, and how much it has corrected in total); AetherEngine exposes neither, so its
    /// line carries position against the log's own timestamps. Logging only; nothing is corrected.
    private func sampleSync() {
        guard started, !paused, Date().timeIntervalSince(syncSampled) >= 60 else { return }
        syncSampled = Date()
        if let player {
            let heading = "sync sample engine=mpv at=\(Int(position))s ", state = "speed=\(speed) buffering=\(buffering)"
            Task {
                let counts = await player.read { player in
                    func seconds(_ name: String) -> String { player.double(name).map { String(format: "%.3f", $0) } ?? "-" }
                    return "avsync=\(seconds("avsync")) total-avsync-change=\(seconds("total-avsync-change")) "
                        + "dropped=\(player.int("frame-drop-count") ?? -1) decoder-dropped=\(player.int("decoder-frame-drop-count") ?? -1) "
                        + "delayed=\(player.int("vo-delayed-frame-count") ?? -1) mistimed=\(player.int("mistimed-frame-count") ?? -1) "
                }
                Diagnostics.shared.record(.info, "player", heading + counts + state)
            }
        } else if aether != nil {
            Diagnostics.shared.record(.info, "player", "sync sample engine=aether at=\(Int(position))s "
                + "speed=\(speed) buffering=\(buffering)")
        }
    }

    /// With the app away the system may take the layer's decoder, and the layer then shows nothing until it is flushed.
    /// mpv's output never asks, so a video paused before another app was opened came back black, with sound only, until
    /// the next seek (#8882). A paused video also needs its frame drawn again.
    private func watchLayer() {
        var names = [AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification]
        #if canImport(UIKit)
        names.append(UIApplication.didBecomeActiveNotification)
        #endif
        layerObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reviveLayer() }
            }
        }
    }
    private func reviveLayer() {
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        let renderer = layer.sampleBufferRenderer
        guard let player, started, renderer.requiresFlushToResumeDecoding || renderer.status == .failed else { return }
        Diagnostics.shared.record(.info, "mpv", "layer flushed after the app was away paused=\(paused)")
        renderer.flush()
        if paused { player.seek(position, relative: false) }
    }

    func stop() {
        layerObservers.forEach(NotificationCenter.default.removeObserver); layerObservers = []
        clock?.cancel(); clock = nil
        bufferedRanges = []
        if let styleObserver { NotificationCenter.default.removeObserver(styleObserver); self.styleObserver = nil }
        gravityObservation = nil
        routeObservers.forEach(NotificationCenter.default.removeObserver); routeObservers = []
        routeSettling?.cancel(); routeSettling = nil
        if let aether {
            Diagnostics.shared.record(.info, "aether", "stop at=\(Int(position))s")
            aether.stop()
            self.aether = nil
            aetherSource?.close(); aetherSource = nil
        }
        if let player {
            Diagnostics.shared.record(.info, "mpv", "stop at=\(Int(position))s dropped=\(dropped)")
            player.stop()
            self.player = nil
        }
        onFirstFrame = nil; onEnd = nil; onFailure = nil; onLayersFailure = nil; onTracks = nil; subtitleClock = nil; onSeek = nil; onStateChange = nil
        onPictureInPictureChange = nil
        audioOnlyVideoID = nil
        source = nil
    }

    var isPlaying: Bool { (player != nil || aether != nil) && !paused }

    func play() { player?.paused = false; aether?.play(); paused = false; steered = Date(); onStateChange?() }
    func pause() { player?.paused = true; aether?.pause(); paused = true; steered = Date(); onStateChange?() }
    func toggle() { paused ? play() : pause() }

    /// AetherEngine's own picture for the window: AVPlayer's layer, or its sample-buffer layer on the software route.
    /// The app's `layer` has nothing in it while AetherEngine plays: a window opened on it failed at once (-1003).
    var pictureInPictureLayer: CALayer? { aether?.pictureInPictureLayer ?? nil }
    /// The software route's answers to the window's controls, on its frames' clock.
    var pictureInPictureDelegate: AnyObject? { aether?.pictureInPicturePlaybackDelegate ?? nil }
    /// The window opened or closed: AetherEngine keeps the picture going with the app away only while it is up.
    func setPictureInPictureActive(_ active: Bool) { aether?.setPictureInPictureActive?(active) }

    func seek(to seconds: Double) {
        guard player != nil || aether != nil else { return }
        let target = duration > 0 ? min(max(0, seconds), duration) : max(0, seconds)
        seekStarted = Date()
        position = target
        ended = false
        player?.seek(target, relative: false)
        aether?.seek(to: target)
        // Waiting until the picture plays on from the new place: mpv says so with `playback-restart`, AetherEngine
        // by its position moving on (`settling`). Either may need seconds to read there from a slow drive.
        if !paused { buffering = true }
        landing = aether != nil && !paused ? (Date(), nil) : nil
        onSeek?(target)
        onStateChange?()
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func setSpeed(_ speed: Float) {
        player?.setProperty("speed", String(speed))
        aether?.setRate(speed)
        self.speed = speed
        onStateChange?()
    }
    func setVolume(_ volume: Float) { player?.setProperty("volume", String(Int((volume * 100).rounded()))); aether?.setVolume(volume) }
    func setMuted(_ muted: Bool) { player?.setProperty("mute", muted ? "yes" : "no"); aether?.setMuted(muted) }

    func selectAudio(_ id: Int) { player?.setProperty("aid", String(id)); aether?.selectAudio(id) }

    /// The video track Audio Only put away, to bring the same one back.
    @ObservationIgnored private var audioOnlyVideoID: Int?

    /// Audio Only (`AudioOnlyPlayback`): mpv drops its video track, so nothing decodes a picture
    /// nobody sees, here or with the app left; off brings the same track back. AetherEngine has no
    /// video-track switch to ask: its picture is hidden by the player screen, and leaving the app
    /// without a floating window releases its picture pipeline (`YXAetherBridge`), which is the
    /// same end by the engine's own road.
    func setAudioOnly(_ on: Bool) {
        guard engine == .mpv, let player else { return }
        if on {
            if audioOnlyVideoID == nil {
                audioOnlyVideoID = tracks.first { $0.kind == .video && $0.selected }?.id
            }
            player.setProperty("vid", "no")
        } else {
            player.setProperty("vid", audioOnlyVideoID.map(String.init) ?? "auto")
            audioOnlyVideoID = nil
        }
    }

    /// nil turns the file's subtitles off.
    func selectSubtitle(_ id: Int?) { player?.setProperty("sid", id.map(String.init) ?? "no"); aether?.selectSubtitle(id ?? -1) }
    /// Seconds the file's subtitles wait (`PlaybackSync`); negative shows them early. Both engines go either way (#6030).
    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = seconds
        player?.setProperty("sub-delay", String(seconds)); aether?.setSubtitleDelay(seconds)
    }
    @ObservationIgnored private var subtitleDelay = 0.0

    /// The sound can be moved against the picture (#6620): mpv always; AetherEngine where it holds the timestamps.
    var canDelaySound: Bool { player != nil || (aether?.canDelayAudio ?? false) }
    /// How far the sound can go either way here.
    var soundRange: ClosedRange<Double> { PlaybackSyncMath.soundRange(aether: aether != nil) }
    /// Seconds the sound comes later (negative: earlier). mpv moves it at once (`audio-delay`, written without waiting);
    /// AetherEngine re-anchors playback for it, so it takes the value once the viewer lets go (`commit`).
    func setSoundDelay(_ seconds: Double, commit: Bool) {
        player?.setProperty("audio-delay", String(seconds))
        soundDelay = seconds
        if commit { applyAetherSoundDelay() }
    }
    @ObservationIgnored private var soundDelay = 0.0
    @ObservationIgnored private var aetherSoundDelay = 0.0
    /// AetherEngine knows its route only once the picture is out: a show's sound offset waits for it.
    private func applyAetherSoundDelay() {
        guard let aether, started, aether.canDelayAudio ?? false, soundDelay != aetherSoundDelay else { return }
        aetherSoundDelay = soundDelay
        aether.setAudioDelay?(soundDelay)
        Diagnostics.shared.record(.info, "aether", "sound delay=\(soundDelay)s")
    }

    /// The file's own subtitle lines mpv showed lately (`sub-text`), by their own time, for the Sync panel.
    @ObservationIgnored private var heard = SyncLineHistory()
    /// Subtitle lines near `time` of the file's own clock, for the Sync panel: AetherEngine's cues (ahead as well as
    /// behind), or the ones mpv has shown.
    func syncLines(near time: Double) -> [SyncLine] {
        if let aether {
            return (aether.subtitleLines?(from: time - 90, to: time + 90) ?? []).compactMap { line in
                guard let start = line["start"] as? Double, let text = line["text"] as? String else { return nil }
                return SyncLine(start: start, end: line["end"] as? Double, text: text)
            }.sorted { $0.start < $1.start }
        }
        return heard.lines
    }
    /// The position now, to the frame where the engine can say (a tap in the Sync panel is measured against it).
    func currentTime() -> Double {
        if let aether { return aether.position }
        // A read waits for mpv's core: only once the first frame is out (`MPVPlayer.command`).
        if started, let time = player?.double("time-pos"), time.isFinite { return time }
        return position
    }
    /// The file's own subtitles in the saved Subtitle Style (#6691): mpv draws them, so the size, colour, edge and place
    /// chosen there reach it only as its properties. Written without waiting, so safe before the first frame.
    /// AetherEngine's view draws them from the same style (`SubtitleStyle.aetherStyle`).
    private func applySubtitleStyle() {
        if let aether { return aether.setSubtitleStyle(SubtitleStyle.load().aetherStyle) }
        guard let player else { return }
        for property in SubtitleStyle.load().mpvProperties { player.setProperty(property.name, property.value) }
    }

    private func handle(_ event: MPVPlayer.Event) {
        guard let player else { return }
        switch event {
        case .fileLoaded:
            Diagnostics.shared.record(.info, "mpv", "file loaded ms=\(Self.ms(since: opened))")
        case .playbackRestart:
            buffering = false
            if !started {
                started = true
                let colours = [player.string("video-params/primaries"), player.string("video-params/gamma")].compactMap { $0 }.joined(separator: " ")
                summary = [player.string("hwdec-current") ?? "software", colours].filter { !$0.isEmpty }.joined(separator: " · ")
                readMedia(player)
                Diagnostics.shared.record(.info, "mpv", "first frame ms=\(Self.ms(since: opened)) codec=\(player.string("video-codec") ?? "-") "
                    + "size=\(player.string("video-params/w") ?? "-")x\(player.string("video-params/h") ?? "-") \(summary) ao=\(player.string("current-ao") ?? "-")")
                onFirstFrame?()
            } else if let since = seekStarted {
                seekStarted = nil
                Diagnostics.shared.record(.info, "mpv", "seek done ms=\(Self.ms(since: since)) at=\(Int(position))")
            }
        case .property(let name, let value):
            switch name {
            case "pause": paused = value == 1
            case "paused-for-cache": buffering = value == 1
            case "duration": duration = value.map { max(0, $0) } ?? 0
            default: break
            }
            if name == "pause" || name == "paused-for-cache" || name == "duration" { onStateChange?() }
            switch name {
            case "eof-reached":
                // `keep-open` holds the last frame at the end instead of unloading the file.
                if value == 1, started, !ended {
                    ended = true
                    Diagnostics.shared.record(.info, "mpv", "end of file at=\(Int(position))s dropped=\(player.int("frame-drop-count") ?? -1)")
                    onEnd?()
                }
            default: break
            }
        case .text("track-list", let json):
            let list = MPVTrack.list(json)
            guard list != tracks else { return }
            let first = tracks.isEmpty && !list.isEmpty
            let subtitlesChanged = tracks.filter { $0.kind == .sub }.map(\.id) != list.filter { $0.kind == .sub }.map(\.id)
            tracks = list
            if started { readMedia(player) }
            if first {
                let described = list.filter { $0.kind != .video }.map { "\($0.kind.rawValue)\($0.id)=\($0.lang ?? "-"):\($0.codec ?? "-")\($0.selected ? "*" : "")" }
                Diagnostics.shared.record(.info, "mpv", "tracks \(described.joined(separator: " "))")
            }
            if first || subtitlesChanged { onTracks?() }
        case .text("sub-text", let text):
            // The line's start as mpv shows it, less the delay: its own time. Read only once the first frame is out.
            guard started else { return }
            let line = text ?? ""
            Task { [weak self] in
                let shown = await player.read { player in line.isEmpty ? player.double("time-pos") : player.double("sub-start") ?? player.double("time-pos") }
                guard let self, self.player === player, let shown, shown.isFinite else { return }
                self.heard.record(line, at: shown - self.subtitleDelay)
            }
        case .text:
            break
        case .endFile(let reason, let error):
            Diagnostics.shared.record(error == nil ? .info : .error, "mpv", "end reason=\(reason) error=\(error ?? "-")")
            if let error { onFailure?(error) }
        case .log(let level, let prefix, let text):
            let important = level == "error" || level == "fatal" || level == "warn"
            guard important || MPVPlayer.traces else { return }
            Diagnostics.shared.record(important ? .warning : .debug, "mpv", "[\(prefix)] \(text)")
        case .shutdown:
            break
        }
    }

    /// Reads `media` from mpv: only after the first frame, when a read can't wait on the main thread (`MPVPlayer.command`).
    private func readMedia(_ player: MPVPlayer) {
        var next = Media()
        next.width = Int(player.int("video-params/w") ?? 0); next.height = Int(player.int("video-params/h") ?? 0)
        next.frameRate = player.double("container-fps")
        next.videoCodec = player.string("video-format")
        next.gamma = player.string("video-params/gamma")
        next.hardware = (player.string("hwdec-current") ?? "no") != "no"
        next.audioCodec = player.string("audio-codec-name")
        next.channels = player.int("audio-params/channel-count").map(Int.init)
        next.sampleRate = player.double("audio-params/samplerate")
        next.fileSize = player.int("file-size")
        if let dolbyVision, [7, 8].contains(dolbyVision.profile) {
            next.droppedDolbyVisionProfile = dolbyVision.profile
            next.dolbyVisionLayer = dolbyVision.layer
        }
        media = next
    }

    private static func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    // MARK: AetherEngine

    private struct AetherUnavailable: LocalizedError {
        var errorDescription: String? { "AetherEngine is not available" }
    }

    private struct AetherReadsNoStreams: LocalizedError {
        var errorDescription: String? { "this YXAether plays no HLS streams" }
    }

    /// `start` for AetherEngine: the YXAether framework reads a file through `AetherRemuxSource`, or a stream from its
    /// address, and reports back through `handleAether`; nothing waits on the main thread.
    private func startAether(_ input: Input, start: Double?, speed: Float, volume: Float, muted: Bool) throws {
        guard let bridge = AetherEngineLoader.make() else {
            input.close()
            throw AetherUnavailable()
        }
        // A YXAether from before #7119 plays files alone: the stream then plays in mpv (`fallBackFromMPV`).
        if case .stream = input, !bridge.responds(to: #selector(AetherBridging.startStream(_:start:options:))) {
            bridge.stop()
            throw AetherReadsNoStreams()
        }
        aether = bridge
        if case .file(let source, _) = input { aetherSource = AetherRemuxSource(source) }
        bridge.onEvent = { [weak self] event, detail in self?.handleAether(event, detail) }
        bridge.setRate(speed); bridge.setVolume(volume); bridge.setMuted(muted)
        self.speed = speed
        bridge.setSubtitleDelay(0)
        applySubtitleStyle()
        styleObserver = NotificationCenter.default.addObserver(forName: SubtitleStyle.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySubtitleStyle() }
        }
        gravityObservation = layer.observe(\.videoGravity, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.applyAetherGravity() }
        }
        applyAetherGravity()
        // Dolby Vision 7 FEL: both layers composed where the device keeps up (Settings › Full Dolby Vision).
        // TrueHD Atmos and DTS:X with their heights (Settings › Lossless Atmos & DTS:X).
        var options: [String: Any] = ["dolbyVisionFEL": DolbyVisionFEL.composes(), "objectAudio": ObjectAudio.isOn()]
        // Surround as binaural stereo on headphones (Settings › Surround on Headphones).
        if HeadphoneSurround.isOn() {
            binaural = AudioOutput.isPlainHeadphones
            options["binaural"] = binaural
            followHeadphones()
            Diagnostics.shared.record(.info, "aether", "headphone surround binaural=\(binaural)")
        }
        #if os(tvOS)
        // The TV follows the video's frame rate and range only where the viewer turned on Match Content.
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        options["matchContent"] = (windows.first(where: \.isKeyWindow) ?? windows.first)?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false
        #endif
        switch input {
        case .file(let source, let name):
            Diagnostics.shared.record(.info, "aether", "load version=\(bridge.engineVersion) start=\(Int(start ?? 0))s length=\(source.length)")
            if let bytes = aetherSource { bridge.start(bytes, name: name, start: start ?? 0, options: options) }
        case .stream(let url):
            Diagnostics.shared.record(.info, "aether", "load version=\(bridge.engineVersion) start=\(Int(start ?? 0))s stream=\(url.pathExtension)")
            bridge.startStream?(url, start: start ?? 0, options: options)
        }
        clock = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self, let bridge = self.aether else { return }
                let fast = self.subtitleClock != nil
                ticks += 1
                if self.started {
                    let time = bridge.position
                    if time.isFinite {
                        if !fast || ticks % 5 == 0 { self.position = max(0, time) }
                        self.subtitleClock?(max(0, time))
                    }
                }
                if !fast || ticks % 5 == 0 {
                    let length = bridge.duration
                    if length > 0, abs(length - self.duration) > 0.5 { self.duration = length; self.onStateChange?() }
                    // The engine's own pauses (the end, an interruption), once it has acted on the last ask.
                    if Date().timeIntervalSince(self.steered) > 1.5, self.paused != bridge.isPaused { self.paused = bridge.isPaused; self.onStateChange?() }
                    let waiting = !self.started || bridge.isBuffering || self.settling(at: bridge.position, paused: bridge.isPaused)
                    if self.buffering != waiting { self.buffering = waiting; self.onStateChange?() }
                    // A file that neither shows a picture nor fails in 45 seconds plays in mpv instead (`fallBackFromMPV`).
                    if !self.started, Date().timeIntervalSince(self.opened) > 45 {
                        self.handleAether("failed", "no picture after 45 s")
                        return
                    }
                }
                self.sampleSync()
                try? await Task.sleep(for: .milliseconds(fast ? 50 : 250))
            }
        }
    }

    /// Turns binaural sound on and off as headphones come and go, or as Spatial Audio is switched on them. A second after
    /// the change: unplugging also pauses the video, and the engine rebuilds in the state it is in, so a rebuild before
    /// that pause would play on out loud. Paused, it waits for the video to play again: until then a rebuilt engine says it
    /// is at 0, which would move the progress bar.
    private func followHeadphones() {
        routeObservers = AudioOutput.changes.map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.routeSettling?.cancel()
                    self?.routeSettling = Task { [weak self] in
                        repeat { try? await Task.sleep(for: .seconds(1)) } while !Task.isCancelled && self?.aether?.isPaused == true
                        guard !Task.isCancelled, let self, let aether = self.aether else { return }
                        let binaural = AudioOutput.isPlainHeadphones
                        guard binaural != self.binaural else { return }
                        self.binaural = binaural
                        aether.setBinaural?(binaural)
                        Diagnostics.shared.record(.info, "aether", "headphone surround binaural=\(binaural)")
                    }
                }
            }
        }
    }

    /// Tells AetherEngine the layer's gravity whole, not just fill-or-fit: a chosen aspect ratio and Stretch are
    /// `.resize` on a view already framed to that shape, and `setFills(false)` turned them back into fitting (#7275).
    /// A YXAether built before `setGravity` keeps the old fill-or-fit.
    private func applyAetherGravity() {
        guard let aether else { return }
        let gravity = layer.videoGravity
        if aether.setGravity?(gravity.rawValue) == nil { aether.setFills(gravity == .resizeAspectFill) }
    }

    /// Whether AetherEngine is still landing a seek: its position, read at `position`, hasn't moved on since the first
    /// reading after the seek. The engine's own wait (`isBuffering`) spans the landing where AVPlayer shows its picture;
    /// where it decodes the picture itself, the position stands still while the new place is read and nothing says so.
    /// Not while paused, and never longer than 30 seconds.
    private func settling(at position: Double, paused: Bool) -> Bool {
        guard let landing else { return false }
        if paused || Date().timeIntervalSince(landing.since) > 30 || !position.isFinite { self.landing = nil; return false }
        guard let at = landing.at else { self.landing = (landing.since, position); return true }
        // Moved on from the first reading either way: forward past it, or dropped back to the new place after a
        // backward seek whose first reading was still the old position — that one never passes `at + 0.3` until
        // it has replayed the whole jump, and the spinner stayed up for up to 30 seconds meanwhile.
        if position > at + 0.3 || position < at - 0.3 { self.landing = nil; return false }
        return true
    }

    private func handleAether(_ event: String, _ detail: String) {
        guard let bridge = aether else { return }
        switch event {
        case "firstFrame":
            buffering = false
            guard !started else { return }
            started = true
            // A new engine forgets the speed it was given before its load: the next episode played at 1× under a menu
            // that said 2× (#10147).
            if speed != 1 { bridge.setRate(speed) }
            readMedia(bridge)
            Diagnostics.shared.record(.info, "aether", "first frame ms=\(Self.ms(since: opened)) codec=\(media.videoCodec ?? "-") size=\(media.width)x\(media.height) \(summary)")
            onFirstFrame?()
            applyAetherSoundDelay()
            // The load's own reading of the file (codec, frame rate) can come a moment after the picture.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let bridge = self.aether else { return }
                self.readMedia(bridge)
            }
        case "tracks":
            let list = bridge.tracks.compactMap(MPVTrack.init(aether:))
            guard list != tracks else { return }
            let first = tracks.isEmpty && !list.isEmpty
            let subtitlesChanged = tracks.filter { $0.kind == .sub }.map(\.id) != list.filter { $0.kind == .sub }.map(\.id)
            tracks = list
            if started { readMedia(bridge) }
            if first {
                let described = list.map { "\($0.kind.rawValue)\($0.id)=\($0.lang ?? "-"):\($0.codec ?? "-")\($0.selected ? "*" : "")" }
                Diagnostics.shared.record(.info, "aether", "tracks \(described.joined(separator: " "))")
            }
            if first || subtitlesChanged { onTracks?() }
        case "ended":
            guard started, !ended else { return }
            ended = true
            paused = true
            Diagnostics.shared.record(.info, "aether", "end of file at=\(Int(position))s")
            onEnd?()
        case "failed":
            Diagnostics.shared.record(.error, "aether", "failed started=\(started): \(detail)")
            onFailure?(detail)
        case "log":
            Diagnostics.shared.record(.warning, "aether", detail)
            if DolbyVisionFEL.decoderFails(detail), DolbyVisionFEL.composes(), bridge.media["dvConversion"] as? String == "dualLayer" {
                DolbyVisionFEL.giveUp()
                onLayersFailure?()
            }
        case "info":
            Diagnostics.shared.record(.info, "aether", detail)
        case "pictureInPicture":
            onPictureInPictureChange?()
        default:
            break
        }
    }

    /// `media` and `summary` from what AetherEngine reports.
    private func readMedia(_ bridge: AetherBridging) {
        let info = bridge.media
        var next = Media()
        next.width = info["width"] as? Int ?? 0; next.height = info["height"] as? Int ?? 0
        next.frameRate = info["frameRate"] as? Double
        next.videoCodec = info["videoCodec"] as? String
        let format = info["format"] as? String ?? "sdr"
        next.gamma = ["hdr10": "pq", "hdr10Plus": "pq", "dolbyVision": "pq", "hlg": "hlg"][format]
        let decoder = info["decoder"] as? String
        next.hardware = info["route"] as? String == "native" || (decoder ?? "").localizedCaseInsensitiveContains("videotoolbox")
        next.audioCodec = info["audioCodec"] as? String
        next.channels = (info["channels"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        next.fileSize = aetherSource.map(\.length).flatMap { $0 > 0 ? $0 : nil }
        // Profile 7 composed from both layers ("dualLayer"), or played as 8.1 ("p81", the FEL folded into its curves);
        // another profile as it is where the screen shows Dolby Vision, else its base layer.
        if let profile = info["dvProfile"] as? Int ?? dolbyVision?.profile {
            switch info["dvConversion"] as? String {
            case "dualLayer": next.droppedDolbyVisionProfile = profile; next.dolbyVisionComposed = true
            case "p81": next.droppedDolbyVisionProfile = profile; next.dolbyVisionProfile = 8
            default:
                if format == "dolbyVision" { next.dolbyVisionProfile = profile } else { next.droppedDolbyVisionProfile = profile }
            }
            next.dolbyVisionLayer = dolbyVision?.layer
        }
        media = next
        summary = [decoder ?? (info["route"] as? String ?? ""), format, info["dvConversion"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension MPVTrack {
    /// One of AetherEngine's tracks (`AetherBridging.tracks`); nil for anything but audio and subtitles.
    init?(aether entry: [String: Any]) {
        guard let id = entry["id"] as? Int else { return nil }
        let kind: Kind
        switch entry["kind"] as? String {
        case "audio": kind = .audio
        case "sub": kind = .sub
        default: return nil
        }
        self.init(id: id, kind: kind, title: entry["title"] as? String, lang: entry["lang"] as? String,
                  codec: entry["codec"] as? String, profile: entry["profile"] as? String, channels: entry["channels"] as? Int,
                  isDefault: entry["default"] as? Bool ?? false, forced: entry["forced"] as? Bool ?? false,
                  external: entry["external"] as? Bool ?? false, selected: entry["selected"] as? Bool ?? false,
                  image: entry["image"] as? Bool ?? false)
    }
}

/// The picture of an `MPVPlayback`.
struct MPVSurface: View {
    let playback: MPVPlayback
    /// Fit, Fill or Stretch (`PicturePresentation.gravity`) on iPhone, iPad and the Mac, as for AVPlayer's layer
    /// (#7124): mpv's display layer takes it, and AetherEngine's picture follows the layer (`gravityObservation`).
    /// Apple TV's player sets the layer itself (`fills`), so there it is nil.
    var gravity: AVLayerVideoGravity? = nil
    var body: some View { MPVLayerHost(layer: playback.layer, engineView: playback.engineView, gravity: gravity) }
}

extension MPVLayerView {
    /// mpv's subtitle layer on the Mac and Apple TV (`vo_avfoundation`'s "mpv-osd", over the picture) takes the display
    /// layer's size only when the video starts, but mpv draws every subtitle for the size the display layer has now.
    /// After the view changed size (the window fitted to the picture, full screen, a drag), the new drawing was squeezed
    /// into the old rectangle at the old corner, so a centred subtitle showed off centre and too small or too large.
    static func fitSubtitleLayer(of displayLayer: CALayer) {
        for layer in displayLayer.sublayers ?? [] where layer.name == "mpv-osd" { layer.frame = displayLayer.bounds }
    }
}

#if canImport(UIKit)
final class MPVLayerView: UIView {
    private(set) var displayLayer: AVSampleBufferDisplayLayer
    /// AetherEngine's picture (`MPVPlayback.engineView`), over the unused display layer.
    private(set) var engineView: AetherHostView?
    init(layer: AVSampleBufferDisplayLayer, engineView: AetherHostView? = nil) {
        displayLayer = layer
        self.engineView = engineView
        super.init(frame: .zero)
        backgroundColor = .black
        self.layer.addSublayer(layer)
        if let engineView { addSubview(engineView) }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// The next episode is a new engine with a new layer in the same host (#7899): swap, or the stopped
    /// engine's black layer stays on screen while the new one draws into a layer nobody shows.
    func show(layer: AVSampleBufferDisplayLayer, engineView: AetherHostView?) {
        if displayLayer !== layer {
            displayLayer.removeFromSuperlayer()
            displayLayer = layer
            self.layer.addSublayer(layer)
        }
        if self.engineView !== engineView {
            self.engineView?.removeFromSuperview()
            self.engineView = engineView
            if let engineView { addSubview(engineView) }
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        engineView?.frame = bounds
        MPVLayerView.fitSubtitleLayer(of: displayLayer)
        CATransaction.commit()
    }
}

struct MPVLayerHost: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    var engineView: AetherHostView? = nil
    var gravity: AVLayerVideoGravity? = nil
    func makeUIView(context: Context) -> MPVLayerView {
        applyGravity()
        return MPVLayerView(layer: layer, engineView: engineView)
    }
    func updateUIView(_ view: MPVLayerView, context: Context) {
        view.show(layer: layer, engineView: engineView)
        applyGravity()
    }
    private func applyGravity() {
        if let gravity, layer.videoGravity != gravity { layer.videoGravity = gravity }
    }
}
#else
final class MPVLayerView: NSView {
    private(set) var displayLayer: AVSampleBufferDisplayLayer
    /// AetherEngine's picture (`MPVPlayback.engineView`), over the unused display layer.
    private(set) var engineView: AetherHostView?
    init(layer: AVSampleBufferDisplayLayer, engineView: AetherHostView? = nil) {
        displayLayer = layer
        self.engineView = engineView
        super.init(frame: .zero)
        wantsLayer = true
        self.layer?.backgroundColor = .black
        self.layer?.addSublayer(layer)
        if let engineView { addSubview(engineView) }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// The next episode is a new engine with a new layer in the same host (#7899): swap, or the stopped
    /// engine's black layer stays on screen while the new one draws into a layer nobody shows.
    func show(layer: AVSampleBufferDisplayLayer, engineView: AetherHostView?) {
        if displayLayer !== layer {
            displayLayer.removeFromSuperlayer()
            displayLayer = layer
            self.layer?.addSublayer(layer)
        }
        if self.engineView !== engineView {
            self.engineView?.removeFromSuperview()
            self.engineView = engineView
            if let engineView { addSubview(engineView) }
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        engineView?.frame = bounds
        MPVLayerView.fitSubtitleLayer(of: displayLayer)
        CATransaction.commit()
    }
}

struct MPVLayerHost: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    var engineView: AetherHostView? = nil
    var gravity: AVLayerVideoGravity? = nil
    func makeNSView(context: Context) -> MPVLayerView {
        applyGravity()
        return MPVLayerView(layer: layer, engineView: engineView)
    }
    func updateNSView(_ view: MPVLayerView, context: Context) {
        view.show(layer: layer, engineView: engineView)
        applyGravity()
    }
    private func applyGravity() {
        if let gravity, layer.videoGravity != gravity { layer.videoGravity = gravity }
    }
}
#endif

#if os(tvOS)
/// The item AVKit's player shows while mpv or AetherEngine plays the file on Apple TV: a clip as long as the file with
/// neither picture nor sound, one timed-metadata entry spanning it (the engine's picture covers the player). With it,
/// AVPlayerViewController keeps everything it does for an AVPlayer video (the transport bar, scrubbing, the info tabs
/// and the app's menus) and `MPVStandInSync` passes what the viewer does there on to the engine.
///
/// No picture track, on purpose: AVKit makes the frame above the scrub bar's handle from a local file's own picture,
/// and the black stand-in it replaced drew an empty black box there. Without one, scrubbing shows the time alone, as
/// it does for the repackaged streams AVPlayer plays.
final class MPVStandInItem: AVPlayerItem {
    /// A stand-in `duration` seconds long, written to Caches.
    static func make(duration: Double) async throws -> MPVStandInItem {
        let clip = try await blankClip(seconds: max(1, duration))
        return MPVStandInItem(asset: AVURLAsset(url: clip), automaticallyLoadedAssetKeys: nil)
    }

    /// The identifier of the stand-in's one metadata entry.
    static let identifier = AVMetadataIdentifier(rawValue: "mdta/com.tvbox.yingxia.stand-in")

    /// A clip `seconds` long holding one timed-metadata entry from start to end, and nothing else: a few hundred
    /// bytes. (A one-second clip stretched in an `AVMutableComposition` plays on the Mac, but tvOS refuses the
    /// insert, -12780.)
    static func blankClip(seconds: Double) async throws -> URL {
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("mpv-stand-in", isDirectory: true)
        let length = CMTime(seconds: seconds, preferredTimescale: 600)
        let url = folder.appendingPathComponent("blank-\(length.value).mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        // One clip at a time: the last film's goes (and the black ones made before).
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent("partial-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let specification: [String: Any] = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: identifier.rawValue,
                                            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_UTF8 as String]
        var format: CMMetadataFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                                                                    metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &format)
        guard let format else { throw CocoaError(.fileWriteUnknown) }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let entry = AVMutableMetadataItem()
        entry.identifier = identifier
        entry.dataType = kCMMetadataBaseDataType_UTF8 as String
        entry.value = "stand-in" as NSString
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        guard adaptor.append(AVTimedMetadataGroup(items: [entry], timeRange: CMTimeRange(start: .zero, duration: length))) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: length)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try FileManager.default.moveItem(at: partial, to: url)
        return url
    }
}

/// Keeps AVKit's player and mpv together while a `MPVStandInItem` stands in for the file. mpv plays; the AVPlayer
/// follows its position and its pauses (the transport bar shows mpv's time). What the viewer does in AVKit's player
/// goes the other way: play, pause and speed (the player's rate), and seeks: scrubbing, the remote's skips, chapters
/// (a jump of the stand-in's time further than the two clocks ever drift apart).
@MainActor final class MPVStandInSync {
    let item: MPVStandInItem
    private weak var player: AVPlayer?
    private let playback: MPVPlayback
    private var rateObservation: NSKeyValueObservation?
    private var jumpObserver: NSObjectProtocol?
    private var clock: Task<Void, Never>?
    /// Set while this class changes the player's rate or time itself, so its own changes don't go back to mpv.
    private var steering = false
    private var seeking = false
    /// mpv's position after a seek it was told to make, until it gets there (or ten seconds pass).
    private var awaited: (seconds: Double, since: Date)?

    init(item: MPVStandInItem, player: AVPlayer, playback: MPVPlayback) {
        self.item = item; self.player = player; self.playback = playback
        playback.onSeek = { [weak self] seconds in self?.moved(to: seconds) }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let rate = player.rate
            MainActor.assumeIsolated { self?.rateChanged(to: rate) }
        }
        jumpObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.jumped() }
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                self?.follow()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        clock?.cancel(); clock = nil
        rateObservation = nil
        playback.onSeek = nil
        if let jumpObserver { NotificationCenter.default.removeObserver(jumpObserver) }
        jumpObserver = nil
    }

    /// mpv moved by the app's own controls (Skip Intro, a resume): the stand-in goes there at once.
    func moved(to seconds: Double) {
        if let awaited, abs(awaited.seconds - seconds) < 0.5 { return }
        awaited = (seconds, Date())
        seek(to: seconds)
    }

    private func rateChanged(to rate: Float) {
        guard !steering, playback.started else { return }
        if rate == 0 {
            // A pause for mpv's own waiting is the clock's, not the viewer's.
            if !playback.paused, !playback.buffering { playback.pause() }
        } else {
            playback.setSpeed(rate)
            if playback.paused { playback.play() }
        }
    }

    private func jumped() {
        guard !seeking, let player else { return }
        let target = player.currentTime().seconds
        guard target.isFinite, abs(target - playback.position) > 1.5 else { return }
        Diagnostics.shared.record(.info, "mpv", "stand-in seek to=\(Int(target)) from=\(Int(playback.position))")
        awaited = (target, Date())
        playback.seek(to: target)
    }

    private func follow() {
        guard let player, player.currentItem === item, playback.started else { return }
        if let awaited {
            // Until mpv has reached a seek the viewer made, the stand-in stays where it was sent.
            if abs(playback.position - awaited.seconds) > 1.5, Date().timeIntervalSince(awaited.since) < 10 { return }
            self.awaited = nil
        }
        let holds = playback.paused || playback.buffering
        let rate: Float = holds ? 0 : max(0.1, player.defaultRate)
        if player.rate != rate {
            steering = true
            player.rate = rate
            steering = false
        }
        let drift = player.currentTime().seconds - playback.position
        if !seeking, !drift.isFinite || abs(drift) > (holds ? 0.3 : 0.75) { seek(to: playback.position) }
    }

    private func seek(to seconds: Double) {
        guard let player, seconds.isFinite else { return }
        seeking = true
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in self?.seeking = false }
        }
    }
}
#endif

/// The Audio picker of the options menus while mpv plays: the file's tracks, named as the AVPlayer menus name them.
struct MPVAudioPicker: View {
    let session: PlaybackSession
    let playback: MPVPlayback

    var body: some View {
        let tracks = playback.audioTracks, names = MPVTrack.names(tracks)
        Picker(L10n.text("Audio"), selection: Binding(get: { playback.selectedAudio }, set: { if let id = $0 { session.chooseMPVAudio(id) } })) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in Text(names[index]).tag(Optional(track.id)) }
        }
        .pickerStyle(.inline)
    }
}

/// The player's Player Engine menu (Automatic, AVPlayer, mpv, AetherEngine where it runs) on iPhone, iPad and Mac; Apple TV has the same in its
/// transport bar's More menu. Where AetherEngine can't run, a saved AetherEngine choice shows (and plays) as mpv.
struct PlayerEngineMenu: View {
    let session: PlaybackSession
    /// The choices alone, as a list on the player panel's page (`PlayerPanel`).
    var inline = false
    @State private var engine = PlayerEngine.chosen

    var body: some View {
        if inline {
            picker
        } else {
            Menu { picker } label: { Label(L10n.text("Player Engine"), menuIcon: "cpu") }
        }
    }

    private var picker: some View {
        Picker(L10n.text("Player Engine"), selection: Binding(get: { engine }, set: { engine = $0; session.switchEngine(to: $0) })) {
            ForEach(PlayerEngine.offered, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
    }
}
