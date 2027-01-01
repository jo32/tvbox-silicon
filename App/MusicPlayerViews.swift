import SwiftUI
import TVCore
import UniformTypeIdentifiers

extension View {
    /// The music player panel under a page, while a song is loaded.
    func musicPlayerInset() -> some View { modifier(MusicPlayerInset()) }
}

extension EnvironmentValues {
    /// Inside Now Playing's own stack (#7915): its pushed pages show no mini player, whose tap would only ask for
    /// the player that is already up. The strip underneath the player, which it zooms from, is not in that stack
    /// and stays.
    @Entry var hidesMusicStrip = false
}

private struct MusicPlayerInset: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.hidesMusicStrip) private var hidesStrip
    @State private var shown: ListeningStrip??
    private var shows: ListeningStrip? { hidesStrip ? nil : ListeningStrip.shown(store) }
    func body(content: Content) -> some View {
        #if os(tvOS) || os(macOS)
        // The remote could only reach a bottom panel through every result above it; Apple TV has
        // the Now Playing card at the top of the page and the full-screen player instead. The Mac's
        // bar floats over every page (`MusicMacBar`, in RootView).
        content
        #else
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            // Always there, so the strip's coming and going is heard: it rises in and the page makes room for it.
            VStack(spacing: 0) {
            if (shown ?? shows) != nil {
                Group {
                #if os(iOS)
                if sizeClass == .compact {
                    // A phone has Music's strip: in the tab bar's accessory slot where the system has
                    // one (it is drawn there, not here), otherwise floating just above the bar.
                    if !MusicAccessory.used(compact: true) {
                        Group { if (shown ?? shows) == .book { NovelListeningBar() } else { MusicMiniPlayer() } }
                            .frame(height: 56)
                            .floatingBarGlass()
                            .padding(.horizontal, FloatingTabBar.inUse ? FloatingTabBar.margin : Layout.gutter).padding(.bottom, 8)
                    }
                } else if !(MusicAccessory.used(compact: true) && PhoneTabs.inUse(horizontal: sizeClass)) {
                    // Not on iPhone Duo's inner display: wide as an iPad, but with the phone's tab bar, whose strip is there
                    // on every page (#9757).
                    if (shown ?? shows) == .book {
                        NovelListeningBar().frame(height: 56).floatingBarGlass().frame(maxWidth: 560)
                            .padding(.horizontal, Layout.gutter).padding(.bottom, 10)
                    } else {
                        MusicNowPlaying().padding(.horizontal, Layout.gutter).padding(.bottom, 10)
                    }
                }
                #else
                MusicNowPlaying().padding(.horizontal, Layout.gutter).padding(.bottom, 10)
                #endif
                }
                .transition(ContinuousMotion.barTransition)
            }
            }
            .lingers(shows, in: $shown)
        }
        #endif
    }
}

/// The mini player inside a full-screen reader, where the tab bar and its accessory are covered:
/// music kept playing while reading, but pausing or skipping meant leaving the book (#3465).
/// It comes and goes with the reader's own controls, above their bottom bar, as the Mac's does: over the page
/// it would hide the last lines for as long as one reads.
#if os(iOS)
struct ReaderMusicStrip: View {
    @Environment(Store.self) private var store: Store?
    var glass = GlassStyle.regular.interactive()
    @State private var shown: ListeningStrip??
    /// What it takes above the reader's bar.
    static let height: CGFloat = 64

    static func shows(_ store: Store?) -> Bool { store.flatMap(ListeningStrip.shown) != nil }

    var body: some View {
        let shows = store.flatMap(ListeningStrip.shown)
        // Always there, so the strip's coming and going is heard.
        VStack(spacing: 0) {
            if (shown ?? shows) != nil {
                Group { if (shown ?? shows) == .book { NovelListeningBar(opensBook: false) } else { MusicMiniPlayer(opensPlayer: false) } }
                    .frame(height: 56)
                    .glassSurface(glass, in: Capsule())
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .transition(ContinuousMotion.barTransition)
            }
        }
        .lingers(shows, in: $shown)
    }
}
#endif

/// A spinner while a channel is found, bars while sound plays.
/// In a fixed square: the symbols differ in width, and a row would shift as they change.
struct MusicActivityMark: View {
    @Environment(Store.self) private var store
    /// The rows' body text.
    private static var size: CGFloat {
        #if os(macOS)
        13
        #else
        UIFont.preferredFont(forTextStyle: .body).pointSize
        #endif
    }
    var body: some View {
        Group {
            if store.music.busy { ProgressView().appControlSize(.small) }
            else if store.music.phase == .playing { PlayingWaveform(size: Self.size, color: Brand.accent).fixedSize() }
            else if store.music.failure != nil { Image(systemName: "exclamationmark.circle").foregroundStyle(Brand.amber) }
            else { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary) }
        }
        .frame(width: 24, height: 24)
    }
}

