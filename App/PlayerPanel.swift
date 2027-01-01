import SwiftUI
import TVCore

/// Where a docked panel's strips of chips are on screen: a swipe back along one scrolls it, and must not put the panel
/// away with it (`PlayerPanelDocking`).
@MainActor final class PlayerPanelStrips {
    var frames: [UUID: CGRect] = [:]
}

extension EnvironmentValues {
    /// Nil outside a docked panel.
    @Entry var playerPanelStrips: PlayerPanelStrips? = nil
}

/// On a strip that scrolls sideways (`SourceStrip`): tells the docked panel it is in, if any, where it is.
struct PlayerPanelStripPlace: ViewModifier {
    @Environment(\.playerPanelStrips) private var strips
    @State private var id = UUID()
    func body(content: Content) -> some View {
        if let strips {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { strips.frames[id] = $0 }
                .onDisappear { strips.frames[id] = nil }
        } else {
            content
        }
    }
}

#if os(iOS)

/// A page of the player panel (`PlayerPanel`): what one of its root rows or tiles opens. One level under the root, never
/// deeper; a choice on a page is a list on that page, not another menu.
enum PlayerPanelPage: Hashable {
    case source, audio, subtitles, danmaku, picture, size, skip, episodes, engine, info, speed, sleep, playlists

    var title: String {
        switch self {
        case .source: L10n.text("Source & Quality")
        case .audio: L10n.text("Audio")
        case .subtitles: L10n.text("Subtitles")
        case .danmaku: L10n.text("Danmaku")
        case .picture: L10n.text("Picture")
        case .size: L10n.text("Picture Size")
        case .skip: L10n.text("Skip intro / outro")
        case .episodes: L10n.text("Episodes & Precache")
        case .engine: L10n.text("Player Engine")
        case .info: L10n.text("On-Screen Info")
        case .speed: L10n.text("Playback Speed")
        case .sleep: L10n.text("Sleep Timer")
        case .playlists: L10n.text("Add to Video Playlist")
        }
    }
}

/// A sheet or prompt the player itself presents for the panel, once the panel is out of the way: on an iPhone held
/// upright the panel is a sheet, and a second sheet can't open over it.
enum PlayerPanelAction {
    case episodes, sources, sendDanmaku, danmakuList, danmakuSettings, subtitleSettings, skipTimes
    case sync(SyncKind?)
    case addSubtitleFile(ExternalSubtitles.Slot), addSubtitleAddress(ExternalSubtitles.Slot), searchSubtitles(ExternalSubtitles.Slot)
    case tvSignIn(CloudDriveQRLogin.Drive)
}

/// The player's settings in one panel (12-18): the controls keep only what is touched while watching, and everything
/// that is set lives here. Quick tiles at the top (Picture Size, Aspect Ratio, Sleep Timer, Save Frame…), then a row for
/// each group of settings with its current value, each opening a page of its own. Docked at the side of the picture on
/// an iPad and an iPhone held sideways, a sheet on an iPhone held upright and under a watch page's player.
///
/// It replaces the gear's menu, which had grown to some 25 rows four levels deep. Every row shows only when that menu
/// showed the same item, and does what it did, through the same pickers (`SleepTimerMenu(inline:)` and the like).
struct PlayerPanel: View {
    let channel: Channel
    let session: PlaybackSession
    /// A watch page's player: the page has the title's own episode settings and buttons.
    let inline: Bool
    /// At the side of the picture, on glass; else in a sheet of its own.
    let docked: Bool
    @Binding var showsDanmaku: Bool
    @Binding var smoothsVideo: Bool
    /// Audio Only for this sitting (`AudioOnlyPlayback`), owned by the player screen.
    @Binding var audioOnly: Bool
    let frames: FrameSaver
    /// Playing here rather than on another device, with its picture up: there is a frame to save.
    let canSaveFrame: Bool
    /// Playing here rather than on another device: its sound can be kept on its own.
    let canAudioOnly: Bool
    /// Picks a speed, ending a kept hold speed as the speed button does.
    let setSpeed: (Float) -> Void
    let perform: (PlayerPanelAction) -> Void
    let close: () -> Void
    @State private var page: PlayerPanelPage?

    @Environment(Store.self) private var store
    /// This title's size, owned by the player (#8257).
    @Binding var videoFill: VideoFill
    @Binding var pictureAspect: PictureAspect
    @StoredSetting(PictureShift.key) private var pictureShift = 0.0
    // The same two settings as Playback Settings and MobilePlayer, not a separate player preference.
    @StoredSetting(PictureLevel.key) private var slidesLevels = true
    @StoredSetting(PictureSlide.episodesKey) private var slidesEpisodes = false
    @StoredSetting(PictureSlide.rightEpisodesKey) private var slidesRightEpisodes = false
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    @StoredSetting(PlaybackTags.alwaysKey) private var alwaysShowsTags = false
    @StoredSetting(TitleArtwork.alwaysKey) private var alwaysShowsTitleArtwork = false
    @StoredSetting(PlaybackTags.cornerKey) private var tagsCorner = ""
    @StoredSetting(PlayerStatusBadge.key) private var showsStatus = true
    @StoredSetting(BatteryPercentage.key) private var batteryPercentage = false
    @StoredSetting(ConnectionStatus.key) private var showsNetworkType = false
    @StoredSetting(PlayerStatusBadge.alwaysKey) private var alwaysShowsStatus = false
    @StoredSetting(PlayerStatusBadge.hourlyKey) private var hourlyShowsStatus = false
    @StoredSetting(PlayerStatusBadge.transparentKey) private var transparentStatus = false
    @StoredSetting(PlayerStatusBadge.compactKey) private var compactStatus = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(PlayerStatusBadge.topLeftKey) private var statusOnTopLeft = false
    @AppStorage(DanmakuArea.key) private var danmakuArea = DanmakuArea.standard

