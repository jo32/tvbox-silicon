#if os(iOS)
import AVKit
import MediaPlayer
import SwiftUI
import TVCore

/// Now Playing, laid out as Music lays it out: the cover large on a backdrop tinted by it, the
/// title, a thin scrubber, the transport, then Shuffle, Lyrics, AirPlay, Up Next and Repeat in one row.
/// Lyrics and Up Next take the cover's place, which shrinks into the corner beside the title.
/// The cover is one view over the page that moves between the two places, as in Music (#857):
/// two copies cross-faded instead, so the cover went see-through in flight.
struct MusicNowPlayingScreen: View {
    enum Panel: Hashable { case lyrics, queue }
    @Environment(Store.self) private var store
    @Environment(\.nowPlayingCoversScreen) private var coversScreen
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel: Panel?
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    /// Music Settings › Auto-Hide Controls in Lyrics (#8165): off unless switched on.
    @StoredSetting(MusicLyricsAutoHide.key) private var lyricsAutoHide = false
    @StoredSetting(MusicCoverLyrics.key) private var lyricsUnderCover = false
    @AppStorage(MusicLyricTranslation.key) private var showsTranslation = true
    /// Full-height lyrics: the title's and controls' measured heights, and the safe area the lines run into.
    @State private var lyricsHeader: CGFloat = 0
    @State private var lyricsControls: CGFloat = 0
    @State private var lyricsInsets = EdgeInsets()
    @State private var tint = Color(white: 0.24)
    @State private var showsChannels = false
    @State private var showsSongInfo = false
    @State private var showsSkip = false
    @State private var showsSpeed = false
    @State private var showsLyricsPicker = false
    /// Music Settings › Lyrics, from the song's menu (#4604): the face, size and colours of the lyrics.
    @State private var showsLyricsLook = false
    @State private var showsSound = false
    /// The lyrics' timing over the lines, from the menu; it hides itself again.
    @State private var showsTiming = false
    /// The song's music video, once found (#3715).
    @State private var video: MusicVideo?
    /// With the lyrics open and the song playing, the title, the scrubber and the buttons fade after a few seconds
    /// untouched, leaving the lines alone (#8165); a tap anywhere brings them back.
    @State private var lyricsAlone = false
    @State private var lyricsIdle: Task<Void, Never>?
    @Namespace private var cover

