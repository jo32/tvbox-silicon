#if os(macOS)
import AVKit
import SwiftUI
import TVCore

/// The player while a song is loaded, as Music has it on the Mac: one glass bar floating over the
/// bottom of the window, on every page. The transport is on the left, the song in the middle (a
/// click opens Now Playing), and the menu, lyrics, Up Next, AirPlay and volume on the right.
struct MusicMacBar: View {
    @Environment(Store.self) private var store
    @State private var showsChannels = false
    @State private var showsLyricsPicker = false
    @State private var showsSongInfo = false
    @State private var showsSkip = false
    /// The song the bar still shows while it leaves.
    @State private var lastTrack: MusicTrack?
    /// The width the page gives the bar. Every button needs 530 pt: beside the assistant in a smaller window the page has
    /// less, and the bar's own width pushed the assistant past the window's edge (#9624). There it keeps the buttons
    /// used most; the others are in Now Playing, a click on the song away.
    @State private var width: CGFloat = 720
    /// Each page has its own bar and cover.
    let cover: CoverZoom
    private var narrow: Bool { width < 530 }
    #if DEBUG
    private static var qaOpened = false
    #endif

    var body: some View {
        let music = store.music
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                if !narrow {
                MusicMacButton(symbol: music.playOrder.symbol, label: music.playOrder.label, size: 11, on: music.playOrder != .inOrder) { music.cyclePlayOrder() }
                }
                // A podcast or a listening chapter skips within itself (#7406, #11834).
                if music.skipsWithinTrack {
                    MusicMacButton(symbol: "gobackward.15", label: "Back 15 Seconds", size: 14, prominent: true) { music.skip(by: -15) }
                } else {
                    MusicMacButton(symbol: "backward.fill", label: "Previous", size: 14, prominent: true) { music.previous() }
                }
                MusicMacPlayButton(size: 19, frame: 34)
                if music.skipsWithinTrack {
                    MusicMacButton(symbol: "goforward.30", label: "Forward 30 Seconds", size: 14, prominent: true) { music.skip(by: 30) }
                } else {
                    MusicMacButton(symbol: "forward.fill", label: "Next", size: 14, prominent: true) { music.next() }.disabled(!music.canAdvance)
                }
                if !narrow {
                MusicMacButton(symbol: "repeat", label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), size: 11, on: music.activeListRepeat) { music.toggleListRepeat() }
                    .disabled(!music.offersRepeat)
                }
            }
            song(music)
            HStack(spacing: 0) {
                MusicMacMenu(showsChannels: $showsChannels, showsSongInfo: $showsSongInfo, showsSkip: $showsSkip, showsLyricsPicker: $showsLyricsPicker, offersMini: narrow)
                if !narrow {
                MusicMacButton(symbol: "quote.bubble", label: "Lyrics", size: 13) { open(.lyrics) }
                MusicMacButton(symbol: "list.bullet", label: "Up Next", size: 13) { open(.queue) }
                MusicMacRoutePicker(player: music.player).frame(width: 30, height: 30).help(L10n.text("AirPlay"))
                }
                MusicMacVolumeButton()
                if !narrow {
                MusicMacMiniButton()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .glassSurface(.regular, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .frame(minWidth: 0, maxWidth: 720)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.horizontal, Layout.gutter).padding(.bottom, 12)
        .sheet(isPresented: $showsChannels) { MusicAudioSourceView() }
        #if DEBUG
        .task { await MusicAudioSourceQA.open($showsChannels) }
        #endif
        .sheet(isPresented: $showsLyricsPicker) { MusicLyricsPicker() }
        .sheet(isPresented: $showsSongInfo) { MusicSongInfoView() }
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: store.music, book: true) }
        #if DEBUG
        // `-qaNowPlaying lyrics|queue` opens Now Playing on that panel once, for screenshots. Once:
        // every page has its own bar.
        .task {
            guard !Self.qaOpened, let panel = UserDefaults.standard.string(forKey: "qaNowPlaying") else { return }
            Self.qaOpened = true
            open(panel == "queue" ? .queue : .lyrics)
            // `-qaCloseNowPlaying <seconds>` closes it again after that long, to see what closing leaves behind.
            let close = UserDefaults.standard.double(forKey: "qaCloseNowPlaying")
            guard close > 0 else { return }
            try? await Task.sleep(for: .seconds(close))
            store.music.presentsPlayer = false
        }
        #endif
    }

    /// Now Playing on `panel`; the same button again closes it.
    private func open(_ panel: MusicNowPlayingPanel) {
        let music = store.music
        if music.presentsPlayer && music.nowPlayingPanel == panel { music.presentsPlayer = false; return }
        music.nowPlayingPanel = panel
        music.windows.showPlayer(store, from: cover)
    }

    /// Cover, title and artist over a hairline of progress; the whole of it opens Now Playing.
    private func song(_ music: MusicPlaybackSession) -> some View {
        let track = music.track ?? lastTrack
        return Button { open(music.nowPlayingPanel) } label: {
            HStack(spacing: 10) {
                MusicArtwork(url: track?.artwork, size: 36).environment(\.coverZoom, cover).musicCoverPlace(.bar)
                    // Large, for the way into Now Playing: the bar's own is decoded at its size.
                    .task(id: track?.artwork) {
                        cover.large = nil
                        if let url = track?.artwork, let image = await PosterPalette.image(url), !Task.isCancelled { cover.large = image }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(track?.title ?? "").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Group {
                        if let notice = music.notice {
                            Text(notice).foregroundStyle(Brand.amber)
                        } else if let failure = music.failure {
                            Text(failure).foregroundStyle(Brand.amber)
                        } else if music.phase == .resolving {
                            Text(L10n.text("Finding the best channel…"))
                        } else {
                            Text(MusicMacNowPlaying.byline(track))
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if !narrow { MusicMacTimes() }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { MusicMacProgressLine().padding(.horizontal, 6) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(minWidth: narrow ? 60 : 160, maxWidth: 360)
        .help(L10n.text("Now Playing"))
        .accessibilityLabel(L10n.text("Now Playing"))
        .onChange(of: music.track, initial: true) { _, track in if let track { lastTrack = track } }
    }
}

extension View {
    /// The music bar floating over the bottom of a page, while a song is loaded. Each page carries
    /// its own: a page pushed in the Mac's detail column takes neither the stack's safe-area
    /// insets nor its overlays.
    func musicBar() -> some View { modifier(MusicBarInset()) }
}

private struct MusicBarInset: ViewModifier {
    @Environment(Store.self) private var store
    @State private var shown: ListeningStrip??
    @State private var cover = CoverZoom()
    private var shows: ListeningStrip? { ListeningStrip.shown(store) }
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            // Always there, so the bar's coming and going is heard: it rises in and the page makes room for it.
            VStack(spacing: 0) {
            if (shown ?? shows) != nil {
                // 閱讀器隱藏控制列時，音樂列也淡出；保留安全區域的高度，頁面文字不會因此重新排版。
                Group {
                    if (shown ?? shows) == .book {
                        NovelListeningBar()
                            .frame(height: 54).glassSurface(.regular, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 16, y: 6)
                            .frame(maxWidth: 480).padding(.horizontal, Layout.gutter).padding(.bottom, 12)
                    } else if !store.music.windows.showsMini && (!store.music.presentsPlayer || store.music.windows.cover === cover) {
                        // Keep the cover in place for the animation without showing the bar through Glass.
                        MusicMacBar(cover: cover)
                            .opacity(store.music.presentsPlayer ? 0 : 1)
                            .allowsHitTesting(!store.music.presentsPlayer)
                            .accessibilityHidden(store.music.presentsPlayer)
                    }
                }
                    .opacity(store.readerChromeVisible ? 1 : 0)
                    .allowsHitTesting(store.readerChromeVisible)
                    .animation(.smooth(duration: 0.2), value: store.readerChromeVisible)
                    .transition(ContinuousMotion.barTransition)
            }
            }
            .lingers(shows, in: $shown)
        }
    }
}

/// While Now Playing covers the window: the pages' toolbar items and the title are hidden, and
/// AirPlay, volume, Mini Player and Close are one title-bar accessory at the trailing end. Controls drawn under
/// the title bar lost their clicks and drags to it (dragging the volume moved the window);
/// replacing the window's toolbar made SwiftUI throw; hiding its items one by one lasted only
/// until SwiftUI next refreshed them. So the toolbar's own view is hidden instead: the toolbar
/// still holds its height, and the window's buttons keep the room they have on the pages.
/// The title bar also draws the toolbar's background over the player, a light strip across
/// the top in full screen (reported on macOS 26, #8561), so while covered it is made
/// transparent with no separator line, as the video playback window already does.
struct NowPlayingWindowChrome: NSViewRepresentable {
    let active: Bool
    let store: Store
    func makeNSView(context: Context) -> NSView { NSView() }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateNSView(_ view: NSView, context: Context) {
        let active = active, coordinator = context.coordinator, store = store
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if active { coordinator.cover(window, store: store) } else { coordinator.uncover(window) }
        }
    }

    @MainActor final class Coordinator {
        private var accessories: [NSTitlebarAccessoryViewController] = []
        private weak var toolbarView: NSView?
        private var titlebarWasTransparent = false
        private var titlebarSeparatorStyleWas: NSTitlebarSeparatorStyle = .automatic
        /// Watches the hidden toolbar: SwiftUI showed it again when it next refreshed the items (a search field
        /// taking focus, a page's toolbar changing), and the pages' toolbar came back over the player (#8078).
        private var toolbarWatch: NSKeyValueObservation?
        private var covering = false

        func cover(_ window: NSWindow, store: Store) {
            covering = true
            // Every update, not only the first: the toolbar's view can be a new one by now.
            hideToolbar(of: window)
            guard accessories.isEmpty else { return }
            titlebarWasTransparent = window.titlebarAppearsTransparent
            titlebarSeparatorStyleWas = window.titlebarSeparatorStyle
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: MusicMacWindowControls().environment(store))
            host.frame.size = host.fittingSize
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .trailing
            accessory.view = host
            window.addTitlebarAccessoryViewController(accessory)
            accessories = [accessory]
        }

        func uncover(_ window: NSWindow) {
            covering = false
            guard !accessories.isEmpty else { return }
            accessories.forEach { $0.removeFromParent() }
            accessories = []
            toolbarWatch = nil
            toolbarView?.isHidden = false
            window.titlebarAppearsTransparent = titlebarWasTransparent
            window.titlebarSeparatorStyle = titlebarSeparatorStyleWas
            window.titleVisibility = .visible
        }

        /// Hides the pages' toolbar and keeps it hidden while covered; a search field in it gives up the keyboard, so
        /// typing doesn't go to a field no one can see.
        private func hideToolbar(of window: NSWindow) {
            let found = Self.toolbarView(of: window)
            if found !== toolbarView {
                toolbarWatch = nil
                toolbarView = found
                toolbarWatch = found?.observe(\.isHidden, options: [.new]) { [weak self] view, _ in
                    MainActor.assumeIsolated {
                        guard let self, self.covering, !view.isHidden else { return }
                        view.isHidden = true
                    }
                }
            }
            guard let bar = toolbarView else { return }
            bar.isHidden = true
            if let responder = window.firstResponder as? NSView, responder.isDescendant(of: bar) { window.makeFirstResponder(nil) }
        }

        /// The window's toolbar view: in its frame view, or, in full screen, in the separate window AppKit moves the
        /// toolbar into at the top of the screen.
        private static func toolbarView(of window: NSWindow) -> NSView? {
            if let found = window.contentView?.superview.flatMap(toolbarView(in:)) { return found }
            for other in NSApp.windows where other !== window && NSStringFromClass(type(of: other)).contains("FullScreen") {
                if let found = other.contentView?.superview.flatMap(toolbarView(in:)) ?? other.contentView.flatMap(toolbarView(in:)) {
                    return found
                }
            }
            return nil
        }

        /// AppKit's view drawing the toolbar's items, inside the window's frame view.
        private static func toolbarView(in view: NSView) -> NSView? {
            if NSStringFromClass(type(of: view)) == "NSToolbarView" { return view }
            for subview in view.subviews { if let found = toolbarView(in: subview) { return found } }
            return nil
        }
    }
}

private struct MusicMacMiniButton: View {
    @Environment(Store.self) private var store

    var body: some View {
        MusicMacButton(symbol: "pip.enter", label: "Mini Player") { store.music.windows.showMini(store) }
    }
}

/// AirPlay, volume, Mini Player and Close, in one glass capsule at the top right of Now Playing.
private struct MusicMacWindowControls: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var system
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard

    var body: some View {
        let scheme = MusicMacNowPlaying.scheme(for: MusicSkinAccess.shared.showing, system: system)
        HStack(spacing: 10) {
            MusicMacRoutePicker(player: store.music.player, color: scheme == .dark ? .white : .black)
                .id(scheme)
                .frame(width: 20, height: 20).help(L10n.text("AirPlay"))
            // Glass and Studio have their own volume in the player; the standard and turntable skins show the
            // same speaker button that opens a slider as the bar at the foot does (#7699).
            if skin == .standard || skin == .turntable { MusicMacVolumeButton() }
            if store.music.presentsPlayer && !store.watchLobbyPresented { MusicMacMiniButton() }
            Divider().frame(height: 16)
            Button { store.music.presentsPlayer = false } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 22).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(L10n.text("Close"))
            .accessibilityLabel(L10n.text("Close"))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .glassSurface(.regular, in: Capsule())
        .padding(.trailing, 14).padding(.vertical, 10)
        .environment(\.colorScheme, scheme)
    }
}