    init(channel: Channel, session: PlaybackSession, inline: Bool, docked: Bool, start: PlayerPanelPage?,
         showsDanmaku: Binding<Bool>, smoothsVideo: Binding<Bool>, audioOnly: Binding<Bool>, videoFill: Binding<VideoFill>, pictureAspect: Binding<PictureAspect>, frames: FrameSaver, canSaveFrame: Bool, canAudioOnly: Bool,
         setSpeed: @escaping (Float) -> Void, perform: @escaping (PlayerPanelAction) -> Void, close: @escaping () -> Void) {
        self.channel = channel
        self.session = session
        self.inline = inline
        self.docked = docked
        _showsDanmaku = showsDanmaku
        _smoothsVideo = smoothsVideo
        _audioOnly = audioOnly
        _videoFill = videoFill
        _pictureAspect = pictureAspect
        self.frames = frames
        self.canSaveFrame = canSaveFrame
        self.canAudioOnly = canAudioOnly
        self.setSpeed = setSpeed
        self.perform = perform
        self.close = close
        _page = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if let page {
                    content(page).id(page)
                        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .trailing)))
                } else {
                    root.transition(.asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .leading)))
                }
            }
            .frame(maxHeight: .infinity)
            .clipped()
        }
        .animation(.smooth(duration: 0.3), value: page)
        .environment(\.colorScheme, .dark)
        // A container of its own: without it the name went onto the header's buttons over theirs, Close's among them.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.panel")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            if page != nil {
                Button { page = nil } label: { headerGlyph("chevron.backward") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Back"))
                    .accessibilityIdentifier("player.panel.back")
            }
            Text(page?.title ?? L10n.text("Settings")).font(.headline).lineLimit(1)
            Spacer(minLength: 0)
            Button(action: close) { headerGlyph("xmark") }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("Close"))
                .accessibilityIdentifier("player.panel.close")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, Self.inset).padding(.top, docked ? 14 : 18).padding(.bottom, 2)
    }

    private func headerGlyph(_ symbol: String) -> some View {
        PlayerIcon.image(symbol).font(.system(size: 14, weight: .semibold))
            .frame(width: 30, height: 30)
            .background(.white.opacity(0.14), in: Circle())
            .contentShape(Circle())
    }

    // MARK: Root

    private var root: some View {
        form {
            // The tiles are the rows' section header, not a row: a grouped list masks its rows to the card's rounded
            // corners, which cut into the tiles at the grid's corners.
            Section { rows } header: {
                // Four across where the panel is wide enough (a docked panel is), else three; left-aligned.
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) { tiles }
                    // By the Smooth Motion tile, which stays bright while Low Power Mode pauses it.
                    EnhancementPausedNote().font(.footnote).foregroundStyle(Color.white.opacity(0.85))
                }
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 12, trailing: 0))
            }
        }
    }

    /// Every tile is laid out alike: its icon over one line. A toggle's or a choice's state shows as the tile's plate,
    /// bright while on (Control Center's way), and a choice's tile reads its current value as its label.
    @ViewBuilder private var tiles: some View {
        if !inline, let previous = store.step(back: true, from: channel, session: session) {
            PlayerPanelTile(symbol: "backward.end.fill", tint: .blue, title: previous.title(back: true)) {
                previous.go(); close()
            }
            .disabled(previous.busy)
        }
        // Both open the choices, as Sleep Timer does: going through them a tap at a time ran past the one wanted (#9155).
        PlayerPanelTile(symbol: "arrow.up.left.and.arrow.down.right", tint: .indigo, title: videoFill.title,
                        name: L10n.text("Picture Size"), value: videoFill.title, on: videoFill != .fit) {
            page = .size
        }
        .accessibilityIdentifier("player.panel.pictureSize")
        PlayerPanelTile(symbol: "aspectratio", tint: .indigo, title: pictureAspect.title,
                        name: L10n.text("Picture Aspect Ratio"), value: pictureAspect.title, on: pictureAspect != .original) {
            page = .size
        }
        .accessibilityIdentifier("player.panel.aspect")
        if WatchTogether.shared.offers(channel, store: store) || WatchTogether.shared.covers(channel) {
            PlayerPanelTile(symbol: watchTogetherSymbol, tint: .pink, title: L10n.text("Watch Together"), on: WatchTogether.shared.covers(channel)) {
                close()
                WatchTogether.shared.open(playing: channel, at: session.currentSeconds, store: store)
            }
            .accessibilityIdentifier("player.watchTogether")
        }
        sleepTimerTile
        if !session.isLive {
            PlayerPanelTile(symbol: "repeat.1", tint: .teal, title: L10n.text("Loop Playback"), toggle: session.looping) {
                session.looping.toggle()
            }
            .accessibilityIdentifier("player.panel.loop")
        }
        // Only the sound, here, locked and with the app left, for this video alone: Play Sound in
        // Background as a sitting's choice, not a setting for every video (`AudioOnlyPlayback`).
        PlayerPanelTile(symbol: "headphones", tint: .purple, title: L10n.text("Audio Only"), toggle: audioOnly) {
            audioOnly.toggle()
        }
        .disabled(!canAudioOnly)
        .accessibilityIdentifier("player.panel.audioOnly")
        if VideoEnhancement.offered && VideoEnhancement.canSmooth {
            PlayerPanelTile(symbol: "film.stack", tint: .indigo, title: L10n.text("Smooth Motion"), toggle: smoothsVideo) {
                smoothsVideo.toggle()
            }
        }
        PlayerPanelTile(symbol: "camera.fill", tint: .green, title: L10n.text("Save Frame")) {
            frames.save(session.player, title: channel.name)
        }
        .disabled(!session.showsPicture || frames.busy || !canSaveFrame)
        .accessibilityIdentifier("player.saveFrame")
        PlayerPanelTile(symbol: "info.circle", tint: .blue, title: L10n.text("Video Info"), toggle: showsPlaybackInfo) {
            withAnimation(.smooth(duration: 0.25)) { showsPlaybackInfo.toggle() }
        }
        if session.isLive {
            // A live room the stream dropped out of asks its platform for a fresh address (`refreshLive`).
            PlayerPanelTile(symbol: "arrow.clockwise", tint: .green, title: L10n.text("Refresh")) { session.refreshLive() }
                .disabled(session.loading)
                .accessibilityIdentifier("player.liveRefresh")
            if !WatchTogether.shared.isLent(channel) {
                let on = store.isFavorite(channel)
                PlayerPanelTile(symbol: on ? "heart.fill" : "heart", tint: .pink, title: L10n.text("Like"), toggle: on) {
                    store.toggleFavorite(channel)
                }
                .accessibilityIdentifier("player.favoriteOption")
            }
        } else if !inline, let context = channel.historyContext, !LentSubscriptions.shared.contains(context.origin) {
            // The title's own Like (#6428), as the history row saves it.
            let item = context.favoriteItem()
            let on = store.favorites.contains(item)
            PlayerPanelTile(symbol: on ? "heart.fill" : "heart", tint: .pink, title: L10n.text("Like"), toggle: on) {
                store.favorites.toggle(item)
            }
        }
    }

    /// The panel is reachable from both control styles, including small inline/live players.
    @ViewBuilder private var sleepTimerTile: some View {
        let timer = SleepTimer.shared
        if case .at = timer.mode {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                sleepTimerTile(timer, title: timer.remaining(at: context.date) ?? sleepTitle(timer))
            }
        } else {
            sleepTimerTile(timer, title: sleepTitle(timer))
        }
    }

    private func sleepTimerTile(_ timer: SleepTimer, title: String) -> some View {
        PlayerPanelTile(symbol: "moon.zzz", tint: .cyan, title: title, name: L10n.text("Sleep Timer"),
                        value: timer.isOn ? title : timer.status(item: .episode), on: timer.isOn) { page = .sleep }
            .accessibilityIdentifier("player.panel.sleepTimer")
    }

    /// Sleep Timer's tile: its name while off, else what it was set to ("30 Minutes", "End of Episode").
    private func sleepTitle(_ timer: SleepTimer) -> String {
        guard timer.isOn else { return L10n.text("Sleep Timer") }
        if timer.endsWithItem { return SleepTimerItem.episode.title }
        return timer.minutes.map(SleepTimer.label(minutes:)) ?? timer.status(item: .episode)
    }

    @ViewBuilder private var rows: some View {
        if sourceOffered {
            panelRow(symbol: "sparkles.tv", tint: .purple, page: .source, value: channel.quality ?? lineValue)
        }
        if PlayerAudioPicker.offered(session) { panelRow(symbol: "speaker.wave.2", tint: .pink, page: .audio) }
        panelRow(symbol: "captions.bubble", tint: .orange, page: .subtitles, value: L10n.text(subtitlesShowing ? "On" : "Off"))
        panelRow(symbol: DanmakuPreference.symbol, tint: .teal, page: .danmaku, value: L10n.text(showsDanmaku ? "On" : "Off"))
        panelRow(symbol: "photo", tint: .blue, page: .picture, value: videoFill.title)
        if session.canSkip && !session.isLive {
            panelRow(symbol: "arrow.right.to.line", tint: .mint, page: .skip, value: session.skipSettings.summary)
        }
        if episodesOffered { panelRow(symbol: "list.bullet", tint: .blue, page: .episodes) }
        // Add to Video Playlist for what plays (#10261), which the Mac's menu has had since #6024.
        if let item = playlistItem {
            let holding = store.videoPlaylists.holding(item).map(\.name)
            panelRow(symbol: "text.badge.plus", tint: .teal, page: .playlists, value: holding.isEmpty ? nil : holding.joined(separator: ", "))
        }
        if !session.isLive { panelRow(symbol: "cpu", tint: .teal, page: .engine, value: PlayerEngine.chosen.title) }
        panelRow(symbol: "slider.horizontal.below.rectangle", tint: .indigo, page: .info)
        // With a seek bar the speed has its own button beside it.
        if !session.isLive && !session.hasTimeline {
            panelRow(symbol: "speedometer", tint: .orange, page: .speed, value: PlayerSpeedPicker.label(session.chosenSpeed))
        }
    }

    private func panelRow(symbol: String, tint: Color, page target: PlayerPanelPage, value: String? = nil) -> some View {
        Button { page = target } label: {
            PlayerPanelRow(symbol: symbol, tint: tint, title: target.title, value: value)
        }
        .accessibilityIdentifier("player.panel.\(target)")
    }

    /// What the Like tile saves, when a video playlist takes it: a Cloud Files file or a whole title. Offered where
    /// that tile is; a watch page has the title's own buttons.
    private var playlistItem: FavoriteItem? {
        guard !session.isLive, !inline, let item = channel.historyContext?.favoriteItem(), VideoPlaylists.accepts(item) else { return nil }
        return item
    }

    private var sourceOffered: Bool {
        PlayerSourcesSheet.offered(for: channel, in: store) || session.lines.count > 1 || PlayerQualityItems.offered(channel, session)
            || (session.playsDriveCopy && DriveTVSignIn.offered(for: channel) != nil) || VideoEnhancement.offered
    }

    private var lineValue: String? {
        session.lines.count > 1 ? L10n.text("Line %@", "\(session.line + 1)") : nil
    }

    /// What the catalog's own items hold (`CatalogPlaybackItems`): auto-play, precaching and the chapters.
    private var episodesOffered: Bool {
        !inline && channel.historyContext != nil
            && (store.catalog(for: channel) != nil || !session.chapters.isEmpty || store.episodeError != nil)
    }

    private var subtitlesShowing: Bool {
        let tracks = session.mediaTracks
        return session.externalSubtitles.selected != nil || session.mpv.map { $0.selectedSubtitle != nil }
            ?? (tracks.legible.flatMap { tracks.selected(in: $0) } != nil)
    }

    // MARK: Pages

    @ViewBuilder private func content(_ page: PlayerPanelPage) -> some View {
        switch page {
        case .source: sourcePage
        case .audio: form { PlayerAudioPicker(session: session) }
        case .subtitles: subtitlesPage
        case .danmaku: danmakuPage
        case .picture: picturePage
        case .size: form { sizePickers }
        case .skip: skipPage
        case .episodes: form { CatalogPlaybackItems(channel: channel, session: session, list: true) { EmptyView() } }
        case .engine: form { PlayerEngineMenu(session: session, inline: true) }
        case .info: infoPage
        case .speed: speedPage
        case .playlists:
            if let item = playlistItem { form { PlayerPanelPlaylists(item: item) } }
        case .sleep:
            form {
                VideoSleepTimerCountdown()
                SleepTimerMenu(item: .episode, offersEnd: !session.isLive, inline: true)
                // The other half of listening in bed (#11279): the picture off, the sound on with the phone locked.
                Section {
                    Toggle(isOn: $audioOnly) {
                        Label { Text(L10n.text("Audio Only")) } icon: { PlayerIcon.image("headphones") }
                    }
                    .settingsSwitch()
                    .disabled(!canAudioOnly)
                    .accessibilityIdentifier("player.sleep.audioOnly")
                }
            }
        }
    }

    /// The speed page. With fine control on, the slider (#5363) sits over the usual speeds in place of twenty 0.1× rows.
    private var speedPage: some View {
        form {
            if PlaybackSpeed.fineControlEnabled() {
                Section {
                    PlayerFineSpeedSlider(speed: session.chosenSpeed, choose: setSpeed)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } footer: {
                    Text(L10n.text("Slide up to speed up, down to slow down."))
                }
            }
            PlayerSpeedPicker(session: session, choose: setSpeed, offersSlider: true)
        }
    }

    private var sourcePage: some View {
        form {
            // Change Source (#3728, #3981): the same title on the other sources, played in this player.
            if PlayerSourcesSheet.offered(for: channel, in: store) {
                Section {
                    Button { perform(.sources) } label: { Label(L10n.text("Change Source"), menuIcon: "arrow.triangle.branch") }
                        .accessibilityIdentifier("player.changeSource")
                }
            }
            // A live channel's lines (#6593).
            if session.lines.count > 1 {
                let names = store.lineNames(session.lines, of: channel)
                Picker(L10n.text("Lines"), selection: Binding(get: { session.line }, set: { session.choose(line: $0) })) {
                    ForEach(names.indices, id: \.self) { index in
                        Text(names[index]).tag(index)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("player.lines")
            }
            // The source's qualities (原画, 代理…, #2371) and the stream's own levels, a live room's included (#3269).
            if PlayerQualityItems.offered(channel, session) {
                PlayerQualityItems(channel: channel, session: session, list: true)
            }
            // A Quark or UC file playing as the drive's compressed copy: its TV sign-in plays the original.
            if session.playsDriveCopy, let drive = DriveTVSignIn.offered(for: channel) {
                Section(L10n.text("Playing a compressed copy")) {
                    Button { perform(.tvSignIn(drive)) } label: { Label(L10n.text("Play Original Quality…"), menuIcon: "tv") }
                        .accessibilityIdentifier("player.tvSignIn")
                }
            }
            // Sharper Picture, SDR to HDR and Smooth Motion sit with the source and quality they enhance (#11018).
            if VideoEnhancement.offered {
                if VideoEnhancement.canUpscale { PlayerUpscalerMenu(inline: true) }
                if VideoEnhancement.canConvertHDR { PlayerHDRMenu(inline: true) }
                if VideoEnhancement.canSmooth {
                    Section {
                        Toggle(isOn: $smoothsVideo) { Label(L10n.text("Smooth Motion (60 fps)"), menuIcon: "film.stack") }
                            .settingsSwitch()
                    } footer: {
                        EnhancementPausedNote().foregroundStyle(Color.white.opacity(0.85))
                    }
                }
            }
        }
    }

    private var subtitlesPage: some View {
        let subtitles = session.externalSubtitles
        return form {
            // Each set is named once: this one here, the second line's over its own tracks (#10514).
            EmbeddedSubtitlePicker(session: session, title: L10n.text("Primary Subtitles"))
            ExternalSubtitleMenu(subtitles: subtitles, addFile: { perform(.addSubtitleFile(.primary)) },
                                 addAddress: { perform(.addSubtitleAddress(.primary)) },
                                 searchOnline: { perform(.searchSubtitles(.primary)) },
                                 heading: EmbeddedSubtitlePicker.shows(session) ? nil : L10n.text("Primary Subtitles"))
            // Subtitles and sound earlier or later, kept for the show (#6030, #6819, #6620).
            if SyncPanel.offered(session) {
                Section {
                    Button {
                        perform(.sync(!session.isLive && session.syncSubtitles != .none ? .subtitles : nil))
                    } label: { Label(L10n.text("Subtitle & Sound Sync"), menuIcon: "arrow.left.and.right") }
                    .accessibilityIdentifier("player.sync.open")
                }
            }
            PlayerSubtitleStyleMenu(secondary: session.secondarySubtitleTrack != nil || subtitles.secondarySelected != nil, inline: true) {
                perform(.subtitleSettings)
            }
            Section(L10n.text("Secondary Subtitles")) { SecondarySubtitlePicker(session: session) }
            ExternalSubtitleMenu(subtitles: subtitles, slot: .secondary, hasEmbeddedSelection: session.secondarySubtitleTrack != nil,
                                 addFile: { perform(.addSubtitleFile(.secondary)) },
                                 addAddress: { perform(.addSubtitleAddress(.secondary)) },
                                 searchOnline: { perform(.searchSubtitles(.secondary)) })
            // A drive's transcoded copy has none of the file's subtitles: said why (#1343).
            if session.playsDriveCopy { Section { Text(L10n.text(ExternalSubtitles.driveCopyNote)) } }
        }
    }

    private var danmakuPage: some View {
        form {
            Section {
                Toggle(isOn: $showsDanmaku) { Label(L10n.text("Show Danmaku"), menuIcon: DanmakuPreference.symbol) }
                    .settingsSwitch()
                    .accessibilityIdentifier("player.panel.showDanmaku")
                SendDanmakuButton(model: session.viewerDanmaku) { perform(.sendDanmaku) }
                // What is loaded, one tap from finding another (#8962).
                DanmakuFindButton(session: session) { perform(.danmakuSettings) }
            }
            Section {
                Picker(selection: $danmakuArea) {
                    ForEach(DanmakuArea.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: { Label(L10n.text("Danmaku Area"), menuIcon: "rectangle.tophalf.inset.filled") }
                .pickerStyle(.menu)
                DanmakuStylePickers(model: session.catalogDanmaku)
            }
            Section {
                // Reads the comments in a view of its own: a live room's chat doesn't redraw the page.
                PlayerDanmakuListButton(session: session, frozenEmpty: nil) { perform(.danmakuList) }
            }
        }
    }

    private var picturePage: some View {
        form {
            // Change the existing gesture without leaving the player (#9101). Both control styles open this panel.
            Section {
                Picker(selection: Binding(get: { PictureSlide(levels: slidesLevels, episodes: slidesEpisodes, rightEpisodes: slidesRightEpisodes) },
                                          set: { slidesLevels = $0.setsLevels; slidesEpisodes = $0.switchesEpisodes; slidesRightEpisodes = $0.switchesRightEpisodes })) {
                    Text(L10n.text("Brightness and Volume")).tag(PictureSlide.levels)
                    Text(L10n.text("Switch Episodes")).tag(PictureSlide.episodes)
                    Text(L10n.text("Brightness Left, Episodes Right")).tag(PictureSlide.rightEpisodes)
                    Text(L10n.text("Off")).tag(PictureSlide.off)
                } label: {
                    Label(L10n.text("Slide Up or Down"), menuIcon: "arrow.up.and.down")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("player.panel.slide")
            }
            sizePickers
        }
    }

    /// Picture Size and Picture Aspect Ratio, on the Picture page and on the page their tiles open.
    @ViewBuilder private var sizePickers: some View {
        Picker(L10n.text("Picture Size"), selection: $videoFill) {
            ForEach(VideoFill.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("player.videoFill")
        // Only Fill has more picture above and below than it shows (#5120).
        if videoFill == .fill && !inline {
            Picker(L10n.text("Picture Position"), selection: $pictureShift) {
                ForEach(PictureShift.choices, id: \.self) { choice in
                    Text(choice == 0 ? L10n.text("Centred") : L10n.text(choice < 0 ? "Up %lld%%" : "Down %lld%%", Int((abs(choice) * 100).rounded()))).tag(choice)
                }
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("player.pictureShift")
        }
        Picker(L10n.text("Picture Aspect Ratio"), selection: $pictureAspect) {
            ForEach(PictureAspect.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("player.pictureAspect")
    }

    private var skipPage: some View {
        form {
            Section {
                // A series' intro and outro (#1488), with what is skipped for this title.
                Button { perform(.skipTimes) } label: {
                    HStack(spacing: 8) {
                        Label(L10n.text("Skip intro / outro"), menuIcon: "arrow.right.to.line").layoutPriority(1)
                        Spacer(minLength: 0)
                        Text(session.skipSettings.summary).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("player.skip")
                Toggle(isOn: Binding(get: { session.looksUpSkipsOnline }, set: { session.looksUpSkipsOnline = $0 })) {
                    Label(L10n.text("Look Up Intro and Outro Times Online"), menuIcon: "globe")
                }
                .settingsSwitch()
            }
        }
    }

    private var infoPage: some View {
        form {
            Section {
                Toggle(isOn: $showsPlaybackInfo) { Label(L10n.text("Show Video Info"), menuIcon: "info.circle") }.settingsSwitch()
                Toggle(isOn: $showsNetworkSpeed) { Label(L10n.text("Show Network Speed"), menuIcon: "speedometer") }.settingsSwitch()
            }
            if !inline {
                Section {
                    Toggle(isOn: $showsTags) { Label(L10n.text("Show Video Tags"), menuIcon: "tag") }.settingsSwitch()
                    Toggle(isOn: $alwaysShowsTags) { Label(L10n.text("Always Show Video Tags"), menuIcon: "pin") }
                        .settingsSwitch().disabled(!showsTags)
                    Picker(selection: Binding(get: { PlaybackTags.Corner(rawValue: tagsCorner) ?? PlaybackTags.corner() },
                                              set: { tagsCorner = $0.rawValue })) {
                        ForEach(PlaybackTags.Corner.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: { Label(L10n.text("Video Tags Corner"), menuIcon: "arrow.up.left.and.arrow.down.right") }
                        .settingsSwitch().disabled(!showsTags || !alwaysShowsTags)
                    Toggle(isOn: $alwaysShowsTitleArtwork) { Label(L10n.text("Always Show Title Artwork"), menuIcon: "pin") }
                        .settingsSwitch()
                }
                Section {
                    Toggle(isOn: $showsStatus) { Label(L10n.text("Show Time and Battery"), menuIcon: "battery.75percent") }.settingsSwitch()
                    Toggle(isOn: $batteryPercentage) { Label(L10n.text("Battery Percentage"), menuIcon: "percent") }
                        .settingsSwitch().disabled(!showsStatus)
                    // Wi-Fi, cellular, a cable or no connection beside the battery (#6793).
                    Toggle(isOn: $showsNetworkType) { Label(L10n.text("Show Network Type"), menuIcon: "antenna.radiowaves.left.and.right") }
                        .settingsSwitch().disabled(!showsStatus)
                    Toggle(isOn: $alwaysShowsStatus) { Label(L10n.text("Always Show"), menuIcon: "pin") }
                        .settingsSwitch().disabled(!showsStatus)
                    // On the hour alone, for viewers who don't want it kept there (#7925).
                    Toggle(isOn: $hourlyShowsStatus) { Label(L10n.text("Show Time on the Hour"), menuIcon: "clock") }
                        .settingsSwitch().disabled(!showsStatus)
                    Toggle(isOn: $transparentStatus) { Label(L10n.text("Transparent Background"), menuIcon: "circle.dashed") }
                        .settingsSwitch().disabled(!showsStatus || (!alwaysShowsStatus && !hourlyShowsStatus))
                    // One dimmed line with the network speed, when both stay on the picture (#7551).
                    Toggle(isOn: $compactStatus) { Label(L10n.text("Compact Corner Readout"), menuIcon: "rectangle.fill") }
                        .settingsSwitch().disabled(!showsStatus || !alwaysShowsStatus || !showsNetworkSpeed || !alwaysShowsNetworkSpeed)
                    Toggle(isOn: $statusOnTopLeft) { Label(L10n.text("Show on Top Left"), menuIcon: "rectangle.tophalf.inset.filled") }
                        .settingsSwitch().disabled(!showsStatus || (!alwaysShowsStatus && !hourlyShowsStatus))
                }
            }
        }
    }

    /// The header's and the lists' inset from the panel's sides, so the tiles and rows line up under the title.
    static let inset: CGFloat = 16

    /// A page's list: on the glass when docked, its rows a light veil over it; in a sheet, the sheet's own grouped list.
    /// Inset from the panel's sides as the header is, rows, their backgrounds and separators included.
    private func form(@ViewBuilder _ content: () -> some View) -> some View {
        Form {
            Group { content() }
                .listRowBackground(docked ? Color.white.opacity(0.09) : nil)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(docked ? .hidden : .automatic)
        // Docked, all but a point of the inset is around the list, not the list's own margin: a list trades its margin for
        // the screen's side safe area (the Dynamic Island's strip) as the panel slides over that strip, so it changed its
        // width and laid out every row again each frame, and the tiles jumped between three and four across. With no
        // margin at all, a list draws its rows edge to edge, with square corners.
        .contentMargins(.horizontal, docked ? 1 : Self.inset, for: .scrollContent)
        .padding(.horizontal, docked ? Self.inset - 1 : 0)
        .contentMargins(.top, 6, for: .scrollContent)
        .contentMargins(.bottom, Self.inset, for: .scrollContent)
    }
}

/// The player panel's Add to Video Playlist page: a switch per playlist and a new one holding `item`, as
/// `VideoPlaylistMenuItems` offers in a menu. Why one couldn't be saved is said here, since an alert from the store
/// would come up behind the player.
private struct PlayerPanelPlaylists: View {
    let item: FavoriteItem
    @Environment(Store.self) private var store
    @State private var failure: String?

    var body: some View {
        let lists = store.videoPlaylists
        if !lists.playlists.isEmpty {
            Section {
                ForEach(lists.playlists) { playlist in
                    Toggle(isOn: Binding(get: { lists.contains(item, in: playlist.id) }, set: { on in
                        failure = nil
                        guard on else { lists.remove(item.key, from: playlist.id); return }
                        switch lists.add(item, to: playlist.id) {
                        case .added, .alreadyThere, .unsupported: break
                        case .full: failure = L10n.text("This video playlist is full.")
                        case .notSaved: failure = notSaved
                        }
                    })) { Label(playlist.name, menuIcon: "list.bullet.rectangle") }
                    .settingsSwitch()
                }
            }
        }
        Section {
            Button {
                failure = nil
                guard lists.playlists.count < VideoPlaylists.maxPlaylists else {
                    failure = L10n.text("You can have up to %d video playlists.", VideoPlaylists.maxPlaylists)
                    return
                }
                if lists.create(named: "", fallback: L10n.text("Video Playlist"), with: [item]) == nil { failure = notSaved }
            } label: { Label(L10n.text("New Video Playlist"), menuIcon: "plus") }
            .accessibilityIdentifier("player.panel.newPlaylist")
        } footer: {
            if let failure { Text(failure).foregroundStyle(Brand.rose) }
        }
    }

    private var notSaved: String { store.videoPlaylists.persistenceError ?? L10n.text("The playlist is too large to save.") }
}

/// A quick setting at the top of the player panel, Control Center style: an icon over one line, every tile the same
/// size with its icon and label in the same place. A toggle that is on, or a choice away from its default, has a bright
/// plate; the rest a dim one. A choice's label is its current value (Fill, 16:9, 30 Minutes); VoiceOver hears its name
/// and state. A tap changes it at once (Picture Size, Aspect Ratio), does it (Save Frame) or opens its page (Sleep Timer).
struct PlayerPanelTile: View {
    let symbol: String
    var tint: Color = .gray
    /// What the tile reads: its name, or a choice's current value.
    let title: String
    /// The setting's name for VoiceOver where the label is its value.
    var name: String? = nil
    /// The state for VoiceOver: a choice's value, or On/Off for a toggle.
    var value: String? = nil
    var on = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    /// A toggle: on is the bright plate, and VoiceOver hears On or Off.
    init(symbol: String, tint: Color = .gray, title: String, toggle: Bool, action: @escaping () -> Void) {
        self.init(symbol: symbol, tint: tint, title: title, value: L10n.text(toggle ? "On" : "Off"), on: toggle, action: action)
    }

    init(symbol: String, tint: Color = .gray, title: String, name: String? = nil, value: String? = nil, on: Bool = false,
         action: @escaping () -> Void) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.name = name
        self.value = value
        self.on = on
        self.action = action
    }

    static let height: CGFloat = 64

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                SettingsIcon(symbol: symbol, tint: tint, size: 24)
                Text(title).font(.caption.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail)
                    .foregroundStyle(on ? Color.black : Color.white)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
            .background(on ? AnyShapeStyle(.white.opacity(0.92)) : AnyShapeStyle(.white.opacity(0.12)),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .animation(.smooth(duration: 0.2), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name ?? title)
        .accessibilityValue(value ?? "")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// A row of the player panel that opens a page: icon, name, the current value and a chevron.
struct PlayerPanelRow: View {
    let symbol: String
    var tint: Color = .gray
    let title: String
    var value: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            FormLabel(symbol: symbol, tint: tint, title: title).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            if let value, !value.isEmpty { Text(value).lineLimit(1).foregroundStyle(.secondary) }
            PlayerIcon.image("chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}

/// The panel docked at the trailing side of the picture: a glass card a little under half the width, at most 380
/// points, that a swipe toward the edge puts away. The dimmed picture beside it closes it on a tap (`PlayerPanelBackdrop`).
struct PlayerPanelDock<Panel: View>: View {
    let close: () -> Void
    @ViewBuilder let panel: () -> Panel

    var body: some View { panel().modifier(PlayerPanelDocking(close: close)) }
}

/// The docked panel's glass, place and drag. A modifier, so a drag's every move only moves the panel: held by the view
/// that makes the panel, the drag made the whole panel again each time.
private struct PlayerPanelDocking: ViewModifier {
    let close: () -> Void
    @State private var drag: CGFloat = 0
    @State private var strips = PlayerPanelStrips()

    func body(content: Content) -> some View {
        content
            .environment(\.playerPanelStrips, strips)
            .containerRelativeFrame(.horizontal) { width, _ in min(380, width * 0.45) }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            // Classic has no glass to blur the picture, and a label's plate let it and its subtitles show through a whole
            // page of small text (#9667): the panel's is darker.
            .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous), backed: true, plate: 0.85)
            // Clear of the screen's top and bottom edges in landscape, where the safe area has no inset at the top.
            .padding(.vertical, 12).padding(.trailing, 10)
            .offset(x: drag)
            .simultaneousGesture(DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onChanged { value in
                    guard value.translation.width > 0, value.translation.width > abs(value.translation.height),
                          !strips.frames.values.contains(where: { $0.contains(value.startLocation) }) else { return }
                    drag = value.translation.width
                }
                .onEnded { value in
                    if drag > 90 || (drag > 0 && value.predictedEndTranslation.width > 240) { close() }
                    withAnimation(.snappy(duration: 0.25)) { drag = 0 }
                })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

/// The picture beside the docked panel, dimmed a little: a tap there closes the panel.
struct PlayerPanelBackdrop: View {
    let close: () -> Void
    var body: some View {
        Color.black.opacity(0.2)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The speeds, under a line saying so when the video can't play as fast as some of them (`PlaybackSession.speedLimit`).
/// Every menu keeps them in order, the one playing among them (#11213, replacing #5174's playing-first list).
struct PlayerSpeedPicker: View {
    let session: PlaybackSession
    let choose: (Float) -> Void
    /// The fine speed's slider is offered (the speed page shows it, the speed button opens it): with fine control on,
    /// the list keeps to the usual speeds and the speed playing (#5363). Off, or where there is no slider (Settings),
    /// the list has every 0.1× step as before.
    var offersSlider = false
    /// Opens the slider, from the speed button's menu: a menu can't hold a slider, so it gets a row that opens the
    /// player panel's speed page.
    var openSlider: (() -> Void)? = nil

    static func label(_ speed: Float) -> String {
        Double(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    var body: some View {
        let speed = session.chosenSpeed
        let slider = offersSlider && PlaybackSpeed.fineControlEnabled()
        let speeds = slider ? FineSpeedSlider.menuSpeeds(playing: speed) : PlaybackSpeed.menuSpeeds()
        // In their own order, the speed playing among them, as the panel's speed page has it: moving it to the
        // front put it at the menu's far end after every pick (#11213).
        // A line of its own: iOS leaves out the titles of a menu's sections.
        if let limit = session.speedLimit { Text(L10n.text("This video plays at up to %@", Self.label(limit))) }
        Picker(L10n.text("Playback Speed"), selection: Binding(get: { speed }, set: choose)) {
            ForEach(speeds, id: \.self) { Text(Self.label($0)).tag($0) }
        }
        .pickerStyle(.inline)
        if slider, let openSlider {
            Button(action: openSlider) { Label(L10n.text("Fine Playback Speed…"), menuIcon: "slider.vertical.3") }
                .accessibilityIdentifier("player.fineSpeed")
        }
    }
}

/// The fine speed as a vertical slider, as Control Center sets the volume (#5363): drag up for faster, from 0.5× to 2×
/// in 0.1× steps (`FineSpeedSlider`). The speed shows as the finger moves and is picked when it lets go, so the player
/// isn't retimed, nor the title's speed saved, at every step on the way. A tap without a drag changes nothing.
/// VoiceOver swipes up and down a step at a time.
struct PlayerFineSpeedSlider: View {
    let speed: Float
    let choose: (Float) -> Void
    /// The speed the drag started from and the one it has reached, while a finger is down.
    @State private var drag: (start: Float, reached: Float)?
    /// Falls back to false when the system takes the drag away too, which never reaches `onEnded`.
    @GestureState private var touching = false

    private let length: CGFloat = 176
    private let width: CGFloat = 72

    var body: some View {
        let shown = drag?.reached ?? speed
        let track = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 12) {
            Text(PlayerSpeedPicker.label(shown))
                .font(.title2.weight(.semibold)).monospacedDigit()
                .contentTransition(.numericText())
            track.fill(.white.opacity(0.14))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.white).frame(height: length * CGFloat(FineSpeedSlider.fraction(for: shown)))
                }
                .overlay(alignment: .bottom) {
                    PlayerIcon.image("speedometer")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.black.opacity(0.55))
                        .padding(.bottom, 14)
                }
                .clipShape(track)
                .frame(width: width, height: length)
                .contentShape(track)
                // Over the page's scrolling, so an up-and-down drag sets the speed instead of moving the list.
                .highPriorityGesture(
                    // A tap is no drag: it would round 1.25× to a tenth.
                    DragGesture(minimumDistance: 4)
                        .updating($touching) { _, touching, _ in touching = true }
                        .onChanged { gesture in
                            let start = drag?.start ?? speed
                            let reached = FineSpeedSlider.speed(from: start, moved: gesture.translation.height, length: length)
                            drag = (start, reached)
                        }
                        .onEnded { _ in
                            guard let reached = drag?.reached else { return }
                            drag = nil
                            if reached != speed { choose(reached) }
                        }
                )
        }
        .foregroundStyle(.white)
        .onChange(of: touching) { _, touching in if !touching { drag = nil } }
        .sensoryFeedback(.selection, trigger: shown)
        .animation(.snappy(duration: 0.15), value: shown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Fine Playback Speed"))
        .accessibilityValue(PlayerSpeedPicker.label(speed))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if let next = FineSpeedSlider.step(from: speed, faster: true) { choose(next) }
            case .decrement: if let next = FineSpeedSlider.step(from: speed, faster: false) { choose(next) }
            @unknown default: break
            }
        }
        .accessibilityIdentifier("player.fineSpeedSlider")
    }
}

#endif