enum MusicTime {
    static func text(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let total = Int(max(0, seconds).rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The player panel: the song, the line being sung, progress, the format actually read, controls.
struct MusicNowPlaying: View {
    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsChannels = false
    @State private var showsLyrics = false
    @State private var showsSkip = false
    /// The song the panel still shows while it leaves.
    @State private var lastTrack: MusicTrack?
    @State private var scrubbing: Double?
    /// Where a drag began: the position it started from and the finger's x. Seeking from that position by the
    /// finger's travel (not jumping to wherever the finger first landed) matches the video player's seek bar.
    @State private var scrubOrigin: (position: Double, x: CGFloat)?
    #if os(tvOS)
    private let art: CGFloat = 96
    /// The line being sung at .subheadline's size, and the next line's.
    private static let lineSize: CGFloat = 29
    private static let nextLineSize: CGFloat = 25
    #else
    private let art: CGFloat = 52
    private static let lineSize: CGFloat = 15
    private static let nextLineSize: CGFloat = 13
    #endif

    var body: some View {
        let music = store.music, track = music.track ?? lastTrack
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    #if os(macOS)
                    showsLyrics = true
                    #else
                    // Apple TV's full-screen player; the Now Playing screen on iPad.
                    music.presentsPlayer = true
                    #endif
                } label: {
                    HStack(spacing: 14) {
                        MusicArtwork(url: track?.artwork, size: art).musicCoverPlace(.bar)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track?.title ?? "").font(.headline).lineLimit(1)
                            Text([track?.artistLine, music.queue.flatMap(queueLine)].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                #if os(tvOS)
                .buttonStyle(.plain)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityHint(L10n.text("Lyrics"))
                Spacer(minLength: 8)
                if compact { extras(music) } else { controls(music) }
            }
            lyricLine(music)
            progress(music)
            // A phone gives the title its width and the playback controls a row of their own.
            if compact { controls(music).frame(maxWidth: .infinity) }
            // Its own full-width line, so the format is never cut short beside the controls.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { status(music); Spacer(minLength: 0); source(music) }
                VStack(alignment: .leading, spacing: 4) { status(music); source(music) }
            }
        }
        .padding(14)
        .contentPanel(cornerRadius: 20)
        // On iPad this panel floats over the music list. Without a gesture of its own, a tap in the
        // blank space between the cover and the controls fell through to the song row underneath and
        // played it instead of opening Now Playing (#6396). Claim the panel itself, as the phone's
        // MusicMiniPlayer does; the margins beside a panel capped at maxWidth still reach the list.
        #if os(iOS)
        .modifier(NowPlayingZoomSource())
        #endif
        .contentShape(.rect(cornerRadius: 20))
        .onTapGesture { music.presentsPlayer = true }
        .onChange(of: music.track, initial: true) { _, track in if let track { lastTrack = track } }
        .frame(maxWidth: Layout.maxWidth)
        .frame(maxWidth: .infinity)
        .tvFocusSection()
        .sheet(isPresented: $showsChannels) { MusicAudioSourceView() }
        .sheet(isPresented: $showsLyrics) { MusicLyricsView() }
        #if !os(tvOS)
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: music, book: true) }
        #endif
        #if DEBUG
        // `-qaMusicLyrics 1` opens the lyrics once they load, for screenshots.
        .onChange(of: music.lyrics) { _, lyrics in
            if lyrics != nil, UserDefaults.standard.bool(forKey: "qaMusicLyrics") { showsLyrics = true }
        }
        #endif
    }

    private func queueLine(_ queue: MusicQueue) -> String? {
        queue.tracks.count > 1 ? "\(queue.index + 1)/\(queue.tracks.count)" : nil
    }

    /// The line being sung, shown as it changes; with Show Next Line on (#4848), the line coming under it.
    @ViewBuilder private func lyricLine(_ music: MusicPlaybackSession) -> some View {
        let look = MusicLyricsLook.shared
        if let lyrics = music.lyrics, lyrics.synced {
            let shown = lyrics.preview(current: music.currentLyric, showsNext: look.showsNextLine)
            if shown.current != nil || shown.next != nil {
                Button { showsLyrics = true } label: {
                    VStack(alignment: .leading, spacing: 2 * look.lineSpacing) {
                        if let index = shown.current {
                            Text(lyrics.lines[index].text)
                                .font(look.face == .standard && look.scale == 1 ? .subheadline.weight(.medium)
                                      : look.font(size: Self.lineSize * look.scale, weight: .medium))
                                .foregroundStyle(look.appearance.sungColor.map { AnyShapeStyle(Color($0)) } ?? AnyShapeStyle(.primary))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                                .transition(.opacity)
                        }
                        if let next = shown.next {
                            Text(lyrics.lines[next].text)
                                .font(look.font(size: Self.nextLineSize * look.scale, weight: .regular))
                                .foregroundStyle(look.upcomingOverride.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("next-\(next)")
                                .transition(.opacity)
                        }
                    }
                }
                .buttonStyle(.plain)
                .animation(.easeInOut(duration: 0.25), value: shown.current)
            }
        }
    }

    @ViewBuilder private func status(_ music: MusicPlaybackSession) -> some View {
        Group {
            // A tap's confirmation ("Finding similar songs…", "Added … to Up Next") flashes while the
            // current song plays on; gated on busy it never showed, so the tap looked dead (#10479).
            // Apple TV and the Mac show the notice as it stands; this panel does too.
            if let notice = music.notice {
                Text(notice).foregroundStyle(Brand.amber)
            } else {
                switch music.phase {
                case .resolving: Text(L10n.text("Finding the best channel…")).foregroundStyle(.secondary)
                case .failed(let message): Text(message).foregroundStyle(Brand.amber)
                default:
                    if let selection = music.selection {
                        HStack(spacing: 6) {
                            Text(selection.probe.format.codec == .unknown ? L10n.text("Quality to be confirmed") : selection.probe.format.label)
                            if selection.isEnhanced { Text("· " + L10n.text("Enhanced")) }
                            if selection.degraded { Text("· " + L10n.text("Lossy quality")).foregroundStyle(Brand.amber) }
                            if selection.probe.completeness == .unknown { Text("· " + L10n.text("Length unconfirmed")) }
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.text("Quality to be confirmed")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.caption.weight(.medium)).monospacedDigit().lineLimit(2)
    }

    @ViewBuilder private func source(_ music: MusicPlaybackSession) -> some View {
        // Some services ask to be named when their audio plays.
        if music.failure == nil, let provider = music.selection?.candidate.provider, let credit = CloudMusic.current?.channel(provider)?.credit {
            Text(credit).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
    }

    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    @ViewBuilder private func controls(_ music: MusicPlaybackSession) -> some View {
        let inQueue = (music.queue?.tracks.count ?? 0) > 1
        HStack(spacing: 8) {
            if inQueue {
                Button { music.previous() } label: { Image(systemName: "backward.fill") }
                    .controlButton().accessibilityLabel(L10n.text("Previous"))
            }
            #if os(tvOS)
            if !inQueue {
                Button { music.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                    .controlButton().accessibilityLabel(L10n.text("Back 15 Seconds"))
            }
            #endif
            if music.failure != nil {
                Button { music.retry() } label: { Image(systemName: "arrow.clockwise").frame(width: 22) }
                    .controlButton(prominent: true).accessibilityLabel(L10n.text("Retry"))
            } else {
                Button { music.toggle() } label: { Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").frame(width: 22) }
                    .controlButton(prominent: true).disabled(music.phase == .resolving)
                    .accessibilityLabel(L10n.text(music.isPlaying ? "Pause" : "Play"))
            }
            if inQueue {
                Button { music.next() } label: { Image(systemName: "forward.fill") }
                    .controlButton().disabled(!music.canAdvance).accessibilityLabel(L10n.text("Next"))
            }
            #if os(tvOS)
            if !inQueue {
                Button { music.skip(by: 15) } label: { Image(systemName: "goforward.15") }
                    .controlButton().accessibilityLabel(L10n.text("Forward 15 Seconds"))
            }
            #endif
            if !compact {
                Button { showsLyrics = true } label: { Image(systemName: "quote.bubble") }
                    .controlButton().accessibilityLabel(L10n.text("Lyrics"))
                if music.sourceStream != nil {
                    Button { music.openInVideoPlayer() } label: { Image(systemName: "play.rectangle") }
                        .controlButton().accessibilityLabel(L10n.text("Open in Video Player"))
                } else {
                    Button { showsChannels = true } label: { Image(systemName: "antenna.radiowaves.left.and.right") }
                        .controlButton().accessibilityLabel(L10n.text("Audio Source"))
                        .disabled(music.cued)
                }
                Button {
                    #if os(tvOS)
                    music.stop()
                    #else
                    music.stopFromBar()
                    #endif
                } label: { Image(systemName: "xmark") }
                    .controlButton().accessibilityLabel(L10n.text("Stop"))
            }
        }
        .labelStyle(.iconOnly)
    }

    /// On a phone: lyrics, channels and Stop behind one button beside the title.
    private func extras(_ music: MusicPlaybackSession) -> some View {
        Menu {
            Button { showsLyrics = true } label: { Label(L10n.text("Lyrics"), menuIcon: "quote.bubble") }
            // Lyrics text size (#2888): the same scale both lyrics renderers read.
            Picker(L10n.text("Lyrics Text Size"), selection: Binding(get: { MusicLyricsLook.shared.appearance.scale },
                                                                     set: { MusicLyricsLook.shared.appearance.scale = $0 })) {
                ForEach(MusicLyricsStyle.scales, id: \.self) { scale in
                    Text(MusicLyricsStyle.title(scale)).tag(scale)
                }
            }
            if music.lyricsHaveChinese { MusicLyricsScriptPicker() }
            if music.sourceStream != nil {
                Button { music.openInVideoPlayer() } label: { Label(L10n.text("Open in Video Player"), menuIcon: "play.rectangle") }
            } else {
                Button { showsChannels = true } label: { Label(L10n.text("Audio Source"), menuIcon: "antenna.radiowaves.left.and.right") }
                    .disabled(music.cued)
            }
            #if !os(tvOS)
            // A book's intro and outro, for all its chapters (#1486); never a song's.
            if music.canSkip { SkipTimesMenuButton(session: music) { showsSkip = true } }
            #endif
            if let track = music.track {
                MusicVideoMenuItem(track: track)
                MusicSongFindMenuItems(track: track)
                MusicDownloadMenuItems(tracks: [track])
            }
            Button(role: .destructive) { music.stop() } label: { Label(L10n.text("Stop"), menuIcon: "xmark") }
        } label: { Image(systemName: "ellipsis") }
            .controlButton().accessibilityLabel(L10n.text("More"))
    }

    @ViewBuilder private func progress(_ music: MusicPlaybackSession) -> some View {
        let total = max(music.duration ?? 0, 1)
        HStack(spacing: 10) {
            Text(MusicTime.text(scrubbing ?? music.seekingTo ?? music.position)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            #if os(tvOS)
            ProgressView(value: min(music.seekingTo ?? music.position, total), total: total).tint(Brand.accent)
            #else
            // Seek like the video player's bar: a drag starts from where the song is and follows the finger's
            // travel, so a touch away from the thumb no longer jumps there; only a tap goes to that point.
            GeometryReader { proxy in
                let width = proxy.size.width
                let value = scrubbing ?? min(music.seekingTo ?? music.position, total)
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Brand.accent).frame(width: max(0, width * CGFloat(value / total)))
                }
                .frame(height: 8)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard width > 0, music.duration != nil else { return }
                        if scrubOrigin == nil {
                            scrubOrigin = (value, g.startLocation.x)
                        }
                        let moved = Double((g.location.x - scrubOrigin!.x) / width) * total
                        scrubbing = min(max(0, scrubOrigin!.position + moved), total)
                    }
                    .onEnded { g in
                        let isTap = hypot(g.translation.width, g.translation.height) < 6
                        let target = isTap ? total * Double(min(max(0, g.startLocation.x / width), 1)) : (scrubbing ?? value)
                        scrubOrigin = nil
                        scrubbing = nil
                        music.seek(to: target)
                    })
            }
            .frame(height: 22)
            .opacity(music.hasStream && music.duration != nil ? 1 : 0.5)
            // Nothing to seek before the song has a stream and a length, as the slider here was disabled.
            .allowsHitTesting(music.hasStream && music.duration != nil)
            // The slider it replaced was adjustable with VoiceOver; the bar is too, as MusicScrubber is.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("Playback Position"))
            .accessibilityValue(MusicTime.text(scrubbing ?? min(music.seekingTo ?? music.position, total)) + " / " + MusicTime.text(total))
            .accessibilityAdjustableAction { direction in music.skip(by: direction == .increment ? 10 : -10) }
            #endif
            Text(music.duration.map(MusicTime.text) ?? "--:--").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// The song's lyrics, following playback: the line being sung is highlighted and kept in view,
/// with its translation under it. Tapping a line plays from there.
struct MusicLyricsView: View {
    @Environment(Store.self) private var store
    @State private var showsPicker = false
    private var fontScale: CGFloat { MusicLyricsLook.shared.scale }
    #if os(tvOS)
    private var size: CGFloat { CGFloat(38 * fontScale) }
    private var translationSize: CGFloat { CGFloat(26 * fontScale) }
    #else
    private var size: CGFloat { CGFloat(22 * fontScale) }
    private var translationSize: CGFloat { CGFloat(15 * fontScale) }
    #endif

    var body: some View {
        let music = store.music
        MusicSheet(title: music.track?.title ?? L10n.text("Lyrics"), symbol: "quote.bubble") {
            VStack(spacing: 0) {
            Group {
                if let lyrics = music.lyrics {
                    lines(lyrics, current: music.currentLyric)
                } else if music.lyricsLoading || music.busy {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if music.lyricsInstrumental {
                    // A song with no words says so, rather than that its lyrics weren't found (#7417).
                    EmptyResults(symbol: "music.note", title: L10n.text("Instrumental Music"), message: L10n.text("This song has no vocals, so there are no lyrics."), fills: true)
                } else {
                    EmptyResults(symbol: "quote.bubble", title: L10n.text("No Lyrics"), message: L10n.text("Neither catalog has lyrics for this song."), fills: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
                if music.lyrics?.synced == true {
                    Divider()
                    MusicLyricsTiming().padding(.vertical, 10)
                }
                #if !os(tvOS)
                // Other lyrics, when these are wrong or out of time (#3995).
                Button { showsPicker = true } label: { Label(L10n.text("Choose Lyrics…"), systemImage: "text.magnifyingglass") }
                    .controlButton()
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("music.lyrics.choose")
                #endif
            }
            #if !os(tvOS)
            .sheet(isPresented: $showsPicker) { MusicLyricsPicker().environment(store) }
            #endif
        }
    }

    private func lines(_ lyrics: MusicLyrics, current: Int?) -> some View {
        MusicLyricLines(lyrics: lyrics, current: current, size: size, translationSize: translationSize)
    }
}

/// Lyrics text size, as a scale of the standard sizes (#2888), following the danmaku font-size
/// setting's pattern (DanmakuStyle.fontSizeKey). Whether jo32 wants another setting is his call.
enum MusicLyricsStyle {
    static let fontSizeKey = MusicLyricsAppearance.scaleKey
    static let standardScale = MusicLyricsAppearance.standardScale
    /// Wider since the lyrics options (#4604): 70% to 200%.
    static let scales = MusicLyricsAppearance.scales
    static func title(_ scale: Double) -> String { "\(Int((scale * 100).rounded()))%" }
}

/// The script Chinese lyrics show in (#3987). Automatic follows the app's language (#3838); Traditional and Simplified
/// hold whatever the app is read in. Japanese lyrics keep their kanji either way (`MusicLyrics.written(in:)`).
struct MusicLyricsScriptPicker: View {
    @Environment(Store.self) private var store

    var body: some View {
        Picker(L10n.text("Chinese Script"), selection: Binding(get: { store.music.lyricsScript }, set: { store.music.lyricsScript = $0 })) {
            ForEach(NovelScript.allCases, id: \.self) { script in
                Text(Self.title(script)).tag(script)
            }
        }
    }

    static func title(_ script: NovelScript) -> String {
        switch script {
        case .original: L10n.text("Automatic")
        case .traditional: L10n.text("Traditional")
        case .simplified: L10n.text("Simplified")
        }
    }
}

/// The lines themselves. The line being sung is kept in the middle through the scroll view's
/// own position binding; scrolling by hand works, and the next line brings the view back.
struct MusicLyricLines: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MusicLyricTranslation.key) private var showsTranslation = true
    let lyrics: MusicLyrics
    let current: Int?
    let size: CGFloat
    let translationSize: CGFloat
    @State private var scrolled: Int?
    /// The list's height, for the room under the last line (below).
    @State private var listHeight: CGFloat = 0

    var body: some View {
        let activeIndices = store.music.currentLyricIndices
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: size * 0.8 * MusicLyricsLook.shared.lineSpacing) {
                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                    let active = activeIndices.contains(index)
                    let wordTimed = lyrics.synced && line.words?.isEmpty == false
                    let alignment = MusicLyricAlignment.shown(for: line, primaryAgent: primaryAgent)
                    Group {
                        #if os(tvOS)
                        // As Music on Apple TV: every line bold and white, the others faded.
                        MusicLyricRow(line: line, fontSize: size, auxiliarySize: translationSize, active: active,
                                      synced: lyrics.synced, color: .white, music: store.music, alignment: alignment,
                                      showsTranslation: showsTranslation)
                        #else
                        MusicLyricSheetRow(line: line, fontSize: size, auxiliarySize: translationSize, active: active,
                                           synced: lyrics.synced, music: store.music, alignment: alignment,
                                           showsTranslation: showsTranslation)
                        #endif
                    }
                    .scaleEffect(reduceMotion ? 1 : (wordTimed ? (active ? 1 : 0.97) : (active ? 1.03 : 1)), anchor: alignment.anchor)
                    .animation(reduceMotion ? nil : (wordTimed ? .spring(response: 0.55, dampingFraction: 0.86) : .easeOut(duration: 0.25)), value: active)
                    .contentShape(Rectangle())
                    #if !os(tvOS)
                    .onTapGesture { if lyrics.synced { store.music.seek(toLyric: line) } }
                    #endif
                    .id(index)
                }
                Text(L10n.text("Lyrics from %@", lyrics.sourceName ?? lyrics.platform.name)).font(.caption).foregroundStyle(.tertiary).padding(.top, 12)
            }
            .scrollTargetLayout()
            .padding(.horizontal, Layout.gutter * 1.5).padding(.vertical, 40)
        }
        .scrollPosition(id: $scrolled, anchor: .center)
        // Room under the last line, so it (and its translation) can reach the centre anchor
        // instead of stopping at the foot; the fixed 40 pt could not at a large text size
        // (#6581, #6737), as in Now Playing's own lyrics panel.
        .contentMargins(.bottom, listHeight * 0.5, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        // Once the lines are laid out: set as the view appeared, the position was dropped, and
        // reopening the player left the lyrics at the top until the next line.
        .task { try? await Task.sleep(for: .milliseconds(60)); scrolled = current }
        .onChange(of: current) { _, index in
            guard let index else { return }
            let wordTimed = lyrics.lines.indices.contains(index) && lyrics.lines[index].words?.isEmpty == false
            withAnimation(reduceMotion ? nil : (wordTimed ? .spring(response: 0.65, dampingFraction: 0.9) : .smooth(duration: 0.45))) { scrolled = index }
        }
    }
}

/// The song's audio source (owner 12-16). The quality playing leads, read from the audio; then every source of the
/// song in the order they are asked in, the one playing marked, each saying what kind of source it is and how it went.
/// Tapping one plays it and the sheet stays, so the switch can be seen working. Edit turns the same list into the
/// search order of every source, with drag handles and switches (Music Settings opens it that way). The earlier
/// "Channels" list named rows "Source · Catalog", which read as if the catalog were the source.
struct MusicAudioSourceView: View {
    /// From Music Settings: only the order, to arrange it without a song playing.
    var orderOnly = false
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The source picked here, while it is tried.
    @State private var trying: MusicCandidate?
    @State private var editing = false
    #if os(iOS)
    @State private var detent: PresentationDetent = .medium
    #endif

    var body: some View {
        let music = store.music
        let sources = MusicAudioSources(music)
        let arranging = editing || orderOnly
        Group {
            #if os(macOS)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    IconTile(symbol: arranging ? "arrow.up.arrow.down" : "antenna.radiowaves.left.and.right", tint: Brand.accent, size: 32)
                    Text(orderOnly ? L10n.text("Play Order") : L10n.text("Audio Source")).font(.title3.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if !orderOnly {
                        Button(editing ? L10n.text("Done Editing") : L10n.text("Edit")) { toggleEditing() }
                            .accessibilityIdentifier("music.source.edit")
                    }
                    Button(L10n.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                Divider()
                list(sources, music: music, arranging: arranging)
            }
            .frame(width: 460, height: arranging ? 520 : min(620, 250 + 46 * CGFloat(max(1, sources.rows.count))))
            #elseif os(iOS)
            if orderOnly {
                // Pushed in Music Settings' stack, which titles it.
                list(sources, music: music, arranging: true)
            } else {
                NavigationStack {
                    list(sources, music: music, arranging: arranging)
                        .navigationTitle(L10n.text("Audio Source"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button(editing ? L10n.text("Done") : L10n.text("Edit")) { toggleEditing() }
                                    .fontWeight(editing ? .semibold : .regular)
                                    .accessibilityIdentifier("music.source.edit")
                            }
                            if !editing {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button(L10n.text("Done")) { dismiss() }.accessibilityIdentifier("music.sheet.done.source")
                                }
                            }
                        }
                }
                .presentationDetents([.medium, .large], selection: $detent)
            }
            #else
            NavigationStack { list(sources, music: music, arranging: arranging).navigationTitle(L10n.text("Audio Source")) }
            #endif
        }
        .onChange(of: music.busy) { _, busy in if !busy { trying = nil } }
        #if DEBUG
        .task {
            if UserDefaults.standard.bool(forKey: "qaAudioSourceEdit") { try? await Task.sleep(for: .seconds(1)); toggleEditing() }
            guard let name = MusicAudioSourceQA.pendingTry() else { return }
            try? await Task.sleep(for: .seconds(3))
            if let row = MusicAudioSources(store.music).rows.first(where: { $0.source.rawValue == name }) { pick(row) }
        }
        #endif
    }

    private func toggleEditing() {
        withAnimation(.smooth(duration: 0.3)) {
            editing.toggle()
            #if os(iOS)
            if editing { detent = .large }
            #endif
        }
    }

    private func list(_ sources: MusicAudioSources, music: MusicPlaybackSession, arranging: Bool) -> some View {
        List {
            if arranging {
                #if !os(tvOS)
                MusicSearchOrderSections()
                #endif
            } else {
                Section { hero(sources, music: music) }
                if sources.orderChanged, !music.busy {
                    Section {
                        Button { music.retry() } label: { Label(L10n.text("Retry in New Order"), menuIcon: "arrow.clockwise") }
                            .accessibilityIdentifier("music.source.retryOrder")
                    }
                }
                if !sources.rows.isEmpty {
                    Section {
                        ForEach(sources.rows) { row($0, sources: sources, music: music) }
                    } header: {
                        Text(L10n.text("Tried in This Order"))
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .environment(\.editMode, .constant(arranging ? .active : .inactive))
        #elseif os(macOS)
        .listStyle(.inset)
        #endif
        .animation(.smooth(duration: 0.3), value: sources.revision)
        .animation(.smooth(duration: 0.3), value: trying)
    }

    /// Sources › Music, where the recommended channels have their page: the sheet and Now Playing close first.
    private func showInSources() {
        dismiss()
        Task { @MainActor [store] in
            try? await Task.sleep(for: .milliseconds(350))
            store.music.presentsPlayer = false
            try? await Task.sleep(for: .milliseconds(350))
            store.section = .sites
            store.sourcesAnchor = "music"
        }
    }

    private func pick(_ row: MusicAudioSources.Row) {
        let music = store.music
        guard !row.isCurrent, !music.busy, let candidate = row.candidate else { return }
        trying = candidate
        music.choose(candidate)
        if !music.busy { trying = nil }
    }

    /// The quality is the star: its name, large, with a level glyph while it plays; what was measured; where from.
    @ViewBuilder private func hero(_ sources: MusicAudioSources, music: MusicPlaybackSession) -> some View {
        if let current = sources.current {
            let tier = MusicAudioSources.Tier(current.probe.format)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 10) {
                    Text(MusicAudioSources.heroTitle(current.probe.format))
                        .font(.title2.weight(.bold))
                        .foregroundStyle(current.degraded ? Brand.amber : tier == .lossy ? Color.primary : Brand.cyan)
                    MusicLevelGlyph(active: music.phase == .playing)
                        .frame(width: 17, height: 15)
                        .foregroundStyle(current.degraded ? Brand.amber : Brand.cyan)
                    Spacer(minLength: 0)
                }
                Text(MusicAudioSources.formatLine(current.probe.format)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                Text(sources.sourceLine(current.candidate)).font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else if let failure = music.failure {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text("Couldn't play")).font(.title2.weight(.bold))
                // Each source's own reason is in its row; the session's message only when there are no rows to read.
                Text(sources.rows.isEmpty ? failure
                     : sources.rows.allSatisfy({ $0.failed || $0.unavailable }) ? L10n.text("None of the sources could play this song.")
                     : L10n.text("Choose another source below."))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text(L10n.text("Finding audio…")).font(.body.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        }
    }

    private func row(_ row: MusicAudioSources.Row, sources: MusicAudioSources, music: MusicPlaybackSession) -> some View {
        let isTrying = trying != nil && trying == row.candidate
        let name = sources.name(row)
        return Button { pick(row) } label: {
            HStack(spacing: 12) {
                MonogramIcon(seed: name, label: SourceLabel(name), size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(name).font(.body).foregroundStyle(.primary).lineLimit(1)
                        if row.pinned { MusicLossyFirst.Pin() }
                    }
                    Text(sources.subtitle(row)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if isTrying {
                    ProgressView()
                        #if !os(tvOS)
                        .controlSize(.small)
                        #endif
                } else {
                    if row.isCurrent {
                        MusicLevelGlyph(active: music.phase == .playing).frame(width: 13, height: 11).foregroundStyle(Brand.cyan)
                    }
                    if let tag = MusicAudioSources.tag(row) { MusicSourceTag(text: tag, alert: row.failed) }
                }
            }
            .opacity(row.unavailable ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .glassRow()
        .disabled(row.unavailable || (music.busy && !isTrying && !row.isCurrent))
        .contextMenu {
            if case .failed(let error) = row.state {
                Button { pick(row) } label: { Label(L10n.text("Try Again"), menuIcon: "arrow.clockwise") }
                Text(error.localizedDescription)
            }
            if case .unavailable(let reason) = row.state { Text(reason) }
            if row.skipped { Text(MusicLossyFirst.skippedReason) }
            if !row.unavailable { MusicLossyFirst.MenuItem(source: row.source, music: music) }
            if CloudMusic.current?.channel(row.source) != nil {
                Button { music.preferences.disabled.insert(row.source) } label: { Label(L10n.text("Turn Off"), menuIcon: "minus.circle") }
                Button { showInSources() } label: { Label(L10n.text("Show in Sources"), menuIcon: "music.note.list") }
            }
        }
        .accessibilityHint(row.failedDescription ?? "")
    }
}

/// A source's state beside its name: one neutral capsule; a failure only adds a small amber dot.
struct MusicSourceTag: View {
    let text: String
    var alert = false
    var body: some View {
        HStack(spacing: 4) {
            if alert { Circle().fill(Brand.amber).frame(width: 5, height: 5) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Color.secondary.opacity(0.14), in: Capsule())
        .fixedSize()
    }
}

/// Three bars that move while music plays, still when paused or with Reduce Motion: drawn only while active.
struct MusicLevelGlyph: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`), as the skins' do.
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        let moving = active && !reduceMotion
        TimelineView(.animation(minimumInterval: nil, paused: !moving || scenePhase.hidesApp)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let gap = size.width * 0.2, width = (size.width - gap * 2) / 3
                for index in 0..<3 {
                    let level = moving ? (sin(time * (5.1 + Double(index) * 1.7) + Double(index) * 1.3) + 1) / 2 : [0.5, 0.9, 0.7][index]
                    let height = size.height * (0.28 + 0.72 * level)
                    let bar = CGRect(x: CGFloat(index) * (width + gap), y: size.height - height, width: width, height: height)
                    canvas.fill(Path(roundedRect: bar, cornerRadius: width / 2), with: .foreground)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The sources of the song playing, for the Audio Source sheet and Apple TV's menu, in the order they are asked in
/// (`MusicRoutes.current`), the one playing included.
@MainActor struct MusicAudioSources {
    enum State: Hashable {
        case played(MusicProbeResult)
        case untried
        case failed(MusicProviderError)
        /// The source can't play this song: it is off, or it has no version of it. The reason is the row's detail.
        case unavailable(String)
    }
    /// One source (owner 12-16: one row per source, its catalogs as tags), in the play order.
    struct Row: Identifiable, Hashable {
        let source: MusicProviderID
        /// The route picked when the row is tapped: the one playing or that played, else one not tried, else a failed one.
        let candidate: MusicCandidate?
        let state: State
        let isCurrent: Bool
        /// Its catalogs for this song, or all it serves when it has none of this song's.
        let catalogs: [MusicPlatform]
        /// Under Lossless First, it answered with complete lossy audio above the lossless source that plays.
        var skipped = false
        /// Marked "Use Even If Lossy".
        var pinned = false
        var id: String { source.rawValue }
        var failed: Bool { if case .failed = state { true } else { false } }
        var unavailable: Bool { if case .unavailable = state { true } else { false } }
        var failedDescription: String? {
            switch state {
            case .failed(let error): error.localizedDescription
            case .unavailable(let reason): reason
            default: skipped ? MusicLossyFirst.skippedReason : nil
            }
        }
    }
    /// Hi-Res (lossless beyond CD: 24-bit, or above 48 kHz), Lossless or Lossy.
    enum Tier {
        case hiRes, lossless, lossy
        init?(_ format: MusicAudioFormat) {
            guard format.codec != .unknown else { return nil }
            if !format.isLossless { self = .lossy }
            else if (format.bitDepth ?? 0) >= 24 || (format.sampleRate ?? 0) > 48_000 { self = .hiRes }
            else { self = .lossless }
        }
    }

    /// What plays now; nil while nothing does (it failed, or a source is still being found).
    let current: MusicPlaybackSelection?
    let rows: [Row]
    /// The play order changed since this song's source was found: the sheet offers to find it again in the new order.
    let orderChanged: Bool

    init(_ music: MusicPlaybackSession) {
        let current = music.failure == nil ? music.selection : nil
        var states: [(MusicCandidate, State)] = music.attempts.map { attempt in
            let state: State = switch attempt.outcome {
            case .playable(let probe): .played(probe)
            case .failed(let error): .failed(error)
            case .skipped: .untried
            }
            return (attempt.candidate, state)
        }
        if let current, !states.contains(where: { $0.0 == current.candidate }) { states.insert((current.candidate, .played(current.probe)), at: 0) }
        for candidate in music.selection?.untried ?? [] where !states.contains(where: { $0.0 == candidate }) { states.append((candidate, .untried)) }
        let routes = MusicRoutes.current.order
        // Every source in the play order, then any other that took part (a music extension's own song).
        var sources = MusicSearchOrder.providers(in: .current).filter(Self.exists)
        for (candidate, _) in states where !sources.contains(candidate.provider) { sources.append(candidate.provider) }
        let preferences = music.preferences, hasSong = music.track != nil || current != nil
        let searching = current == nil && music.failure == nil && music.busy
        var rows: [Row] = sources.compactMap { source in
            let mine = states.filter { $0.0.provider == source }
            let served = MusicPlatform.allCases.filter { platform in routes.contains { $0.provider == source && $0.platform == platform } }
            guard !mine.isEmpty else {
                guard hasSong else { return nil }
                // Still looking: no source has answered yet, which isn't the same as having no version (#10753).
                if searching, !served.isEmpty, !Self.isOff(source, preferences: preferences) {
                    return Row(source: source, candidate: nil, state: .untried, isCurrent: false, catalogs: served)
                }
                return Row(source: source, candidate: nil, state: .unavailable(Self.reason(source, catalogs: served, preferences: preferences)),
                           isCurrent: false, catalogs: served)
            }
            // Playing, then what played (the best first), then what is left to try, then what failed.
            func weight(_ item: (MusicCandidate, State)) -> Int {
                if item.0 == current?.candidate { return 0 }
                switch item.1 {
                case .played(let probe): return Tier(probe.format) == .lossy ? 2 : 1
                case .untried: return 3
                case .failed: return 4
                case .unavailable: return 5
                }
            }
            let pick = mine.enumerated().min { (weight($0.element), $0.offset) < (weight($1.element), $1.offset) }!.element
            let catalogs = served.filter { platform in mine.contains { $0.0.platform == platform } }
            return Row(source: source, candidate: pick.0, state: pick.1, isCurrent: pick.0 == current?.candidate,
                       catalogs: catalogs.isEmpty ? mine.map(\.0.platform) : catalogs)
        }
        // Lossless First passed over complete lossy audio from a source above the one playing: said so on its row.
        if let current, current.preference == .losslessPreferred, current.probe.format.isLossless,
           let playing = rows.firstIndex(where: \.isCurrent) {
            for index in rows.indices {
                rows[index].pinned = preferences.lossyFirst.contains(rows[index].source)
                guard index < playing, case .played(let probe) = rows[index].state, !probe.format.isLossless,
                      probe.completeness == .complete, !rows[index].pinned else { continue }
                rows[index].skipped = true
            }
        } else {
            for index in rows.indices { rows[index].pinned = preferences.lossyFirst.contains(rows[index].source) }
        }
        self.rows = rows
        self.current = current
        let resolved = music.resolvedOrder
        orderChanged = resolved != nil && resolved != MusicSearchOrder.providers(in: .current)
    }

    /// A source the listener has: a listed channel, an LX Music source in the library, a source marked music, a server.
    private static func exists(_ source: MusicProviderID) -> Bool {
        if let id = source.lxSourceID { return LXSourceLibrary.shared.sources.contains { $0.id == id } }
        if let id = source.spiderID { return MusicSpiders.shared.item(id) != nil }
        if let id = source.serverID { return MusicServerLibrary.shared.server(id) != nil }
        return CloudMusic.current?.channel(source) != nil
    }

    private static func isOff(_ source: MusicProviderID, preferences: MusicPreferences) -> Bool {
        if let id = source.lxSourceID {
            return !preferences.enabled(.lx) || LXSourceLibrary.shared.sources.first { $0.id == id }?.enabled != true
        }
        if source.isSpider { return !preferences.enabled(.spider) || !preferences.enabled(source) }
        return !preferences.enabled(source)
    }

    /// Why a source has no part in this song.
    private static func reason(_ source: MusicProviderID, catalogs: [MusicPlatform], preferences: MusicPreferences) -> String {
        if isOff(source, preferences: preferences) { return L10n.text("Turned off in Play Order.") }
        // A source marked music or a server finds the song by name: it has no catalog of its own to name.
        let named = catalogs.filter { $0 != .spider && $0 != .server }.map(\.name)
        if named.isEmpty { return L10n.text("This source doesn't have this song.") }
        return L10n.text("No %@ version of this song was found.", named.joined(separator: " / "))
    }

    /// Changes whenever what the sheet or the menu shows does.
    var revision: String {
        rows.map { row in
            let state = switch row.state { case .played: "p"; case .untried: "u"; case .failed: "f"; case .unavailable: "n" }
            return row.id + "=" + state + (row.isCurrent ? "*" : "")
        }.joined(separator: ",") + (orderChanged ? "!" : "")
    }

    /// The source's own name: the service, or the TVBox source a spider song comes from. Never the catalog.
    static func name(_ candidate: MusicCandidate) -> String {
        if candidate.platform == .spider, let source = MusicSpiders.shared.name(ofSong: candidate.songID) { return source }
        return candidate.provider.name
    }
    func name(_ candidate: MusicCandidate) -> String { Self.name(candidate) }
    func name(_ row: Row) -> String { row.candidate.map(Self.name) ?? row.source.name }

    /// What kind of source it is, in the app's own words; "Recommended", never built-in.
    static func kind(_ provider: MusicProviderID, platform: MusicPlatform? = nil) -> String {
        if provider.isLX { return L10n.text("LX Music Source") }
        if provider.isSpider { return L10n.text("On-Demand Source") }
        if provider.serverID != nil { return L10n.text("Music Server") }
        switch provider {
        case .extension: return L10n.text("Music Extension")
        default:
            if CloudMusic.current?.channel(provider) != nil { return L10n.text("Recommended Channels") }
            return platform.map(\.name) ?? ""
        }
    }
    /// The kind, then its catalogs: "Recommended Channels · Kuwo · NetEase Cloud Music".
    func subtitle(_ row: Row) -> String {
        ([Self.kind(row.source, platform: row.candidate?.platform)] + row.catalogs.filter { Self.catalogPlatform($0) }.map(\.name))
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "VKeys · QQ Music catalog": the source, and the catalog the song's ID comes from when it is one the app searches.
    func sourceLine(_ candidate: MusicCandidate) -> String {
        guard Self.catalogPlatform(candidate.platform) else { return name(candidate) }
        return name(candidate) + " · " + L10n.text("%@ catalog", candidate.platform.name)
    }
    private static func catalogPlatform(_ platform: MusicPlatform) -> Bool {
        switch platform {
        case .qq, .netease, .migu, .kuwo: true
        case .ext, .spider, .server, .local, .cloud: false
        }
    }

    /// "Hi-Res Lossless", "Lossless", "Lossy 320k".
    static func heroTitle(_ format: MusicAudioFormat) -> String {
        switch Tier(format) {
        case .hiRes: L10n.text("Hi-Res Lossless")
        case .lossless: L10n.text("Lossless")
        case .lossy: format.bitrate.map { L10n.text("Lossy %lldk", $0) } ?? L10n.text("Lossy")
        case nil: L10n.text("Quality to be confirmed")
        }
    }

    /// "FLAC · 24-bit · 48 kHz · Measured", "MP3 · 320 kbps · Measured": only what was read from the audio.
    static func formatLine(_ format: MusicAudioFormat) -> String {
        guard format.codec != .unknown else { return L10n.text("Quality to be confirmed") }
        var parts = [format.codec.name]
        if format.isLossless {
            if let depth = format.bitDepth { parts.append("\(depth)-bit") }
            if let rate = format.sampleRate { parts.append(khz(rate)) }
        } else if let bitrate = format.bitrate {
            parts.append("\(bitrate) kbps")
        } else if let rate = format.sampleRate {
            parts.append(khz(rate))
        }
        return (parts + [L10n.text("Measured")]).joined(separator: " · ")
    }
    private static func khz(_ rate: Int) -> String {
        let value = Double(rate) / 1000
        return (value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)) + " kHz"
    }

    /// The row's tag: its state's, or "Lossy · Skipped" when Lossless First passed over it.
    static func tag(_ row: Row) -> String? { row.skipped ? L10n.text("Lossy · Skipped") : tag(row.state) }

    /// The state tag: "Hi-Res", "Lossless", "Lossy", "Not Tried", "Timed Out", "Failed".
    static func tag(_ state: State) -> String? {
        switch state {
        case .played(let probe):
            switch Tier(probe.format) {
            case .hiRes: L10n.text("Hi-Res")
            case .lossless: L10n.text("Lossless")
            case .lossy: L10n.text("Lossy")
            case nil: nil
            }
        case .untried: L10n.text("Not Tried")
        case .failed(.timeout): L10n.text("Timed Out")
        case .failed: L10n.text("Failed")
        case .unavailable: L10n.text("N/A")
        }
    }
}

#if DEBUG
/// `-qaAudioSource 1` opens the Audio Source sheet once, 2 s after iPhone's Now Playing or the Mac's music bar appears;
/// `-qaAudioSourceTry <source>` then picks that source 3 s after the sheet opens (with `-qaMusicSources`, App/MusicQADemo.swift);
/// `-qaAudioSourceEdit 1` turns on Edit.
@MainActor enum MusicAudioSourceQA {
    private static var opened = false, tried = false
    static func open(_ shows: Binding<Bool>) async {
        guard !opened, UserDefaults.standard.bool(forKey: "qaAudioSource") else { return }
        opened = true
        try? await Task.sleep(for: .seconds(2))
        shows.wrappedValue = true
    }
    static func pendingTry() -> String? {
        guard !tried, let name = UserDefaults.standard.string(forKey: "qaAudioSourceTry") else { return nil }
        tried = true
        return name
    }
}
#endif

/// Quality preference and the channels to use.
struct MusicSettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    // Present from the page root: Form sections are flattened into multiple rows.
    @State private var editingLyricsMirror = false
    @State private var editingLyricsLook = false
    #if os(macOS)
    @State private var editsLayout = false
    #endif
    @State private var editingLyricsServer = false
    @State private var showsSound = false
    @State private var showsOrder = false
    @StoredSetting(MusicQueue.previousAlwaysTrackKey) private var previousAlwaysTrack = false
    #if os(tvOS)
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @StoredSetting(MusicRemoteSkipsSongs.key) private var remoteSkipsSongs = false
    #elseif os(iOS)
    @StoredSetting(MusicRemoteControl.lyricLineKey) private var lyricsInNowPlaying = false
    @StoredSetting(MusicRemoteControl.lyricModeKey) private var lyricMode = "full"
    @StoredSetting(MusicLyricsAutoHide.key) private var lyricsAutoHide = false
    @StoredSetting(MusicCoverLyrics.key) private var lyricsUnderCover = false
    #endif

    private static var qualityNote: String {
        L10n.text("Hi-Res first asks for 24-bit or above-48 kHz lossless where a channel has it, then lossless. Lossless first plays the best lossy stream, marked as such, when no channel has lossless audio. Lossless only stops instead.")
    }

    /// Cycles one per-place quality through Follow Default and every choice, for Apple TV's one-press rows (#8155).
    private static func nextSlotQuality(after current: MusicQualityPreference?) -> MusicQualityPreference? {
        let choices: [MusicQualityPreference?] = [nil] + MusicQualityPreference.allCases.map { Optional($0) }
        let index = choices.firstIndex(of: current) ?? 0
        return choices[(index + 1) % choices.count]
    }

    var body: some View {
        @Bindable var music = store.music
        #if os(tvOS)
        // A page like Settings' own, over the whole screen: a tvOS sheet is a small card that cut the
        // channels off. Quality steps through its choices; Menu closes the page.
        ScrollViewReader { proxy in
        TVSettingsSubpage(symbol: "slider.horizontal.3", title: L10n.text("Music Settings")) {
            TVSettingsSection(footer: Self.qualityNote) {
                TVSettingsAction(title: L10n.text("Audio Quality"), value: music.preferences.quality.name) {
                    let choices = MusicQualityPreference.allCases
                    music.preferences.quality = choices[((choices.firstIndex(of: music.preferences.quality) ?? 0) + 1) % choices.count]
                }
                // Wi‑Fi, cellular and download quality, each following the default until chosen (#8155).
                ForEach(MusicQualitySlot.allCases) { slot in
                    TVSettingsAction(title: slot.title, value: music.preferences[slot]?.name ?? L10n.text("Follow Default")) {
                        music.preferences[slot] = Self.nextSlotQuality(after: music.preferences[slot])
                    }
                }
            }
            // Equalizer, effects, volume levelling and crossfade (#1861, #4396, #4407, #4480); all off until turned on.
            // Over the page, as Lyrics Mirror's editor is: this page is itself presented, with no stack to push on.
            TVSettingsSection {
                Button { showsSound = true } label: {
                    TVSettingsRowLabel(title: L10n.text("Sound"), value: MusicSoundController.shared.summary, chevron: true)
                }
                .glassRow()
            }
            // How Now Playing looks; also in the player's transport bar.
            TVSettingsSection(footer: AccountStore.shared.isPro ? nil : MusicSkinAccess.shared.note) {
                TVSettingsAction(title: L10n.text("Player Style"), value: MusicPlayerSkin.shown(skin).name) {
                    let choices = MusicPlayerSkin.offered
                    skin = choices[((choices.firstIndex(of: MusicPlayerSkin.shown(skin)) ?? 0) + 1) % choices.count]
                }
            }
            // What Left and Right do in Now Playing (#4397).
            TVSettingsSection(footer: L10n.text("Clicking left or right on the remote in Now Playing goes to the previous or next song, as in Apple Music, instead of back or ahead 10 seconds.")) {
                TVSettingsToggle(title: L10n.text("Left and Right Change Songs"), isOn: $remoteSkipsSongs)
            }
            TVSettingsSection(footer: L10n.text("Previous goes to the song before however far into this one you are, instead of restarting it once a few seconds have played.")) {
                TVSettingsToggle(title: L10n.text("Previous Always Goes to Previous Song"), isOn: $previousAlwaysTrack)
            }
            // The order music sources are asked in (owner 12-16).
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Play Order")) { showsOrder = true }
            }
            // The lyrics' face, size, colours and next line (#4604, #4848), with a preview.
            TVSettingsSection(title: L10n.text("Lyrics")) {
                TVSettingsAction(title: L10n.text("Lyrics Appearance"), value: Self.lookValue) { editingLyricsLook = true }
                    .accessibilityIdentifier("music.lyricsLook.open")
            }
            MusicOnlineLyricsSection { editingLyricsMirror = true }
            MusicLyricsServerSection { editingLyricsServer = true }
            // Where songs come from is on the Sources page, with the app's other sources: this row goes there.
            TVSettingsSection(footer: Self.sourcesNote) {
                Button(action: openSources) {
                    TVSettingsRowLabel(title: L10n.text("Music Sources"), value: L10n.text("Sources"), chevron: true)
                }
                .glassRow()
                .accessibilityIdentifier("music.settings.sources")
                .id("music.settings.sources")
            }
        }
        .fullScreenCover(isPresented: $editingLyricsMirror) { MusicLyricsMirrorEditor() }
        .fullScreenCover(isPresented: $editingLyricsLook) { MusicLyricsSettingsView() }
        .fullScreenCover(isPresented: $editingLyricsServer) { MusicLyricsServerEditor() }
        .fullScreenCover(isPresented: $showsSound) { MusicSoundView() }
        .fullScreenCover(isPresented: $showsOrder) { MusicSearchOrderView() }
        #if DEBUG
        // `-qaLyricsLook 1` opens Lyrics Appearance, `-qaLyricsServer 1` My Lyrics Server, for screenshots.
        .task {
            if UserDefaults.standard.bool(forKey: "qaLyricsLook") { editingLyricsLook = true }
            if UserDefaults.standard.bool(forKey: "qaLyricsServer") { editingLyricsServer = true }
            // `-qaOpenMusicSources 1` presses Music Sources, which closes this page and opens Sources › Music.
            if UserDefaults.standard.bool(forKey: "qaOpenMusicSources") {
                try? await Task.sleep(for: .seconds(2))
                openSources()
            }
        }
        #endif
        #if DEBUG
        // `-qaMusicSettingsScroll 1` scrolls down to Music Sources for screenshots.
        .task {
            guard UserDefaults.standard.string(forKey: "qaMusicSettingsScroll") != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            proxy.scrollTo("music.settings.sources", anchor: .center)
        }
        #endif
        }
        #else
        MusicSheet(title: L10n.text("Music Settings"), symbol: "slider.horizontal.3") {
            ScrollViewReader { proxy in
            Form {
                Section {
                    Picker(L10n.text("Audio Quality"), selection: $music.preferences.quality) {
                        ForEach(MusicQualityPreference.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    // Wi‑Fi, cellular and download quality, each following the default until chosen (#8155).
                    ForEach(MusicQualitySlot.allCases) { slot in
                        MusicSlotQualityPicker(slot: slot, selection: Binding(get: { music.preferences[slot] },
                                                                             set: { music.preferences[slot] = $0 }))
                    }
                } footer: {
                    Text(Self.qualityNote)
                }
                // Equalizer, effects, volume levelling and crossfade (#1861, #4396, #4407, #4480); all off until turned on.
                Section {
                    #if os(iOS)
                    NavigationLink { MusicSoundForm().navigationTitle(L10n.text("Sound")).navigationBarTitleDisplayMode(.inline) } label: { soundRow }
                    #else
                    Button { showsSound = true } label: { soundRow.contentShape(Rectangle()) }.buttonStyle(.plain)
                    #endif
                }
                MusicPlayerStyleSection()
                Section {
                    Toggle(L10n.text("Previous Always Goes to Previous Song"), isOn: $previousAlwaysTrack).settingsSwitch()
                        .accessibilityIdentifier("music.previousAlwaysTrack")
                } footer: {
                    Text(L10n.text("Previous goes to the song before however far into this one you are, instead of restarting it once a few seconds have played."))
                }
                // The order music sources are asked in (owner 12-16), also from the Audio Source sheet.
                Section {
                    #if os(iOS)
                    NavigationLink { MusicSearchOrderPage() } label: { MusicSearchOrderLabel() }
                    #else
                    Button { showsOrder = true } label: { MusicSearchOrderLabel() }.buttonStyle(.plain)
                    #endif
                }
                // The Music page's sections, in the viewer's own order (#9128).
                Section {
                    #if os(iOS)
                    NavigationLink(L10n.text("Edit Layout")) { MusicHomeLayoutEditor() }
                        .accessibilityIdentifier("music.settings.layout")
                    #else
                    Button { editsLayout = true } label: {
                        HStack {
                            Text(L10n.text("Edit Layout"))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.settings.layout")
                    #endif
                }
                // The lyrics' face, size, colours, next line and floating lyrics (#4604, #4848, #5169), with a preview.
                Section {
                    Button { editingLyricsLook = true } label: {
                        HStack {
                            Text(L10n.text("Lyrics Appearance"))
                            Spacer()
                            Text(Self.lookValue).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.lyricsLook.open")
                } header: {
                    Text(L10n.text("Lyrics"))
                } footer: {
                    Text(L10n.text("Font, size, colors, line spacing, the next line and floating lyrics."))
                }
                #if os(iOS)
                // #9276: the line being sung without opening the lyrics. Off unless switched on.
                Section {
                    Toggle(L10n.text("Lyrics Under the Cover"), isOn: $lyricsUnderCover).settingsSwitch()
                        .accessibilityIdentifier("music.lyricsUnderCover")
                } footer: {
                    Text(L10n.text("In the Standard player held upright, shows the line being sung and the next ones under the song's title when its lyrics are timed. Tap them to open the lyrics."))
                }
                // #8165: the lyrics left alone while a song plays. Off unless switched on.
                Section {
                    Toggle(L10n.text("Auto-Hide Controls in Lyrics"), isOn: $lyricsAutoHide).settingsSwitch()
                        .accessibilityIdentifier("music.lyricsAutoHide")
                } footer: {
                    Text(L10n.text("With the lyrics open while a song plays, the title, progress bar and buttons fade after 3 seconds. Tap to bring them back."))
                }
                // #5249: the car's Now Playing screen has no lyrics of its own. Off unless switched on.
                Section {
                    Toggle(L10n.text("Lyrics in Now Playing"), isOn: $lyricsInNowPlaying).settingsSwitch()
                        .accessibilityIdentifier("music.lyricsInNowPlaying")
                    if lyricsInNowPlaying {
                        Picker(L10n.text("CarPlay Long Lines"), selection: $lyricMode) {
                            Text(L10n.text("Scrolling")).tag("scrolling")
                            Text(L10n.text("Full Line")).tag("full")
                        }.accessibilityIdentifier("music.lyricsInNowPlayingMode")
                    }
                } footer: {
                    Text(L10n.text("Shows the line being sung as the title in CarPlay and on the Lock Screen, with the song and artist under it."))
                }
                #endif
                MusicOnlineLyricsSection { editingLyricsMirror = true }
                MusicLyricsServerSection { editingLyricsServer = true }
                // Where songs come from is on the Sources page, with the app's other sources: this row goes there.
                Section {
                    #if os(iOS)
                    // Push onto Music Settings' own stack so Back returns here instead of More (#10665).
                    RouteLink { SourcesLibraryView(page: .music) } label: {
                        HStack {
                            Text(L10n.text("Music Sources"))
                            Spacer()
                            Text(L10n.text("Sources")).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("music.settings.sources")
                    .id("music.settings.sources")
                    #else
                    Button(action: openSources) {
                        HStack {
                            Text(L10n.text("Music Sources"))
                            Spacer()
                            Text(L10n.text("Sources")).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.settings.sources")
                    .id("music.settings.sources")
                    #endif
                } footer: {
                    Text(Self.sourcesNote)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            #if DEBUG
            // `-qaMusicSettingsScroll <id>` scrolls to a row for screenshots, such as `music.settings.addFolder`.
            .task {
                guard let id = UserDefaults.standard.string(forKey: "qaMusicSettingsScroll") else { return }
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo(id, anchor: .bottom)
            }
            #endif
            }
        }
        .sheet(isPresented: $editingLyricsMirror) { MusicLyricsMirrorEditor() }
        .sheet(isPresented: $editingLyricsLook) { MusicLyricsSettingsView() }
        .sheet(isPresented: $editingLyricsServer) { MusicLyricsServerEditor() }
        #if os(macOS)
        .sheet(isPresented: $showsSound) { MusicSoundView() }
        .sheet(isPresented: $showsOrder) { MusicSearchOrderPage() }
        .sheet(isPresented: $editsLayout) {
            MusicSheet(title: L10n.text("Edit Layout"), symbol: "rectangle.grid.1x2") { MusicHomeLayoutEditor() }
        }
        #endif
        #if DEBUG
        // `-qaLyricsLook 1` opens Lyrics Appearance, `-qaLyricsServer 1` My Lyrics Server, for screenshots.
        .task {
            if UserDefaults.standard.bool(forKey: "qaLyricsLook") { editingLyricsLook = true }
            if UserDefaults.standard.bool(forKey: "qaLyricsServer") { editingLyricsServer = true }
            // `-qaOpenMusicSources 1` presses Music Sources, which closes this page and opens Sources › Music.
            if UserDefaults.standard.bool(forKey: "qaOpenMusicSources") {
                try? await Task.sleep(for: .seconds(2))
                openSources()
            }
        }
        #endif
        #endif
    }

    private static var sourcesNote: String {
        #if os(tvOS)
        L10n.text("LX Music sources, music extensions and music servers are on the Sources page, with your other sources.")
        #else
        L10n.text("LX Music sources, music extensions, music servers and local music are on the Sources page, with your other sources.")
        #endif
    }

    /// Closes Music Settings and opens Sources at its Music section, where LX Music sources, extensions and servers are
    /// added and managed. The tab changes once the sheet has started closing, and Sources scrolls once it shows.
    private func openSources() {
        dismiss()
        Task { @MainActor [store] in
            try? await Task.sleep(for: .milliseconds(300))
            store.section = .sites
            store.sourcesAnchor = "music"
        }
    }

    /// Default while every lyrics option is the style's own, Custom otherwise.
    private static var lookValue: String {
        MusicLyricsLook.shared.appearance.isStandard ? L10n.text("Default") : L10n.text("Custom")
    }

    #if !os(tvOS)
    private var soundRow: some View {
        HStack {
            Label(L10n.text("Sound"), systemImage: "slider.vertical.3")
            Spacer()
            Text(MusicSoundController.shared.summary).foregroundStyle(.secondary).lineLimit(1)
            #if os(macOS)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .accessibilityIdentifier("music.settings.sound")
    }
    #endif

}

/// A sheet's frame: on the Mac a header with the sheet's symbol, title and Done, since a navigation
/// bar in a Mac sheet is an empty strip; elsewhere a titled navigation stack.
struct MusicSheet<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @State private var stack = RoutePath()
    #endif
    #if os(macOS)
    /// The appearance of the sheet's own window, which follows the system.
    private static var windowScheme: ColorScheme {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
    #endif

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, tint: Brand.accent, size: 32)
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                Button(L10n.text("Done")) { dismiss() }
                    .accessibilityIdentifier("music.sheet.done.\(symbol)")
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            content
        }
        .frame(minWidth: 480, minHeight: 420)
        // Now Playing is always dark with white ink, and a sheet presented from it inherits both; the
        // sheet's window follows the system instead, so in light appearance the labels came out white
        // on white (#8407). Read the window's appearance back in.
        // `AppColorScheme`, as `.primary` alone is the inherited white again.
        .modifier(AppColorScheme(scheme: Self.windowScheme))
        // And the player's white tint, which a form's menus and buttons are written in (#10581).
        .tint(Brand.accent)
        #elseif os(iOS)
        @Bindable var stack = self.stack
        NavigationStack(path: $stack.path) {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done")) { dismiss() }
                            .accessibilityIdentifier("music.sheet.done.\(symbol)")
                    }
                }
                .routeDestinations()
        }
        .environment(\.openRoute, stack.opener)
        .environment(\.swapRoute, stack.swapper)
        #else
        NavigationStack {
            content
                .navigationTitle(title)
        }
        #endif
    }
}

/// Moves the lyrics earlier or later against the audio, in half seconds, remembered per song.
struct MusicLyricsTiming: View {
    @Environment(Store.self) private var store
    var body: some View {
        let music = store.music
        HStack(spacing: 12) {
            Button { music.adjustLyrics(by: -0.5) } label: { Label(L10n.text("Lyrics Later"), systemImage: "minus") }
                .controlButton()
            Text(music.lyricsOffset == 0 ? L10n.text("Lyrics in sync") : String(format: "%+.1f s", music.lyricsOffset))
                .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 110)
            Button { music.adjustLyrics(by: 0.5) } label: { Label(L10n.text("Lyrics Earlier"), systemImage: "plus") }
                .controlButton()
            if music.lyricsOffset != 0 {
                Button(L10n.text("Reset")) { music.resetLyricsOffset() }.controlButton()
            }
        }
        .labelStyle(.titleAndIcon)
        .frame(maxWidth: .infinity)
    }
}

#if !os(tvOS)
/// A thin bar that thickens while dragged, with elapsed and the song's whole length under it (#10047). A tap on the
/// length counts down what is left instead, and back; the choice is kept.
/// The position follows the finger and holds at the target until the seek lands.
struct MusicScrubber: View {
    @Environment(Store.self) private var store
    /// No dots: a dotted `@AppStorage` key doesn't redraw on iOS 17.
    @AppStorage("musicShowsTimeLeft") private var showsTimeLeft = false
    @State private var dragging: Double?
    /// Where a drag began: the song's place on the bar and the finger's x. A drag moves from there by the finger's
    /// travel, as the video player's bar does, instead of jumping to where the finger landed (#2485); a tap still
    /// goes to its point.
    @State private var origin: (fraction: Double, x: CGFloat)?

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let position = dragging.map { $0 * total } ?? min(music.seekingTo ?? music.position, total)
        let fraction = total > 0 ? min(1, max(0, position / total)) : 0
        VStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    // A rectangle clipped to the track's capsule, not a capsule of its own: a capsule
                    // narrower than the bar's height draws as a lens, so the fill's left end came out
                    // pointed and lost the bar's rounded corner at the start of playback (#2617).
                    Rectangle().fill(.white.opacity(dragging == nil ? 0.78 : 1))
                        .frame(width: max(0, proxy.size.width * fraction))
                }
                .frame(height: dragging == nil ? 7 : 12)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let width = proxy.size.width
                        guard total > 0, width > 0 else { return }
                        let start = origin ?? (fraction, value.startLocation.x)
                        origin = start
                        dragging = min(1, max(0, start.fraction + Double((value.location.x - start.x) / width)))
                    }
                    .onEnded { value in
                        defer { dragging = nil; origin = nil }
                        let width = proxy.size.width
                        guard total > 0, width > 0 else { return }
                        let tapped = hypot(value.translation.width, value.translation.height) < 6
                        let target = tapped ? min(1, max(0, Double(value.startLocation.x / width))) : dragging
                        if let target { music.seek(to: target * total) }
                    })
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 22)
            HStack {
                Text(MusicTime.text(position))
                Spacer()
                let end = total <= 0 ? "--:--" : showsTimeLeft ? "-" + MusicTime.text(total - position) : MusicTime.text(total)
                Button { showsTimeLeft.toggle() } label: {
                    // Room for a thumb around the small digits, without moving anything.
                    Text(end).padding(.leading, 24).padding(.vertical, 10).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.leading, -24).padding(.vertical, -10)
                .disabled(total <= 0)
                .accessibilityLabel(L10n.text(showsTimeLeft ? "Time Left" : "Duration"))
                .accessibilityValue(end)
                .accessibilityIdentifier("music.timeLeft")
            }
            .font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
        }
        .disabled(!music.hasStream || total == 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Playback Position"))
        .accessibilityValue(MusicTime.text(position) + " / " + MusicTime.text(total))
        .accessibilityAdjustableAction { direction in
            music.skip(by: direction == .increment ? 10 : -10)
        }
    }
}
#endif

/// The LX Music custom sources, on their page off Sources › Music (`MusicSourcesPage`): add one by address (or from
/// a file on iPhone, iPad and Mac), turn each on or off, remove it. Adding runs the script once to read which catalogs
/// it covers.
@MainActor @Observable final class MusicLXSourcesModel {
    private(set) var sources: [LXSource] = LXSourceLibrary.shared.sources
    private(set) var busy = false
    var message: String?
    var failed = false
    /// Bumps when a new source is added, for the Add sheet to close.
    private(set) var addedCount = 0

    static var note: String {
        L10n.text("Scripts made for LX Music's custom sources. They are asked for a song's audio in the search order (Music Settings › Search Order), for QQ Music, NetEase Cloud Music, Kuwo and Migu songs. Yingxia includes none: add only sources you trust.")
    }

    func add(address text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = URL(string: trimmed), url.host() != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            report(TVError.invalidURL); return
        }
        run { try await LXSourceLibrary.shared.add(script: LXSourceLibrary.download(url), origin: url) }
    }

    /// Every picked file, one after another (#7011: the music picker took one file where the video
    /// sources' picker takes many); one that fails names its file and the rest still go in.
    func add(files: [URL]) {
        run(files.map { file -> @MainActor () async throws -> LXSource in
            {
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let data = try ImportedFiles.read(file)
                guard let script = String(data: data, encoding: .utf8) else { throw TVError.unsupported(L10n.text("This file is not an LX Music source.")) }
                return try await LXSourceLibrary.shared.add(script: script, origin: nil)
            }
        }, names: files.map(\.lastPathComponent))
    }

    func reportImportFailure(_ message: String) { failed = true; self.message = message }

    var updateCount: Int { sources.filter { $0.origin != nil }.count }

    func reload() { sources = LXSourceLibrary.shared.sources }

    func updateAll() {
        guard !busy else { return }
        busy = true; message = nil
        Task {
            let failures = await LXSourceLibrary.shared.refreshAll()
            reload()
            RefreshFailures.shared.replace([.lxSource], with: failures)
            failed = !failures.isEmpty
            message = SourceRefresh.notice(failures) ?? L10n.text("Refreshed.")
            busy = false
        }
    }

    func enabled(_ source: LXSource) -> Binding<Bool> {
        Binding(get: { self.sources.first { $0.id == source.id }?.enabled ?? false }, set: { on in
            LXSourceLibrary.shared.setEnabled(source.id, on)
            self.sources = LXSourceLibrary.shared.sources
        })
    }

    func remove(_ source: LXSource) {
        LXSourceLibrary.shared.remove(source.id)
        sources = LXSourceLibrary.shared.sources
        message = nil
    }

    /// Sources are asked in the list's order; this one first from the next song on (#1537).
    func moveToTop(_ source: LXSource) {
        LXSourceLibrary.shared.moveToTop(source.id)
        withAnimation(.smooth) { sources = LXSourceLibrary.shared.sources }
    }

    /// A source's `origin` is the address it came from; only then can its script be fetched again (#1436).
    func canUpdate(_ source: LXSource) -> Bool { source.origin != nil }

    func update(_ source: LXSource) {
        guard canUpdate(source), !busy else { return }
        busy = true; message = nil; failed = false
        Task {
            do {
                let result = try await LXSourceLibrary.shared.update(source.id)
                sources = LXSourceLibrary.shared.sources
                RefreshFailures.shared.update(.lxSource, source.id, failure: nil)
                message = MusicLXSourcesModel.updateMessage(result)
            } catch {
                RefreshFailures.shared.update(.lxSource, source.id, failure: SourceRefresh.failure(.lxSource, item: source.id, name: source.info.name, error))
                report(error)
            }
            busy = false
        }
    }

    /// What an update did: a new version, or nothing because the address still serves the same script.
    static func updateMessage(_ result: (source: LXSource, changed: Bool)) -> String {
        result.changed ? L10n.text("Updated “%@”.", result.source.info.name) : L10n.text("“%@” is up to date.", result.source.info.name)
    }

    func isFirst(_ source: LXSource) -> Bool { sources.first?.id == source.id }

    /// Why the source's last update failed, in place of its details.
    static func failure(_ source: LXSource) -> String? { RefreshFailures.shared.failure(.lxSource, source.id)?.reason }

    static func detail(_ source: LXSource) -> String {
        ([source.info.version] + [source.platforms.map(\.name).joined(separator: ", ")]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func run(_ work: @escaping @MainActor () async throws -> LXSource) { run([work]) }

    /// The picked files in turn, under the one busy flag: calling `add` per file would drop every file
    /// after the first while the first is still being read. `addedCount` bumps once at the end, so the
    /// Add sheet closes when the batch is done, not after its first file; a failure is kept and named.
    private func run(_ works: [@MainActor () async throws -> LXSource], names: [String] = []) {
        guard !busy, !works.isEmpty else { return }
        busy = true; message = nil; failed = false
        Task {
            var failures: [String] = []
            var addedNew = 0
            for (index, work) in works.enumerated() {
                do {
                    let added = Set(sources.map(\.id))
                    let source = try await work()
                    sources = LXSourceLibrary.shared.sources
                    message = added.contains(source.id) ? L10n.text("“%@” is already added.", source.info.name) : L10n.text("Added “%@”.", source.info.name)
                    if !added.contains(source.id) { addedNew += 1 }
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failures.append(names.indices.contains(index) ? "\(names[index]): \(reason)" : reason)
                }
            }
            if !failures.isEmpty { message = failures.joined(separator: "\n"); failed = true }
            if addedNew > 0 { addedCount += addedNew }
            busy = false
        }
    }

    private func report(_ error: Error) {
        failed = true
        message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

#if os(tvOS)
struct MusicLXSourcesSection: View {
    @State private var model = MusicLXSourcesModel()
    @State private var address = ""
    var body: some View {
        TVSettingsSection(footer: [model.message, MusicLXSourcesModel.note].compactMap { $0 }.joined(separator: "\n\n")) {
            if model.updateCount > 0 {
                TVSettingsAction(title: L10n.text("Update All (%lld)", model.updateCount), busy: model.busy) { model.updateAll() }
                    .disabled(model.busy)
            }
            ForEach(model.sources) { source in
                TVSettingsToggle(title: source.info.name, detail: MusicLXSourcesModel.failure(source) ?? MusicLXSourcesModel.detail(source), isOn: model.enabled(source))
                if !model.isFirst(source) {
                    TVSettingsAction(title: L10n.text("Move “%@” to Top", source.info.name)) { model.moveToTop(source) }
                }
                if model.canUpdate(source) {
                    TVSettingsAction(title: L10n.text("Update “%@”", source.info.name)) { model.update(source) }
                }
                TVSettingsAction(title: L10n.text("Remove “%@”", source.info.name), destructive: true) { model.remove(source) }
            }
            // Apple TV has no files to pick: sources come from an address.
            TVSettingsField(title: L10n.text("Add from Address"), text: $address)
                .disabled(model.busy)
                .onChange(of: address) { _, text in
                    guard !text.isEmpty else { return }
                    model.add(address: text)
                    address = ""
                }
        }
        .onReceive(NotificationCenter.default.publisher(for: LXSourceLibrary.changed)) { _ in model.reload() }
    }
}
#else
struct MusicLXSourcesSection: View {
    @State private var model = MusicLXSourcesModel()
    @State private var address = ""
    @State private var importing = false
    var body: some View {
        Section {
            ForEach(model.sources) { source in
                // The trash inside the switch's label: after the switch, it pushed the switch out of line with the channels'.
                Toggle(isOn: model.enabled(source)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.info.name)
                            if let failure = MusicLXSourcesModel.failure(source) {
                                Text(failure).font(.caption).foregroundStyle(Brand.amber).lineLimit(2)
                            } else {
                                Text(MusicLXSourcesModel.detail(source)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) { model.remove(source) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("Remove “%@”", source.info.name))
                    }
                }
                .settingsSwitch()
                .contextMenu {
                    if !model.isFirst(source) {
                        Button { model.moveToTop(source) } label: { Label(L10n.text("Move to Top"), menuIcon: "pin") }
                    }
                    if model.canUpdate(source) {
                        Button { model.update(source) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
                    }
                    Button(role: .destructive) { model.remove(source) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                }
                .accessibilityAction(named: L10n.text("Remove “%@”", source.info.name)) { model.remove(source) }
                .accessibilityAction(named: L10n.text("Move to Top")) { model.moveToTop(source) }
            }
            HStack {
                TextField(L10n.text("Source address"), text: $address)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    .onSubmit(add)
                if model.busy { ProgressView().appControlSize(.small) }
                else { Button(L10n.text("Add"), action: add).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            Button(L10n.text("Add from File…")) { importing = true }.disabled(model.busy)
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(model.failed ? Brand.amber : Color.secondary)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(MusicLXSourcesModel.note)
                if model.sources.count > 1 {
                    #if os(macOS)
                    Text(L10n.text("They are asked from the top down. Control-click one to move it to the top."))
                    #else
                    Text(L10n.text("They are asked from the top down. Touch and hold one to move it to the top."))
                    #endif
                }
            }
        }
        .copyingFileImporter(isPresented: $importing, allowedContentTypes: [.javaScript, .plainText, .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files) where !files.isEmpty: model.add(files: files)
            case .success: model.reportImportFailure(L10n.text("Import failed: %@", L10n.text("No file was handed over.")))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): model.reportImportFailure(L10n.text("Import failed: %@", error.localizedDescription))
            }
        }
    }

    private func add() {
        model.add(address: address)
        address = ""
    }
}
#endif

/// The music extensions, on their page off Sources › Music: Listenify-format scripts (such as allfm.js) and individual
/// musicdl Python sources. Add one by address (or from a file on iPhone, iPad and Mac), turn each on or off, remove
/// it. Their lists show on the Music page, which reloads their shelves after a change; their songs show in Music search.
@MainActor @Observable final class MusicExtensionsModel {
    private(set) var items: [MusicExtension] = MusicExtensionLibrary.shared.extensions
    private(set) var busy = false
    var message: String?
    var failed = false
    /// Bumps when a new extension is added, for the Add sheet to close.
    private(set) var addedCount = 0
    /// Called after a change, to refresh the Music page's shelves.
    var changed: () -> Void = {}

    static var note: String {
        L10n.text("Add a Listenify extension (.js) or a single musicdl Python source file (.py). Folders aren't supported. You can paste a direct link or a GitHub file link. Extensions can add charts, playlists and search results. Some use your LX Music sources for playback. Yingxia includes no extensions. Only add scripts you trust.")
    }

    func add(address text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = URL(string: trimmed), url.host() != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            report(TVError.invalidURL); return
        }
        run { try await MusicExtensionLibrary.shared.add(script: MusicExtensionLibrary.download(url), origin: url) }
    }

    /// Every picked file, one after another (#7011: the music picker took one file where the video
    /// sources' picker takes many); one that fails names its file and the rest still go in.
    func add(files: [URL]) {
        run(files.map { file -> @MainActor () async throws -> MusicExtension in
            {
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let data = try ImportedFiles.read(file)
                guard let script = String(data: data, encoding: .utf8) else { throw TVError.unsupported(L10n.text("This file is not a music extension.")) }
                return try await MusicExtensionLibrary.shared.add(script: script, origin: nil, fileName: file.lastPathComponent)
            }
        }, names: files.map(\.lastPathComponent))
    }

    func reportImportFailure(_ message: String) { failed = true; self.message = message }

    var updateCount: Int { items.filter { $0.origin != nil }.count }

    func reload() { items = MusicExtensionLibrary.shared.extensions }

    func updateAll() {
        guard !busy else { return }
        busy = true; message = nil
        Task {
            let failures = await MusicExtensionLibrary.shared.refreshAll()
            reload()
            RefreshFailures.shared.replace([.musicExtension], with: failures)
            failed = !failures.isEmpty
            message = SourceRefresh.notice(failures) ?? L10n.text("Refreshed.")
            changed()
            busy = false
        }
    }

    func update(_ item: MusicExtension) {
        guard item.origin != nil, !busy else { return }
        busy = true; message = nil; failed = false
        Task {
            do {
                let result = try await MusicExtensionLibrary.shared.update(item.id)
                reload()
                RefreshFailures.shared.update(.musicExtension, item.id, failure: nil)
                message = result.changed ? L10n.text("Updated “%@”.", result.item.name) : L10n.text("“%@” is up to date.", item.name)
                if result.changed { changed() }
            } catch {
                RefreshFailures.shared.update(.musicExtension, item.id, failure: SourceRefresh.failure(.musicExtension, item: item.id, name: item.name, error))
                failed = true
                message = L10n.text("%@ could not be refreshed; its last copy stays in use.", item.name)
            }
            busy = false
        }
    }

    func enabled(_ item: MusicExtension) -> Binding<Bool> {
        Binding(get: { self.items.first { $0.id == item.id }?.enabled ?? false }, set: { on in
            MusicExtensionLibrary.shared.setEnabled(item.id, on)
            self.items = MusicExtensionLibrary.shared.extensions
            self.changed()
        })
    }

    func remove(_ item: MusicExtension) {
        MusicExtensionLibrary.shared.remove(item.id)
        items = MusicExtensionLibrary.shared.extensions
        message = nil
        changed()
    }

    /// Why the extension's last update failed, in place of its details.
    static func failure(_ item: MusicExtension) -> String? { RefreshFailures.shared.failure(.musicExtension, item.id)?.reason }

    static func detail(_ item: MusicExtension) -> String {
        [item.version, item.summary].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func run(_ work: @escaping @MainActor () async throws -> MusicExtension) { run([work]) }

    /// The picked files in turn, under the one busy flag: calling `add` per file would drop every file
    /// after the first while the first is still being read. `addedCount` bumps once at the end, so the
    /// Add sheet closes when the batch is done, not after its first file; a failure is kept and named.
    private func run(_ works: [@MainActor () async throws -> MusicExtension], names: [String] = []) {
        guard !busy, !works.isEmpty else { return }
        busy = true; message = nil; failed = false
        Task {
            var failures: [String] = []
            var addedNew = 0
            var anyAdded = false
            for (index, work) in works.enumerated() {
                do {
                    let added = Set(items.map(\.id))
                    let item = try await work()
                    items = MusicExtensionLibrary.shared.extensions
                    message = added.contains(item.id) ? L10n.text("“%@” is already added.", item.name) : L10n.text("Added “%@”.", item.name)
                    if !added.contains(item.id) { addedNew += 1 }
                    anyAdded = true
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failures.append(names.indices.contains(index) ? "\(names[index]): \(reason)" : reason)
                }
            }
            if !failures.isEmpty { message = failures.joined(separator: "\n"); failed = true }
            if addedNew > 0 { addedCount += addedNew }
            if anyAdded { changed() }
            busy = false
        }
    }

    private func report(_ error: Error) {
        failed = true
        message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

#if os(tvOS)
struct MusicExtensionsSection: View {
    @Environment(Store.self) private var store
    @State private var model = MusicExtensionsModel()
    @State private var address = ""
    var body: some View {
        TVSettingsSection(footer: [model.message, MusicExtensionsModel.note].compactMap { $0 }.joined(separator: "\n\n")) {
            if model.updateCount > 0 {
                TVSettingsAction(title: L10n.text("Update All (%lld)", model.updateCount), busy: model.busy) { model.updateAll() }
                    .disabled(model.busy)
            }
            ForEach(model.items) { item in
                TVSettingsToggle(title: item.name, detail: MusicExtensionsModel.failure(item) ?? MusicExtensionsModel.detail(item), isOn: model.enabled(item))
                if item.origin != nil {
                    TVSettingsAction(title: L10n.text("Update “%@”", item.name)) { model.update(item) }.disabled(model.busy)
                }
                TVSettingsAction(title: L10n.text("Remove “%@”", item.name), destructive: true) { model.remove(item) }
            }
            // Apple TV has no files to pick: extensions come from an address.
            TVSettingsField(title: L10n.text("Add from Address"), text: $address)
                .disabled(model.busy)
                .onChange(of: address) { _, text in
                    guard !text.isEmpty else { return }
                    model.add(address: text)
                    address = ""
                }
        }
        .onReceive(NotificationCenter.default.publisher(for: MusicExtensionLibrary.changed)) { _ in model.reload() }
        .onAppear { model.changed = { [store] in Task { @MainActor in store.musicHomes.sourcesChanged(.ext) } } }
    }
}
#else
struct MusicExtensionsSection: View {
    @Environment(Store.self) private var store
    @State private var model = MusicExtensionsModel()
    @State private var address = ""
    @State private var importing = false
    var body: some View {
        Section {
            ForEach(model.items) { item in
                // The trash inside the switch's label, as for LX Music sources, so the switches line up.
                Toggle(isOn: model.enabled(item)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                            if let failure = MusicExtensionsModel.failure(item) {
                                Text(failure).font(.caption).foregroundStyle(Brand.amber).lineLimit(2)
                            } else if !MusicExtensionsModel.detail(item).isEmpty {
                                Text(MusicExtensionsModel.detail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) { model.remove(item) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("Remove “%@”", item.name))
                    }
                }
                .settingsSwitch()
                .accessibilityAction(named: L10n.text("Remove “%@”", item.name)) { model.remove(item) }
            }
            HStack {
                TextField(L10n.text("Extension address"), text: $address)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    .onSubmit(add)
                if model.busy { ProgressView().appControlSize(.small) }
                else { Button(L10n.text("Add"), action: add).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            Button(L10n.text("Add from File…")) { importing = true }.disabled(model.busy)
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(model.failed ? Brand.amber : Color.secondary)
            }
        } footer: {
            Text(MusicExtensionsModel.note)
        }
        .copyingFileImporter(isPresented: $importing, allowedContentTypes: [.javaScript, .pythonScript, .plainText, .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files) where !files.isEmpty: model.add(files: files)
            case .success: model.reportImportFailure(L10n.text("Import failed: %@", L10n.text("No file was handed over.")))
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error): model.reportImportFailure(L10n.text("Import failed: %@", error.localizedDescription))
            }
        }
        .onAppear { model.changed = { [store] in Task { @MainActor in store.musicHomes.sourcesChanged(.ext) } } }
    }

    private func add() {
        model.add(address: address)
        address = ""
    }
}
#endif
