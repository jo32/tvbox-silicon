import SwiftUI
import TVCore
import CryptoKit
@preconcurrency import AVFoundation

// MARK: The Holidays page's hero
// As Discover's: the page opens on a picture as wide as the screen, running under the bars, that fades into the page at
// its foot and drifts up and away as the page scrolls. Its pictures are the holiday's clips of the app's mascot (the
// feed's `heroes`), played muted, each looping until it comes round and the next one takes over. A swipe, the page dots,
// the Mac's arrows or the remote move between them, and the speaker button turns the sound on. Until a clip is on the
// device, and for a holiday without clips, the hero is the holiday's living scene (FestivalAtmosphere.swift).

/// The holiday's clips and pictures, downloaded once into Caches and read from there: a looping clip streamed from the
/// site would be fetched again on every loop.
actor FestivalAssetCache {
    static let shared = FestivalAssetCache()
    private var pending: [URL: Task<URL?, Never>] = [:]

    func file(for url: URL) async -> URL? {
        if url.isFileURL { return url }
        let folder = URL.cachesDirectory.appending(path: "FestivalAssets", directoryHint: .isDirectory)
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let target = folder.appending(path: digest + "." + (url.pathExtension.isEmpty ? "mp4" : url.pathExtension))
        if FileManager.default.fileExists(atPath: target.path) { return target }
        if let task = pending[url] { return await task.value }
        let task = Task<URL?, Never> {
            do {
                // The feed names these addresses: a stalled or endless answer must not hold the
                // hero (or fill Caches) forever. Clips and pictures are far under the cap.
                var request = URLRequest(url: url)
                request.timeoutInterval = 30
                let (download, response) = try await URLSession.shared.download(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                let limit: Int64 = 128 * 1024 * 1024
                let size = (try? FileManager.default.attributesOfItem(atPath: download.path)[.size] as? NSNumber)?.int64Value
                guard response.expectedContentLength <= limit, let size, size <= limit else {
                    try? FileManager.default.removeItem(at: download)
                    return nil
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: download, to: target)
                return target
            } catch {
                return nil
            }
        }
        pending[url] = task
        let file = await task.value
        pending[url] = nil
        return file
    }
}

/// A player for the holiday's clips (the hero's, the background's, the overlay's): one clip at a time, looping, muted
/// until the viewer turns the sound on.
@MainActor @Observable final class FestivalClipPlayer {
    let player = AVQueuePlayer()
    /// The clip is playing, so its picture can replace the scene.
    private(set) var ready = false
    private(set) var muted = true
    /// Called each time the clip comes round to its start.
    @ObservationIgnored var looped: () -> Void = {}
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var loops: NSKeyValueObservation?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var active = false

    init() {
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func load(_ remote: URL?) async {
        guard remote != url else { return }
        stop()
        url = remote
        guard let remote, let file = await FestivalAssetCache.shared.file(for: remote), !Task.isCancelled, url == remote else { return }
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        self.looper = looper
        loops = looper.observe(\.loopCount, options: [.new]) { [weak self] looper, _ in
            let count = looper.loopCount
            Task { @MainActor [weak self] in if count > 0 { self?.looped() } }
        }
        status = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor [weak self] in if playing, let self, !self.ready { self.ready = true } }
        }
        if active { play() }
    }

    /// Plays while the hero is on screen and the page is near its top; paused otherwise.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active { play() } else { player.pause() }
    }

    func toggleSound() {
        muted.toggle()
        #if os(iOS)
        // A muted clip mixes with other apps' audio (MutedPreviewAudio); one with its sound on plays as the app's videos do.
        if !muted { try? SilentSwitch.session(movie: true).apply() }
        #endif
        player.isMuted = muted
    }

    private func play() {
        guard looper != nil else { return }
        if muted { MutedPreviewAudio.prepare() }
        player.play()
    }

    func stop() {
        ready = false
        url = nil
        player.pause()
        loops = nil
        status = nil
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}

