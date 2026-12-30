import AVKit
import SwiftUI
import TVCore

#if os(tvOS)
/// Now Playing on Apple TV through AVKit's own player, as the video player does: the remote
/// behaves as everywhere on Apple TV (click left or right for 10 seconds, swipe to scrub, hold to
/// fast-forward, Play/Pause), and the transport bar carries previous and next, lyrics, channels,
/// the queue and lyric timing. The song itself, its cover and its lyrics, fill the content overlay.
struct MusicPlayerScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Lyrics show by themselves when the song has them; the transport bar turns them off.
    @State private var showsLyrics = true
    /// The song's music video, once found: the transport bar offers it, for singing along (#3715).
    @State private var video: MusicVideo?
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @StoredSetting(TurntableDeck.key) private var deck = TurntableDeck.standard
    @StoredSetting(TurntableRotation.key) private var rotation = TurntableRotation.standard

    var body: some View {
        let music = store.music
        // Read here so the transport bar is rebuilt whenever what it lists changes.
        let revision = [String(music.queue?.index ?? -1), String(music.queue?.tracks.count ?? 0), String(music.attempts.count),
                        music.selection?.candidate.id ?? "", String(music.lyrics != nil), String(music.lyricsOffset), String(showsLyrics),
                        video?.url.absoluteString ?? "", skin.rawValue, deck.rawValue, rotation.rawValue, music.lyricsScript.rawValue,
                        String(music.track.map { store.favorites.contains(.music($0)) } ?? false),
                        music.selection?.probe.format.label ?? "", String(music.changingQuality), music.preferences.quality.rawValue,
                        MusicSoundController.shared.summary, MusicAudioSources(music).revision, MusicQueuePlaylistMenu.target(store)?.title ?? "", music.failure ?? "", String(music.busy)]
            .joined(separator: "|")
        MusicNativePlayer(store: store, showsLyrics: $showsLyrics, video: video, revision: revision).modifier(MusicPlaylistToastHost(bottomPadding: 160))
            .musicInstrumentalChoices()
            .ignoresSafeArea()
            .onChange(of: music.track == nil) { _, gone in if gone { dismiss() } }
            .musicVideoLookup(music.track, into: $video)
    }
}

/// Clicking left or right on the remote in Now Playing: back and ahead 10 seconds, as everywhere on Apple TV, or, with
/// this on, the previous and next song, as in Apple Music (#4397). Off until turned on in Music Settings.
enum MusicRemoteSkipsSongs {
    static let key = "music.remoteSkipsSongs"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

/// AVKit lays its bottom controls into the TV's overscan margin when told there is no safe area;
/// this keeps them title-safe while the overlay still fills the screen, as for videos.
private final class MusicPlayerController: AVPlayerViewController {
    private static let titleSafe = UIEdgeInsets(top: 60, left: 80, bottom: 60, right: 80)
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let given = view.safeAreaInsets, extra = additionalSafeAreaInsets
        let wanted = UIEdgeInsets(top: max(0, Self.titleSafe.top - (given.top - extra.top)), left: max(0, Self.titleSafe.left - (given.left - extra.left)),
                                  bottom: max(0, Self.titleSafe.bottom - (given.bottom - extra.bottom)), right: max(0, Self.titleSafe.right - (given.right - extra.right)))
        if wanted != extra { additionalSafeAreaInsets = wanted }
    }
}

