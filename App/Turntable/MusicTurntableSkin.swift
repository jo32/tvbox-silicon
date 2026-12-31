#if os(macOS) || os(iOS) || os(tvOS)
import SceneKit
import SwiftUI
import TVCore
#if os(iOS)
import AVKit
#endif

/// The Turntable player style: a record player in 3D (TurntableStage) with the queue beside it as a shelf of record sleeves.
/// Scroll or swipe the shelf, click or tap a sleeve to bring it to the front, and again to play it: its record leaves the
/// sleeve for the platter, and the one there goes back to its own sleeve first. Clicking the deck plays or pauses.
/// The song, its place and the transport sit in one glass panel below, as in the other styles.
@MainActor @Observable final class TurntableDirector {
    /// The stage, built away from the main thread once the player opens (on the main thread it took ~75 ms on an M5, in the
    /// middle of the zoom that opens the player), and gone with the player. Nil until then, or if the model can't be read.
    private(set) var stage: TurntableStage?
    /// The model couldn't be read.
    private(set) var failed = false
    /// Whether the stage moves: the view draws while it does, and stops while it's still (TurntableStage.Pace).
    private(set) var pace = TurntableStage.Pace.moving
    /// The shelf: beside the deck on a wide view, under it on a tall one. Out until put away with the Records button.
    var browsing = true { didSet { if browsing { lyrics = false }; savePanel() } }
    /// The lyrics, in the shelf's place: one or the other.
    var lyrics = false { didSet { if lyrics { browsing = false }; savePanel() } }
    /// The record in front of the shelf.
    private(set) var focused = 0
    @ObservationIgnored private var tracks: [MusicTrack] = []
    @ObservationIgnored private var requested: Set<String> = []
    /// The deck being built, while it is.
    @ObservationIgnored private var loading: TurntableDeck?
    /// The other deck, built and ready to draw, waiting for the viewer to pick it.
    @ObservationIgnored private var spare: TurntableStage?
    @ObservationIgnored private var building: (deck: TurntableDeck, task: Task<TurntableStage?, Never>)?
    @ObservationIgnored private var standingBy: Task<Void, Never>?
    /// Has the view that draws the stage get another stage ready to draw (shaders, meshes, textures), off the main
    /// thread: shown cold, a new deck's first frame held everything up. Set by the scene view.
    @ObservationIgnored var warm: ((TurntableStage) async -> Void)?
    /// Whether the panel beside the deck (records, lyrics, or neither) is the viewer's saved choice. The phone and
    /// Mac player remember it, so minimizing and reopening does not bring the shelf back (#5123); Apple TV's panel
    /// follows its transport bar instead.
    @ObservationIgnored private let remembersPanel: Bool
    private static let panelKey = "music.turntable.panel"

    /// Nothing is built here: SwiftUI makes a new director each time the player's page is read again (it keeps only the first),
    /// so the work waits for `load`. Only the saved panel is read.
    init(remembersPanel: Bool = false) {
        self.remembersPanel = remembersPanel
        guard remembersPanel else { return }
        switch UserDefaults.standard.string(forKey: Self.panelKey) {
        case "deck": browsing = false
        case "lyrics": browsing = false; lyrics = true
        default: break
        }
    }
    private func savePanel() {
        guard remembersPanel else { return }
        UserDefaults.standard.set(lyrics ? "lyrics" : browsing ? "records" : "deck", forKey: Self.panelKey)
    }
    /// Reads the models and builds the stage with a deck on another thread: when the player opens, and when the viewer
    /// picks the other deck, which then takes the first one's place with the same records on the shelf.
    func load(_ deck: TurntableDeck) async {
        // Back to the deck on the stage while the other is still being made ready: that one is dropped.
        if stage?.kind == deck { loading = nil; return }
        guard loading != deck, !failed else { return }
        loading = deck
        var built = spare?.kind == deck ? spare : nil
        if built == nil {
            built = await build(deck).value
            // The viewer picked again meanwhile: that load has the last word.
            guard loading == deck else { return }
            // A deck that can't be read leaves the one on the stage where it is.
            guard let built else { loading = nil; failed = stage == nil; return }
            if stage != nil {
                await warm?(built)
                guard loading == deck else { return }
            }
        }
        guard let built else { return }
        loading = nil
        spare = nil
        built.onPace = { [weak self] pace in self?.pace = pace }
        if let old = stage {
            built.take(from: old)
            // A cover still on its way goes to the old stage: it's asked for again.
            requested = built.coverIDs
        }
        pace = .moving
        stage = built
        standBy()
    }

    /// One build of a deck at a time: a pick during the stand-by build waits for that one.
    private func build(_ deck: TurntableDeck) -> Task<TurntableStage?, Never> {
        if let building, building.deck == deck { return building.task }
        #if os(iOS)
        var light = true
        #else
        var light = false
        #endif
        #if DEBUG
        // `-qaTurntableFull 1` draws with every pass, as the Mac does, to compare.
        if UserDefaults.standard.bool(forKey: "qaTurntableFull") { light = false }
        #endif
        let task = Task.detached(priority: .userInitiated) { () -> TurntableStage? in
            func model(_ name: String) -> GLBModel? {
                Bundle.main.url(forResource: name, withExtension: "glb").flatMap { try? Data(contentsOf: $0) }.flatMap { try? GLBModel(data: $0) }
            }
            // turntable.glb always: the record and the sleeves are its own, whichever deck they go to.
            guard let base = model("turntable") else { return nil }
            guard let resource = deck.resource else { return TurntableStage(model: base, deck: deck, light: light) }
            return model(resource).map { TurntableStage(model: base, deck: deck, body: $0, light: light) }
        }
        building = (deck, task)
        Task { _ = await task.value; if building?.task == task { building = nil } }
        return task
    }