/// The page's scroll, for the hero alone: the page itself doesn't read it, so scrolling doesn't evaluate the page again.
@MainActor @Observable final class FestivalScroll {
    var y: CGFloat = 0
}

/// The hero's picture: the scene, and over it the clip once it plays, fading into the page at the foot.
struct FestivalHeroBackdrop: View {
    let festival: FestivalFeed.Festival
    let hero: FestivalFeed.Hero?
    let player: FestivalClipPlayer
    let motion: FestivalMotion
    let scroll: FestivalScroll
    let size: CGSize
    /// The page is on screen and the app in front.
    let active: Bool
    let animates: Bool
    /// Draws the style's scene until a clip plays: false when the feed gives the page a background of its own.
    var scenery = true

    var body: some View {
        let y = max(0, scroll.y)
        let playing = active && y < size.height * 0.35
        ZStack {
            if scenery, hero == nil || !player.ready {
                FestivalHeroScene(style: festival.style, motion: motion, size: size, animates: animates && y < size.height)
            }
            if hero != nil {
                FestivalVideoLayer(player: player.player)
                    .opacity(player.ready ? 1 : 0)
                    .animation(.easeOut(duration: 0.5), value: player.ready)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55), .init(color: .black.opacity(0.85), location: 0.7),
                                   .init(color: .black.opacity(0.35), location: 0.87), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .offset(y: -y * 0.6)
        .opacity(max(0, 1 - y / max(size.height, 1)))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: playing, initial: true) { _, playing in player.setActive(playing) }
    }
}

/// The holiday's scene as wide as the hero: its sky, its trimmings along the top and four ornaments across it.
private struct FestivalHeroScene: View {
    let style: FestivalFeed.Style
    let motion: FestivalMotion
    let size: CGSize
    let animates: Bool

    var body: some View {
        // Ornaments the size a card's would be on a phone, a little bigger on wider screens.
        let unit = min(2.4, max(1, size.width / 300))
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animates)) { timeline in
            let _ = motion.step(to: timeline.date)
            FestivalScenery(style: style, frame: motion.frame, ornaments: 4, room: size.width * 0.92, unit: unit)
        }
    }
}

/// What the hero shows over its picture: the clip's title (or the holiday's greeting) in metal, its line, the page dots,
/// and the sound button while a clip plays. Swipes and the remote move between clips; a tap on the scene blows a gust.
struct FestivalHeroPager: View {
    let festival: FestivalFeed.Festival
    let heroes: [FestivalFeed.Hero]
    @Binding var selection: Int
    let player: FestivalClipPlayer
    let motion: FestivalMotion
    #if os(macOS)
    @State private var hovering = false
    #endif

    #if os(tvOS)
    private let titleSize: CGFloat = 76, subtitleSize: CGFloat = 30
    #else
    private let titleSize: CGFloat = 40, subtitleSize: CGFloat = 15
    #endif

    private var hero: FestivalFeed.Hero? { heroes.indices.contains(selection) ? heroes[selection] : nil }