private struct MusicNativePlayer: UIViewControllerRepresentable {
    let store: Store
    @Binding var showsLyrics: Bool
    let video: MusicVideo?
    let revision: String
    @MainActor final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        var host: UIHostingController<AnyView>?
        weak var store: Store?
        // AVKit asks these when its skipping behavior is `.skipItem` (Left and Right Change Songs).
        func skipToNextItem(for playerViewController: AVPlayerViewController) { store?.music.next() }
        func skipToPreviousItem(for playerViewController: AVPlayerViewController) { store?.music.previous() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = MusicPlayerController()
        controller.player = store.music.player
        context.coordinator.store = store
        controller.delegate = context.coordinator
        let host = UIHostingController(rootView: overlay)
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.safeAreaRegions = []
        controller.loadViewIfNeeded()
        if let container = controller.contentOverlayView {
            controller.addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host.view)
            NSLayoutConstraint.activate([host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                                         host.view.topAnchor.constraint(equalTo: container.topAnchor), host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
            host.didMove(toParent: controller)
        }
        context.coordinator.host = host
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        let music = store.music
        if controller.player !== music.player { controller.player = music.player }
        context.coordinator.host?.rootView = overlay
        let skipsSongs = MusicRemoteSkipsSongs.isOn
        if controller.skippingBehavior != (skipsSongs ? .skipItem : .default) { controller.skippingBehavior = skipsSongs ? .skipItem : .default }
        if skipsSongs, let queue = music.queue {
            controller.isSkipForwardEnabled = queue.nextIndex(repeat: music.queueRepeat) != nil
            controller.isSkipBackwardEnabled = !queue.tracks.isEmpty
        }
        var items: [UIMenuElement] = []
        if let queue = music.queue, queue.tracks.count > 1 {
            // With the whole queue repeating, the last song is followed by the first, and the first goes back to the last.
            let previous = queue.previousIndex(repeat: music.queueRepeat).map { queue.tracks[$0].title }
            let next = queue.nextIndex(repeat: music.queueRepeat).map { queue.tracks[$0].title }
            items.append(UIAction(title: L10n.text("Previous"), subtitle: previous, image: UIImage(systemName: "backward.end.fill")) { _ in music.previous() })
            items.append(UIAction(title: L10n.text("Next"), subtitle: next, image: UIImage(systemName: "forward.end.fill"),
                                  attributes: next == nil ? [.disabled] : []) { _ in music.next() })
        }
        // Like, beside Previous and Next: the song kept in Liked Songs without leaving the player (#5519).
        if let track = music.track {
            let favorites = store.favorites
            let liked = favorites.contains(.music(track))
            items.append(UIAction(title: L10n.text(liked ? "Unlike" : "Like"), image: UIImage(systemName: liked ? "heart.fill" : "heart"),
                                  state: liked ? .on : .off) { _ in favorites.toggle(.music(track)) })
        }
        // Go to Artist and Go to Album, as the song's title and artist open them in Now Playing on iPhone, iPad and Mac:
        // the player closes and the page is pushed onto the section underneath. Each singer of a duet on their own.
        if let track = music.track {
            let open = RouteOpener.underNowPlaying(store)
            let artists = track.source == nil ? track.separateArtists : []
            if artists.count == 1, let artist = artists.first {
                items.append(UIAction(title: L10n.text("Go to Artist"), subtitle: artist, image: MenuIcon.uiImage("music.mic")) { _ in
                    open(Route { MusicArtistMenu.page(track, artist) })
                })
            } else if artists.count > 1 {
                let each = artists.map { artist in
                    UIAction(title: artist) { _ in open(Route { MusicArtistMenu.page(track, artist) }) } as UIMenuElement
                }
                items.append(UIMenu(title: L10n.text("Go to Artist"), image: MenuIcon.uiImage("music.mic"), children: each))
            }
            if MusicAlbumLookup.canLook(track) {
                items.append(UIAction(title: L10n.text("Go to Album"), subtitle: track.displayAlbum, image: MenuIcon.uiImage("square.stack")) { _ in
                    // Already on that album's page under the player: close onto it (#8675).
                    if MusicCurrentPage.isCurrent(albumOf: track) { music.presentsPlayer = false }
                    else { open(Route { AnyView(MusicTrackAlbumView(track: track)) }) }
                })
            }
            if let target = MusicQueuePlaylistMenu.target(store) {
                items.append(UIAction(title: L10n.text("Go to Playlist"), subtitle: target.title, image: MenuIcon.uiImage("music.note.list")) { _ in
                    if MusicCurrentPage.isCurrent(playlistOrigin: music.queue?.playlistOrigin) { music.presentsPlayer = false }
                    else { open(target.route) }
                })
            }
            if let target = MusicQueuePlaylistMenu.target(store) {
                items.append(UIAction(title: L10n.text("Go to Playlist"), subtitle: target.title, image: MenuIcon.uiImage("music.note.list")) { _ in
                    open(target.route)
                })
            }
            // Similar Songs (#7286) and the song's instrumental version (#7432), as in the song's menu elsewhere.
            if track.source == nil {
                items.append(UIAction(title: L10n.text("Play Similar Songs"), image: MenuIcon.uiImage("dot.radiowaves.left.and.right")) { _ in
                    music.startRadio(from: track)
                })
            }
            if MusicInstrumental.canLook(track) {
                items.append(UIAction(title: L10n.text("Find Instrumental Version"), image: MenuIcon.uiImage("mic.slash")) { _ in
                    MusicInstrumentalSearch.start(track, music: music)
                })
            }
        }
        // Repeat is for songs; an audiobook's chapters go on to the next (#3907).
        if let queue = music.queue, !queue.tracks.isEmpty, music.offersRepeat {
            // How songs are picked, then whether the list starts over (#7890): Repeat One left the repeat choices for
            // the play order, beside In Order and Shuffle.
            let orders = MusicPlayOrder.allCases.filter { $0 != .shuffle || queue.tracks.count > 1 }.map { order in
                UIAction(title: order.label, image: MenuIcon.uiImage(order.menuSymbol), state: music.playOrder == order ? .on : .off) { _ in
                    music.setPlayOrder(order)
                } as UIMenuElement
            }
            items.append(UIMenu(title: music.playOrder.label, image: MenuIcon.uiImage(music.playOrder.menuSymbol), children: orders))
            items.append(UIAction(title: L10n.text("Repeat All"), image: MenuIcon.uiImage("repeat"), state: music.activeListRepeat ? .on : .off) { _ in
                music.toggleListRepeat()
            })
        }
        if let video, let track = music.track {
            let store = store
            items.append(UIAction(title: L10n.text("Play Music Video"), subtitle: video.quality, image: UIImage(systemName: "music.note.tv")) { _ in
                store.playMusicVideo(video, for: track)
            })
        }
        if let lyrics = music.lyrics, !lyrics.lines.isEmpty {
            let binding = $showsLyrics
            items.append(UIAction(title: L10n.text("Lyrics"), image: UIImage(systemName: showsLyrics ? "quote.bubble.fill" : "quote.bubble"),
                                  state: showsLyrics ? .on : .off) { _ in binding.wrappedValue.toggle() })
        }
        // The Turntable style's record player, near the front of the bar so it is found at once: the deck on its stage (MusicTurntableTV).
        if MusicSkinAccess.shared.showing == .turntable {
            let picked = UserDefaults.standard.string(forKey: TurntableDeck.key).flatMap(TurntableDeck.init(rawValue:)) ?? TurntableDeck.standard
            let decks = TurntableDeck.allCases.map { deck in
                UIAction(title: deck.name, state: deck == picked ? .on : .off) { _ in
                    UserDefaults.standard.set(deck.rawValue, forKey: TurntableDeck.key)
                } as UIMenuElement
            }
            let speed = TurntableRotation.load()
            let speeds = TurntableRotation.allCases.map { choice in
                UIAction(title: choice.label, state: choice == speed ? .on : .off) { _ in
                    UserDefaults.standard.set(choice.rawValue, forKey: TurntableRotation.key)
                } as UIMenuElement
            }
            let rotationMenu = UIMenu(title: L10n.text("Record Rotation Speed"), options: .singleSelection, children: speeds)
            items.append(UIMenu(title: L10n.text("Record Player"), image: UIImage(systemName: "record.circle"), children: decks + [rotationMenu]))
        }
        // The transport bar is the only place to reach a setting on Apple TV. Every skin shares it,
        // so the listener can convert Chinese lyrics whichever style is showing (#3987).
        if music.lyricsHaveChinese {
            let scripts = NovelScript.allCases.map { script in
                UIAction(title: MusicLyricsScriptPicker.title(script), state: music.lyricsScript == script ? .on : .off) { _ in
                    music.lyricsScript = script
                } as UIMenuElement
            }
            items.append(UIMenu(title: L10n.text("Chinese Script"), image: UIImage(systemName: "character"), children: scripts))
        }
        // The song's audio source, as the sheet on iPhone and Mac shows it: every source in the order they are asked in,
        // the one playing checked, each with its state and kind.
        let sources = MusicAudioSources(music)
        let sourceItems = sources.rows.map { row in
            let detail = [MusicAudioSources.tag(row), row.unavailable ? row.failedDescription : sources.subtitle(row)].compactMap { $0 }.filter { !$0.isEmpty }
            return UIAction(title: sources.name(row), subtitle: detail.joined(separator: " · "),
                            attributes: row.unavailable || (music.busy && !row.isCurrent) ? .disabled : [], state: row.isCurrent ? .on : .off) { _ in
                if !row.isCurrent, let candidate = row.candidate { music.choose(candidate) }
            } as UIMenuElement
        }
        if !sourceItems.isEmpty {
            items.append(UIMenu(title: L10n.text("Audio Source"), subtitle: sources.current.map { sources.name($0.candidate) },
                                image: MenuIcon.uiImage("antenna.radiowaves.left.and.right"), children: sourceItems))
        }
        if let queue = music.queue, queue.tracks.count > 1 {
            let tracks = queue.tracks.enumerated().map { index, track in
                UIAction(title: track.title, subtitle: track.artistLine, state: index == queue.index ? .on : .off) { _ in
                    if index != queue.index { music.jump(to: index) }
                } as UIMenuElement
            }
            items.append(UIMenu(title: L10n.text("Up Next"), image: UIImage(systemName: "list.bullet"), children: tracks))
        }
        if music.lyrics?.synced == true {
            var timing: [UIMenuElement] = [
                UIAction(title: L10n.text("Lyrics Earlier"), image: UIImage(systemName: "plus")) { _ in music.adjustLyrics(by: 0.5) },
                UIAction(title: L10n.text("Lyrics Later"), image: UIImage(systemName: "minus")) { _ in music.adjustLyrics(by: -0.5) },
            ]
            if music.lyricsOffset != 0 { timing.append(UIAction(title: L10n.text("Reset")) { _ in music.resetLyricsOffset() }) }
            let state = music.lyricsOffset == 0 ? L10n.text("Lyrics in sync") : String(format: "%+.1f s", music.lyricsOffset)
            items.append(UIMenu(title: state, image: UIImage(systemName: "timer"), children: timing))
        }
        // The quality playing, and another for this song or as the default (#4882).
        if music.offersQuality { items.append(MusicTVSoundMenus.quality(music)) }
        // The equalizer's presets, levelling and crossfade at hand; the bands and effects are in Music Settings › Sound.
        items.append(MusicTVSoundMenus.sound())
        // A book's speed, which the other devices already had: the usual ones, then 0.05× at a time (#4864).
        if music.offersSpeed {
            let speed = music.audiobookSpeed
            let rates = MusicListeningSpeed.presets + (MusicListeningSpeed.presets.contains(speed) ? [] : [speed])
            var choices = rates.map { rate in
                UIAction(title: MusicListeningSpeed.label(rate), state: rate == speed ? .on : .off) { _ in music.setAudiobookSpeed(rate) } as UIMenuElement
            }
            for (faster, title, symbol) in [(false, "0.05× Slower", "minus"), (true, "0.05× Faster", "plus")] {
                guard let next = MusicListeningSpeed.stepped(speed, faster: faster) else { continue }
                choices.append(UIAction(title: L10n.text(title), image: UIImage(systemName: symbol)) { _ in music.setAudiobookSpeed(next) })
            }
            items.append(UIMenu(title: L10n.text("Playback Speed"), subtitle: MusicListeningSpeed.label(speed), image: MenuIcon.uiImage("speedometer"), children: choices))
        }
        // A book's intro and outro, for all its chapters (#1486); never a song's.
        if music.canSkip {
            items.append(SkipTimesMenu.make(music.skipSettings, set: { music.applySkipSettings($0) }, mark: { music.markSkip(intro: $0) }))
        }
        // How this screen looks; also in Music Settings.
        let skin = MusicPlayerSkin.shown(MusicPlayerSkin(rawValue: UserDefaults.standard.string(forKey: MusicPlayerSkin.key) ?? "") ?? .standard)
        let styles = MusicPlayerSkin.offered.map { style in
            UIAction(title: style.name, state: style == skin ? .on : .off) { _ in
                UserDefaults.standard.set(style.rawValue, forKey: MusicPlayerSkin.key)
            } as UIMenuElement
        }
        items.append(UIMenu(title: L10n.text("Player Style"), image: UIImage(systemName: "paintpalette"), children: styles))
        items.append(SleepTimer.shared.uiMenu(item: music.sleepItem))
        controller.transportBarCustomMenuItems = items
    }

    private var overlay: AnyView {
        AnyView(MusicTVContent(showsLyrics: showsLyrics).environment(store))
    }
}

/// What fills the screen behind AVKit's controls: the cover's colours, the source at the top, and
/// the cover with the song, or beside its lyrics.
private struct MusicTVContent: View {
    @Environment(Store.self) private var store
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    let showsLyrics: Bool

