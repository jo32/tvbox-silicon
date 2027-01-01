#if !os(tvOS)
import SwiftUI
import TVCore

/// Catalog-only actions alongside the existing native transport controls. The episodes have their own button
/// (`PlayerEpisodesButton`, #524).
struct CatalogPlaybackActions: View {
    let channel: Channel
    let session: PlaybackSession
    /// Skip Intro / Outro here, for the player without a settings menu (the Mac's in-window one).
    var offersSkip = false
    @Environment(Store.self) private var store
    @State private var showsSkip = false

    var body: some View {
        // Nothing to offer (a drive's file has no next episode to play on, and no chapters): no empty menu.
        if channel.historyContext != nil,
           offersSkip || store.catalog(for: channel) != nil || !session.chapters.isEmpty || store.episodeError != nil {
            Menu {
                // The players with a settings menu have Skip Intro / Outro there (#1488); a lone switch here, on with no
                // times set, skipped nothing and looked broken (#1405).
                CatalogPlaybackItems(channel: channel, session: session) {
                    if offersSkip {
                        SkipTimesMenuButton(session: session) { showsSkip = true }
                        Toggle(L10n.text("Look Up Intro and Outro Times Online"), isOn: Binding(get: { session.looksUpSkipsOnline }, set: { session.looksUpSkipsOnline = $0 }))
                    }
                }
                PlayerFavoriteButton(channel: channel)
                // The title playing, as the Like above saves it (#6024).
                if let context = channel.historyContext { VideoPlaylistMenuItems(item: context.favoriteItem()) }
            } label: {
                #if os(macOS)
                PlayerIcon.image("ellipsis").font(.system(size: 14, weight: .medium))
                    .frame(width: 34, height: 34).contentShape(Circle())
                #else
                PlayerIcon.image("ellipsis.circle").font(.headline).frame(width: 22, height: 22)
                #endif
            }
            #if os(macOS)
            // A 34 pt button in the window's glass button group; a bordered menu drew a wider capsule, and a
            // borderless one drew its icon at the leading edge of the circle instead of the centre.
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .playerBarButton()
            .help(L10n.text("Playback Options"))
            #else
            .chromeButton()
            #endif
            .accessibilityLabel(L10n.text("Playback Options"))
            .accessibilityIdentifier("player.catalogOptions")
            // Store handed in, as for every sheet over the player (`PlayerSheetPresentation`).
            .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: session).playerSheet().environment(store) }
        }
    }
}

/// The catalog's items: Auto-play next episode, the chapters and the episode's error. Their own menu on the Mac;
/// the top of the iPhone and iPad player's settings menu, which saves a button beside it.
struct CatalogPlaybackItems<Middle: View>: View {
    let channel: Channel
    let session: PlaybackSession
    /// Rows of the player panel's Episodes page (`PlayerPanel`): the precache choices as pickers with their value,
    /// and the chapters as a list, rather than submenus.
    var list = false
    @ViewBuilder var middle: () -> Middle
    @Environment(Store.self) private var store
    @State private var precacheSnapshot: StreamPrecache.Progress?
    @State private var snapshotOwner: UUID?

    private var progressOwner: UUID? {
        guard list, store.autoPlayNext, store.precacheNext else { return nil }
        return store.precacheProgressID(after: channel)
    }

    private func observeProgress(_ owner: UUID?) async {
        guard !Task.isCancelled, progressOwner == owner else { return }
        precacheSnapshot = nil
        snapshotOwner = owner
        guard let owner else { return }
        while !Task.isCancelled {
            let progress = await StreamPrecache.shared.progress(for: owner)
            guard !Task.isCancelled, progressOwner == owner else { return }
            precacheSnapshot = progress
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
        }
    }