    var body: some View {
        #if os(tvOS)
        Button { act() } label: { content }
            .buttonStyle(FestivalHeroButtonStyle())
            .onMoveCommand { direction in
                switch direction {
                case .left: move(by: -1)
                case .right: move(by: 1)
                default: break
                }
            }
            .accessibilityIdentifier("festival.hero")
        #else
        content
            .contentShape(Rectangle())
            .onTapGesture { act() }
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.5, abs(value.translation.width) > 50 else { return }
                move(by: value.translation.width < 0 ? 1 : -1)
            })
            #if os(macOS)
            .overlay {
                if heroes.count > 1 {
                    HStack {
                        arrow("chevron.left", label: L10n.text("Previous"), by: -1)
                        Spacer()
                        arrow("chevron.right", label: L10n.text("Next"), by: 1)
                    }
                    .padding(.horizontal, 20).opacity(hovering ? 1 : 0).animation(.easeOut(duration: 0.2), value: hovering)
                }
            }
            .onHover { hovering = $0 }
            #endif
            // Swiping is the only way between clips here (the dots are hidden from VoiceOver,
            // and the Mac's arrows show on hover), so the same move is offered as actions.
            // The sound button inside stays its own element.
            .accessibilityElement(children: .contain)
            .accessibilityActions {
                if heroes.count > 1 {
                    Button(L10n.text("Previous")) { move(by: -1) }
                    Button(L10n.text("Next")) { move(by: 1) }
                }
            }
            .accessibilityIdentifier("festival.hero")
        #endif
    }

    private var content: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                FestivalTitle(festival: festival, text: hero?.title?.text(), size: titleSize, light: 0.32)
                if let subtitle = (hero?.subtitle ?? festival.subtitle)?.text(), !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: subtitleSize, weight: .medium))
                        .foregroundStyle(Color(festival: festival.colors?.secondaryText) ?? .white.opacity(0.9))
                        .multilineTextAlignment(.center).lineLimit(2)
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                }
            }
            .id(selection)
            .transition(.opacity)
            if heroes.count > 1 { dots }
        }
        .padding(.horizontal, 30).padding(.bottom, 34)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if hero != nil, player.ready { sound }
        }
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(heroes.indices, id: \.self) { index in
                Capsule().fill(.white.opacity(index == selection ? 1 : 0.35))
                    .frame(width: index == selection ? 18 : 7, height: 7)
                    #if !os(tvOS)
                    .frame(height: 24).contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.35)) { selection = index } }
                    #endif
            }
        }
        .animation(.easeInOut(duration: 0.25), value: selection)
        .accessibilityHidden(true)
    }

    private var sound: some View {
        #if os(tvOS)
        // The remote's select turns it on and off; this shows which.
        Image(systemName: player.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 26)).frame(width: 64, height: 64).glassSurface(.regular, in: Circle())
            .padding(.trailing, DiscoverLayout.gutter).padding(.bottom, 30)
        #else
        Button { player.toggleSound() } label: {
            Image(systemName: player.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 15, weight: .semibold)).frame(width: 38, height: 38).glassSurface(.regular, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, DiscoverLayout.gutter).padding(.bottom, 30)
        .accessibilityLabel(player.muted ? L10n.text("Unmute") : L10n.text("Mute"))
        .accessibilityIdentifier("festival.hero.sound")
        #endif
    }

    #if os(macOS)
    private func arrow(_ symbol: String, label: String, by step: Int) -> some View {
        Button { move(by: step) } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                .glassSurface(.regular, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
    #endif

    /// A tap or the remote's select: the sound of a clip on and off; over the scene, a gust through the snow.
    private func act() {
        if hero != nil, player.ready { player.toggleSound() } else { motion.gust(Bool.random() ? 0.9 : -0.9) }
    }

    private func move(by step: Int) {
        guard heroes.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.35)) { selection = (selection + step + heroes.count) % heroes.count }
    }
}

#if os(tvOS)
/// The hero takes focus without a platter: the clip stays as it is, and the sound sign shows the focus.
private struct FestivalHeroButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}
#endif

#if os(macOS)
/// A clip's picture, transparent where the clip is (HEVC with alpha).
struct FestivalVideoLayer: NSViewRepresentable {
    let player: AVPlayer
    final class Host: NSView {
        let video = AVPlayerLayer()
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            video.videoGravity = .resizeAspectFill
            layer?.addSublayer(video)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Host { let view = Host(); view.video.player = player; return view }
    func updateNSView(_ view: Host, context: Context) { view.video.player = player }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.video.player = nil }
}
#else
/// A clip's picture, transparent where the clip is (HEVC with alpha).
struct FestivalVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.video.videoGravity = .resizeAspectFill
        view.video.player = player
        return view
    }
    func updateUIView(_ view: Host, context: Context) { view.video.player = player }
    static func dismantleUIView(_ view: Host, coordinator: ()) { view.video.player = nil }
}
#endif
