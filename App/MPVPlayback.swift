import AVFoundation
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
@MainActor @Observable
final class MPVPlayback {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var paused = false
    /// Waiting for data (`paused-for-cache`), or for the first frame.
    private(set) var buffering = true
    /// The first frame is on its way to the screen.
    private(set) var started = false
    /// The decoder and colours, for the info panel: "videotoolbox · bt.2020 pq".
    private(set) var summary = ""
    /// The file's tracks (`track-list`), with mpv's current picks marked `selected`.
    private(set) var tracks: [MPVTrack] = []
    var audioTracks: [MPVTrack] { tracks.filter { $0.kind == .audio } }
    var subtitleTracks: [MPVTrack] { tracks.filter { $0.kind == .sub } }
    var selectedAudio: Int? { audioTracks.first(where: \.selected)?.id }
    var selectedSubtitle: Int? { subtitleTracks.first(where: \.selected)?.id }
    /// Called once, when the file's tracks are first known: the session puts back the remembered picks.
    @ObservationIgnored var onTracks: (() -> Void)?
    /// The clock subtitles the app draws itself follow (a file added beside the video): called twenty times a
    /// second with the position while set, as AVPlayer's periodic observer does.
    @ObservationIgnored var subtitleClock: ((Double) -> Void)?
    @ObservationIgnored var onFirstFrame: (() -> Void)?
    @ObservationIgnored var onEnd: (() -> Void)?
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored private var player: MPVPlayer?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private let opened = Date()
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var seekStarted: Date?

    /// Whether files the repackager would convert to SDR play in mpv. `-qaEngine av` keeps them on AVPlayer, to compare.
    static var enabled: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "qaEngine") == "av" { return false }
        #endif
        return true
    }

    /// `-qaEngine mpv`: every file the repackager opens plays in mpv, whatever its picture, for QA.
    static var forced: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "qaEngine") == "mpv"
        #else
        false
        #endif
    }

    /// Starts playing `source` (closed by the player when it stops) from `start` seconds.
    func start(_ source: RemuxSource, name: String, start: Double?, speed: Float, volume: Float, muted: Bool) throws {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        let player = MPVPlayer(layer: layer)
        player.onEvent = { [weak self] event in Task { @MainActor in self?.handle(event) } }
        do { try player.start(logLevel: MPVPlayer.traces ? "v" : "info") } catch {
            Task { await source.close() }
            throw error
        }
        self.player = player
        player.setProperty("speed", String(speed))
        player.setProperty("volume", String(Int((volume * 100).rounded())))
        player.setProperty("mute", muted ? "yes" : "no")
        for flag in ["pause", "paused-for-cache", "eof-reached"] { player.observe(flag, flag: true) }
        player.observe("duration")
        player.observeText("track-list")
        Diagnostics.shared.record(.info, "mpv", "load api=\(MPVPlayer.clientAPI) start=\(Int(start ?? 0))s length=\(source.length)")
        player.load(source, name: name, start: start)
        // The position, four times a second: observing `time-pos` would wake every view on each frame.
        clock = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Twenty times a second while subtitles follow it; the views' position only every quarter second.
                let fast = self.subtitleClock != nil
                ticks += 1
                // Not before the first frame: a read waits for mpv's core, which may be waiting for the main thread.
                if self.started, let time = self.player?.double("time-pos"), time.isFinite {
                    if !fast || ticks % 5 == 0 { self.position = max(0, time) }
                    self.subtitleClock?(max(0, time))
                }
                if MPVPlayer.traces, ticks % (fast ? 100 : 20) == 0 { Diagnostics.shared.record(.debug, "mpv", "clock at=\(Int(self.position)) buffering=\(self.buffering)") }
                try? await Task.sleep(for: .milliseconds(fast ? 50 : 250))
            }
        }
    }

    func stop() {
        clock?.cancel(); clock = nil
        guard let player else { return }
        Diagnostics.shared.record(.info, "mpv", "stop at=\(Int(position))s dropped=\(started ? player.int("frame-drop-count") ?? -1 : -1)")
        player.stop()
        self.player = nil
        onFirstFrame = nil; onEnd = nil; onFailure = nil; onTracks = nil; subtitleClock = nil
    }

    var isPlaying: Bool { player != nil && !paused }

    func play() { player?.paused = false; paused = false }
    func pause() { player?.paused = true; paused = true }
    func toggle() { paused ? play() : pause() }

    func seek(to seconds: Double) {
        guard let player else { return }
        let target = duration > 0 ? min(max(0, seconds), duration) : max(0, seconds)
        seekStarted = Date()
        position = target
        ended = false
        player.seek(target, relative: false)
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func setSpeed(_ speed: Float) { player?.setProperty("speed", String(speed)) }
    func setVolume(_ volume: Float) { player?.setProperty("volume", String(Int((volume * 100).rounded()))) }
    func setMuted(_ muted: Bool) { player?.setProperty("mute", muted ? "yes" : "no") }

    func selectAudio(_ id: Int) { player?.setProperty("aid", String(id)) }
    /// nil turns the file's subtitles off.
    func selectSubtitle(_ id: Int?) { player?.setProperty("sid", id.map(String.init) ?? "no") }
    /// Seconds the file's subtitles wait (`SubtitleDelay`); negative shows them early.
    func setSubtitleDelay(_ seconds: Double) { player?.setProperty("sub-delay", String(seconds)) }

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
            tracks = list
            if first {
                let described = list.filter { $0.kind != .video }.map { "\($0.kind.rawValue)\($0.id)=\($0.lang ?? "-"):\($0.codec ?? "-")\($0.selected ? "*" : "")" }
                Diagnostics.shared.record(.info, "mpv", "tracks \(described.joined(separator: " "))")
                onTracks?()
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

    private static func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }
}