    /// Builds the other deck and has it made ready to draw a moment after one is on the stage, so that picking it in
    /// the menu changes the deck at once: built on the pick, it came a second or two after the tap.
    private func standBy() {
        standingBy?.cancel()
        standingBy = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, let shown = self.stage?.kind,
                  let other = TurntableDeck.allCases.first(where: { $0 != shown }), self.loading == nil else { return }
            guard let built = await self.build(other).value, !Task.isCancelled, self.stage?.kind == shown else { return }
            // A pick while it was being built took it for itself.
            guard self.loading == nil else { return }
            await self.warm?(built)
            guard !Task.isCancelled, self.stage?.kind == shown, self.loading == nil else { return }
            self.spare = built
        }
    }

    /// The record's id in the shelf: a song can be in the queue twice.
    static func id(_ offset: Int, _ track: MusicTrack) -> String { "\(offset):\(track.id)" }

    func sync(_ music: MusicPlaybackSession, size: CGSize, top: CGFloat, bottom: CGFloat, rotation: TurntableRotation) {
        guard let stage, size.width > 0, size.height > 0 else { return }
        var inputs = stage.inputs
        let queue = music.queue?.tracks ?? []
        if queue != tracks {
            tracks = queue
            inputs.records = queue.enumerated().map {
                TurntableRecord(id: Self.id($0.offset, $0.element), title: $0.element.title, artist: $0.element.artistLine)
            }
        }
        inputs.current = music.queue?.index
        inputs.playing = music.isPlaying
        inputs.rotation = rotation
        inputs.progress = MusicSkinParts.fraction(music)
        inputs.browsing = browsing
        inputs.aside = lyrics
        inputs.aspect = size.width / size.height
        inputs.height = size.height
        inputs.top = top / size.height
        inputs.bottom = bottom / size.height
        stage.inputs = inputs
        focused = stage.focused
        loadCovers(around: [focused, music.queue?.index ?? 0])
    }

    /// Covers for the sleeves near the front and near the song playing, each once; those far from both are let go (a long
    /// queue scrolled through kept every cover it passed, 1.4 MB each).
    private func loadCovers(around places: [Int]) {
        guard let stage else { return }
        for id in requested {
            guard let index = Int(id.prefix { $0 != ":" }), !places.contains(where: { abs($0 - index) <= 12 }) else { continue }
            requested.remove(id)
            stage.dropCover(id)
        }
        #if os(iOS)
        // The front sleeve is about 130 points across on a phone: 400 pixels are plenty there.
        let pixels = UIDevice.current.userInterfaceIdiom == .phone ? 400 : 600
        #else
        let pixels = 600
        #endif
        for place in places {
            for index in max(0, place - 8)...max(0, min(tracks.count - 1, place + 8)) where tracks.indices.contains(index) {
                let track = tracks[index]
                let id = Self.id(index, track)
                guard let url = track.artwork, !requested.contains(id) else { continue }
                requested.insert(id)
                Task {
                    if let image = await PosterPalette.image(MusicCovers.upscaled(url, side: pixels) ?? url, pixels: pixels),
                       requested.contains(id) {
                        stage.setCover(image, for: id)
                    }
                }
            }
        }
    }

    func scroll(by records: Double) {
        stage?.drag(by: records)
        focused = stage?.focused ?? focused
    }

    func endScroll(velocity: Double) {
        stage?.endDrag(velocity: velocity)
        focused = stage?.focused ?? focused
    }

    func focus(_ index: Int) {
        guard tracks.indices.contains(index) else { return }
        stage?.focus(index)
        focused = index
    }

    /// A click or tap: a sleeve at the side comes to the front; the one in front plays (or, playing, pauses); the deck plays
    /// or pauses.
    func tap(_ target: TurntableStage.Target?, music: MusicPlaybackSession, wide: Bool) {
        switch target {
        case .sleeve(let index):
            if index != focused {
                focus(index)
            } else {
                play(index, music: music, wide: wide)
            }
        case .deck:
            if music.track != nil { music.toggle() }
        case nil:
            break
        }
    }

    func play(_ index: Int, music: MusicPlaybackSession, wide: Bool) {
        if index == music.queue?.index {
            music.toggle()
        } else {
            music.jump(to: index)
        }
    }

    func record(_ index: Int) -> MusicTrack? { tracks.indices.contains(index) ? tracks[index] : nil }
    var count: Int { tracks.count }
}

#if os(macOS) || os(iOS)
struct MusicTurntableNowPlaying<Menu: View>: View {
    @Environment(Store.self) private var store
    let menu: Menu
    /// Closes Now Playing; nil only in a Mac window. On iOS it is always passed: a swipe down can't
    /// close this style, sheet or not (#5124).
    var close: (() -> Void)? = nil
    @State private var director = TurntableDirector(remembersPanel: true)
    @State private var tint = Color(white: 0.24)
    @State private var topInset: CGFloat = 0
    @State private var bottomInset: CGFloat = 0
    @AppStorage("musicShowsTranslation") private var showsTranslation = true
    @StoredSetting(TurntableDeck.key) private var deck = TurntableDeck.standard
    @StoredSetting(TurntableRotation.key) private var rotation = TurntableRotation.standard
    #if os(iOS)
    /// Music Settings › Auto-Hide Controls in Lyrics (#8165, #10019): off unless switched on.
    @StoredSetting(MusicLyricsAutoHide.key) private var lyricsAutoHide = false
    /// With the lyrics open and the song playing, the title, controls and deck fade after a few seconds untouched,
    /// leaving the lines alone; a tap anywhere brings them back.
    @State private var lyricsAlone = false
    @State private var lyricsIdle: Task<Void, Never>?
    #endif