    var body: some View {
        if channel.historyContext != nil {
            if store.catalog(for: channel) != nil {
                Toggle(isOn: Binding(get: { store.autoPlayNext }, set: { store.autoPlayNext = $0 })) {
                    Label(L10n.text("Auto-play next episode"), menuIcon: "forward.end")
                }
                .settingsSwitch()
                #if !os(tvOS)
                Toggle(isOn: Binding(get: { store.autoSwitchSource }, set: { store.autoSwitchSource = $0 })) {
                    Label(L10n.text("Switch source automatically when playback fails"), menuIcon: "arrow.triangle.2.circlepath")
                }
                .settingsSwitch()
                #endif
                if store.autoPlayNext {
                    Toggle(isOn: Binding(get: { store.precacheNext }, set: { store.precacheNext = $0 })) {
                        Label(L10n.text("Precache next episode"), menuIcon: "arrow.down.circle")
                    }
                    .settingsSwitch()
                    // Submenus with their titles and the current choice: inline, a menu showed only "50 MB" and
                    // "50%" rows with nothing saying what they were (12-02).
                    if store.precacheNext && list {
                        Picker(selection: Binding(get: { store.precacheMinutes }, set: { store.precacheMinutes = $0 })) {
                            ForEach(StreamPrecache.minuteChoices, id: \.self) { minutes in Text(L10n.text("%lld min", minutes)).tag(minutes) }
                        } label: { Label(L10n.text("Precache Size"), menuIcon: "internaldrive") }
                        .pickerStyle(.menu)
                        Picker(selection: Binding(get: { store.precacheCapMegabytes },
                                                  set: { store.precacheCapMegabytes = $0 })) {
                            ForEach(StreamPrecache.capChoices, id: \.self) { cap in
                                Text(cap == 0 ? L10n.text("No Limit") : L10n.text("%lld MB", cap)).tag(cap)
                            }
                        } label: { Label(L10n.text("Precache Limit"), menuIcon: "internaldrive") }
                        .pickerStyle(.menu)
                        Picker(selection: Binding(get: { store.precacheProgress }, set: { store.precacheProgress = $0 })) {
                            ForEach(Store.precacheProgressOptions, id: \.self) { percent in
                                Text(L10n.text("When %@ has played", "\(percent)%")).tag(percent)
                            }
                        } label: { Label(L10n.text("Start Precaching"), menuIcon: "clock") }
                        .pickerStyle(.menu)
                        .task(id: progressOwner) { await observeProgress(progressOwner) }
                        if let owner = progressOwner, snapshotOwner == owner, let progress = precacheSnapshot {
                            ProgressView(value: Double(progress.downloadedBytes), total: Double(progress.totalBytes)) {
                                Text(L10n.text("Downloading… %@ of %@",
                                               ByteCountFormatter.string(fromByteCount: progress.downloadedBytes, countStyle: .file),
                                               ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file)))
                            }
                            .accessibilityIdentifier("player.precacheProgress")
                        }
                    } else if store.precacheNext {
                        Menu {
                            // In minutes of video (#4166), as the episode playing reads them; its own size isn't known yet.
                            Picker(L10n.text("Precache Size"), selection: Binding(get: { store.precacheMinutes }, set: { store.precacheMinutes = $0 })) {
                                ForEach(StreamPrecache.minuteChoices, id: \.self) { minutes in Text(L10n.text("%lld min", minutes)).tag(minutes) }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label { Text(L10n.text("Precache Size")); Text(L10n.text("%lld min", store.precacheMinutes)) } icon: { MenuIcon.image("internaldrive") }
                        }
                        Menu {
                            Picker(L10n.text("Precache Limit"),
                                   selection: Binding(get: { store.precacheCapMegabytes },
                                                      set: { store.precacheCapMegabytes = $0 })) {
                                ForEach(StreamPrecache.capChoices, id: \.self) { cap in
                                    Text(cap == 0 ? L10n.text("No Limit") : L10n.text("%lld MB", cap)).tag(cap)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label {
                                Text(L10n.text("Precache Limit"))
                                Text(store.precacheCapMegabytes == 0 ? L10n.text("No Limit")
                                     : L10n.text("%lld MB", store.precacheCapMegabytes))
                            } icon: { MenuIcon.image("internaldrive") }
                        }
                        Menu {
                            Picker(L10n.text("Start Precaching"), selection: Binding(get: { store.precacheProgress }, set: { store.precacheProgress = $0 })) {
                                ForEach(Store.precacheProgressOptions, id: \.self) { percent in
                                    Text(L10n.text("When %@ has played", "\(percent)%")).tag(percent)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label {
                                Text(L10n.text("Start Precaching"))
                                Text(L10n.text("When %@ has played", "\(store.precacheProgress)%"))
                            } icon: { MenuIcon.image("clock") }
                        }
                    }
                }
            }
            middle()
            if !session.chapters.isEmpty && list {
                Section(L10n.text("Chapters")) {
                    ForEach(Array(session.chapters.enumerated()), id: \.offset) { _, chapter in
                        Button { session.jump(to: chapter.start) } label: {
                            HStack {
                                Text(chapter.title).foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(EpisodeSkipSettings.formatTime(chapter.start)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("player.chapters")
            } else if !session.chapters.isEmpty {
                Menu {
                    ForEach(Array(session.chapters.enumerated()), id: \.offset) { _, chapter in
                        Button { session.jump(to: chapter.start) } label: {
                            Text(EpisodeSkipSettings.formatTime(chapter.start) + "  " + chapter.title)
                        }
                    }
                } label: { Label(L10n.text("Chapters"), menuIcon: "list.bullet") }
                .accessibilityIdentifier("player.chapters")
            }
            if let error = store.episodeError { Text(error) }
        }
    }
}

/// Change Source in the player's settings menu (#3728): a source that plays badly is left for the same title on the
/// other sources, as its page's Change Source does, without going back to that page first. It opens the player's own
/// list of the other sources (`PlayerSourcesSheet`), and the one chosen plays in the same player (#3981); the player used
/// to close for Search's results. Only for a source's video: a drive's file or a link has no title to look for.
struct PlayerChangeSourceButton: View {
    let channel: Channel
    let open: () -> Void
    @Environment(Store.self) private var store

    var body: some View {
        if PlayerSourcesSheet.offered(for: channel, in: store) {
            Button(action: open) { Label(L10n.text("Change Source"), systemImage: "arrow.triangle.swap") }
                .accessibilityIdentifier("player.changeSource")
        }
    }
}

extension CatalogPlaybackItems where Middle == EmptyView {
    init(channel: Channel, session: PlaybackSession) {
        self.init(channel: channel, session: session) { EmptyView() }
    }
}

/// The Quality menu's items: the qualities the source offers the episode in (原画, 代理…, #2371), then the stream's own
/// levels (`QualityPicker`). Picking another of the source's plays it from here (`Store.switchQuality`).
struct PlayerQualityItems: View {
    let channel: Channel
    let session: PlaybackSession
    /// On the player panel's page (`PlayerPanel`) each picker is a list of its own, with no divider between.
    var list = false
    @Environment(Store.self) private var store

    static func offered(_ channel: Channel, _ session: PlaybackSession) -> Bool {
        channel.qualities.count > 1 || session.qualities.count > 1
    }

    var body: some View {
        if channel.qualities.count > 1 {
            Picker(L10n.text("Quality"), selection: Binding(get: { channel.quality ?? "" },
                                                            set: { store.switchQuality(to: $0, from: channel, session: session) })) {
                ForEach(channel.qualities, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("player.sourceQuality")
        }
        if session.qualities.count > 1 {
            if channel.qualities.count > 1 && !list { Divider() }
            QualityPicker(session: session)
        }
    }
}

extension PlaybackSkip {
    /// The button that skips it: a jump from the comments says where it lands, since only they vouch for it.
    var title: String {
        switch kind {
        case .intro: L10n.text("Skip Intro")
        case .outro: L10n.text("Skip Outro")
        case .jump: L10n.text("Skip to %@", EpisodeSkipSettings.formatTime(end))
        }
    }
}

/// The source's opening or ending credits playing now (#256): one tap skips them, as Bilibili's own player offers.
struct SourceSkipButton: View {
    let session: PlaybackSession
    /// Above the controls at the foot of the picture.
    var bottom: CGFloat = 96
    var body: some View {
        if let skip = session.skipOffer {
            Button { session.skipSourceSegment() } label: {
                Label(skip.title, systemImage: "forward.fill")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 9)
                    .playerSurface(.regular.interactive(), in: Capsule(), backed: true)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(.trailing, 20).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .transition(.opacity)
            .accessibilityIdentifier("player.skipSource")
        }
    }
}

/// The viewer's own intro and outro times at work (#1003): the intro just skipped, with Undo, and a countdown before
/// the outro is skipped, with Cancel, so a wrong time can be put right on the spot.
struct SkipNoticeView: View {
    let session: PlaybackSession
    var bottom: CGFloat = 96
    var body: some View {
        if let notice = session.skipNotice {
            HStack(spacing: 12) {
                switch notice {
                case .introSkipped:
                    Text(L10n.text("Intro skipped"))
                    Button(L10n.text("Undo")) { session.undoIntroSkip() }
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("player.skipNotice.undo")
                case .jumped(_, let to):
                    Text(L10n.text("Skipped to %@", EpisodeSkipSettings.formatTime(to))).monospacedDigit()
                    Button(L10n.text("Undo")) { session.undoJump() }
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("player.skipNotice.undoJump")
                case .outroIn(let seconds):
                    Text(L10n.text("Skipping the outro in %@ s", String(seconds)))
                        .contentTransition(.numericText(countsDown: true))
                        .monospacedDigit()
                    Button(L10n.text("Cancel")) { session.keepOutro() }
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("player.skipNotice.keep")
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .playerSurface(.regular.interactive(), in: Capsule(), backed: true)
            .foregroundStyle(.white)
            .animation(.smooth(duration: 0.25), value: notice)
            .padding(.leading, 20).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .transition(.opacity)
            .accessibilityIdentifier("player.skipNotice")
        }
    }
}

extension View {
    /// A settings sheet over the player, dark like the player. A player at the top of a page makes only its own views
    /// dark (`PlayerScheme`); before iOS 26 a sheet it opens inherits that for its text but keeps the phone's light
    /// background, so on a phone in light mode the sheet showed white text on a white form (#533).
    /// The Mac's sheets keep the window's appearance, as before.
    @ViewBuilder func playerSheet() -> some View {
        #if os(iOS)
        preferredColorScheme(.dark).playerSheetStatusBar()
        #else
        self
        #endif
    }
}

#if os(iOS)
extension EnvironmentValues {
    /// Inside the full-screen player, which hides the status bar.
    @Entry var playerHidesStatusBar = false
}

extension View {
    /// A sheet over the full-screen player hides the status bar as the player does. Dragged to the top on an iPad, the
    /// sheet has a say in it: the bar came back, moved the sheet's safe area and with it the sheet, which gave the say
    /// back to the player, and the two never settled: the app froze (#9901, read from its watchdog reports).
    func playerSheetStatusBar() -> some View { modifier(PlayerSheetStatusBar()) }
}

private struct PlayerSheetStatusBar: ViewModifier {
    @Environment(\.playerHidesStatusBar) private var hidden
    func body(content: Content) -> some View {
        content.statusBarHidden(hidden && UIDevice.current.userInterfaceIdiom == .pad)
    }
}
#endif
#endif