/// The picture of an `MPVPlayback`.
struct MPVSurface: View {
    let playback: MPVPlayback
    var body: some View { MPVLayerHost(layer: playback.layer) }
}

#if canImport(UIKit)
final class MPVLayerView: UIView {
    let displayLayer: AVSampleBufferDisplayLayer
    init(layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        super.init(frame: .zero)
        backgroundColor = .black
        self.layer.addSublayer(layer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

struct MPVLayerHost: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeUIView(context: Context) -> MPVLayerView { MPVLayerView(layer: layer) }
    func updateUIView(_ view: MPVLayerView, context: Context) {}
}
#else
final class MPVLayerView: NSView {
    let displayLayer: AVSampleBufferDisplayLayer
    init(layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        super.init(frame: .zero)
        wantsLayer = true
        self.layer?.backgroundColor = .black
        self.layer?.addSublayer(layer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

struct MPVLayerHost: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeNSView(context: Context) -> MPVLayerView { MPVLayerView(layer: layer) }
    func updateNSView(_ view: MPVLayerView, context: Context) {}
}
#endif

#if os(tvOS)
/// The Apple TV player while mpv plays the file: its picture, and a glass transport bar of the app's own (phase 3 of
/// `Docs/mpv-player-plan.md` grows it into the full one). Play/Pause plays or pauses; left and right go back or ahead
/// 10 seconds, held down they keep going; up, down and a click show the bar; Back hides it, then closes.
struct TVMPVPlayerView: View {
    let session: PlaybackSession
    let playback: MPVPlayback
    let title: String
    let close: () -> Void
    @State private var barVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// The Subtitles and Audio panel, opened with a swipe down as in AVKit's player.
    @State private var tracksShown = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            screen
            if tracksShown {
                TVMPVTrackPanel(session: session, playback: playback)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .onExitCommand { closeTracks() }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: tracksShown)
    }

    private var screen: some View {
        ZStack(alignment: .bottom) {
            Color.black
            MPVSurface(playback: playback)
            // Lines the app draws itself: a subtitle file beside the video or added now. mpv draws the file's own.
            SubtitleOverlay(cues: session.subtitles)
            if session.buffering && session.showsPicture {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if barVisible && !tracksShown && session.showsPicture {
                bar.transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: barVisible)
        .focusable(!tracksShown)
        .focused($focused)
        .onAppear {
            focused = true; showBar()
            #if DEBUG
            // `-qaMPVTracksPanel 1`: opens the Subtitles and Audio panel once the tracks are known, for screenshots.
            if UserDefaults.standard.bool(forKey: "qaMPVTracksPanel") {
                Task {
                    for _ in 0..<40 where playback.tracks.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
                    try? await Task.sleep(for: .seconds(3))
                    hideTask?.cancel(); barVisible = false; focused = false; tracksShown = true
                }
            }
            #endif
        }
        .onDisappear { hideTask?.cancel() }
        .onPlayPauseCommand { session.togglePlayback(); showBar() }
        .onMoveCommand { direction in
            switch direction {
            case .left: session.skip(-10)
            case .right: session.skip(10)
            case .down:
                guard !playback.subtitleTracks.isEmpty || playback.audioTracks.count > 1 else { break }
                hideTask?.cancel(); barVisible = false; focused = false; tracksShown = true
                return
            default: break
            }
            showBar()
        }
        .onTapGesture { if barVisible { session.togglePlayback() }; showBar() }
        .onExitCommand {
            if barVisible, !playback.paused { hideTask?.cancel(); barVisible = false } else { close() }
        }
        .accessibilityIdentifier("player.mpv")
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 24)
                if !playback.subtitleTracks.isEmpty || playback.audioTracks.count > 1 {
                    Label(L10n.text("Subtitles and Audio"), systemImage: "chevron.down")
                        .font(.callout).foregroundStyle(.secondary).fixedSize()
                }
            }
            HStack(spacing: 24) {
                Image(systemName: playback.paused ? "play.fill" : "pause.fill").font(.title3).frame(width: 36)
                GeometryReader { proxy in
                    let fraction = session.duration > 0 ? min(1, max(0, session.position / session.duration)) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 10)
                Text(Self.clock(session.position) + " / " + Self.clock(session.duration))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 40).padding(.vertical, 28)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 80).padding(.bottom, 60)
        .allowsHitTesting(false)
    }

    private func closeTracks() {
        tracksShown = false
        focused = true
        showBar()
    }

    private func showBar() {
        barVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !playback.paused else { return }
            barVisible = false
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// The file's subtitle and audio tracks while mpv plays on Apple TV, side by side on one glass panel; Back closes it.
private struct TVMPVTrackPanel: View {
    let session: PlaybackSession
    let playback: MPVPlayback
    /// The row with focus: "sub:<id>", "sub:off" or "audio:<id>". It starts on the subtitle playing.
    @FocusState private var focus: String?

    var body: some View {
        HStack(alignment: .top, spacing: 48) {
            if !playback.subtitleTracks.isEmpty {
                let tracks = playback.subtitleTracks, names = MPVTrack.names(tracks)
                let selected = session.externalSubtitles.selected == nil ? playback.selectedSubtitle : -1
                column(L10n.text("Subtitles"), kind: "sub", rows: [(Int?.none, L10n.text("Off"))] + tracks.indices.map { (Optional(tracks[$0].id), names[$0]) },
                       selected: selected) { session.chooseMPVSubtitle($0) }
            }
            if playback.audioTracks.count > 1 {
                let tracks = playback.audioTracks, names = MPVTrack.names(tracks)
                column(L10n.text("Audio"), kind: "audio", rows: tracks.indices.map { (Optional(tracks[$0].id), names[$0]) },
                       selected: playback.selectedAudio) { if let id = $0 { session.chooseMPVAudio(id) } }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 80).padding(.bottom, 60)
        .focusSection()
        .accessibilityIdentifier("player.mpv.tracks")
        .onAppear {
            focus = playback.subtitleTracks.isEmpty ? playback.selectedAudio.map { "audio:\($0)" }
                : session.externalSubtitles.selected == nil ? "sub:" + (playback.selectedSubtitle.map(String.init) ?? "off") : "sub:off"
        }
    }

    private func column(_ title: String, kind: String, rows: [(id: Int?, name: String)], selected: Int?, choose: @escaping (Int?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(.secondary).padding(.leading, 40)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        Button { choose(row.id) } label: {
                            HStack(spacing: 16) {
                                Image(systemName: "checkmark").opacity(row.id == selected ? 1 : 0)
                                Text(row.name).lineLimit(1)
                            }
                        }
                        .glassRow()
                        .focused($focus, equals: "\(kind):" + (row.id.map(String.init) ?? "off"))
                    }
                }
                .glassRowInsets()
            }
            // As tall as its rows, up to about eight of them; longer lists scroll.
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .focusSection()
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