/// The song's progress as a hairline along the bottom of the bar's middle.
struct MusicMacProgressLine: View {
    @Environment(Store.self) private var store
    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let fraction = total > 0 ? min(1, max(0, (music.seekingTo ?? music.position) / total)) : 0
        Capsule().fill(Color.primary.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in Capsule().fill(Color.primary.opacity(0.55)).frame(width: proxy.size.width * fraction) }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
    }
}

/// Elapsed and total beside the song (#6317): the hairline alone said how far, not how long. A view of its own, like the
/// hairline, so the bar around it isn't drawn again as the song plays.
private struct MusicMacTimes: View {
    @Environment(Store.self) private var store
    var body: some View {
        let music = store.music
        if let duration = music.duration, duration > 0 {
            Text(MusicTime.text(min(music.seekingTo ?? music.position, duration)) + " / " + MusicTime.text(duration))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .accessibilityHidden(true)
        }
    }
}

/// A borderless round control: secondary at rest, filled behind when switched on.
struct MusicMacButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 13
    var on = false
    /// Drawn in the primary colour without being on, like the play button.
    var prominent = false
    var frame: CGFloat = 30
    /// False where a light of the row's own slides to the button that is on.
    var lit = true
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(on || prominent ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .opacity(enabled ? 1 : 0.4)
                .frame(width: frame, height: frame)
                .background(Color.primary.opacity(on ? (lit ? 0.14 : 0) : hovering && enabled ? 0.07 : 0), in: Circle())
                .contentShape(Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L10n.text(label))
        .accessibilityLabel(L10n.text(label))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The script Chinese lyrics show in (`MusicLyricsScriptPicker`), beside Show Translation: lit while it holds one
/// script instead of following the app's language.
private struct MusicLyricsScriptMenu: View {
    @Environment(Store.self) private var store
    @State private var hovering = false

    var body: some View {
        let chosen = store.music.lyricsScript != .original
        Menu {
            MusicLyricsScriptPicker().pickerStyle(.inline)
        } label: {
            Image(systemName: "character")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(chosen ? 0.14 : hovering ? 0.07 : 0), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(L10n.text("Chinese Script"))
        .accessibilityLabel(L10n.text("Chinese Script"))
        .accessibilityValue(MusicLyricsScriptPicker.title(store.music.lyricsScript))
    }
}

/// Play or pause; a spinner while a channel is found, Retry after a failure.
struct MusicMacPlayButton: View {
    @Environment(Store.self) private var store
    var size: CGFloat
    var frame: CGFloat
    var body: some View {
        let music = store.music
        if music.failure != nil {
            MusicMacButton(symbol: "arrow.clockwise", label: "Retry", size: size * 0.8, prominent: true, frame: frame) { music.retry() }
        } else if music.busy && !music.isPlaying {
            ProgressView().appControlSize(frame > 40 ? .regular : .small).frame(width: frame, height: frame)
        } else {
            MusicMacButton(symbol: music.isPlaying ? "pause.fill" : "play.fill", label: music.isPlaying ? "Pause" : "Play",
                           size: size, prominent: true, frame: frame) { music.toggle() }
        }
    }
}

/// The song's menu: what is playing and from where, Channels, lyrics timing, and Stop.
struct MusicMacMenu: View {
    @Environment(Store.self) private var store
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @Binding var showsChannels: Bool
    @Binding var showsSongInfo: Bool
    @Binding var showsSkip: Bool
    @Binding var showsLyricsPicker: Bool
    var offersMini = false
    @State private var showsLyricsLook = false
    @State private var showsSound = false
    @State private var showsSpeed = false
    var body: some View {
        let music = store.music
        Menu {
            if offersMini {
                Button { music.windows.showMini(store) } label: { Label(L10n.text("Mini Player"), menuIcon: "pip.enter") }
                Divider()
            }
            if let track = music.track {
                Button { showsSongInfo = true } label: { Label(L10n.text("Song Info"), menuIcon: "info.circle") }
                FavoriteMenuButton(item: .music(track), name: track.title)
                MusicPlaylistMenu(tracks: [track])
                MusicArtistMenu(track: track)
                MusicAlbumMenu(track: track)
                MusicQueuePlaylistMenu()
                MusicVideoMenuItem(track: track)
                MusicSongFindMenuItems(track: track)
                Divider()
            }
            if music.sourceStream != nil {
                Button { music.openInVideoPlayer() } label: { Label(L10n.text("Open in Video Player"), menuIcon: "play.rectangle") }
            } else {
                Button { showsChannels = true } label: { Label(L10n.text("Audio Source"), menuIcon: "antenna.radiowaves.left.and.right") }
            }
            // The quality playing, and another for this song or as the default (#4882); the equalizer and the rest (#1861).
            if music.offersQuality { MusicQualityMenu() }
            // Listening chapters play faster or slower (#2540, #9382): the phone's Now Playing has
            // the speed beside its transport, the Mac's menu had none, so a book on the Mac was 1×.
            if music.offersSpeed {
                Menu {
                    MusicSpeedChoices(music: music) { showsSpeed = true }
                } label: {
                    Label(L10n.text("Playback Speed"), menuIcon: "speedometer")
                }
            }
            MusicSoundMenuButton { showsSound = true }
            // A book's intro and outro, for all its chapters (#1486); never a song's.
            if music.canSkip { SkipTimesMenuButton(session: music) { showsSkip = true } }
            if let track = music.track { MusicDownloadMenuItems(tracks: [track]) }
            if music.lyrics?.synced == true {
                Divider()
                Button(L10n.text("Lyrics Earlier")) { music.adjustLyrics(by: 0.5) }
                Button(L10n.text("Lyrics Later")) { music.adjustLyrics(by: -0.5) }
                if music.lyricsOffset != 0 { Button(L10n.text("Reset")) { music.resetLyricsOffset() } }
            }
            // Other lyrics, when these are wrong or out of time, or none were found (#3995).
            if music.track != nil {
                if music.lyrics?.synced != true { Divider() }
                Button(L10n.text("Choose Lyrics…")) { showsLyricsPicker = true }
            }
            // Every player style shares this menu, so the script choice is here as well as on
            // Standard's panel switch (#3987).
            if music.lyricsHaveChinese {
                Menu {
                    MusicLyricsScriptPicker().pickerStyle(.inline)
                } label: {
                    Label(L10n.text("Chinese Script"), menuIcon: "character")
                }
            }
            // The lyrics window over other apps (#5169), and the lyrics' look (#4604); both also in Music Settings.
            MusicFloatingLyricsMenuItems()
            Button { showsLyricsLook = true } label: { Label(L10n.text("Lyrics Settings…"), menuIcon: "paintpalette") }
            Divider()
            // Switches Now Playing's look in place; also in Music Settings.
            Picker(selection: $skin) {
                MusicPlayerStyleChoices()
            } label: {
                Label(L10n.text("Player Style"), menuIcon: "paintpalette")
            }
            .pickerStyle(.menu)
            SleepTimerMenu(item: music.sleepItem)
            Button(role: .destructive) { music.stopFromBar() } label: { Label(L10n.text("Stop"), menuIcon: "xmark") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.text("More"))
        .accessibilityLabel(L10n.text("More"))
        .popover(isPresented: $showsSpeed) { MusicListeningSpeedControls(music: music).frame(width: 300) }
        .sheet(isPresented: $showsSound) { MusicSoundView().environment(store) }
        // The same menu is in the bar and in Now Playing: either way the page opens on the section's stack.
        .environment(\.openRoute, .underNowPlaying(store))
        .environment(\.swapRoute, nil)
        .sheet(isPresented: $showsLyricsLook) { MusicLyricsSettingsView() }
    }
}

/// A speaker button that shows the volume slider over it only while asked for (#7699): the player bar at the
/// window's foot and Now Playing's top-right controls both use it, so a volume bar no longer sits permanently on
/// screen in the standard and turntable skins.
struct MusicMacVolumeButton: View {
    @Environment(Store.self) private var store
    var size: CGFloat = 13
    @State private var showsVolume = false

    var body: some View {
        MusicMacButton(symbol: MusicMacVolume.symbol(store.music.volume), label: "Volume", size: size) { showsVolume.toggle() }
            .popover(isPresented: $showsVolume, arrowEdge: .top) { MusicMacVolume().frame(width: 200).padding(14) }
            .accessibilityValue("\(Int((store.music.volume * 100).rounded()))%")
    }
}

/// The player's volume between a quiet and a loud speaker.
struct MusicMacVolume: View {
    @Environment(Store.self) private var store
    static func symbol(_ volume: Double) -> String {
        volume <= 0 ? "speaker.slash.fill" : volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
    var body: some View {
        @Bindable var music = store.music
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
            Slider(value: $music.volume, in: 0...1).appControlSize(.small)
            Image(systemName: "speaker.wave.3.fill").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Volume"))
    }
}

/// The system's AirPlay button, sending this player's sound.
struct MusicMacRoutePicker: NSViewRepresentable {
    let player: AVPlayer
    var color: NSColor = .secondaryLabelColor
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = player
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(color, for: .normal)
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        // The session makes a new player after the system's media services restart.
        if view.player !== player { view.player = player }
    }
}

/// Now Playing over the whole window: the cover, the song and its controls on the left on a
/// backdrop blurred from the cover, and the lyrics or Up Next filling the right. Escape, the close
/// button or the bar's song closes it.
struct MusicMacNowPlaying: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var system
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @State private var tint = Color(white: 0.22)
    @State private var showsChannels = false
    @State private var showsLyricsPicker = false
    @State private var showsSongInfo = false
    @State private var showsSkip = false
    @AppStorage("musicShowsTranslation") private var showsTranslation = true

    var body: some View {
        let music = store.music
        let showing = MusicSkinAccess.shared.showing
        Group {
            switch showing {
            case .standard: standard(music)
            case .glass: MusicGlassNowPlaying(menu: menu)
            case .studio: MusicStudioNowPlaying(menu: menu)
            case .turntable: MusicTurntableNowPlaying(menu: menu)
            }
        }
        .id(showing)
        .transition(.opacity)
        .animation(.smooth(duration: 0.35), value: showing)
        .onChange(of: skin) { _, skin in MusicSkinAccess.shared.chose(skin) }
        .modifier(MusicSkinRefusalToast())
        .background {
            // Escape closes; Close itself is in the window's toolbar (NowPlayingWindowChrome).
            Button(L10n.text("Close")) { music.presentsPlayer = false }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            // ⌘W closes Now Playing too, not the window under it (#7404). Only while it shows, so ⌘W closes windows as before.
            MusicCloseKeyCatcher { music.presentsPlayer = false }.frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .environment(\.colorScheme, Self.scheme(for: showing, system: system))
        .task(id: music.track?.artwork) {
            guard let url = music.track?.artwork, let color = await PosterPalette.average(url) else { return }
            withAnimation(.easeInOut(duration: 0.6)) { tint = color }
        }
        .onChange(of: music.track == nil) { _, gone in if gone { music.presentsPlayer = false } }
        .sheet(isPresented: $showsChannels) { MusicAudioSourceView() }
        .sheet(isPresented: $showsLyricsPicker) { MusicLyricsPicker() }
        .sheet(isPresented: $showsSongInfo) { MusicSongInfoView() }
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: store.music, book: true) }
    }

    /// Standard is always dark, Studio always light; Glass follows the system and picks its ink from the cover.
    static func scheme(for skin: MusicPlayerSkin, system: ColorScheme) -> ColorScheme {
        switch skin {
        case .standard: .dark
        case .glass: system
        case .studio: .light
        case .turntable: .dark
        }
    }

    private var menu: MusicMacMenu {
        MusicMacMenu(showsChannels: $showsChannels, showsSongInfo: $showsSongInfo, showsSkip: $showsSkip, showsLyricsPicker: $showsLyricsPicker)
    }

    /// The cover, the song and its controls on the left, the lyrics or Up Next on the right, on the cover's blurred colours.
    private func standard(_ music: MusicPlaybackSession) -> some View {
        GeometryReader { proxy in
            let art = max(180, min(proxy.size.width * 0.28, proxy.size.height - 340, 400))
            HStack(spacing: max(48, proxy.size.width * 0.07)) {
                VStack(alignment: .leading, spacing: 0) {
                    // The cover opens the album too, as the title does.
                    MusicTrackLink(.album, track: music.track) { MusicLargeArtwork(url: music.track?.artwork, lookup: .song(music.track), size: art) }
                        .coverLanding(cornerRadius: art * 0.12)
                        .shadow(color: .black.opacity(0.4), radius: 26, y: 14)
                        // As in Music, the cover steps back while paused.
                        .scaleEffect(music.isPlaying || music.busy ? 1 : 0.9)
                        .animation(.spring(response: 0.5, dampingFraction: 0.75), value: music.isPlaying)
                    header(music).padding(.top, 22)
                    MusicScrubber().padding(.top, 10)
                    transport.padding(.top, 4)
                    status(music).padding(.top, 8)
                }
                .frame(width: art)
                Group {
                    switch music.nowPlayingPanel {
                    case .lyrics: MusicNowPlayingLyrics(showsTranslation: showsTranslation)
                    case .queue: MusicUpNext()
                    }
                }
                .frame(maxWidth: 580, maxHeight: .infinity, alignment: .leading)
            }
            .padding(.horizontal, max(56, proxy.size.width * 0.08)).padding(.top, 64).padding(.bottom, 72)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay(alignment: .bottomTrailing) { panelSwitch(music).padding(.trailing, 22).padding(.bottom, 20) }
        .foregroundStyle(.white)
        .tint(.white)
        .background { backdrop(music) }
    }

    /// The cover's colour, then the cover itself blurred to a wash over it.
    private func backdrop(_ music: MusicPlaybackSession) -> some View {
        ZStack {
            LinearGradient(colors: [tint.mix(with: .black, by: 0.12), tint.mix(with: .black, by: 0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let artwork = music.track?.artwork {
                // Blurred small and drawn once, then scaled up: a full-window blur redrawn every
                // frame made opening the player and scrolling the lyrics stutter.
                GeometryReader { proxy in
                    PosterImage(url: artwork, symbol: nil)
                        .frame(width: 48, height: 48)
                        .blur(radius: 7, opaque: true)
                        .saturation(1.25)
                        .drawingGroup()
                        .scaleEffect(max(proxy.size.width, proxy.size.height) / 48 * 1.25)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .opacity(0.8)
                .id(artwork)
                .transition(.opacity)
            }
            Color.black.opacity(0.18)
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func header(_ music: MusicPlaybackSession) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                MusicTrackLink(.album, track: music.track) {
                    Text(music.track?.title ?? "").font(.system(size: 15, weight: .bold)).lineLimit(1)
                }
                MusicBylineLinks(track: music.track)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MusicLikeCurrentButton(size: 13, frame: 30, off: .white) { Circle().fill(.white.opacity(0.14)) }
            menu.background(.white.opacity(0.14), in: Circle())
        }
    }

    private var transport: some View {
        let music = store.music
        return HStack {
            MusicMacButton(symbol: music.playOrder.symbol, label: music.playOrder.label, size: 14, on: music.playOrder != .inOrder, frame: 36) { music.cyclePlayOrder() }
            Spacer(minLength: 0)
            if music.skipsWithinTrack {
                MusicMacButton(symbol: "gobackward.15", label: "Back 15 Seconds", size: 20, prominent: true, frame: 44) { music.skip(by: -15) }
            } else {
                MusicMacButton(symbol: "backward.fill", label: "Previous", size: 20, prominent: true, frame: 44) { music.previous() }
            }
            Spacer(minLength: 0)
            MusicMacPlayButton(size: 28, frame: 52)
            Spacer(minLength: 0)
            if music.skipsWithinTrack {
                MusicMacButton(symbol: "goforward.30", label: "Forward 30 Seconds", size: 20, prominent: true, frame: 44) { music.skip(by: 30) }
            } else {
                MusicMacButton(symbol: "forward.fill", label: "Next", size: 20, prominent: true, frame: 44) { music.next() }.disabled(!music.canAdvance)
            }
            Spacer(minLength: 0)
            MusicMacButton(symbol: "repeat", label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), size: 14, on: music.activeListRepeat, frame: 36) { music.toggleListRepeat() }
                .disabled(!music.offersRepeat)
        }
    }

    /// What needs attention (a failure, the search for a channel) and the channel's credit where it asks for one; the format is in Song Info.
    private func status(_ music: MusicPlaybackSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let failure = music.failure {
                Text(failure).foregroundStyle(Brand.amber)
            } else if music.phase == .resolving {
                Text(L10n.text("Finding the best channel…"))
            }
            // Some services ask to be named while their audio plays, so the credit stays on screen, not only in Song Info.
            if let credit = Self.credit(music) { Text(credit).foregroundStyle(.tertiary) }
        }
        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
    }

    private func panelSwitch(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 10) {
            if music.nowPlayingPanel == .lyrics, music.lyricsHaveChinese {
                MusicLyricsScriptMenu().glassSurface(.regular, in: Circle())
            }
            if music.nowPlayingPanel == .lyrics, music.lyrics?.lines.contains(where: { $0.translation != nil }) == true {
                MusicMacButton(symbol: "character.bubble", label: showsTranslation ? "Hide Translation" : "Show Translation",
                               size: 14, on: showsTranslation, frame: 34) { withAnimation(ContinuousMotion.settle) { showsTranslation.toggle() } }
                    .glassSurface(.regular, in: Circle())
            }
            HStack(spacing: 2) {
                ForEach([MusicNowPlayingPanel.lyrics, .queue], id: \.self) { panel in
                    MusicMacButton(symbol: panel == .lyrics ? "quote.bubble" : "list.bullet", label: panel == .lyrics ? "Lyrics" : "Up Next",
                                   size: 13, on: music.nowPlayingPanel == panel, frame: 30, lit: false) {
                        withAnimation(.smooth(duration: 0.3)) { music.nowPlayingPanel = panel }
                    }
                    .macSelected(music.nowPlayingPanel == panel, id: panel == .lyrics ? "lyrics" : "queue", in: "panel")
                }
            }
            .macHighlights(["panel"], color: .primary.opacity(0.14), radius: 15)
            .padding(2)
            .glassSurface(.regular, in: Capsule())
        }
    }

    static func byline(_ track: MusicTrack?) -> String { MusicSkinParts.byline(track) }

    static func credit(_ music: MusicPlaybackSession) -> String? { MusicSkinParts.credit(music) }
}

/// ⌘W while Now Playing covers the window: Now Playing closes, as Escape does (#7404), and the window stays. File › Close
/// would close the whole window. A local key monitor sees the key before the menu does; it is installed only while Now
/// Playing is on screen, and acts only for the window that shows it, so ⌘W anywhere else closes that window as before.
struct MusicCloseKeyCatcher: NSViewRepresentable {
    let close: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.close = close }
    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stop() }

    final class CatcherView: NSView {
        var close: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      Self.isCommandW(event) else { return event }
                self.close?()
                return nil
            }
        }

        static func isCommandW(_ event: NSEvent) -> Bool {
            event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command
                && event.charactersIgnoringModifiers?.lowercased() == "w"
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