    /// The scene and its clocks run only while this skin is the one showing. Switching skins cross-fades the old
    /// one out with the player still presented, so `presentsPlayer` alone left the turntable's SceneKit stage and
    /// 60 fps clocks running through the fade; a clock still running can keep a removal transition from ever
    /// finishing, leaving the hidden skin over the window eating clicks (#5847, as Glass did before 569e5066).
    private var live: Bool { store.music.presentsPlayer && MusicSkinAccess.shared.showing == .turntable }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let size = proxy.size
            let wide = size.width > size.height
            // The scene fills the screen on a phone, under the status bar, the notch and the home bar: the stage, its
            // caption and the room the controls leave are all worked out on that whole screen, not the safe area.
            #if os(iOS)
            let insets = proxy.safeAreaInsets
            #else
            let insets = EdgeInsets()
            #endif
            let screen = CGSize(width: size.width + insets.leading + insets.trailing, height: size.height + insets.top + insets.bottom)
            // Upright lyrics with Auto-Hide on take the whole height, as Standard Now Playing does (#8165, #10019).
            #if os(iOS)
            let fullLyrics = lyricsAutoHide && !wide && director.lyrics
            let lyricsHidden = lyricsAlone
            #else
            let fullLyrics = false
            let lyricsHidden = false
            #endif
            ZStack {
                if let stage = director.stage {
                    TurntableScene(director: director, stage: stage, active: live && !lyricsHidden, browsing: director.browsing,
                                       recordsPerPoint: 1 / max(40, size.height * (wide ? 0.11 : 0.08)),
                                       scroll: { director.scroll(by: $0) },
                                       endScroll: { director.endScroll(velocity: $0) },
                                       tap: { director.tap($0, music: music, wide: wide) })
                        #if os(iOS)
                        .ignoresSafeArea()
                        #endif
                        .opacity(lyricsHidden ? 0 : 1)
                        .allowsHitTesting(!lyricsHidden)
                        .accessibilityHidden(true)
                } else if director.failed {
                    Text(L10n.text("The turntable couldn't be loaded.")).foregroundStyle(.secondary)
                }
                caption(screen: screen, insets: insets, wide: wide)
                if director.lyrics { lyricsPanel(size: size, wide: wide, fullLyrics: fullLyrics, tapSeeks: !lyricsHidden) }
                controls(music, wide: wide)
                    #if os(iOS)
                    .modifier(TurntableChromeFade(hidden: lyricsAlone))
                    #endif
            }
            .background { TurntableStageSync(director: director, size: screen, top: topInset, bottom: bottomInset) }
            #if os(iOS)
            // Any touch wakes the faded controls; the buttons under it still take theirs.
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded { wakeLyrics() })
            #endif
        }
        .foregroundStyle(.white)
        .tint(.white)
        .background { backdrop }
        .environment(\.colorScheme, .dark)
        .task(id: deck) { await director.load(deck) }
        .task(id: music.track?.artwork) {
            guard let url = music.track?.artwork, let color = await PosterPalette.average(url) else { return }
            withAnimation(.easeInOut(duration: 0.8)) { tint = color }
        }
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { director.focus(director.focused - 1); return .handled }
        .onKeyPress(.downArrow) { director.focus(director.focused + 1); return .handled }
        .onKeyPress(.return) { director.play(director.focused, music: music, wide: true); return .handled }
        .onKeyPress(.space) { music.toggle(); return .handled }
        .onKeyPress(.leftArrow) { director.stage?.orbit(yaw: -15, pitch: 0); return .handled }
        .onKeyPress(.rightArrow) { director.stage?.orbit(yaw: 15, pitch: 0); return .handled }
        #endif
        #if DEBUG
        .task { await qaScript(music) }
        #endif
        #if os(iOS)
        .onChange(of: director.lyrics) { _, _ in wakeLyrics() }
        .onChange(of: music.isPlaying) { _, _ in wakeLyrics() }
        // The lyrics themselves, not only their line count (#11177), as the standard player does.
        .onChange(of: music.lyrics) { _, _ in wakeLyrics() }
        .onChange(of: music.track?.id) { _, _ in wakeLyrics() }
        .onChange(of: lyricsAutoHide) { _, _ in wakeLyrics() }
        .onDisappear { lyricsIdle?.cancel() }
        #endif
    }

    /// The room: dark, lit from above in the colour of the cover.
    private var backdrop: some View {
        ZStack {
            Color(white: 0.04)
            TurntableDots(tint: tint, playing: store.music.isPlaying && live)
            RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.16), .clear], center: UnitPoint(x: 0.62, y: 0.32),
                           startRadius: 0, endRadius: 900)
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: The shelf's caption

    /// Under the sleeve in front: its song, and where it is in the queue; a hint to click it, or that it's playing.
    /// `screen`: the scene's whole size; `insets`: how far the safe area this is laid out in sits inside it.
    @ViewBuilder private func caption(screen: CGSize, insets: EdgeInsets, wide: Bool) -> some View {
        let index = director.focused
        if let track = director.record(index), let stage = director.stage {
            // Read every frame from the scene, so it slides and fades with the shelf.
            TurntableClock(director: director, active: live) {
                let place = stage.captionPoint()
                let width = min(screen.width * 0.4, max(120, place.width * screen.width))
                let playing = index == store.music.queue?.index
                VStack(spacing: 3) {
                    Text(track.displayTitle).font(.system(size: wide ? 15 : 14, weight: .semibold)).lineLimit(1)
                    Text(track.displayArtistLine).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    HStack(spacing: 5) {
                        if playing {
                            Image(systemName: store.music.isPlaying ? "waveform" : "pause.fill")
                                .symbolEffect(.variableColor.iterative, isActive: store.music.isPlaying)
                            Text(L10n.text("Now Playing"))
                        } else {
                            Text(L10n.text("%lld of %lld", index + 1, director.count))
                            Text("·")
                            #if os(macOS)
                            Text(L10n.text("Click to play"))
                            #else
                            Text(L10n.text("Tap to play"))
                            #endif
                        }
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5)).padding(.top, 2)
                }
                .multilineTextAlignment(.center)
                .frame(width: width)
                .contentShape(.rect)
                .onTapGesture { director.play(index, music: store.music, wide: wide) }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.text("Records"))
                .accessibilityValue("\(track.title), \(track.artistLine)")
                .accessibilityHint(L10n.text(playing ? "Now Playing" : "Tap to play"))
                .accessibilityAdjustableAction { direction in
                    director.focus(index + (direction == .increment ? 1 : -1))
                }
                .accessibilityAction { director.play(index, music: store.music, wide: wide) }
                // Centred on its point, in a frame the size of the view: never wider than the view, whatever it holds.
                .offset(x: place.x * screen.width - insets.leading - width / 2, y: place.y * screen.height - insets.top + 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(place.alpha)
                .allowsHitTesting(director.browsing)
            }
        }
    }

    // MARK: Controls

    @ViewBuilder private func controls(_ music: MusicPlaybackSession, wide: Bool) -> some View {
        #if os(macOS)
        VStack {
            Spacer()
            macPanel(music)
                .frame(maxWidth: 820)
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .measure($bottomInset, extra: 24)
        }
        .onAppear { topInset = 52 }
        #else
        VStack(spacing: 0) {
            phoneHeader(music, wide: wide).measure($topInset, extra: 0, includesSafeArea: true)
            Spacer(minLength: 0)
            // On its side the phone has little height: the Mac's one glass bar instead of the upright stack.
            if wide {
                phoneBar(music)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .measure($bottomInset, extra: 6, includesSafeArea: true)
            } else {
                phonePanel(music).measure($bottomInset, extra: 0, includesSafeArea: true)
            }
        }
        #endif
    }

    private func transport(_ music: MusicPlaybackSession, size: CGFloat, play: CGFloat) -> some View {
        HStack(spacing: size * 0.9) {
            Button { music.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: size)).frame(width: size * 1.6, height: size * 1.6).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(music.queue == nil)
            .help(L10n.text("Previous"))
            .accessibilityLabel(L10n.text("Previous"))
            MusicSkinPlayButton(diameter: play, fill: .white, ink: .black)
            Button { music.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: size)).frame(width: size * 1.6, height: size * 1.6).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!music.canAdvance)
            .help(L10n.text("Next"))
            .accessibilityLabel(L10n.text("Next"))
        }
    }

    /// The lyrics where the shelf stands: a column on the left of a wide view, beside the deck; over the whole of a tall one.
    /// The wide column stands on a dimmed ground of its own, as the tall one does: the deck behind it no longer
    /// runs through the lines (#5167).
    /// Upright, with Auto-Hide Controls in Lyrics on, the lines run the whole height and the title and controls float
    /// over them, then fade, as Standard Now Playing already does (#8165, #10019).
    @ViewBuilder private func lyricsPanel(size: CGSize, wide: Bool, fullLyrics: Bool, tapSeeks: Bool) -> some View {
        if wide {
            MusicNowPlayingLyrics(showsTranslation: showsTranslation, tapSeeks: tapSeeks)
                .frame(width: min(560, size.width * 0.4))
                .padding(.leading, max(28, size.width * 0.05))
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    LinearGradient(stops: [.init(color: .black.opacity(0.62), location: 0),
                                           .init(color: .black.opacity(0.62), location: 0.42),
                                           .init(color: .clear, location: 0.62)],
                                   startPoint: .leading, endPoint: .trailing)
                        .ignoresSafeArea()
                        // It covers the deck too, which is still tapped and dragged.
                        .allowsHitTesting(false)
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
        } else if fullLyrics {
            MusicNowPlayingLyrics(showsTranslation: showsTranslation, topRoom: topInset, tapSeeks: tapSeeks)
                .padding(.horizontal, 24)
                .mask { lyricsMask }
                .ignoresSafeArea(.container, edges: .vertical)
                .background { Color.black.opacity(0.62).ignoresSafeArea() }
                .transition(.opacity)
        } else {
            MusicNowPlayingLyrics(showsTranslation: showsTranslation, tapSeeks: tapSeeks)
                .padding(.horizontal, 24)
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
                .background { Color.black.opacity(0.62).ignoresSafeArea() }
                .transition(.opacity)
        }
    }

    /// Full-height lyrics fade out behind the title and controls while those show.
    private var lyricsMask: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0.8), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: topInset)
                Color.black
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.12)], startPoint: .top, endPoint: .bottom)
                    .frame(height: bottomInset)
            }
            #if os(iOS)
            Color.black.opacity(lyricsAlone ? 1 : 0)
            #endif
        }
    }

    #if os(iOS)
    /// Shows the controls again and, with the lyrics open and the song playing, fades them after three seconds
    /// untouched (#8165, #10019). Only with lines to read; never with VoiceOver, which reads the controls.
    private func wakeLyrics() {
        lyricsIdle?.cancel()
        if lyricsAlone { withAnimation(.smooth(duration: 0.3)) { lyricsAlone = false } }
        guard MusicLyricsAutoHide.canHide(enabled: lyricsAutoHide, lyricsOpen: director.lyrics, playing: store.music.isPlaying,
                                          hasLines: store.music.lyrics?.lines.isEmpty == false,
                                          voiceOver: UIAccessibility.isVoiceOverRunning) else { return }
        lyricsIdle = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, MusicLyricsAutoHide.canHide(enabled: lyricsAutoHide, lyricsOpen: director.lyrics,
                                                                playing: store.music.isPlaying,
                                                                hasLines: store.music.lyrics?.lines.isEmpty == false) else { return }
            withAnimation(.smooth(duration: 0.6)) { lyricsAlone = true }
        }
    }
    #endif

    private func lyricsButton(size: CGFloat) -> some View {
        Button { withAnimation(.smooth) { director.lyrics.toggle() } } label: {
            Image(systemName: director.lyrics ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: size, weight: .medium)).frame(width: size * 2, height: size * 2).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L10n.text("Lyrics"))
        .accessibilityLabel(L10n.text("Lyrics"))
        .accessibilityAddTraits(director.lyrics ? .isSelected : [])
    }

    private func recordsButton(size: CGFloat) -> some View {
        Button { withAnimation(.smooth) { director.browsing.toggle() } } label: {
            Image(systemName: director.browsing ? "square.stack.3d.down.forward.fill" : "square.stack.3d.down.forward")
                .font(.system(size: size, weight: .medium)).frame(width: size * 2, height: size * 2).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L10n.text(director.browsing ? "Hide Records" : "Show Records"))
        .accessibilityLabel(L10n.text(director.browsing ? "Hide Records" : "Show Records"))
    }

    /// Which record player stands on the stage: a menu of the decks, beside Lyrics and Records.
    private func deckButton(size: CGFloat) -> some View {
        // `Menu` here is the view's own parameter (the More menu's type).
        SwiftUI.Menu {
            Picker(L10n.text("Record Player"), selection: $deck) {
                ForEach(TurntableDeck.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Picker(L10n.text("Record Rotation Speed"), selection: $rotation) {
                ForEach(TurntableRotation.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            Image(systemName: "record.circle")
                .font(.system(size: size, weight: .medium)).frame(width: size * 2, height: size * 2).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(L10n.text("Record Player"))
        .accessibilityLabel(L10n.text("Record Player"))
        .accessibilityValue(deck.name)
        .accessibilityIdentifier("music.turntable.deck")
    }

    #if os(macOS)
    /// The song, the transport, the bar and the menu in one glass panel along the bottom.
    private func macPanel(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 3) {
                MusicTrackLink(.album, track: music.track) {
                    Text(music.track?.title ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                MusicBylineLinks(track: music.track)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(width: 190, alignment: .leading)
            transport(music, size: 17, play: 46)
            MusicScrubber().frame(maxWidth: .infinity).padding(.top, 14)
            MusicLikeCurrentButton(size: 15, frame: 30, off: .primary)
            // The Mac's toggle, as the other styles draw Shuffle (#5728).
            MusicMacButton(symbol: music.playOrder.symbol, label: music.playOrder.label, size: 15, on: music.playOrder != .inOrder, frame: 30) { music.cyclePlayOrder() }
            lyricsButton(size: 15)
            recordsButton(size: 15)
            deckButton(size: 15)
            menu.frame(width: 30, height: 30)
        }
        .padding(.horizontal, 22)
        .frame(height: 80)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
    #endif

    #if os(iOS)
    private func phoneHeader(_ music: MusicPlaybackSession, wide: Bool) -> some View {
        HStack(spacing: 12) {
            if let close {
                Button(action: close) {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                        .frame(width: 40, height: 40).glassSurface(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Close"))
            }
            Spacer()
            lyricsButton(size: 16).glassSurface(.regular, in: Circle())
            recordsButton(size: 16).glassSurface(.regular, in: Circle())
            deckButton(size: 16).frame(width: 40, height: 40).glassSurface(.regular, in: Circle())
            menu.frame(width: 40, height: 40).glassSurface(.regular, in: Circle())
        }
        .padding(.horizontal, wide ? 12 : 18)
        .padding(.top, wide ? 4 : 8)
    }

    /// The phone on its side: the song, the transport, the bar, repeat and AirPlay in one glass bar along the bottom.
    private func phoneBar(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                MusicTrackLink(.album, track: music.track) {
                    Text(music.track?.title ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                MusicBylineLinks(track: music.track)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(width: 150, alignment: .leading)
            .contentShape(.rect)
            .simultaneousGesture(trackSwipe(music))
            transport(music, size: 17, play: 44)
            MusicScrubber().frame(maxWidth: .infinity).padding(.top, 14)
            MusicLikeCurrentButton(size: 16, frame: 36, off: .white.opacity(0.55))
            shuffleButton(music)
            repeatButton(music)
            TurntableRoutePicker().frame(width: 32, height: 32)
        }
        .padding(.horizontal, 18)
        .frame(height: 68)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func repeatButton(_ music: MusicPlaybackSession) -> some View {
        Button { music.toggleListRepeat() } label: {
            Image(systemName: "repeat").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(music.activeListRepeat ? .white : .white.opacity(0.55))
                .frame(width: 36, height: 36).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!music.offersRepeat)
        .accessibilityLabel(L10n.text("Repeat"))
        .accessibilityValue(L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"))
    }

    private func shuffleButton(_ music: MusicPlaybackSession) -> some View {
        Button { music.cyclePlayOrder() } label: {
            Image(systemName: music.playOrder.symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(music.playOrder != .inOrder ? .white : .white.opacity(0.55))
                .frame(width: 36, height: 36).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Play Order"))
        .accessibilityValue(music.playOrder.label)
        .disabled(!music.changesPlayOrder)
    }

    private func phonePanel(_ music: MusicPlaybackSession) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    MusicTrackLink(.album, track: music.track) {
                        Text(music.track?.title ?? "").font(.system(size: 21, weight: .bold)).lineLimit(1)
                    }
                    MusicBylineLinks(track: music.track)
                        .font(.system(size: 15)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .simultaneousGesture(trackSwipe(music))
                MusicLikeCurrentButton(size: 20, frame: 40, off: .white.opacity(0.8)) { Circle().fill(.clear).glassSurface(.regular, in: Circle()) }
            }
            MusicScrubber()
            transport(music, size: 26, play: 72)
            HStack {
                TurntableRoutePicker().frame(width: 36, height: 36)
                Spacer()
                shuffleButton(music)
                repeatButton(music)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .background {
            LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }
    /// Swipe over the title and byline to change tracks. The 3D stage keeps its gestures for orbiting the deck and
    /// browsing records, and the scrubber, buttons and lyrics retain their own touch regions (#5167).
    private func trackSwipe(_ music: MusicPlaybackSession) -> some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            guard live, music.track != nil else { return }
            switch TurntableTrackSwipe.direction(dx: Double(value.translation.width), dy: Double(value.translation.height)) {
            case .next:
                if music.canAdvance { music.next() }
            case .previous:
                if music.queue != nil { music.previous() }
            case nil: break
            }
        }
    }
    #endif

    #if DEBUG
    /// `-qaTurntable browse|play|next|listen` runs a step for screenshots: show the shelf, play the sleeve in front after
    /// moving two along, play the next song, or put the shelf away.
    private func qaScript(_ music: MusicPlaybackSession) async {
        guard let steps = UserDefaults.standard.string(forKey: "qaTurntable") else { return }
        // From the moment the song is playing, a step every few seconds (`-qaTurntableGap`, 4 by default).
        while !music.isPlaying { try? await Task.sleep(for: .seconds(0.5)) }
        let gap = max(1, UserDefaults.standard.double(forKey: "qaTurntableGap").nonZero ?? 4)
        for step in steps.split(separator: ",") {
            try? await Task.sleep(for: .seconds(gap))
            switch step {
            case "browse": director.browsing = true
            case "listen": director.browsing = false
            case "lyrics": director.lyrics = true
            case "play":
                director.focus(director.focused + 2)
                try? await Task.sleep(for: .seconds(1))
                director.play(director.focused, music: music, wide: true)
            case "next": music.next()
            #if os(iOS)
            // `landscape` and `portrait` turn the simulator's iPhone, to watch the stage follow the turn.
            case "landscape": PlayerOrientation.set(landscape: true)
            case "portrait": PlayerOrientation.set(landscape: false)
            #endif
            case "pause": music.pause()
            // `deck` puts the other record player on the stage.
            case "deck":
                let all = TurntableDeck.allCases
                deck = all[((all.firstIndex(of: deck) ?? 0) + 1) % all.count]
            // `turn` turns the deck round by 120° in steps, as a scroll would.
            case "turn":
                for _ in 0..<24 {
                    director.stage?.orbit(yaw: 5, pitch: 0.4)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            default: break
            }
        }
    }
    #endif
}
#endif

#if DEBUG
private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
#endif

extension TurntableDeck {
    /// The deck's name in the Record Player menu.
    var name: String {
        switch self {
        case .classic: L10n.text("Classic")
        case .walnut: L10n.text("Walnut")
        case .graphite: L10n.text("Graphite")
        }
    }
}

/// Tells the stage what it follows, from a view of its own. Read in the skin's body, the song's position (ticking every
/// quarter second) made the whole skin draw again on every tick, its top buttons and the Record Player menu with it: an
/// open menu flickered, and picking a deck or a style lagged (#6290, #6400). Here a tick redraws only this empty view.
private struct TurntableStageSync: View {
    @Environment(Store.self) private var store
    @StoredSetting(TurntableRotation.key) private var rotation = TurntableRotation.standard
    let director: TurntableDirector
    let size: CGSize
    let top: CGFloat
    let bottom: CGFloat

    var body: some View {
        let music = store.music
        Color.clear
            .onChange(of: TurntableSync(music: music, size: size, top: top, bottom: bottom, browsing: director.browsing,
                                        lyrics: director.lyrics, deck: director.stage?.kind, rotation: rotation), initial: true) { _, _ in
                director.sync(music, size: size, top: top, bottom: bottom, rotation: rotation)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the stage follows: when any of it changes, the stage hears.
private struct TurntableSync: Equatable {
    // Share the queue's buffer across ticks. Mapping every ID also missed a cover arriving for the same song.
    let queue: [MusicTrack]
    let index: Int?
    let playing: Bool
    let progress: Double
    let size: CGSize
    let top: CGFloat
    let bottom: CGFloat
    let browsing: Bool
    let lyrics: Bool
    /// The deck on the stage, once it has been built; another deck is another stage, to be told everything again.
    let deck: TurntableDeck?
    let rotation: TurntableRotation

    @MainActor init(music: MusicPlaybackSession, size: CGSize, top: CGFloat, bottom: CGFloat, browsing: Bool, lyrics: Bool, deck: TurntableDeck?, rotation: TurntableRotation) {
        queue = music.queue?.tracks ?? []
        index = music.queue?.index
        playing = music.isPlaying
        // Fine enough for the arm, coarse enough not to sync on every tick.
        progress = (MusicSkinParts.fraction(music) * 400).rounded() / 400
        self.size = size
        self.top = top
        self.bottom = bottom
        self.browsing = browsing
        self.lyrics = lyrics
        self.deck = deck
        self.rotation = rotation
    }
}

/// The loading animation's dots (HeroDotGrid and its fBm) behind the scene, very faint, in the cover's colour: they drift
/// slowly while the song plays and hold still while it's paused or the player is closed.
private struct TurntableDots: View {
    let tint: Color
    let playing: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`), as the other skins' do.
    @Environment(\.scenePhase) private var scenePhase
    @State private var clock = Date()

    var body: some View {
        GeometryReader { proxy in
            let grid = HeroDotGrid(box: proxy.size, pitch: 16, noiseScale: 220)
            if DotShaders.supported {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing || reduceMotion || scenePhase.hidesApp)) { context in
                    // Half the heroes' breathing pace: a backdrop, not a show.
                    let time = reduceMotion ? 0 : Float(context.date.timeIntervalSince(clock) * HeroCoverLook.breathing * 0.5)
                    Rectangle().fill(tint).brightness(0.3)
                        .mask {
                            Rectangle().colorEffect(grid.dots(grid.values(time: time), pixel: Float(1 / max(displayScale, 1)),
                                                              foot: true, dotSize: 0.16, glow: 0.2))
                        }
                }
            } else {
                // No dots where the shaders cannot run (#5551): the faint tint alone.
                Rectangle().fill(tint).brightness(0.3)
            }
        }
        .opacity(0.16)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if os(iOS)
/// The title, scrubber and buttons over the lyrics, faded while the lines are left alone (#8165, #10019): they keep
/// their places, so the lines don't jump, and take no touches while hidden.
private struct TurntableChromeFade: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}
#endif

private extension View {
    /// Keeps a view's height (plus a margin) in a binding, for the stage to keep the deck clear of it.
    func measure(_ height: Binding<CGFloat>, extra: CGFloat, includesSafeArea: Bool = false) -> some View {
        background {
            GeometryReader { proxy in
                let value = proxy.size.height + extra + (includesSafeArea ? proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom : 0)
                Color.clear
                    .onAppear { height.wrappedValue = value }
                    .onChange(of: value) { _, value in height.wrappedValue = value }
            }
        }
    }
}

#if os(iOS)
private struct TurntableRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

// MARK: The 3D view

/// What the 3D view does with the pointer or a finger. Over the shelf, scrolling and dragging move the records; anywhere
/// else they turn the deck round (and tip the view). A click or tap picks.
@MainActor struct TurntableGestures {
    /// How far the shelf moves for a point of scrolling or dragging.
    var recordsPerPoint: Double
    var scroll: (Double) -> Void
    var endScroll: (Double) -> Void
    var orbit: (_ yaw: Double, _ pitch: Double) -> Void
    var tap: (CGPoint) -> Void
    var onShelf: (CGPoint) -> Bool
}

/// The stage's view, reading by itself whether the stage moves. The pace changes with every step of the song's
/// progress; read in the player's own body it redrew the whole style each time, and an open menu's rows blinked (#9794).
private struct TurntableScene: View {
    let director: TurntableDirector
    let stage: TurntableStage
    let active: Bool
    let browsing: Bool
    let recordsPerPoint: Double
    let scroll: (Double) -> Void
    let endScroll: (Double) -> Void
    let tap: (TurntableStage.Target?) -> Void

    var body: some View {
        TurntableSceneView(director: director, stage: stage, active: active, pace: director.pace, browsing: browsing,
                           recordsPerPoint: recordsPerPoint, scroll: scroll, endScroll: endScroll, tap: tap)
    }
}

/// Redraws its content every frame while the stage moves, and stops with it, without waking the view around it (#9794).
private struct TurntableClock<Content: View>: View {
    let director: TurntableDirector
    let active: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !active || director.pace != .moving)) { _ in content() }
    }
}

/// The stage in a SceneKit view, clear so the backdrop shows through. It draws only while Now Playing is open.
struct TurntableSceneView {
    let director: TurntableDirector
    let stage: TurntableStage
    let active: Bool
    /// Still, there's nothing new to draw: the view stops until the stage moves again.
    let pace: TurntableStage.Pace
    let browsing: Bool
    let recordsPerPoint: Double
    let scroll: (Double) -> Void
    let endScroll: (Double) -> Void
    let tap: (TurntableStage.Target?) -> Void

    @MainActor private func configure(_ view: SCNView) {
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.delegate = stage
        view.backgroundColor = .clear
        #if os(tvOS)
        // A 4K TV has four times the Mac window's pixels: lighter smoothing keeps it at 60 frames a second.
        view.antialiasingMode = .multisampling2X
        #elseif os(iOS)
        // A phone's pixels are small enough that 2x smoothing looks the same as 4x, for half the samples to store and resolve.
        view.antialiasingMode = .multisampling2X
        #else
        view.antialiasingMode = .multisampling4X
        #endif
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.preferredFramesPerSecond = 60
        #if DEBUG
        // `-qaTurntableStats 1`: SceneKit's own frame rate and frame time over the scene.
        view.showsStatistics = UserDefaults.standard.bool(forKey: "qaTurntableStats")
        #endif
    }

    @MainActor private func update(_ view: TurntableSCNView) {
        let stage = stage, browsing = browsing, tap = tap
        // Another deck is another stage: the view shows its scene from here on.
        if view.scene !== stage.scene {
            view.scene = stage.scene
            view.pointOfView = stage.cameraNode
            view.delegate = stage
        }
        // The next deck is made ready by this view's own renderer, away from the main thread; two seconds at most.
        director.warm = { [weak view] next in
            guard let view else { return }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var open = true
                let finish = { @MainActor in if open { open = false; done.resume() } }
                view.prepare([next.scene]) { _ in Task { @MainActor in finish() } }
                Task { @MainActor in try? await Task.sleep(for: .seconds(2)); finish() }
            }
        }
        // The view keeps these: holding the view back weakly, or it never went away (with the stage and its textures, the
        // whole player) and every opening of the player added another.
        func hit(_ point: CGPoint, in view: SCNView) -> TurntableStage.Target? {
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
            return hits.lazy.compactMap { stage.target(of: $0.node) }.first
        }
        view.gestures = TurntableGestures(
            recordsPerPoint: recordsPerPoint, scroll: scroll, endScroll: endScroll,
            orbit: { stage.orbit(yaw: $0, pitch: $1) },
            tap: { [weak view] point in tap(view.flatMap { hit(point, in: $0) }) },
            onShelf: { [weak view] point in
                guard browsing, let view else { return false }
                if case .sleeve = hit(point, in: view) { return true }
                // The shelf's column, between the sleeves too.
                return point.x < view.bounds.width * (view.bounds.width > view.bounds.height ? 0.4 : 0.5)
            })
        // Drawing at 60 frames a second while anything moves (the platter turns whenever a song plays); not at all while
        // the stage is still (paused and settled) or the player is closed: the picture on screen stays as it is.
        let running = active && pace != .still
        if view.isPlaying != running {
            view.isPlaying = running
            view.rendersContinuously = running
        }
    }

    /// Degrees the deck turns for a point of scrolling or dragging.
    fileprivate static let degreesPerPoint = 0.45
}

#if os(macOS)
extension TurntableSceneView: NSViewRepresentable {
    func makeNSView(context: Context) -> TurntableSCNView {
        let view = TurntableSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        view.wantsLayer = true
        view.layer?.isOpaque = false
        configure(view)
        update(view)
        return view
    }

    func updateNSView(_ view: TurntableSCNView, context: Context) { update(view) }

    /// Whatever it's offered. Left to AppKit, the view answered with its own last size, which ignoring the safe area made
    /// larger than what it was offered: each layout pass widened the window again, 160 points a frame, until Metal refused
    /// a texture that wide and the app stopped.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TurntableSCNView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: proposal.height ?? 100)
    }

    static func dismantleNSView(_ view: TurntableSCNView, coordinator: ()) {
        view.isPlaying = false
        view.delegate = nil
        view.gestures = nil
        view.scene = nil
    }
}

/// Over the shelf a scroll moves the records (a mouse wheel a record a notch); elsewhere it turns the deck. A trackpad
/// gesture keeps to what it began on. Dragging works the same way; a click picks.
final class TurntableSCNView: SCNView {
    var gestures: TurntableGestures?
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    private var settle: DispatchWorkItem?
    private var scrollingShelf: Bool?
    private var pressed: CGPoint?
    private var draggingShelf = false
    private var dragged = false

    private func point(_ event: NSEvent) -> CGPoint {
        // SceneKit's hit tests on the Mac count from the bottom left, as the view does.
        convert(event.locationInWindow, from: nil)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let gestures else { return }
        // A trackpad gesture (and its momentum) keeps to what it began over; a mouse wheel decides at each notch.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) || scrollingShelf == nil {
            scrollingShelf = gestures.onShelf(point(event))
        }
        if scrollingShelf == true {
            if event.hasPreciseScrollingDeltas {
                gestures.scroll(-Double(event.scrollingDeltaY) * gestures.recordsPerPoint)
                // The shelf settles on a record once the scrolling (and its momentum) stops.
                settle?.cancel()
                let work = DispatchWorkItem { gestures.endScroll(0) }
                settle = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            } else if event.scrollingDeltaY != 0 {
                gestures.scroll(event.scrollingDeltaY > 0 ? -1 : 1)
                gestures.endScroll(0)
            }
        } else if event.hasPreciseScrollingDeltas {
            // Two fingers turn the deck sideways and tip it up and down.
            gestures.orbit(Double(event.scrollingDeltaX) * TurntableSceneView.degreesPerPoint,
                           Double(event.scrollingDeltaY) * TurntableSceneView.degreesPerPoint * 0.5)
        } else {
            // A mouse wheel turns it, 12° a notch; with Shift (a sideways wheel), the same.
            let notch = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            gestures.orbit(Double(notch) * 12, 0)
        }
    }

    /// Dragging the scene turns the deck or moves the shelf; it never moves the window.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        // The title bar's strip over the scene is for moving the window: a drag that starts there doesn't turn the deck.
        let strip = window.map { $0.frame.height - $0.contentLayoutRect.height } ?? 0
        if point(event).y > bounds.height - strip {
            pressed = nil
            super.mouseDown(with: event)
            return
        }
        pressed = point(event)
        dragged = false
        draggingShelf = pressed.map { gestures?.onShelf($0) ?? false } ?? false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let gestures, let pressed else { return }
        let location = point(event)
        if !dragged, hypot(location.x - pressed.x, location.y - pressed.y) < 5 { return }
        dragged = true
        if draggingShelf {
            // Dragging down pulls earlier songs into view.
            gestures.scroll(Double(event.deltaY) * -gestures.recordsPerPoint)
        } else {
            gestures.orbit(Double(event.deltaX) * TurntableSceneView.degreesPerPoint, Double(event.deltaY) * TurntableSceneView.degreesPerPoint * 0.5)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let gestures else { return }
        if dragged {
            if draggingShelf { gestures.endScroll(0) }
        } else {
            gestures.tap(point(event))
        }
    }
}
#else
extension TurntableSceneView: UIViewRepresentable {
    func makeUIView(context: Context) -> TurntableSCNView {
        let view = TurntableSCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        view.isOpaque = false
        configure(view)
        update(view)
        return view
    }

    func updateUIView(_ view: TurntableSCNView, context: Context) { update(view) }

    /// Whatever it's offered, as on the Mac.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TurntableSCNView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: proposal.height ?? 100)
    }

    static func dismantleUIView(_ view: TurntableSCNView, coordinator: ()) {
        view.isPlaying = false
        view.delegate = nil
        view.gestures = nil
        view.scene = nil
    }
}

/// A swipe over the shelf moves the records; elsewhere it turns the deck. A tap picks.
final class TurntableSCNView: SCNView {
    var gestures: TurntableGestures?
    private var last: CGPoint = .zero
    private var onShelf = false

    override init(frame: CGRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var shape: CGSize = .zero

    /// When the phone turns, SceneKit doesn't draw while the screen rotates: its last picture would be stretched (or zoomed)
    /// into the new shape. The scene steps out for the turn, over the backdrop, and fades back in at its new place while the
    /// stage finishes sliding the deck and the shelf there.
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        defer { shape = size }
        guard shape.width > 0, shape.height > 0, size.width > 0, size.height > 0,
              (shape.width > shape.height) != (size.width > size.height) else { return }
        layer.removeAnimation(forKey: "opacity")
        UIView.performWithoutAnimation { alpha = 0 }
        UIView.animate(withDuration: 0.3, delay: 0.3, options: [.overrideInheritedDuration, .overrideInheritedCurve, .allowUserInteraction, .curveEaseOut]) {
            self.alpha = 1
        }
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        guard let gestures else { return }
        let moved = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            last = .zero
            onShelf = gestures.onShelf(gesture.location(in: self))
        case .changed:
            if onShelf {
                gestures.scroll(-Double(moved.y - last.y) * gestures.recordsPerPoint)
            } else {
                gestures.orbit(Double(moved.x - last.x) * TurntableSceneView.degreesPerPoint,
                               TurntableOrbit.pitch(dragY: Double(moved.y - last.y), degreesPerPoint: TurntableSceneView.degreesPerPoint))
            }
            last = moved
        case .ended, .cancelled:
            if onShelf { gestures.endScroll(-Double(gesture.velocity(in: self).y) * gestures.recordsPerPoint) }
        default: break
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        gestures?.tap(gesture.location(in: self))
    }
}
#endif

#if os(tvOS)
/// The Turntable style on Apple TV, behind AVKit's controls (which the remote works as everywhere): the deck, and the queue
/// beside it as a shelf of sleeves that follows the song playing. Songs are picked in the transport bar's Up Next: the
/// record leaves its sleeve for the platter as on the Mac and the iPhone. With the transport bar's Lyrics on, the lyrics
/// stand in the shelf's place. Nothing on it takes focus.
struct MusicTurntableTV: View {
    @Environment(Store.self) private var store
    /// The transport bar's Lyrics switch.
    let showsLyrics: Bool
    @State private var director = TurntableDirector()
    @State private var tint = Color(white: 0.24)
    /// The transport bar's Record Player menu sets it (MusicPlayerScreen).
    @StoredSetting(TurntableDeck.key) private var deck = TurntableDeck.standard

    /// The room the stage keeps clear: the title-safe edge at the top, AVKit's transport bar at the foot.
    private static let top: CGFloat = 80
    private static let bottom: CGFloat = 190

    var body: some View {
        let music = store.music
        let lyricsShown = showsLyrics && !(music.lyrics?.lines.isEmpty ?? true)
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if let stage = director.stage {
                    TurntableScene(director: director, stage: stage, active: music.presentsPlayer, browsing: director.browsing, recordsPerPoint: 0,
                                       scroll: { _ in }, endScroll: { _ in }, tap: { _ in })
                } else if director.failed {
                    Text(L10n.text("The turntable couldn't be loaded.")).foregroundStyle(.secondary)
                }
                caption(size: size)
                if director.lyrics { lyricsColumn(music, size: size) }
            }
            .background { TurntableStageSync(director: director, size: size, top: Self.top, bottom: Self.bottom) }
        }
        .onChange(of: lyricsShown, initial: true) { _, shown in
            withAnimation(.smooth) {
                director.lyrics = shown
                if !shown { director.browsing = true }
            }
        }
        .foregroundStyle(.white)
        .background { backdrop(playing: music.isPlaying) }
        .environment(\.colorScheme, .dark)
        .task(id: deck) { await director.load(deck) }
        .task(id: music.track?.artwork) {
            guard let url = music.track?.artwork, let color = await PosterPalette.average(url) else { return }
            withAnimation(.easeInOut(duration: 0.8)) { tint = color }
        }
    }

    /// The room: dark, lit from above in the colour of the cover, the dots faint over it, darker at the foot for the
    /// transport bar.
    private func backdrop(playing: Bool) -> some View {
        ZStack {
            Color(white: 0.04)
            TurntableDots(tint: tint, playing: playing && store.music.presentsPlayer)
            RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.16), .clear], center: UnitPoint(x: 0.62, y: 0.3),
                           startRadius: 0, endRadius: 1300)
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    /// Under the sleeve in front: the song, and whether it plays (or why it doesn't).
    @ViewBuilder private func caption(size: CGSize) -> some View {
        let index = director.focused
        if let track = director.record(index), let stage = director.stage {
            // Read every frame from the scene, so it slides and fades with the shelf.
            TurntableClock(director: director, active: store.music.presentsPlayer) {
                let music = store.music
                let place = stage.captionPoint()
                let width = min(size.width * 0.34, max(260, place.width * size.width))
                let playing = index == music.queue?.index
                VStack(spacing: 4) {
                    Text(track.displayTitle).font(.system(size: 29, weight: .semibold)).lineLimit(1)
                    Text(track.displayArtistLine).font(.system(size: 23)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    Group {
                        if playing, let notice = music.notice ?? music.failure {
                            Text(notice).foregroundStyle(Brand.amber).lineLimit(2)
                        } else if playing, music.phase == .resolving {
                            Text(L10n.text("Finding the best channel…"))
                        } else if playing {
                            HStack(spacing: 8) {
                                Image(systemName: music.isPlaying ? "waveform" : "pause.fill")
                                    .symbolEffect(.variableColor.iterative, isActive: music.isPlaying)
                                Text(L10n.text("Now Playing"))
                            }
                        } else {
                            Text(L10n.text("%lld of %lld", index + 1, director.count))
                        }
                    }
                    .font(.system(size: 19, weight: .medium)).foregroundStyle(.white.opacity(0.5)).padding(.top, 4)
                }
                .multilineTextAlignment(.center)
                .frame(width: width)
                .offset(x: place.x * size.width - width / 2, y: place.y * size.height + 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(place.alpha)
            }
        }
    }

    /// The lyrics in the shelf's place, on the left; the deck keeps to the right.
    @ViewBuilder private func lyricsColumn(_ music: MusicPlaybackSession, size: CGSize) -> some View {
        if let lyrics = music.lyrics, !lyrics.lines.isEmpty {
            MusicLyricLines(lyrics: lyrics, current: music.currentLyric, size: 40 * MusicLyricsLook.shared.scale,
                            translationSize: 24 * MusicLyricsLook.shared.scale)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                             .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: size.width * 0.38, height: max(200, size.height - Self.top - Self.bottom))
                .padding(.leading, 110)
                .padding(.top, Self.top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }
}
#endif
#endif