    var body: some View {
        // The style picked in Music Settings › Player Style, or the transport bar.
        let showing = MusicSkinAccess.shared.showing
        Group {
            switch showing {
            case .glass: MusicGlassTV(showsLyrics: showsLyrics)
            case .studio: MusicStudioTV(showsLyrics: showsLyrics)
            case .turntable: MusicTurntableTV(showsLyrics: showsLyrics)
            case .standard: standard
            }
        }
        .id(showing)
        .transition(.opacity)
        .animation(.smooth(duration: 0.35), value: showing)
        .onChange(of: skin) { _, skin in MusicSkinAccess.shared.chose(skin) }
        .modifier(MusicSkinRefusalToast())
    }

    private var standard: some View {
        let music = store.music
        return ZStack {
            MusicTVBackdrop(artwork: music.track?.artwork)
            VStack(spacing: 0) {
                Text(ContentText.display(music.queue?.source ?? music.track?.album ?? L10n.text("Music")))
                    .font(.system(size: 24, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    .padding(.top, 70)
                Spacer(minLength: 30)
                if showsLyrics, let lyrics = music.lyrics, !lyrics.lines.isEmpty {
                    HStack(alignment: .center, spacing: 100) {
                        MusicTVSong(music: music, art: 400, alignment: .leading)
                        MusicLyricLines(lyrics: lyrics, current: music.currentLyric, size: 44 * MusicLyricsLook.shared.scale,
                                        translationSize: 26 * MusicLyricsLook.shared.scale)
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(maxWidth: .infinity, maxHeight: 620)
                    }
                    .padding(.horizontal, 120)
                } else {
                    MusicTVSong(music: music, art: 500, alignment: .center)
                }
                Spacer(minLength: 170)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: showsLyrics)
    }
}

/// The cover with the song under it. It sinks a little while paused, as in Music.
private struct MusicTVSong: View {
    let music: MusicPlaybackSession
    let art: CGFloat
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            MusicLargeArtwork(url: music.track?.artwork, lookup: .song(music.track), size: art, cornerRadius: 16)
                .shadow(color: .black.opacity(0.35), radius: 36, y: 20)
                .scaleEffect(music.phase == .paused ? 0.92 : 1)
                .animation(.spring(duration: 0.5), value: music.phase == .paused)
            VStack(alignment: alignment, spacing: 4) {
                Text(music.track?.title ?? "").font(.system(size: 29, weight: .semibold)).lineLimit(1)
                Text(music.track?.artistLine ?? "").font(.system(size: 27)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                if let notice = music.notice ?? music.failure {
                    Text(notice).font(.system(size: 22)).foregroundStyle(Brand.amber).lineLimit(2).padding(.top, 6)
                } else if music.phase == .resolving {
                    Text(L10n.text("Finding the best channel…")).font(.system(size: 22)).foregroundStyle(.white.opacity(0.6)).padding(.top, 6)
                }
            }
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .frame(width: art + 200, alignment: alignment == .center ? .center : .leading)
            .padding(.top, 26)
        }
        .foregroundStyle(.white)
    }
}

/// The cover's colours across the screen: the cover blurred far past recognition, still vivid.
private struct MusicTVBackdrop: View {
    let artwork: URL?
    var body: some View {
        ZStack {
            Color.black
            PosterImage(url: artwork, symbol: nil)
                .scaleEffect(1.8)
                .blur(radius: 140)
                .saturation(1.6)
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}
#endif