    var body: some View {
        let music = store.music
        Group {
            // A layout project's own player goes before any style.
            if let project = PlayerLayoutLibrary.shared.redraws(.musicPlayer) {
                laidOut(project, music)
            } else
            // The style picked in Music Settings › Player Style, upright; sideways, the standard layout's two columns.
            // Each look's ⋯ takes taps on its whole round button, not only on the three dots: a menu answers only where its
            // own label is, and the dots alone are some 17 by 4 points, so most taps on the button did nothing (#5124, #4969).
            if MusicSkinAccess.shared.showing == .studio && !sideways {
                MusicStudioPhone(menu: moreMenu(music) { Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).frame(width: 36, height: 36).contentShape(.rect) },
                                 close: coversScreen ? { music.presentsPlayer = false } : nil)
                    .presentationDragIndicator(.visible)
            } else if MusicSkinAccess.shared.showing == .turntable {
                // The close button always: swipes on the stage turn the deck instead of dismissing it, so in a
                // sheet there would be no way out but Stop or switching style without the button (#5124).
                MusicTurntableNowPlaying(menu: moreMenu(music) { Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold)).frame(width: 40, height: 40).contentShape(.rect) },
                                         close: { music.presentsPlayer = false })
                    .preferredColorScheme(coversScreen ? .dark : nil)
                    // Swipes turn the deck and run the shelf: a swipe down mustn't close the player too. The chevron does.
                    .interactiveDismissDisabled()
                    .nowPlayingSheetGround { Color.black }
            } else if MusicSkinAccess.shared.showing == .glass && !sideways {
                MusicGlassPhone(menu: moreMenu(music) { Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold)).frame(width: 34, height: 34).contentShape(.rect) },
                                close: coversScreen ? { music.presentsPlayer = false } : nil)
                    .presentationDragIndicator(.visible)
            } else {
                standard(music)
            }
        }
        .onChange(of: skin) { _, skin in MusicSkinAccess.shared.chose(skin) }
        .modifier(MusicSkinRefusalToast())
        // Playlist prompts, toasts, and instrumental choices live on MusicNowPlayingStack so pages
        // pushed onto its NavigationStack (Artist, Album) can present them without being blocked (#11521).
        .task(id: music.track?.artwork) {
            guard let url = music.track?.artwork, let color = await PosterPalette.average(url) else { return }
            withAnimation(.easeInOut(duration: 0.6)) { tint = color }
            // The next song's cover, decoded ahead, is there the moment the song changes.
            if let queue = music.queue, queue.hasNext, let next = queue.tracks[queue.index + 1].artwork, next != url {
                _ = await PosterPalette.image(next)
            }
        }
        // Closed through what presents it, not `dismiss`: on iOS 17 the sheet's dismiss action came back changed on
        // every update, so this page was read again without end, frozen with its memory climbing until the system
        // stopped the app (#1813, #1215).
        .onChange(of: music.track == nil) { _, gone in if gone { music.presentsPlayer = false } }
        .onChange(of: music.offersSpeed) { _, offered in if !offered { showsSpeed = false } }
        .musicVideoLookup(music.track, into: $video)
        #if DEBUG
        .onAppear {
            // `-qaNowPlayingLandscape 1` turns the simulator's iPhone sideways, for the two-column layout (#4228).
            if UserDefaults.standard.bool(forKey: "qaNowPlayingLandscape") {
                Task { try? await Task.sleep(for: .seconds(1)); PlayerOrientation.set(landscape: true) }
            }
            switch UserDefaults.standard.string(forKey: "qaNowPlaying") {
            case "lyrics": panel = .lyrics
            // `-qaNowPlaying choose-lyrics` opens Choose Lyrics over the lyrics (#3995).
            case "choose-lyrics":
                panel = .lyrics
                Task { try? await Task.sleep(for: .seconds(2)); showsLyricsPicker = true }
            // `-qaNowPlaying lyrics-timing` opens the timing as the menu does; it shows once timed lyrics are there
            // (with `-qaLyricsPick <n>`, after picking that entry in Choose Lyrics).
            case "lyrics-timing":
                panel = .lyrics
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if UserDefaults.standard.integer(forKey: "qaLyricsPick") > 0 { showsLyricsPicker = true }
                    withAnimation(.smooth) { showsTiming = true }
                }
            case "queue": panel = .queue
            default: break
            }
        }
        #endif
        .onChange(of: panel) { _, _ in showsTiming = false }
        .sheet(isPresented: $showsChannels) { MusicAudioSourceView() }
        #if DEBUG
        .task { await MusicAudioSourceQA.open($showsChannels) }
        #endif
        .sheet(isPresented: $showsSongInfo) { MusicSongInfoView() }
        .sheet(isPresented: $showsLyricsPicker) { MusicLyricsPicker() }
        .sheet(isPresented: $showsLyricsLook) { MusicLyricsSettingsView() }
        .sheet(isPresented: $showsSound) { MusicSoundView() }
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: music, book: true).preferredColorScheme(.dark) }
        .sheet(isPresented: $showsSpeed) { MusicListeningSpeedSheet(music: music) }
    }

    /// The cover, the song and its controls on the cover's blurred colours, as Music lays them out.
    private func standard(_ music: MusicPlaybackSession) -> some View {
        Group {
            if sideways {
                landscape(music)
            } else if fullLyrics {
                // The lines run the whole height and the title and controls float over them, as in Music: faded out
                // (#8165) in the stack below, they kept their place and the lines stopped short of the screen's edges.
                // Over the lines they come and go without the panel changing height, so the line being sung stays put.
                ZStack {
                    panelView(.lyrics, music)
                        .mask { lyricsMask }
                        .ignoresSafeArea(.container, edges: .vertical)
                    VStack(spacing: 0) {
                        // The small cover and the song's name stay while the controls fade, so the song being sung is
                        // still named (#10020).
                        header(music, compact: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lyricsHeader = $0 }
                        Spacer(minLength: 0)
                        VStack(spacing: 0) { controls(music) }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lyricsControls = $0 }
                            .modifier(MusicChromeFade(hidden: lyricsAlone))
                    }
                    .padding(.top, panelTop).padding(.bottom, 6)
                }
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { lyricsInsets = $0 }
            } else {
                LayoutSections(page: .musicPlayer, panel: panel.map { $0 == .lyrics ? "lyrics" : "queue" }, fills: true, part: { layoutSection($0, music) ?? layoutPart($0, size: $1, music) }) { upright(music) }
            }
        }
        // Over a whole iPad the scrubber, the buttons and the lines would run from edge to edge: they keep a column.
        .frame(maxWidth: sideways ? nil : Self.column)
        .overlay { artwork(music).opacity(lyricsAlone && panel != .lyrics ? 0 : 1) }
        .frame(maxWidth: .infinity)
        // Any touch on the page wakes the faded controls, the buttons under it still taking theirs.
        // The whole page is the tap area, blank ground included, not only the lines and buttons.
        .contentShape(.rect)
        .simultaneousGesture(TapGesture().onEnded { wakeLyrics() })
        // Opened, or come back to, with the lyrics already up: the wait only began with a first touch (#11177).
        .onAppear { wakeLyrics() }
        .onChange(of: panel) { _, _ in wakeLyrics() }
        .onChange(of: music.isPlaying) { _, _ in wakeLyrics() }
        .onChange(of: showsTiming) { _, _ in wakeLyrics() }
        .onChange(of: music.lyrics?.lines.count) { _, _ in wakeLyrics() }
        .onChange(of: lyricsAutoHide) { _, _ in wakeLyrics() }
        .onDisappear { lyricsIdle?.cancel() }
        // The full-screen close button sits in the top overlay (8pt + 40pt). A sideways cover, or the small cover
        // beside the title with a panel open, starts at the very top of the content, so both must clear that row:
        // otherwise the button lands on the artwork (#4532). The upright large cover has a spacer above it and the
        // sheet form has no such button.
        // Full-height lyrics carry that padding on their title and controls instead.
        .padding(.horizontal, 28)
        .padding(.top, fullLyrics ? 0 : sideways || panel != nil ? panelTop : 30)
        .padding(.bottom, fullLyrics ? 0 : 6)
        .foregroundStyle(.white)
        .tint(.white)
        .overlay(alignment: .top) { closer(music) }
        // The cover, blurred and slowly turning, as in Music (#3664); the sheet's own backdrop is its colour alone.
        .background { MusicArtworkBackdrop(url: music.track?.artwork, tint: tint, playing: music.isPlaying).ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        // Full screen, the status bar is over this backdrop, so it is drawn light.
        .preferredColorScheme(coversScreen ? .dark : nil)
        .presentationDragIndicator(.visible)
        .nowPlayingSheetGround { backdrop }
    }

    private func upright(_ music: MusicPlaybackSession) -> some View {
        VStack(spacing: 0) {
            if let panel {
                header(music, compact: true).modifier(MusicChromeFade(hidden: lyricsAlone && panel != .lyrics))
                panelView(panel, music)
            } else {
                Spacer(minLength: 12)
                coverPlace(music)
                Spacer(minLength: 12)
                header(music, compact: false)
                if lyricsUnderCover {
                    MusicCoverLyrics { withAnimation(ContinuousMotion.nowPlaying) { panel = .lyrics } }
                }
            }
            VStack(spacing: 0) { controls(music) }.modifier(MusicChromeFade(hidden: lyricsAlone))
        }
    }

    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    /// The sections of the standard player held upright, for a script whose base is standard. The cover moves to wherever its place is.
    private func layoutSection(_ name: String, _ music: MusicPlaybackSession) -> AnyView? {
        switch name {
        case "space": return AnyView(Spacer(minLength: 12))
        case "cover": return panel == nil ? AnyView(coverPlace(music)) : nil
        case "heading": return AnyView(header(music, compact: panel != nil).modifier(MusicChromeFade(hidden: lyricsAlone && panel != nil && panel != .lyrics)))
        case "lyrics": return lyricsUnderCover ? layoutPart("LyricLine", size: nil, music) : nil
        case "panel": return panel.map { AnyView(panelView($0, music)) }
        case "controls": return AnyView(VStack(spacing: 0) { controls(music) }.modifier(MusicChromeFade(hidden: lyricsAlone)))
        default: return nil
        }
    }
    /// The player where a project's script draws it: the way out, the ground and the menus stay the app's.
    private func laidOut(_ project: LayoutProject, _ music: MusicPlaybackSession) -> some View {
        let queue = music.queue, next = (queue?.index ?? 0) + 1
        let now = PageData.Playing(song: music.track.flatMap { PageData.rows([$0]).first } ?? .init(), upNext: PageData.rows(Array((queue?.tracks ?? []).dropFirst(next).prefix(50))), first: next,
                                   playing: music.isPlaying, busy: music.busy, order: music.playOrder.rawValue, repeats: music.activeListRepeat, podcast: music.isPodcast,
                                   panel: panel.map { $0 == .lyrics ? "lyrics" : "queue" }, sideways: sideways, wide: UIDevice.current.userInterfaceIdiom == .pad)
        return LayoutMusicPlayer(project: project, now: now, part: { layoutPart($0, size: $1, music) }, show: { name in
            withAnimation(ContinuousMotion.nowPlaying) { panel = name == "lyrics" ? .lyrics : name == "queue" ? .queue : nil }
        }, top: coversScreen ? 38 : 26) { MusicArtworkBackdrop(url: music.track?.artwork, tint: tint, playing: music.isPlaying) }
        .foregroundStyle(.white)
        .tint(.white)
        .overlay(alignment: .top) { closer(music) }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(coversScreen ? .dark : nil)
        .presentationDragIndicator(.visible)
        .nowPlayingSheetGround { backdrop }
    }
    /// The player's parts by the names a script has for them, without margins of their own.
    private func layoutPart(_ name: String, size: CGFloat?, _ music: MusicPlaybackSession) -> AnyView? {
        let track = music.track
        switch name {
        case "Artwork":
            // As large as the room it gets, or `size` points.
            return AnyView(Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { MusicLargeArtwork(url: track?.artwork, lookup: .song(track), cornerRadius: (size ?? 200) < 100 ? 8 : 14, fades: true) }
                .shadow(color: .black.opacity(0.35), radius: (size ?? 200) < 100 ? 6 : 16, y: (size ?? 200) < 100 ? 4 : 12)
                .frame(width: size, height: size)
                .scaleEffect(size != nil || music.isPlaying || music.busy ? 1 : 0.88)
                .animation(.spring(response: 0.5, dampingFraction: 0.72), value: music.isPlaying)
                .accessibilityHidden(true))
        case "Heading": return AnyView(header(music, compact: false))
        case "Format": return MusicSkinParts.format(music).map { AnyView(audioFormat($0, music: music)) }
        case "Scrubber": return AnyView(MusicScrubber())
        case "Status": return AnyView(playbackStatus(music))
        case "Transport": return AnyView(transport(music))
        case "PlayPause": return AnyView(playButton(music))
        case "Previous": return AnyView(previousButton(music))
        case "Next": return AnyView(nextButton(music))
        case "Options": return AnyView(bottomBar(music))
        case "Shuffle": return music.offersRepeat ? AnyView(MusicShuffleButton(music: music, tint: tint)) : nil
        case "Repeat": return music.offersRepeat ? AnyView(MusicRepeatButton(music: music, tint: tint)) : nil
        case "AirPlay": return AnyView(MusicRoutePicker().frame(width: 44, height: 44))
        case "Favorite": return track.map { AnyView(FavoriteHeartButton(item: .music($0), name: $0.title, iconSize: size ?? 24)) }
        case "Menu": return AnyView(moreMenu(music) { Image(systemName: "ellipsis").font(.system(size: 20, weight: .bold)).frame(width: 44, height: 44).contentShape(.rect) })
        case "Lyrics": return AnyView(panelView(.lyrics, music))
        case "Queue": return AnyView(panelView(.queue, music))
        case "LyricLine": return AnyView(MusicCoverLyrics { withAnimation(ContinuousMotion.nowPlaying) { panel = .lyrics } })
        default: return nil
        }
    }

    @ViewBuilder private func closer(_ music: MusicPlaybackSession) -> some View {
        if coversScreen {
            // The grabber closes, and it is the only thing that does (#6645): the chevron beside it closed the
            // same screen, a finger's width apart, and the sheet form this layout replaces keeps its grabber
            // alone. The tap is on the grabber's own row, wide enough for a thumb.
            Button { music.presentsPlayer = false } label: {
                grabber
                    .frame(width: 120, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Close"))
            .accessibilityIdentifier("music.close")
            .padding(.top, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 38, alignment: .top)
            .contentShape(.rect)
            .pullsNowPlayingDown()
        }
    }

    /// An iPhone turned sideways: in its few hundred points of height the portrait stack's controls alone left the
    /// square cover a dot (#4228).
    private var sideways: Bool { verticalSizeClass == .compact }
    /// The widest the standard layout grows on an iPad, about the page-sized sheet it came in before.
    private static let column: CGFloat = 720

    /// Upright lyrics whose controls hide by themselves take the whole height; with the controls always up, the lines
    /// stay between the title and them.
    private var fullLyrics: Bool { hidesControls && !sideways && panel == .lyrics }
    /// A layout project's player keeps its controls where its script put them.
    private var hidesControls: Bool { lyricsAutoHide && PlayerLayoutLibrary.shared.redraws(.musicPlayer) == nil }
    /// Over the title or a sideways cover: clear of the close button's row where there is one.
    private var panelTop: CGFloat { coversScreen ? 56 : 30 }
    /// How far the title reaches down, and the controls up, over full-height lyrics.
    private var lyricsTop: CGFloat { lyricsInsets.top + panelTop + lyricsHeader }
    private var lyricsBottom: CGFloat { lyricsInsets.bottom + 6 + lyricsControls }

    /// Full-height lyrics fade out behind the title, which always stays (#10962), and behind the controls while those show.
    private var lyricsMask: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: [.init(color: .clear, location: 0.8), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: lyricsTop)
            Color.black
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.12)], startPoint: .top, endPoint: .bottom)
                .overlay { Color.black.opacity(lyricsAlone ? 1 : 0) }
                .frame(height: lyricsBottom)
        }
    }

    /// Sideways, two columns: the cover on the left at the full height, the title and controls on the right. Lyrics
    /// and Up Next take the right column instead, with the title (and the small cover) above the controls on the left.
    private func landscape(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 28) {
            if let panel {
                VStack(spacing: 0) {
                    header(music, compact: true)
                    Spacer(minLength: 0)
                    controls(music)
                }
                .frame(maxWidth: .infinity)
                .modifier(MusicChromeFade(hidden: lyricsAlone))
                panelView(panel, music)
            } else {
                coverPlace(music)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    header(music, compact: false)
                    controls(music)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Lyrics or Up Next, in the cover's place: under the title upright, the right-hand column sideways.
    private func panelView(_ panel: Panel, _ music: MusicPlaybackSession) -> some View {
        Group {
            switch panel {
            case .lyrics:
                // The timing over the lines only when asked for in the menu (#3995): a tap on the lines or a
                // scroll puts it away.
                // While the controls are faded out, a tap only brings them back (the page's own tap
                // gesture wakes them): it must not play from the line tapped.
                MusicNowPlayingLyrics(showsTranslation: showsTranslation, topRoom: fullLyrics ? lyricsTop : 0, tapSeeks: !lyricsAlone)
                    .simultaneousGesture(TapGesture().onEnded { hideTiming() })
                    .onUserScroll { hideTiming(); wakeLyrics() }
                    .overlay(alignment: .bottom) {
                        if showsTiming, music.lyrics?.synced == true {
                            MusicLyricsTimingBar(music: music, isPresented: $showsTiming)
                                .padding(.bottom, fullLyrics ? lyricsBottom : 4)
                                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                        }
                    }
            case .queue: MusicUpNext()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    /// The scrubber, the transport and the row of Shuffle, Lyrics, AirPlay, Up Next and Repeat: under the cover
    /// upright, beside it sideways. No volume slider (owner, 12-12): the phone's buttons, Control Center and the
    /// AirPlay device set the volume, and the space went to the cover and the row.
    @ViewBuilder private func controls(_ music: MusicPlaybackSession) -> some View {
        MusicScrubber().padding(.top, 16)
        playbackStatus(music)
        transport(music)
        bottomBar(music).padding(.top, 18)
    }

    /// The format readout opens the same Audio Source sheet as the song's menu (#7106). A listening
    /// episode or a stream handed in by a video source keeps its readout, not an unrelated song's sources.
    private func canChooseAudioSource(_ music: MusicPlaybackSession) -> Bool {
        guard let track = music.track else { return false }
        return track.source == nil && music.sourceStream == nil && music.selection?.track.id == track.id
    }

    @ViewBuilder private func audioFormat(_ format: String, music: MusicPlaybackSession) -> some View {
        let caption = Text(format).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            // Beside the heart and the menu a long format shrinks a little before it is cut.
            .minimumScaleFactor(0.75).truncationMode(.middle)
        let capsule = caption
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(.white.opacity(0.14), in: Capsule())

        if let trackID = music.track?.id, canChooseAudioSource(music) {
            Button {
                // The track may have changed since the controls were drawn.
                guard music.track?.id == trackID, canChooseAudioSource(music) else { return }
                showsChannels = true
            } label: {
                capsule.contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Audio Source"))
            .accessibilityValue(format)
            .accessibilityIdentifier("music.quality.source")
        } else {
            capsule
        }
    }

    /// Shows the controls again and, with the lyrics open and the song playing, fades them after three seconds
    /// untouched (#8165). Only with lines to read; never with VoiceOver, which reads the controls, nor while the timing
    /// bar is up.
    private func wakeLyrics() {
        lyricsIdle?.cancel()
        if lyricsAlone { withAnimation(.smooth(duration: 0.3)) { lyricsAlone = false } }
        guard MusicLyricsAutoHide.canHide(enabled: hidesControls, lyricsOpen: panel == .lyrics, playing: store.music.isPlaying,
                                          hasLines: store.music.lyrics?.lines.isEmpty == false, timingShown: showsTiming,
                                          voiceOver: UIAccessibility.isVoiceOverRunning) else { return }
        lyricsIdle = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, MusicLyricsAutoHide.canHide(enabled: hidesControls, lyricsOpen: panel == .lyrics,
                                                                playing: store.music.isPlaying,
                                                                hasLines: store.music.lyrics?.lines.isEmpty == false,
                                                                timingShown: showsTiming) else { return }
            withAnimation(.smooth(duration: 0.6)) { lyricsAlone = true }
        }
    }

    private func hideTiming() {
        guard showsTiming else { return }
        withAnimation(.smooth) { showsTiming = false }
    }

    private var backdrop: some View {
        LinearGradient(colors: [tint.blend(with: .black, by: 0.2), tint.blend(with: .black, by: 0.62)], startPoint: .top, endPoint: .bottom)
    }

    /// An iPhone on iOS 18 and later shows Now Playing over the whole screen, as Music does (`musicNowPlaying`); before
    /// #9791 only from iOS 26. iOS 17 has no zoom, which also closes it with a swipe down, so it keeps the sheet.
    /// As a sheet there, the page behind showed around its corners: a light edge at the bottom ones (#797), and light
    /// wedges beside the top ones in the light appearance (#1153).
    static let phoneCoversScreen: Bool = {
        if #available(iOS 18, *) { UIDevice.current.userInterfaceIdiom == .phone } else { false }
    }()
    static let zoomSource = "music.nowPlaying"

    /// The sheet's drag indicator, drawn where the full-screen form has none: a swipe down still closes it, and a tap
    /// on it closes too (#6645).
    private var grabber: some View {
        Capsule().fill(.white.opacity(0.35)).frame(width: 36, height: 5).accessibilityHidden(true)
    }

    /// The cover, drawn once over the page at the place laid out for it: large above the title, or small beside it
    /// while a panel is open. It stays opaque and keeps its image while it moves between them.
    private func artwork(_ music: MusicPlaybackSession) -> some View {
        let large = panel == nil
        return MusicLargeArtwork(url: music.track?.artwork, lookup: .song(music.track), cornerRadius: large ? 12 : 8, fades: true)
            .shadow(color: .black.opacity(large ? 0.35 : 0.3), radius: large ? 16 : 8, y: large ? 14 : 5)
            // As in Music, the large cover steps back while paused.
            .scaleEffect(!large || music.isPlaying || music.busy ? 1 : 0.84)
            .animation(.spring(response: 0.5, dampingFraction: 0.72), value: music.isPlaying)
            .matchedGeometryEffect(id: "cover", in: cover, isSource: false)
            .allowsHitTesting(false)
    }

    /// Where the large cover is drawn (`artwork`, which lets touches through): a tap there opens the lyrics, as in
    /// other music players (#9114). The album stays on the title and in the song's menu, so the page's largest surface
    /// no longer leaves Now Playing by accident (#8675).
    private func coverPlace(_ music: MusicPlaybackSession) -> some View {
        Button {
            withAnimation(ContinuousMotion.nowPlaying) { panel = .lyrics }
        } label: {
            Color.clear.aspectRatio(1, contentMode: .fit).contentShape(.rect)
        }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Lyrics"))
            .accessibilityIdentifier("music.cover")
            .pullsNowPlayingDown()
            .matchedGeometryEffect(id: "cover", in: cover)
    }

    /// Title, artist and the menu; beside the small cover's place when a panel is open.
    private func header(_ music: MusicPlaybackSession, compact: Bool) -> some View {
        HStack(spacing: 14) {
            if compact {
                // Return from lyrics or Up Next via the same cover's small hit area (#9267).
                // The actual artwork remains a single, non-interactive matched-geometry overlay.
                Button {
                    withAnimation(ContinuousMotion.nowPlaying) { panel = nil }
                } label: {
                    Color.clear.frame(width: 64, height: 64).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Artwork"))
                .accessibilityIdentifier("music.cover.compact")
                .matchedGeometryEffect(id: "cover", in: cover)
            }
            VStack(alignment: .leading, spacing: 2) {
                // The title opens the album, the artist their page (#7269).
                MusicTrackLink(.album, track: music.track) {
                    Text(music.track?.title ?? "").font(compact ? .headline : .title3.weight(.bold)).lineLimit(1)
                }
                MusicTrackLink(.artist, track: music.track) { Text(music.track?.artistLine ?? "").lineLimit(1) }
                    .font(compact ? .subheadline : .title3).foregroundStyle(.secondary)
                // What the channel is sending (#6644), under the artist in every panel: below the scrubber in
                // the lyrics panel it pushed the scrubber up and took a row from the lines (#9671).
                if let format = MusicSkinParts.format(music) {
                    audioFormat(format, music: music)
                        .padding(.top, 2)
                }
                // Its row is kept while the channel is still being looked for, so the title and the cover don't move up
                // once the sound starts (#9896).
                if music.track != nil, MusicSkinParts.format(music) == nil {
                    Text(" ").font(.caption2.weight(.semibold)).lineLimit(1).padding(.vertical, 2).padding(.top, 2)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let track = music.track {
                FavoriteHeartButton(item: .music(track), name: track.title, iconSize: compact ? 22 : 24)
            }
            if let video, let track = music.track {
                Button { store.playMusicVideo(video, for: track) } label: {
                    MenuIcon.toolbarImage("music.note.tv")
                        .frame(width: 40, height: 40).background(.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .help(L10n.text("Play Music Video"))
                .accessibilityLabel(L10n.text("Play Music Video"))
                .accessibilityIdentifier("music.nowPlaying.mv")
            }
            moreMenu(music) {
                Image(systemName: "ellipsis").font(.system(size: compact ? 20 : 22, weight: .bold))
                    .frame(width: 40, height: 40).background(.white.opacity(0.16), in: Circle())
            }
        }
        .padding(.bottom, compact ? 14 : 0)
    }

    /// The song's menu, behind the look's own button.
    private func moreMenu<Face: View>(_ music: MusicPlaybackSession, @ViewBuilder label: () -> Face) -> some View {
        Menu {
            if let track = music.track {
                FavoriteMenuButton(item: .music(track), name: track.title)
                Button { showsSongInfo = true } label: {
                    Label(L10n.text("Song Info"), menuIcon: "info.circle")
                }
                MusicPlaylistMenu(tracks: [track])
                MusicArtistMenu(track: track)
                MusicAlbumMenu(track: track)
                MusicQueuePlaylistMenu()
                if let video { MusicVideoButton(video: video, track: track) }
                MusicSongFindMenuItems(track: track)
                Button { showsLyricsPicker = true } label: {
                    Label(L10n.text("Choose Lyrics…"), menuIcon: "text.magnifyingglass")
                }
                if music.lyrics?.synced == true {
                    Button {
                        withAnimation(ContinuousMotion.nowPlaying) { panel = .lyrics }
                        withAnimation(.smooth) { showsTiming = true }
                    } label: {
                        Label(L10n.text("Lyrics Timing…"), menuIcon: "timer")
                    }
                }
                // Traditional or Simplified, whatever the app is read in (#3987).
                if music.lyricsHaveChinese {
                    Menu {
                        MusicLyricsScriptPicker().pickerStyle(.inline)
                    } label: {
                        Label(L10n.text("Chinese Script"), menuIcon: "character")
                    }
                }
                Button { showsLyricsLook = true } label: {
                    Label(L10n.text("Lyrics Settings…"), menuIcon: "paintpalette")
                }
                .accessibilityIdentifier("music.lyricsLook.open")
                // The controls leave the lyrics by themselves, a tap brings them back (#8165): also here,
                // where the lyrics are being read, not only in Music Settings (#10389).
                Toggle(isOn: $lyricsAutoHide) {
                    Label(L10n.text("Auto-Hide Controls in Lyrics"), menuIcon: "eye.slash")
                }
                .accessibilityIdentifier("music.lyricsAutoHide")
                Divider()
            }
            if music.sourceStream != nil {
                Button { music.openInVideoPlayer() } label: { Label(L10n.text("Open in Video Player"), menuIcon: "play.rectangle") }
            } else {
                Button { showsChannels = true } label: { Label(L10n.text("Audio Source"), menuIcon: "antenna.radiowaves.left.and.right") }
                    .disabled(music.cued)
            }
            // The quality playing, and another for this song or as the default (#4882); the equalizer and the rest (#1861).
            if music.offersQuality { MusicQualityMenu() }
            MusicSoundMenuButton { showsSound = true }
            // A book's intro and outro, for all its chapters (#1486); never a song's.
            if music.canSkip { SkipTimesMenuButton(session: music) { showsSkip = true } }
            // Listening chapters play faster or slower (#2540); songs have no speed.
            if music.offersSpeed {
                Menu(L10n.text("Playback Speed")) {
                    MusicSpeedChoices(music: music) { showsSpeed = true }
                }
                .accessibilityIdentifier("music.speedMenu")
            }
            if let track = music.track { MusicDownloadMenuItems(tracks: [track]) }
            // Repeat in the menu too, not only beside Up Next, where it went unfound (#3907).
            if music.offersRepeat { MusicRepeatPicker(music: music) }
            // The look of this screen; also in Music Settings. While a layout project's own
            // player is up (#11653) the style picker changes nothing on screen, so offer the
            // way back to the app's own player instead, as the other laid-out pages do; the
            // style picked before applies again once the layout is off.
            if PlayerLayoutLibrary.shared.redraws(.musicPlayer) != nil || PlayerLayoutLibrary.shared.standardPages.contains(.musicPlayer) {
                StandardLayoutButton(page: .musicPlayer)
            }
            if PlayerLayoutLibrary.shared.redraws(.musicPlayer) == nil {
                Picker(selection: $skin) {
                    MusicPlayerStyleChoices()
                } label: {
                    Label(L10n.text("Player Style"), menuIcon: "paintpalette")
                }
                .pickerStyle(.menu)
            }
            SleepTimerMenu(item: music.sleepItem)
            Button(role: .destructive) { music.stop() } label: { Label(L10n.text("Stop"), menuIcon: "xmark") }
        } label: {
            label()
        }
        .menuOrder(.fixed)
        .accessibilityLabel(L10n.text("More"))
    }

    /// The current playback status and sleep timer take up the same row without exposing format metadata.
    private func playbackStatus(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 8) {
            Group {
                if let failure = music.failure {
                    Text(failure).foregroundStyle(Brand.amber)
                } else if let notice = music.notice {
                    // A tap's confirmation while the song plays on (#10479), as Apple TV and the Mac show it.
                    Text(notice).foregroundStyle(Brand.amber)
                } else if music.phase == .resolving {
                    Text(L10n.text("Finding the best channel…")).foregroundStyle(.secondary)
                } else {
                    Color.clear.frame(width: 20)
                }
            }
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            SleepTimerBadge(item: music.sleepItem)
            Spacer(minLength: 0)
            // An audiobook's speed, one tap away instead of two levels into the song's menu (#5675).
            if music.offersSpeed {
                MusicSpeedButton(music: music) { showsSpeed = true }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.smooth, value: SleepTimer.shared.isOn)
        // A fixed height: the speed button's larger tap area overhangs the row instead of pushing the transport down,
        // so the page doesn't move for an audiobook, which has it.
        .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .leading)
        .padding(.top, 2)
    }

    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack {
            Spacer()
            previousButton(music)
            Spacer()
            playButton(music)
            Spacer()
            nextButton(music)
            Spacer()
        }
        .frame(height: 84)
    }
    // A podcast or a listening chapter skips within itself, as in Podcasts (#7406, #11834).
    @ViewBuilder private func previousButton(_ music: MusicPlaybackSession) -> some View {
        if music.skipsWithinTrack {
            control("gobackward.15", size: 30, label: "Back 15 Seconds") { music.skip(by: -15) }
        } else {
            control("backward.fill", size: 30, label: "Previous") { music.previous() }
        }
    }
    @ViewBuilder private func playButton(_ music: MusicPlaybackSession) -> some View {
        if music.failure != nil {
            control("arrow.clockwise", size: 36, label: "Retry") { music.retry() }
        } else if music.busy && !music.isPlaying {
            ProgressView().appControlSize(.large).frame(width: 72, height: 72)
        } else {
            control(music.isPlaying ? "pause.fill" : "play.fill", size: 44, label: music.isPlaying ? "Pause" : "Play") { music.toggle() }
                .contentTransition(.symbolEffect(.replace))
        }
    }
    @ViewBuilder private func nextButton(_ music: MusicPlaybackSession) -> some View {
        if music.skipsWithinTrack {
            control("goforward.30", size: 30, label: "Forward 30 Seconds") { music.skip(by: 30) }
        } else {
            control("forward.fill", size: 30, label: "Next") { music.next() }.disabled(!music.canAdvance)
        }
    }

    private func control(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Keep the 72-point frame for even spacing, but let taps land only near the glyph:
            // a full-frame hit area fired when viewers tapped well away from the button (#4064).
            Image(systemName: symbol).font(.system(size: size)).frame(width: 72, height: 72)
                .contentShape(Rectangle().inset(by: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }

    /// Play Order, Lyrics, AirPlay, Up Next and Repeat, evenly spaced (owner, 12-12): Shuffle and Repeat left the row over
    /// the transport (#5783) for this one, where they are as big as its other buttons and lit the same way when on
    /// (#6253). The Up Next panel has both too, so while it is open they step aside, keeping their places. An
    /// audiobook has neither (#3907): the row is Lyrics, AirPlay and Up Next.
    private func bottomBar(_ music: MusicPlaybackSession) -> some View {
        let modes = music.offersRepeat
        return HStack {
            Spacer()
            if modes {
                MusicShuffleButton(music: music, tint: tint).modifier(MusicBarStepAside(hidden: panel == .queue))
                Spacer()
            }
            toggle(.lyrics, symbol: "quote.bubble", label: "Lyrics")
            Spacer()
            MusicRoutePicker().frame(width: 44, height: 44)
            Spacer()
            toggle(.queue, symbol: "list.bullet", label: "Up Next")
            Spacer()
            if modes {
                MusicRepeatButton(music: music, tint: tint).modifier(MusicBarStepAside(hidden: panel == .queue))
                Spacer()
            }
        }
        .animation(.smooth, value: panel)
        .frame(height: 50)
    }

    private func toggle(_ target: Panel, symbol: String, label: String) -> some View {
        let on = panel == target
        return Button {
            withAnimation(ContinuousMotion.nowPlaying) { panel = on ? nil : target }
        } label: {
            MusicBarFace(on: on, tint: tint) { Image(systemName: symbol).font(.body.weight(.semibold)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The play order (In Order, Shuffle or Repeat One) as a submenu, and the list's repeat as a switch, in Now Playing's menu
/// (#3907, #7890).
struct MusicRepeatPicker: View {
    let music: MusicPlaybackSession

    var body: some View {
        Picker(selection: Binding(get: { music.playOrder }, set: { music.setPlayOrder($0) })) {
            ForEach(MusicPlayOrder.allCases.filter { $0 != .shuffle || (music.queue?.tracks.count ?? 0) > 1 }, id: \.self) {
                Label($0.label, menuIcon: $0.menuSymbol).tag($0)
            }
        } label: {
            Label(L10n.text("Play Order"), menuIcon: music.playOrder.menuSymbol)
        }
        .pickerStyle(.menu)
        Toggle(isOn: Binding(get: { music.activeListRepeat }, set: { if $0 != music.activeListRepeat { music.toggleListRepeat() } })) {
            Label(L10n.text("Repeat All"), menuIcon: "repeat")
        }
    }
}

/// The speed a book is playing at, beside the repeat button: a tap lists the speeds (#5675).
/// Off 1× it lights, so a chapter left fast is noticed.
private struct MusicSpeedButton: View {
    let music: MusicPlaybackSession
    let open: () -> Void
    private var changed: Bool { music.audiobookSpeed != MusicListeningSpeed.standard }

    var body: some View {
        Menu {
            MusicSpeedChoices(music: music, openFine: open)
        } label: {
            Text(MusicListeningSpeed.label(music.audiobookSpeed))
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.white)
                // Dim at 1×, bright once the chapter plays faster or slower: the row shows at a glance that it does.
                .opacity(changed ? 1 : 0.62)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(L10n.text("Playback Speed"))
        .accessibilityValue(MusicListeningSpeed.label(music.audiobookSpeed))
        .accessibilityIdentifier("music.speedBadge")
    }
}

/// One of the bottom row's buttons: the glyph dim on its own, or dark on a bright disc when on (a panel open, Shuffle
/// on, Repeat All or One), so the state reads at a glance (#6253). 40-point discs in 44-point tap areas.
private struct MusicBarFace<Glyph: View>: View {
    let on: Bool
    /// The cover's colour, which the glyph takes on the disc.
    let tint: Color
    @ViewBuilder var glyph: Glyph

    var body: some View {
        glyph
            .foregroundStyle(on ? AnyShapeStyle(tint.blend(with: .black, by: 0.4)) : AnyShapeStyle(.secondary))
            .frame(width: 40, height: 40)
            .background(on ? Color.white.opacity(0.9) : .clear, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .animation(.smooth(duration: 0.2), value: on)
    }
}

/// Shuffle and Repeat while the Up Next panel, which has its own, is open: still there, so the row doesn't move.
private struct MusicBarStepAside: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}

/// The play order, at the start of the bottom row (#5783, #7890): a tap moves In Order to Shuffle to Repeat One and back.
/// In Order is the numbered list; Shuffle and Repeat One are lit on their disc (#6253, #10314; a pale disc first, from #6313). An
/// audiobook keeps its chapters in order as it keeps its repeat (#3907), and one song has nothing to shuffle.
private struct MusicShuffleButton: View {
    let music: MusicPlaybackSession
    let tint: Color

    var body: some View {
        let order = music.playOrder
        Button { music.cyclePlayOrder() } label: {
            MusicBarFace(on: order != .inOrder, tint: tint) {
                Image(systemName: order.symbol).font(.body.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .disabled(!music.changesPlayOrder)
        .accessibilityLabel(L10n.text("Play Order"))
        .accessibilityValue(order.label)
        .accessibilityHint(L10n.text("Switches to %@.", order.next(canShuffle: (music.queue?.tracks.count ?? 0) > 1, canRepeatOne: music.offersRepeat).label))
        .accessibilityIdentifier("music.shuffleBadge")
    }
}

/// The list's repeat, at the end of the bottom row (#4871, #7890): a tap turns starting over after the last song on or off;
/// Repeat One moved to the play order button. On it is lit as the play order is (#6253).
private struct MusicRepeatButton: View {
    let music: MusicPlaybackSession
    let tint: Color

    var body: some View {
        Button { music.toggleListRepeat() } label: {
            MusicBarFace(on: music.activeListRepeat, tint: tint) {
                MusicRepeatSymbol(on: music.activeListRepeat)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Repeat"))
        .accessibilityValue(L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"))
        .accessibilityHint(L10n.text("Switches to %@.", L10n.text(music.activeListRepeat ? "Repeat Off" : "Repeat All")))
        .accessibilityIdentifier("music.repeatBadge")
    }
}

/// The device volume, drawn like the scrubber: a thin bar between a quiet and a loud speaker that
/// thickens while dragged and follows the volume buttons. The system's own slider draws nothing in
/// the Simulator and looks unlike the rest; a hidden copy of it carries the changes, as players
/// do, and while it is on screen the system's volume overlay stays away.
struct MusicVolumeSlider: View {
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var dragging = false
    @State private var system = SystemSlider()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(dragging ? 1 : 0.78)).frame(width: max(0, proxy.size.width * level))
                }
                .frame(height: dragging ? 12 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        level = min(1, max(0, value.location.x / proxy.size.width))
                        system.set(level)
                    }
                    .onEnded { _ in dragging = false })
                .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(height: 40)
        .background { HiddenVolumeView(system: system).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { volume in
            if !dragging { withAnimation(.easeOut(duration: 0.15)) { level = Double(volume) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Volume"))
        .accessibilityValue(Text(level, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            level = min(1, max(0, level + (direction == .increment ? 0.0625 : -0.0625)))
            system.set(level)
        }
    }

    /// The system slider inside the hidden volume view, once it exists.
    @MainActor final class SystemSlider {
        weak var slider: UISlider?
        func set(_ value: Double) { slider?.setValue(Float(value), animated: false); slider?.sendActions(for: .valueChanged) }
    }

    /// Also carries the player's slides up and down for the volume.
    struct HiddenVolumeView: UIViewRepresentable {
        let system: SystemSlider
        func makeUIView(context: Context) -> MPVolumeView {
            let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            // Since iOS 26 the slider's knob is Liquid Glass, which shows through the near-zero opacity as a faint
            // capsule while the volume changes: in the middle of the player on every slide up or down. No knob, no capsule.
            view.setVolumeThumbImage(UIImage(), for: .normal)
            system.slider = view.subviews.compactMap { $0 as? UISlider }.first
            return view
        }
        func updateUIView(_ view: MPVolumeView, context: Context) {
            if system.slider == nil { system.slider = view.subviews.compactMap { $0 as? UISlider }.first }
        }
    }
}

/// The system's AirPlay button.
struct MusicRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.6)
        view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

extension EnvironmentValues {
    /// Where Now Playing zooms out of and back into on an iPhone: the mini player (`musicNowPlaying`).
    @Entry var nowPlayingZoom: Namespace.ID? = nil
    /// Presentation shape, fixed at the start of this opening even if the viewer changes player styles.
    @Entry var nowPlayingCoversScreen: Bool = false
}

extension View {
    /// An iPhone on iOS 18 and later zooms out of the mini player. On iPad every style opens full screen, as
    /// Turntable already did (#5167): the page-sized sheet left the player short of the screen in the other
    /// styles, which iPad listeners kept reporting (#5341, #1439, #5998).
    @ViewBuilder func musicNowPlaying(isPresented: Binding<Bool>, zoom: Namespace.ID, store: Store) -> some View {
        if #available(iOS 18, *), MusicNowPlayingScreen.phoneCoversScreen {
            fullScreenCover(isPresented: isPresented) {
                MusicNowPlayingStack()
                    .environment(\.nowPlayingCoversScreen, true)
                    .navigationTransition(.zoom(sourceID: MusicNowPlayingScreen.zoomSource, in: zoom))
            }
            .environment(\.nowPlayingZoom, zoom)
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(isPresented: isPresented) {
                MusicNowPlayingStack()
                    .environment(\.nowPlayingCoversScreen, true)
                    .environment(store)
                    .growsFromMusicBar(in: zoom)
            }
            .environment(\.nowPlayingZoom, zoom)
        } else {
            sheet(isPresented: isPresented) { MusicNowPlayingStack() }
        }
    }

    /// On iPad too the player grows out of the music bar, from iOS 26; before it the cover slides up.
    @ViewBuilder fileprivate func growsFromMusicBar(in zoom: Namespace.ID) -> some View {
        if #available(iOS 26, *) { navigationTransition(.zoom(sourceID: MusicNowPlayingScreen.zoomSource, in: zoom)) } else { self }
    }

    /// A pull down from here closes the player where the system has no gesture for it: an iPad's full-screen cover before
    /// iOS 26, which doesn't zoom. There only a tap on the small bar at the top closed it (#11905). On the top row and the
    /// large cover, clear of the lyrics, lists and sliders that take drags of their own.
    func pullsNowPlayingDown() -> some View { modifier(NowPlayingPull()) }

    /// The sheet's own ground under Now Playing, from iOS 18. On iOS 17 a presentation background of its own,
    /// gradient or plain colour, kept the sheet laying itself out without end as it came up: the app froze at full CPU
    /// with its memory climbing by over 100 MB a second until the system stopped it (#6432, #6375). There the page's
    /// backdrop, which fills the whole sheet, is all that shows. Every style goes through here: the skins set
    /// their own grounds on the same sheet, and the loop was the sheet's, not the standard layout's.
    @ViewBuilder func nowPlayingSheetGround<Ground: View>(@ViewBuilder _ ground: () -> Ground) -> some View {
        if #available(iOS 18, *) { presentationBackground(content: ground) } else { self }
    }
}

/// Now Playing in a stack of its own (#7915), as the import sheet has one (#7152): Go to Artist and Go to Album —
/// the menu's, the title's, the cover's and the artist line's — push onto it, so Back returns to the player instead
/// of closing it and landing on the section underneath. The player keeps no navigation bar; a pushed page shows
/// its own. The mini player stays out of the pushed pages (`hidesMusicStrip`): its tap would only ask for the
/// player that is already up, and the player is one Back away. Underneath, the strip the player zooms from is
/// untouched.
private struct MusicNowPlayingStack: View {
    @State private var stack = RoutePath()
    var body: some View {
        @Bindable var stack = self.stack
        NavigationStack(path: $stack.path) {
            MusicNowPlayingOpening { MusicNowPlayingScreen() }
                .toolbar(.hidden, for: .navigationBar)
                .routeDestinations()
        }
        .environment(\.openRoute, stack.opener)
        .environment(\.swapRoute, stack.swapper)
        .environment(\.hidesMusicStrip, true)
        // Host alerts and toasts on the NavigationStack itself so pushed Artist/Album pages can present them (#11521).
        .musicPlaylistPrompts().modifier(MusicPlaylistToastHost(bottomPadding: 140))
        .musicInstrumentalChoices()
    }
}

/// Now Playing while it opens (owner, 12-07): the zoom out of the mini player, or the sheet sliding up, carries only the
/// loading dots on the player's own ground. The player itself, with its style's cover and backdrop, lyrics, Up Next and
/// Turntable's 3D deck, is built once the screen has landed and fades in over the dots. Built in the first frame of
/// the zoom, it held the animation for 170 to 310 ms (`-qaFrameGaps`, iPhone simulator, -O build). Closing keeps the
/// player as it is: nothing is built again on the way down. The classic (Standard) skin skips the wait: it needs no
/// initialization, so it shows at once with no centered loading (#6177).
private struct MusicNowPlayingOpening<Player: View>: View {
    @ViewBuilder var player: () -> Player
    @State private var phase = Phase.opening
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// The dots alone, then the player fading in over them, then the player alone (the dots and their clock gone).
    private enum Phase { case opening, fading, open }

    /// Whether this opening needs the wait: the classic (Standard) layout needs no initialization — no 3D deck to
    /// build — so it shows at once. The other styles keep the wait. Sideways, Glass and Studio show the standard
    /// layout too (the same rule as MusicNowPlayingWait.shown), so they skip the wait as well; only the Turntable
    /// deck keeps it sideways. This only gates what is visible: the phase machine below still runs to .open, so
    /// switching to another style later cannot strand the player on the wait screen.
    private var needsWait: Bool {
        // Nor does a layout project's player.
        guard PlayerLayoutLibrary.shared.redraws(.musicPlayer) == nil else { return false }
        let skin = MusicSkinAccess.shared.showing
        let shown = verticalSizeClass == .compact && skin != .turntable ? MusicPlayerSkin.standard : skin
        return shown != .standard
    }

    var body: some View {
        ZStack {
            if needsWait && phase != .open {
                MusicNowPlayingWait(skin: MusicSkinAccess.shared.showing, sideways: verticalSizeClass == .compact)
            }
            if !needsWait || phase != .opening {
                player().transition(.opacity)
            }
        }
        .background {
            PresentationLanded {
                guard phase == .opening else { return }
                #if DEBUG
                QAFrameGaps.note("now playing: landed, player in") // with -qaFrameGaps
                #endif
                withAnimation(.easeOut(duration: 0.25)) { phase = .fading } completion: { phase = .open }
            }
        }
    }
}

/// The dots, or Classic's spinner (Settings › Playback › Loading Animation), on the ground the style draws on: the
/// cover's colour for Standard, black for Glass and Turntable, Studio's ground.
private struct MusicNowPlayingWait: View {
    let skin: MusicPlayerSkin
    let sideways: Bool
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.nowPlayingCoversScreen) private var coversScreen
    @State private var tint = Color(white: 0.24)

    /// Sideways, Glass and Studio show the standard layout (MusicNowPlayingScreen).
    private var shown: MusicPlayerSkin { sideways && skin != .turntable ? .standard : skin }
    private var light: Bool { shown == .studio && scheme == .light }

    var body: some View {
        ZStack {
            ground.ignoresSafeArea()
            if LoadingStyle.isClassic {
                ProgressView().controlSize(.large).tint(light ? .black : .white)
            } else if light {
                // The dots are white; on Studio's light ground they are drawn dark.
                BreathingField(pattern: .current).colorInvert().opacity(0.6).ignoresSafeArea()
            } else {
                BreathingField(pattern: .current).ignoresSafeArea()
            }
        }
        .preferredColorScheme(coversScreen && shown != .studio ? .dark : nil)
        .task(id: store.music.track?.artwork) {
            // The colour the standard player's ground starts from, when the cover gives one in time.
            guard shown == .standard, let url = store.music.track?.artwork, let color = await PosterPalette.average(url) else { return }
            withAnimation(.easeInOut(duration: 0.3)) { tint = color }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Now Playing"))
    }

    @ViewBuilder private var ground: some View {
        switch shown {
        case .studio: MusicStudioLook.ground
        case .glass, .turntable: Color.black
        case .standard:
            LinearGradient(colors: [tint.blend(with: .black, by: 0.2), tint.blend(with: .black, by: 0.62)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Calls `landed` once the screen it is in has come to rest. The zoom out of the mini player takes about a second to
/// report itself finished, but its last 0.6 s or so move the screen by less than a point, so a zoom has landed after
/// `zoomTime`. UIKit's end of the presentation (sheets), a screen that came on with no animation, or a second's wait
/// cover the rest. Never by looking at the layer being zoomed: asking for its presentation layer makes the system's
/// AnimationKit work the zoom out there and then, and on iOS 27 it ended the app when the mini player's layer was gone.
private struct PresentationLanded: UIViewControllerRepresentable {
    let landed: @MainActor () -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller(landed: landed, zooms: context.environment.nowPlayingCoversScreen && Self.canZoom)
    }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.landed = landed }

    /// Where the screen grows out of the music bar (`musicNowPlaying`) and doesn't slide up.
    private static var canZoom: Bool {
        if #available(iOS 26, *) { return true }
        if #available(iOS 18, *) { return UIDevice.current.userInterfaceIdiom == .phone }
        return false
    }

    final class Controller: UIViewController {
        var landed: @MainActor () -> Void
        private let zooms: Bool
        private static let zoomTime = 0.45
        private var fallback: Task<Void, Never>?

        init(landed: @escaping @MainActor () -> Void, zooms: Bool) {
            self.landed = landed
            self.zooms = zooms
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // UIKit finds the presentation's coordinator from this child.
            let coordinator = transitionCoordinator
            coordinator?.animate(alongsideTransition: nil) { [weak self] context in
                if !context.isCancelled { self?.land() }
            }
            let wait = zooms && coordinator != nil ? Self.zoomTime : 1
            fallback?.cancel()
            fallback = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.land()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            land()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            fallback?.cancel()
        }

        private func land() {
            fallback?.cancel()
            landed()
        }
    }
}

private struct NowPlayingPull: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.nowPlayingCoversScreen) private var coversScreen
    private var needed: Bool {
        if #available(iOS 26, *) { return false }
        return coversScreen && !MusicNowPlayingScreen.phoneCoversScreen
    }
    func body(content: Content) -> some View {
        // Before the buttons under it, so a pull that starts on one isn't also a tap.
        content.highPriorityGesture(DragGesture(minimumDistance: 16, coordinateSpace: .global).onChanged { drag in
            guard drag.translation.height > 90, drag.translation.height > abs(drag.translation.width) * 1.5, store.music.presentsPlayer else { return }
            store.music.presentsPlayer = false
        }, including: needed ? .all : .subviews)
    }
}

/// Marks the mini player as the place Now Playing zooms from, where it is shown full screen.
struct NowPlayingZoomSource: ViewModifier {
    /// Off for a reader's strip, which opens nothing: two sources of one ID would leave the zoom to either.
    var active = true
    @Environment(\.nowPlayingZoom) private var zoom
    func body(content: Content) -> some View {
        if #available(iOS 18, *), active, let zoom {
            content.matchedTransitionSource(id: MusicNowPlayingScreen.zoomSource, in: zoom)
        } else {
            content
        }
    }
}
private extension View {
    /// Runs `action` when a finger starts scrolling the scroll view in here, not when it follows the song. iOS 17
    /// can't tell, so there only a tap or the time puts the lyrics' timing away.
    @ViewBuilder func onUserScroll(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            self
        }
    }
}

/// The line being sung and the ones after it, under the cover and title (#9276), so following the words needs no trip into
/// the lyrics and back; a tap opens them. Only timed lyrics can say which line that is. A view of its own: the line
/// follows the song's clock, four times a second, which would redraw the whole page and its open menus.
struct MusicCoverLyrics: View {
    /// Music Settings › Lyrics Under the Cover; off unless switched on.
    static let key = "musicLyricsUnderCover"
    let open: () -> Void
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        if let lyrics = music.lyrics, lyrics.synced, !lyrics.lines.isEmpty {
            let look = MusicLyricsLook.shared, current = music.currentLyric, count = Self.count
            let size = 15 * min(look.scale, 1.3), spacing = 4 * look.lineSpacing
            Button(action: open) {
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(MusicLyrics.window(current: current, count: count, total: lyrics.lines.count, before: 0, showsNext: false), id: \.self) { index in
                        let text = lyrics.lines[index].text.trimmingCharacters(in: .whitespaces)
                        Text(text.isEmpty ? "♪" : text)
                            .font(look.font(size: size, weight: index == current ? .semibold : .regular))
                            .foregroundStyle(index == current ? look.sung(.white) : look.upcoming(.white.opacity(0.55)))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: size * 1.3, maxHeight: size * 1.3, alignment: (look.pickedAlignment ?? .leading).frame)
                    }
                }
                // As high for a last line or two as for all of them, so the controls don't move.
                .frame(height: CGFloat(count) * size * 1.3 + CGFloat(count - 1) * spacing, alignment: .top)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .accessibilityLabel(L10n.text("Lyrics"))
            .accessibilityIdentifier("music.coverLyrics")
            .animation(.easeInOut(duration: 0.25), value: current)
        }
    }

    /// A small iPhone (SE) has room for two under a cover still worth looking at.
    private static var count: Int { UIScreen.main.bounds.height < 700 ? 2 : 3 }
}

/// The title, scrubber and buttons beside the lyrics, faded while the lines are left alone (#8165): they keep their
/// places, so the lines don't jump, and take no touches while hidden.
private struct MusicChromeFade: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}
#endif
