import SwiftUI
import AVKit
import VideoToolbox
import CoreImage
import ImageIO
import QuartzCore
#if os(iOS)
import Photos
#endif
#if os(macOS)
import MediaPlayer
#endif
import TVCore

extension Store {
    /// A video parked in Picture in Picture still needs its source and Now Playing after its screen closes (#8375).
    var videoFloats: Bool {
        #if os(iOS)
        FloatingPlayback.shared.parked != nil
        #elseif os(tvOS)
        TVFloatingPlayback.shared.parked != nil
        #else
        false
        #endif
    }
    #if !os(macOS)
    /// The video on screen's playback, or the one in its floating window.
    var videoSession: PlaybackSession? {
        #if os(iOS)
        FloatingPlayback.shared.parked?.session ?? PlaybackSession.current
        #else
        TVFloatingPlayback.shared.parked?.session ?? PlaybackSession.current
        #endif
    }
    #endif
}

struct PicturePresentation: Equatable {
    var fill = VideoFill.fit
    var aspect = PictureAspect.original

    var stretchesToScreen: Bool { fill == .stretch && aspect == .original }

    var gravity: AVLayerVideoGravity {
        aspect == .original ? fill.gravity : .resize
    }

    func frame(in bounds: CGRect) -> CGRect {
        guard let ratio = aspect.ratio, bounds.width > 0, bounds.height > 0 else { return bounds }
        let picture = CGSize(width: ratio, height: 1)
        let fitted = PictureZoom.fitted(picture, in: bounds.size)
        // Stretch can use the screen's shape only when there is no explicit ratio.
        let scale = fill == .fill ? PictureZoom.fillScale(picture: picture, in: bounds.size) : 1
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

extension PictureAspect {
    var title: String {
        switch self {
        case .original: L10n.text("Original Aspect Ratio")
        case .widescreen: "16:9"
        case .standard: "4:3"
        case .fiveFour: "5:4"
        case .sixteenTen: "16:10"
        case .eighteenNine: "18:9"
        }
    }
}

extension VideoFill {
    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }
}

extension View {
    func pictureFrame(_ presentation: PicturePresentation) -> some View {
        PictureFrame(presentation: presentation) { frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
}

/// Keep the same view and player layer when the picture size changes, so PiP retains its source.
private struct PictureFrame: SwiftUI.Layout {
    let presentation: PicturePresentation

    // The enhanced picture's surface is empty where video enhancement isn't supported, so there may be no subview:
    // reading `subviews[0]` there crashed the player as it opened.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let picture = subviews.first else { return }
        let frame = presentation.frame(in: bounds)
        picture.place(at: frame.origin, anchor: .topLeading, proposal: ProposedViewSize(frame.size))
    }
}

/// Makes its value when it is first asked for. SwiftUI runs a view's `init` on every redraw of the page around it and
/// keeps only the first `@State` value: a player made there was built and thrown away each time, on the main thread.
@MainActor private final class MadeOnce<Value> {
    private var make: (() -> Value)?
    private var made: Value?

    init(_ make: @escaping () -> Value) { self.make = make }

    var value: Value {
        if let made { return made }
        let value = make!()
        made = value; make = nil
        return value
    }
}

struct PlaybackView: View {
    let channel: Channel
    #if os(iOS)
    /// Set when the player is the top of an iPhone watch page rather than a screen of its own.
    var watch: WatchPlayback? = nil
    #endif
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    #if os(iOS)
    @State private var madeSession: MadeOnce<PlaybackSession>
    @State private var madePip: MadeOnce<PictureInPicture>
    private var session: PlaybackSession { madeSession.value }
    private var pip: PictureInPicture { madePip.value }
    @State private var downloadPortraitTransition = DownloadPortraitPlayback.Transition()

    /// A video still playing in Picture in Picture after its player closed, or handed off across an iPhone Duo fold
    /// transition (#1967, #2103), comes back to the new player as it is.
    init(channel: Channel, watch: WatchPlayback? = nil) {
        self.channel = channel
        self.watch = watch
        let parked = FloatingPlayback.shared.parked(for: channel)
        let handedOff = parked == nil ? PlaybackHandoff.shared.peek(for: channel) : nil
        _madeSession = State(initialValue: MadeOnce { parked?.session ?? handedOff?.session ?? PlaybackSession() })
        _madePip = State(initialValue: MadeOnce { parked?.pip ?? handedOff?.pip ?? PictureInPicture() })
    }
    #elseif os(tvOS)
    @State private var madeSession: MadeOnce<PlaybackSession>
    private var session: PlaybackSession { madeSession.value }

    /// Reclaims a tvOS session still playing in Picture in Picture when returning to the player screen.
    init(channel: Channel) {
        self.channel = channel
        let parked = TVFloatingPlayback.shared.parked(for: channel)
        _madeSession = State(initialValue: MadeOnce { parked?.session ?? PlaybackSession() })
    }
    #else
    @State private var madeSession = MadeOnce { PlaybackSession() }
    private var session: PlaybackSession { madeSession.value }
    #if os(macOS)
    @State private var macRemote = MacNowPlaying()
    #endif
    #endif
    @State private var showsChrome = true
    @State private var hideTask: Task<Void, Never>?
    #if os(iOS)
    /// A watch page starts playing by itself, so its controls wait for a tap (`-qaPlayerControls` keeps them up).
    @State private var quietStart = !UserDefaults.standard.bool(forKey: "qaPlayerControls")
    #endif
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @AppStorage(DanmakuArea.key) private var danmakuArea = DanmakuArea.standard
    @State private var showsDanmakuList = false
    @State private var showsDanmakuSettings = false
    @State private var writesDanmaku = false
    @State private var showsSubtitleSettings = false
    @State private var showsEpisodes = false
    @State private var showsChannels = false
    /// The live channel's program guide (#4170).
    @State private var showsGuide = false
    #if os(iOS)
    @State private var showsErrorDetails = false
    #endif
    @AppStorage(VideoEnhancement.upscaleKey) private var upscalesVideo = false
    @AppStorage(VideoEnhancement.smoothKey) private var smoothsVideo = false
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    #if os(tvOS)
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(TVPlayerClock.Corner.key) private var clockCorner = TVPlayerClock.Corner.topRight.rawValue
    /// The speed picked for this title (#3813), which the session can change as an episode begins.
    private var playbackSpeed: Float { session.chosenSpeed }
    /// Picture › Fill Screen, kept like the iPhone's Fit and Fill (#3737): a choice held only by this screen went back to
    /// fitted each time the player opened again, from a video page's next episode, say.
    @StoredSetting(VideoFill.key) private var videoFill = VideoFill.fit
    /// The ratio for this video, from its orientation bucket once its size locks one (#10776); the shared
    /// choice until then, and a hand pick is remembered for the bucket.
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false
    @State private var pictureAspect = PictureAspect.shared()
    @State private var aspectLock = AspectOrientationLock()
    private var pictureAspectBinding: Binding<PictureAspect> {
        Binding(get: { pictureAspect }, set: { aspect in
            pictureAspect = aspect
            aspectLock.pickedByHand(aspect)
            if aspectByOrientation, let orientation = aspectLock.orientation {
                PictureAspect.remember(aspect, for: orientation)
            } else {
                UserDefaults.standard.set(aspect.rawValue, forKey: PictureAspect.key)
            }
        })
    }
    private func aspectSizeArrived(_ size: CGSize) {
        guard aspectByOrientation, let event = aspectLock.sizeArrived(size) else { return }
        switch event {
        case .apply(let orientation): pictureAspect = PictureAspect.remembered(for: orientation)
        case .remember(let orientation, let aspect): PictureAspect.remember(aspect, for: orientation)
        }
    }
    private var fillsScreen: Binding<Bool> { Binding(get: { videoFill != .fit }, set: { videoFill = $0 ? .fill : .fit }) }
    @State private var transportBar = TransportBarVisibility()
    /// Press Back Twice to Stop (#1907, #2456): the first Back with the bare picture up only arms the second.
    @StoredSetting(TVBack.twiceToStopKey) private var backTwiceToStop = false
    /// Up and Down Switch Episodes (#10846).
    @StoredSetting(RemoteEpisodeStep.key) private var remoteStepsEpisodes = false
    private var backArmed: Bool { transportBar.backDeadline != nil }
    #endif
    #if os(macOS)
    @State private var importsSubtitleFile = false
    @State private var asksSubtitleAddress = false
    @State private var searchesSubtitles = false
    @State private var subtitleSlot = ExternalSubtitles.Slot.primary
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// With Start in Full Screen on, a player that opens as its own screen (a Discover search, say, rather than a
    /// watch page) turns for the video the moment its picture appears. Watch pages apply it on their own.
    @StoredSetting(WatchPage.fullScreenKey) private var startsFullScreen = false
    /// Settings › Return to Full Screen (#5028): a watch page that was full screen when its window opened goes back to it.
    @StoredSetting(PictureInPicturePreference.returnsFullScreenKey) private var returnsFullScreen = false
    @State private var floatedFromFullScreen = false
    /// Start in Full Screen already turned this player once: later episodes leave the phone as the
    /// viewer left it, instead of turning landscape again after they turned it back upright.
    @State private var turnedForStart = false
    /// When the first picture appeared, and whether this player's turn by hand was counted (`FullScreenHabit`).
    @State private var pictureSince: Date?
    @State private var countedTurn = false
    @State private var offersFullScreenStart = false
    #endif

    private var chromeVisible: Bool {
        #if os(iOS)
        if playerLayout == .inline, quietStart { return session.error != nil }
        #endif
        return showsChrome || session.error != nil || session.loading
    }

    var body: some View {
        #if DEBUG
        // Phase 0 of Docs/mpv-player-plan.md: `-qaEngine mpv` plays the video in libmpv instead (MPVSpikeView).
        if MPVSpike.enabled {
            MPVSpikeView(url: channel.url, resume: channel.resumePosition)
        } else {
            avPlayerBody
        }
        #else
        avPlayerBody
        #endif
    }

    private var avPlayerBody: some View {
        ZStack {
            #if os(iOS)
            Color.black.playerBleed(playerLayout != .inline)
            #else
            Color.black.ignoresSafeArea()
            #endif
            #if os(tvOS)
            // Remove the native focus environment while recovery controls are shown.
            if session.error == nil {
                NativePlayerView(player: session.player, comments: session.danmaku, showsDanmaku: $showsDanmaku, opacity: session.danmakuOpacity, revision: session.danmakuRevision,
                                 subtitles: session.subtitles, qualities: session.qualities, quality: session.quality, choose: { session.choose(quality: $0) },
                                 sourceQualities: channel.qualities, sourceQuality: channel.quality,
                                 chooseSourceQuality: { store.switchQuality(to: $0, from: channel, session: session) },
                                 audioTracks: session.mediaTracks.audio,
                                 selectedAudioTrack: session.mediaTracks.audio.flatMap { session.mediaTracks.selected(in: $0) },
                                 chooseAudioTrack: { session.chooseAudioTrack($0, in: $1) },
                                 audio: session.audioChoices, audioChoice: session.audioChoice, chooseAudio: { session.chooseAudio($0) },
                                 live: session.isLive, previous: episodeAction(store.step(back: true, from: channel, session: session)),
                                 next: episodeAction(store.step(back: false, from: channel, session: session)), waiting: waitContent,
                                 enhancer: session.enhancer, upscale: $upscalesVideo, smooth: $smoothsVideo, hdr: $convertsToHDR, info: $showsPlaybackInfo,
                                 speed: playbackSpeed, speedLimit: session.speedLimit, setSpeed: { session.setSpeed($0) },
                                 fills: fillsScreen, aspect: pictureAspectBinding, danmakuArea: $danmakuArea,
                                 external: session.externalSubtitles, subtitleTracks: session.mediaTracks.legible,
                                 selectedSubtitle: session.mediaTracks.legible.flatMap { session.mediaTracks.selected(in: $0) },
                                 chooseSubtitle: session.chooseSubtitle,
                                 secondarySubtitleTracks: session.secondarySubtitleTracks, secondarySubtitleTrack: session.secondarySubtitleTrack,
                                 chooseSecondarySubtitleTrack: { session.chooseSecondarySubtitleTrack($0) }, skip: session.skipOffer, skipSource: { session.skipSourceSegment() },
                                 skipping: session.canSkip ? session.skipSettings : nil, setSkipping: { session.applySkipSettings($0) },
                                 markSkip: { session.markSkip(intro: $0) },
                                 onlineSkips: session.looksUpSkipsOnline, setOnlineSkips: { session.looksUpSkipsOnline = $0 },
                                 chapters: session.chapters,
                                 exitWhileWaiting: session.showsPicture ? nil : { dismiss() }, backPressed: pressedBack, zap: channelZap,
                                 episodeSteps: episodeSteps,
                                 episodes: episodeChoices, channels: channelChoices,
                                 lines: store.lineNames(session.lines, of: channel), line: session.line,
                                 chooseLine: { session.choose(line: $0) }, transportBar: transportBar,
                                 replaySeekSession: session.canSeekReplay ? session : nil,
                                 syncSession: session.isLive ? nil : session, syncOffered: SyncPanel.offered(session),
                                 looping: session.looping,
                                 titleRow: AnyView(TVPlayerTitleRow(channel: channel, session: session, transportBar: transportBar).environment(store)),
                                 findDanmaku: danmakuFinder, viewers: session.viewerDanmaku, sendsDanmaku: session.viewerDanmaku.sends, position: { session.currentSeconds },
                                 onReadyForDisplay: { session.setDisplayReady($0) },
                                 mpvLayer: session.mpv?.layer, mpvEngineView: session.mpv?.engineView, mpvAudio: session.mpv?.audioTracks ?? [],
                                 mpvSubtitles: session.mpv?.subtitleTracks ?? [],
                                 mpvSubtitle: session.externalSubtitles.selected == nil ? session.mpv?.selectedSubtitle : nil,
                                 chooseMPVAudio: { session.chooseMPVAudio($0) }, chooseMPVSubtitle: { session.chooseMPVSubtitle($0) },
                                 chooseEngine: { session.switchEngine(to: $0) },
                                 onWillStartPictureInPicture: { controller, coordinator in
                                     TVFloatingPlayback.shared.park(channel, session: session, controller: controller,
                                                                    coordinator: coordinator, store: store)
                                 }).ignoresSafeArea()
            }
            // Until the picture starts, AVKit's player keeps the Back press to itself, so a stream that never
            // loads (a dead live channel) left no way out but quitting the app. This takes focus and closes instead.
            if session.error == nil && !session.showsPicture {
                Color.clear.loadingFocus(takeFocus: true) { dismiss() }
                    .accessibilityIdentifier("player.waiting")
            }
            // In the title-safe corner, over the picture and clear of the transport bar; with the transport bar, so
            // the picture is the viewer's again when it goes (#1446).
            Group {
                if showsPlaybackInfo && session.error == nil && session.showsPicture && transportBar.visible {
                    PlaybackInfoPanel(session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .transition(.opacity)
                } else {
                    // The drive gave its transcoded copy, not the file: said once, as it starts. Not over the info
                    // panel, which has the same line.
                    DriveCopyNotice(session: session, top: 0)
                }
            }
            .animation(.smooth(duration: 0.25), value: session.playerNotice)
            .animation(.easeInOut(duration: 0.3), value: transportBar.visible)
            // The network speed line (#2261): in the title-safe corner across from the info panel, with the bar, and
            // without it too unless Always Show is off (#7642), when it goes with the bar.
            if NetworkSpeedReadout.shows(shown: showsNetworkSpeed, always: alwaysShowsNetworkSpeed,
                                          controls: transportBar.visible) && session.error == nil {
                PlaybackSpeedReadout(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: TVPlayerClock.Corner(stored: clockCorner) == .topLeft ? .topLeading : .topTrailing)
            }
            // Where the transport bar's title would be: the picture stays clear in the middle.
            Group {
                if backArmed {
                    Label(L10n.text("Press Back again to stop playing"), systemImage: "arrow.uturn.backward")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28).padding(.vertical, 16)
                        .glassSurface(.regular, in: Capsule())
                        .environment(\.colorScheme, .dark)
                        .accessibilityIdentifier("player.backAgain")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 60)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: backArmed)
            .task(id: transportBar.backDeadline) {
                guard let deadline = transportBar.backDeadline else { return }
                try? await Task.sleep(until: deadline, clock: .continuous)
                if !Task.isCancelled { transportBar.backDeadline = nil }
            }
            .onDisappear { transportBar.backDeadline = nil }
            #elseif os(iOS)
            MobilePlayerView(channel: channel, session: session, pip: pip, showsDanmaku: $showsDanmaku, upscalesVideo: $upscalesVideo, smoothsVideo: $smoothsVideo,
                             // The Watch Together chat has the screen to itself, beside the picture.
                             waiting: waitContent, chromeVisible: chromeVisible && !WatchTogether.shared.chatOpen, toggleChrome: toggleChrome, poke: poke, hold: holdChrome,
                             close: exit, layout: playerLayout, toggleFullScreen: watch.map { _ in toggleFullScreen },
                             stopsInline: watch?.stops == true, turnedByHand: turnedByHand)
            #else
            NativePlayerView(player: session.player, comments: session.danmaku, showsDanmaku: $showsDanmaku, opacity: session.danmakuOpacity, revision: session.danmakuRevision,
                             subtitles: session.subtitles).ignoresSafeArea()
            chrome.opacity(chromeVisible ? 1 : 0).allowsHitTesting(chromeVisible)
            #endif
            status
            #if os(tvOS)
            WatchTogetherPlayer(channel: channel, session: session, controls: transportBar.visible || session.error != nil, top: 0, bottom: 330)
            #elseif os(iOS)
            if playerLayout != .inline {
                // Keep the room's faces and chat button up when playback fails (#11093), as on Mac.
                WatchTogetherPlayer(channel: channel, session: session, controls: chromeVisible)
            }
            #endif
            #if !os(tvOS)
            #if os(iOS)
            // Full screen: the phone's title row and playback badges sit low; keep the skip capsule above them
            // while the controls show, as the desktop player already does. The inline watch-page player is too
            // short for that, and keeps the default.
            if playerLayout == .inline {
                SourceSkipButton(session: session)
            } else {
                SourceSkipButton(session: session, bottom: chromeVisible ? 176 : 40)
            }
            #else
            SourceSkipButton(session: session)
            #endif
            SkipNoticeView(session: session)
            #endif
            #if os(iOS)
            if playerLayout != .inline {
                FullScreenOffer(shown: $offersFullScreenStart, starts: $startsFullScreen, top: chromeVisible ? 112 : 24)
            }
            #endif
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaPlaybackProbe") {
                VStack {
                    Text(session.catalogDanmaku.automaticState)
                        .accessibilityIdentifier("player.qa.danmaku")
                        .accessibilityValue("\(session.danmaku.count)")
                    #if os(tvOS)
                    Text("Transport bar").accessibilityIdentifier("player.qa.bar")
                        .accessibilityValue(transportBar.visible ? "true" : "false")
                    #endif
                    Text("Playback position").accessibilityIdentifier("player.qa.position")
                        .accessibilityValue("\(session.position)")
                    Text("Playback paused").accessibilityIdentifier("player.qa.paused")
                        .accessibilityValue(session.paused ? "true" : "false")
                    Text("Playback muted").accessibilityIdentifier("player.qa.muted")
                        .accessibilityValue(session.muted ? "true" : "false")
                }
                .font(.caption2).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .allowsHitTesting(false)
            }
            // `-qaEnhanceHUD 1`: what the enhancer is doing, the frame rate it draws, and the screen's own rate.
            if UserDefaults.standard.bool(forKey: "qaEnhanceHUD") {
                Text(enhanceHUD)
                    .font(.system(size: 22, weight: .medium, design: .monospaced)).foregroundStyle(.white)
                    .padding(12).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    .padding(60)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
            #endif
        }
        #if os(iOS)
        // Registers the external-display accessory while the player is on screen (iOS 27): the system only
        // offers the display to apps that ask for it, and takes it back when the player closes.
        .background(ExternalDisplaySceneRegistrar().allowsHitTesting(false))
        // On a watch page the rest of the page keeps its own appearance.
        .modifier(PlayerScheme(ownsScreen: watch == nil))
        // The home indicator fades with the controls while the picture fills the screen (#650); a swipe up
        // brings it back first, as in other video apps. A watch page's player leaves it to the page.
        .persistentSystemOverlays(playerLayout != .inline && !chromeVisible ? .hidden : .automatic)
        #else
        .preferredColorScheme(.dark)
        #endif
        // Translated subtitles are translated here, where Translation can ask to download a language.
        .subtitleTranslation()
        #if !os(tvOS)
        // Liquid Glass or Classic (`PlayerControlsStyle`): the failure screen and its buttons too.
        .playerControlsStyle()
        #endif
        #if os(macOS)
        .frame(minWidth: 880, minHeight: 540)
        #endif
        #if !os(tvOS)
        .onContinuousHover { _ in poke() }
        #if os(iOS)
        // The controls stay up while paused and start their countdown again on play.
        .onChange(of: session.paused) { _, paused in if paused { hideTask?.cancel() } else if showsChrome { scheduleHide() } }
        #else
        .simultaneousGesture(TapGesture().onEnded { poke() })
        #endif
        #endif
        .onAppear {
            #if os(macOS)
            macRemote.step = { [store, session, channel] back in store.step(back: back, from: channel, session: session) }
            macRemote.start(session, title: channel.name)
            #endif
            #if os(iOS)
            if watch == nil {
                store.fullScreenPlayers += 1
                PlayerOrientation.setStandalonePlayer(true)
            }
            if let parked = FloatingPlayback.shared.take(session) {
                // Back from Picture in Picture: the video plays on where it is.
                reclaim(parked)
                // Turned landscape before it floated (#2483): closing the screen dropped the turn, so put it back.
                // Only for a player of its own screen (a watch page turns for itself), and not on a foldable's
                // large inner screen, which plays the way it is held (#1967).
                if parked.landscape, playerLayout == .screen, PlayerOrientation.available,
                   horizontalSizeClass == .compact || verticalSizeClass == .compact {
                    PlayerOrientation.set(landscape: true)
                }
            } else if PlaybackHandoff.shared.take(session) {
                // Handed off across an iPhone Duo layout transition: keep the live session playing (#1967, #2103).
                startCatalogPlayback(session, channel: channel, store: store, resuming: true)
            } else {
                FloatingPlayback.shared.end()
                PlaybackHandoff.shared.discard()
                startCatalogPlayback(session, channel: channel, store: store)
            }
            showOnStart()
            ExternalDisplay.shared.attach(session.player, subtitles: session.subtitles)
            updateDownloadPortrait(for: channel)
            #elseif os(tvOS)
            if TVFloatingPlayback.shared.takeSession(session) {
                startCatalogPlayback(session, channel: channel, store: store, resuming: true)
            } else {
                TVFloatingPlayback.shared.end()
                startCatalogPlayback(session, channel: channel, store: store)
            }
            showOnStart()
            #else
            startCatalogPlayback(session, channel: channel, store: store); showOnStart()
            #endif
        }
        #if os(iOS)
        // Manual Picture in Picture started: the player screen goes, and the video plays on in the window over the app.
        // A watch page stays: its detail page is where the video comes back to (#2970). Leaving it here meant the
        // restore opened a fullscreen player instead, and Back from that landed on the main menu with the detail
        // page gone. A fullscreen page drops back to the page first, so the window does not float over a
        // fullscreen black player; the parked session is the page's own, so no new player screen is needed.
        .onChange(of: pip.floating) { _, floating in
            // The window came back into a watch page, which stayed (#4519): nothing opens the page's player again, so it
            // takes the session back here. Left with the window's links, the queue moved only the window on, and the page
            // and the next window went on with the episode shown before, queueing again an episode already playing.
            if !floating {
                let wasFullScreen = floatedFromFullScreen
                floatedFromFullScreen = false
                // A player screen that closed for the window is not coming back by itself: `FloatingPlayback` opens it again.
                guard watch != nil else { return }
                if session.error == nil, let parked = FloatingPlayback.shared.take(session) {
                    reclaim(parked)
                    // Only a window that came back: one that was closed ended its video, and nothing is left to take.
                    if returnsFullScreen, wasFullScreen, watch?.fullScreen == false { toggleFullScreen() }
                }
                return
            }
            guard session.error == nil else { return }
            FloatingPlayback.shared.park(channel, session: session, pip: pip, store: store)
            if let watch {
                floatedFromFullScreen = watch.fullScreen
                if watch.fullScreen { watch.toggleFullScreen(false) }
            } else {
                dismiss()
            }
        }
        // Automatic Picture in Picture started when leaving the app: returning to Yingxia (e.g. via the home bar,
        // #2441) brings the video straight back into the open player in its landscape orientation (#2483).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { pip.returnIfAutomatic() }
        }
        #endif
        #if DEBUG && os(iOS)
        // `-qaWatchFullScreen <seconds>`: a watch page's player goes full screen after that long, for screenshots.
        .task(id: watch != nil) {
            let delay = UserDefaults.standard.double(forKey: "qaWatchFullScreen")
            guard watch?.fullScreen == false, delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { toggleFullScreen() }
        }
        #endif
        #if os(tvOS)
        // The next video decides its orientation bucket afresh (#10776).
        .onChange(of: channel.id) { _, _ in aspectLock.reset(); pictureAspect = PictureAspect.shared() }
        .onChange(of: session.showsPicture ? session.subtitles.pictureSize : .zero, initial: true) { _, size in
            aspectSizeArrived(size)
        }
        #endif
        .onChange(of: channel) { _, channel in
            startCatalogPlayback(session, channel: channel, store: store)
            #if os(tvOS)
            transportBar.backDeadline = nil
            #endif
            #if os(iOS)
            updateDownloadPortrait(for: channel)
            #endif
            showOnStart(opening: false)
        }
        #if os(tvOS) && DEBUG
        // `-qaClosePlayer <seconds>`: the player closes after that long, as the remote's Back does (#2691 QA).
        .task {
            let delay = UserDefaults.standard.double(forKey: "qaClosePlayer")
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { dismiss() }
        }
        #endif
        #if os(iOS)
        .onChange(of: session.showsPicture || session.error != nil, initial: true) { _, started in watch?.started(started) }
        // Start in Full Screen (#2097): a player that opened as its own screen turns as soon as its picture appears,
        // as the watch page's player does. Watch pages apply the setting themselves, so only the standalone player
        // on a compact phone screen (not iPad or iPhone Duo's inner display).
        .onChange(of: session.showsPicture) { _, showing in
            if showing, pictureSince == nil { pictureSince = Date() }
            guard showing, startsFullScreen, !turnedForStart, playerLayout == .screen, session.error == nil,
                  PlayerOrientation.available, horizontalSizeClass == .compact || verticalSizeClass == .compact else { return }
            turnedForStart = true
            let landscape = DownloadPortraitPlayback.startsPortrait(for: channel.url)
                ? false : FullScreenOrientation.current().landscape(pictureLandscape: session.pictureLandscape)
            PlayerOrientation.set(landscape: landscape)
        }
        .onAppear { watch?.opened(session) }
        #endif
        .onChange(of: showsDanmaku) { _, value in session.catalogDanmaku.enabled = value }
        .onChange(of: session.catalogDanmaku.enabled) { _, value in showsDanmaku = value }
        #if os(macOS)
        .onChange(of: session.paused) { _, _ in macRemote.refresh(session, title: nil) }
        // Control Centre extrapolates the position from the last rate: a speed change must re-anchor it.
        .onChange(of: session.chosenSpeed) { _, _ in macRemote.refresh(session, title: nil) }
        .onChange(of: session.boost) { _, _ in macRemote.refresh(session, title: nil) }
        .onChange(of: channel) { _, channel in
            macRemote.step = { [store, session] back in store.step(back: back, from: channel, session: session) }
            macRemote.refresh(session, title: channel.name)
        }
        #endif
        .onDisappear {
            #if os(macOS)
            macRemote.stop()
            #endif
            hideTask?.cancel(); store.cancelEpisodeSelection()
            #if os(iOS)
            if watch == nil {
                store.fullScreenPlayers = max(0, store.fullScreenPlayers - 1)
                PlayerOrientation.setStandalonePlayer(false)
            }
            // Unfolding iPhone Duo replaces the watch page with the regular detail page: hand the live session over
            // to the full-screen cover so playback never stops (#1967, #1528, #2103).
            if watch != nil, WatchPage.unfolded, store.playing == channel, session.error == nil,
               !FloatingPlayback.shared.holds(session) {
                PlaybackHandoff.shared.park(channel, session: session, pip: pip)
            }
            if !FloatingPlayback.shared.holds(session), !PlaybackHandoff.shared.holds(session) { session.stop() }
            ExternalDisplay.shared.detach(session.player)
            PlayerOrientation.release(forcePortrait: !WatchPage.isLargeDisplay)
            #elseif os(tvOS)
            if TVFloatingPlayback.shared.holds(session) {
                TVFloatingPlayback.shared.markDisappeared(session)
                if store.playing == channel { store.playing = nil }
            } else {
                session.stop()
            }
            // Back to the TV's own mode, on every window a mode was asked on (#2691).
            DisplayCriteria.playerPageClosed()
            #else
            session.stop()
            #endif
        }
        #if os(iOS)
        // Opening iPhone Duo moves the app to the inner display, which ignores orientations: drop a
        // landscape lock without forcing portrait (#1967, #1528).
        .onChange(of: horizontalSizeClass == .regular && verticalSizeClass == .regular) { _, large in
            if large {
                PlayerOrientation.release(forcePortrait: false)
                PlayerOrientation.refresh()
            }
        }
        #endif
    }

    #if DEBUG
    private var enhanceHUD: String {
        let hdr: String = UserDefaults.standard.bool(forKey: VideoEnhancement.hdrKey) ? "on" : "off"
        let hlg: String = session.enhancer.status.converting ? " hlg" : ""
        var lines = ["Sharper \(UserDefaults.standard.bool(forKey: VideoEnhancement.upscaleKey) ? "on" : "off") · Smooth \(UserDefaults.standard.bool(forKey: VideoEnhancement.smoothKey) ? "on" : "off")"
                     + " · HDR \(hdr) · drawing: \(session.enhancer.status.upscaling ? "upscaled " : "")\(session.enhancer.status.smoothing ? "smoothed" : session.enhancer.status.active ? "" : "AVKit picture")\(hlg)",
                     session.enhancer.summary]
        #if !os(macOS)
        if let screen = UIApplication.shared.appWindowScene?.screen {
            lines.append("screen \(screen.maximumFramesPerSecond) Hz \(Int(screen.nativeBounds.width))×\(Int(screen.nativeBounds.height))")
        }
        #endif
        return lines.joined(separator: "\n")
    }
    #endif

    #if os(tvOS)
    /// Back with the picture bare closes the player. With Press Back Twice to Stop on (#1907, #2456), the first only
    /// says so, and a second within `TVBack.twiceWindow` closes it. A Back that hides the transport bar or the info
    /// panel never gets here: AVKit takes those itself. Before the picture starts it always closes: there is nothing
    /// to lose yet, and a wait whose transport bar took focus from `exitWhileWaiting` must still be left with Back.
    private func pressedBack() {
        // The press that hides the bar over the picture isn't one to stop with. Without a picture it still leaves.
        guard !transportBar.visible || !session.showsPicture || session.error != nil else { return }
        if !backTwiceToStop || !session.showsPicture || session.error != nil || transportBar.confirmStop() {
            dismiss()
        }
    }

    private func episodeAction(_ step: PlayerStep?) -> EpisodeAction? {
        step.map { EpisodeAction(name: $0.name, busy: $0.busy, channel: $0.channel, play: $0.go) }
    }

    /// Up and down on the remote while a live channel plays with the picture bare (#5044, #4538): the channel above or
    /// below in the list it was picked from, the same switch as the Previous and Next Channel buttons (`store.playing`).
    private var channelZap: (@MainActor (LiveChannelZap.Direction) -> Void)? {
        guard LiveChannelZap.offered(live: session.isLive, channel: channel, showsPicture: session.showsPicture,
                                     failed: session.error != nil, lineup: store.lineup(for: channel)) else { return nil }
        return { [store, channel] direction in
            if let other = LiveChannelZap.target(from: channel, in: store.lineup(for: channel), going: direction) { store.playing = other }
        }
    }

    /// Up and down on the remote while an episode plays with the picture bare (#10846): the previous or next episode,
    /// the same switch as the Previous and Next Episode buttons. Empty unless turned on in Settings.
    private var episodeSteps: [Bool: @MainActor () -> Void] {
        guard RemoteEpisodeStep.offered(enabled: remoteStepsEpisodes, live: session.isLive, showsPicture: session.showsPicture,
                                        failed: session.error != nil) else { return [:] }
        var steps: [Bool: @MainActor () -> Void] = [:]
        for back in [true, false] {
            let step = store.step(back: back, from: channel, session: session)
            guard RemoteEpisodeStep.takes(hasStep: step?.channel == false, busy: step?.busy ?? false) else { continue }
            steps[back] = { [store, channel, session] in
                // Looked up again at the click: another episode may be opening by then.
                let now = store.step(back: back, from: channel, session: session)
                if RemoteEpisodeStep.takes(hasStep: now?.channel == false, busy: now?.busy ?? false) { now?.go() }
            }
        }
        return steps
    }

    /// Finding danmaku by hand from the player's Danmaku menu (#1089). None for live channels: their comments are the room's.
    private var danmakuFinder: (() -> AnyView)? {
        guard !session.isLive else { return nil }
        let model = session.catalogDanmaku, name = channel.name
        return { AnyView(CatalogDanmakuSettingsView(model: model, channelName: name)) }
    }

    /// The video's lines and episodes for the player's Episodes menu and info-panel tab: nil for one episode.
    private var episodeChoices: EpisodeChoices? {
        if channel.url.scheme == DownloadLibrary.scheme {
            let items = DownloadLibrary.shared.completedEpisodes(inShowOf: channel.url)
            guard items.count > 1 else { return nil }
            let episodes = items.map { Episode(id: $0.id, name: $0.episode, address: "", flag: $0.source.flag) }
            var seen = Set<String>()
            let flags = episodes.map(\.flag).filter { seen.insert($0).inserted }
            let labels = Dictionary(uniqueKeysWithValues: items.map {
                ($0.id, EpisodeLabels.displayLabel(EpisodeRow.title($0.episode)))
            })
            let store = store, channel = channel
            return EpisodeChoices(
                key: "cached:\(items.map(\.id).joined(separator: ","))",
                lines: flags.map { flag in (flag, episodes.filter { $0.flag == flag }) },
                labels: labels, current: channel.url.host(),
                busy: false,
                select: { episode in
                    guard let item = items.first(where: { $0.id == episode.id }) else { return }
                    store.playing = store.savedChannel(item)
                },
                panel: { AnyView(TVPlayerEpisodesPanel(channel: channel).environment(store)) })
        }
        guard let catalog = store.catalog(for: channel), catalog.video.episodes.count > 1 else { return nil }
        let episodes = catalog.video.episodes
        var seen = Set<String>()
        let flags = episodes.map(\.flag).filter { seen.insert($0).inserted }
        let store = store, channel = channel
        return EpisodeChoices(
            key: "\(catalog.video.id):\(episodes.count)",
            lines: flags.map { flag in (flag, episodes.filter { $0.flag == flag }) },
            labels: catalog.labels, current: channel.historyContext?.episode(in: episodes)?.id,
            busy: store.resolvingEpisode != nil,
            select: { store.selectEpisode($0, from: channel) },
            panel: { AnyView(TVPlayerEpisodesPanel(channel: channel).environment(store)) })
    }

    /// The list the live channel was picked from, for the info panel's Channel List tab (#1010): nil when there is none.
    private var channelChoices: ChannelChoices? {
        guard let lineup = store.lineup(for: channel) ?? store.replayLineup(for: channel)
                ?? (store.liveShelf != nil && store.liveBase != nil ? store.openLineup(for: channel) : nil)
                ?? (store.liveSources.count > 1 ? store.openLineup(for: channel) : nil) else { return nil }
        let store = store, channel = channel
        return ChannelChoices(key: "\(lineup.title):\(lineup.channels.count):\(channel.id)", panel: {
            AnyView(TVPlayerChannelsPanel(channel: channel).environment(store))
        }, list: { close in
            AnyView(TVLiveChannelList(channel: channel, close: close).environment(store))
        })
    }
    #endif

    #if !os(tvOS)
    #if os(macOS)
    private var chrome: some View {
        // One row when it fits: a long title truncates, and only when the buttons leave no room for any do they get
        // a row of their own. (One copy of each view: ViewThatFits with a candidate per title width built every glass
        // button many times over and stalled the main thread past the watchdog.) The iPhone and iPad player draws its
        // own (MobilePlayerView).
        ChromeRow { chromeTitle; chromeButtons; chromeClose }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
            .playerControlsStyle()
        .subtitleImport(files: $importsSubtitleFile, address: $asksSubtitleAddress, search: $searchesSubtitles, subtitles: session.externalSubtitles, slot: subtitleSlot)
        .playerEpisodesSheet(isPresented: $showsEpisodes, channel: channel)
        .playerChannelsSheet(isPresented: $showsChannels, channel: channel, session: session)
        .playerGuideSheet(isPresented: $showsGuide, channel: channel, session: session)
        .sheet(isPresented: $showsDanmakuList) {
            DanmakuListView(player: session.player, comments: session.danmaku, viewers: session.viewerDanmaku) { showsDanmakuList = false }
                .danmakuListPresentation()
        }
        .sheet(isPresented: $showsDanmakuSettings) {
            CatalogDanmakuSettingsView(model: session.catalogDanmaku, channelName: channel.name).playerSheet()
        }
        .sheet(isPresented: $writesDanmaku) { DanmakuComposer(model: session.viewerDanmaku, position: { session.currentSeconds }) { writesDanmaku = false } }
        .sheet(isPresented: $showsSubtitleSettings) { SubtitleSettingsSheet() }
    }

    private var chromeTitle: some View {
        Text(channel.name).font(.headline).lineLimit(1)
            .padding(.horizontal, 18).padding(.vertical, 11)
            .playerSurface(.regular, in: Capsule())
    }

    private var chromeButtons: some View {
        HStack(spacing: 2) {
            if let previous = store.step(back: true, from: channel, session: session) {
                Button { previous.go() } label: {
                    PlayerIcon.image("backward.end.fill").font(.headline).frame(width: 22, height: 22)
                }
                .chromeButton()
                .disabled(previous.busy)
                .accessibilityLabel(previous.title(back: true)).help(previous.name)
            }
            if let next = store.step(back: false, from: channel, session: session) {
                Button { next.go() } label: {
                    PlayerIcon.image("forward.end.fill").font(.headline).frame(width: 22, height: 22)
                }
                .chromeButton()
                .disabled(next.busy)
                .accessibilityLabel(next.title(back: false)).help(next.name)
            }
            PlayerEpisodesButton(channel: channel, isPresented: $showsEpisodes) {
                PlayerIcon.image(PlayerEpisodesSheet.symbol).font(.headline).frame(width: 22, height: 22)
            }
            .chromeButton()
            PlayerChannelsButton(channel: channel, session: session, isPresented: $showsChannels) {
                PlayerIcon.image(PlayerChannelsSheet.symbol).font(.headline).frame(width: 22, height: 22)
            }
            .chromeButton()
            PlayerGuideButton(channel: channel, isPresented: $showsGuide) {
                PlayerIcon.image(PlayerGuideSheet.symbol).font(.headline).frame(width: 22, height: 22)
            }
            .chromeButton()
            PlayerBackToLiveButton(channel: channel) {
                PlayerIcon.image("dot.radiowaves.left.and.right").font(.headline).frame(width: 22, height: 22)
            }
            .chromeButton()
            CatalogPlaybackActions(channel: channel, session: session, offersSkip: true)
            if PlayerQualityItems.offered(channel, session) {
                Menu {
                    PlayerQualityItems(channel: channel, session: session)
                } label: {
                    PlayerIcon.image("sparkles.tv").font(.headline).frame(width: 22, height: 22)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text("Quality"))
            }
            // A file whose sound tracks AVKit's own menu can't offer (#428).
            if session.audioChoices.count > 1 {
                Menu {
                    Picker(L10n.text("Audio"), selection: Binding(get: { session.audioChoice }, set: { if let id = $0 { session.chooseAudio(id) } })) {
                        ForEach(session.audioChoices) { Text($0.label).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    PlayerIcon.image("speaker.wave.2").font(.headline).frame(width: 22, height: 22)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text("Audio"))
            }
            // Individual embedded tracks as well as subtitle files beside the video.
            Menu {
                MacSubtitleFiles(session: session, addFile: { subtitleSlot = $0; importsSubtitleFile = true },
                                 addAddress: { subtitleSlot = $0; asksSubtitleAddress = true },
                                 searchOnline: { subtitleSlot = $0; searchesSubtitles = true })
                Divider()
                // Size, place and opacity on the playing video (#6578); More… opens the whole editor.
                PlayerSubtitleStyleMenu(secondary: session.secondarySubtitleTrack != nil || session.externalSubtitles.secondarySelected != nil) {
                    showsSubtitleSettings = true
                }
            } label: {
                PlayerIcon.image(session.externalSubtitles.selected == nil ? "captions.bubble" : "captions.bubble.fill")
                    .font(.headline).frame(width: 22, height: 22)
                    .foregroundStyle(session.externalSubtitles.selected == nil ? AnyShapeStyle(.foreground) : AnyShapeStyle(Color.orange))
            }
            .chromeButton()
            .accessibilityLabel(L10n.text("Subtitles"))
            // Settings stay reachable before comments load, including when automatic matching found none.
            Menu {
                Toggle(isOn: $showsDanmaku) { Label(L10n.text("Show Danmaku"), menuIcon: DanmakuPreference.symbol) }
                SendDanmakuButton(model: session.viewerDanmaku) { writesDanmaku = true }
                DanmakuFindButton(session: session) { showsDanmakuSettings = true }
                Picker(selection: $danmakuArea) {
                    ForEach(DanmakuArea.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: { Label(L10n.text("Danmaku Area"), menuIcon: "rectangle.tophalf.inset.filled") }
                .pickerStyle(.menu)
                DanmakuStylePickers(model: session.catalogDanmaku)
                Button { showsDanmakuList = true } label: { Label(L10n.text("Danmaku List"), menuIcon: "list.bullet.rectangle") }
                    .disabled(session.danmaku.isEmpty)
            } label: {
                PlayerIcon.image(DanmakuPreference.symbol(shown: showsDanmaku)).font(.headline).frame(width: 22, height: 22)
            }
            .chromeButton()
            .accessibilityLabel(L10n.text("Danmaku"))
        }
        .chromeGroup(inset: 3)
    }

    private var chromeClose: some View {
        Button { dismiss() } label: { PlayerIcon.image("xmark").font(.headline).frame(width: 22, height: 22) }
            .chromeButton()
            .accessibilityLabel(L10n.text("Close"))
            .accessibilityIdentifier("player.close")
            .keyboardShortcut(.cancelAction)
    }
    #endif

    private func poke() {
        #if os(iOS)
        quietStart = false
        #endif
        showsChrome = true
        scheduleHide()
    }

    #if os(iOS)
    /// Links a session back from Picture in Picture to the store again. The queue may have moved it on to a later
    /// episode in the window, which only the window followed (#4519): the player then moves on to that episode, and
    /// `.onChange(of: channel)` links it, rather than linking the session to the episode the player showed before.
    private func reclaim(_ parked: FloatingPlayback.Parked) {
        let decision = FloatingReturn.decide(reached: parked.channel, shown: channel, playing: store.playing)
        if decision != .relink {
            Diagnostics.shared.record(.info, "player", "back from Picture in Picture on a later episode name=\(parked.channel.name) \(decision)")
        }
        switch decision {
        case .relink: startCatalogPlayback(session, channel: channel, store: store, resuming: true)
        case .follow: store.playing = parked.channel
        case .wait: break
        }
    }
    #endif

    /// Opening the player shows the controls for a moment, except at the top of a watch page, which plays by itself.
    /// Another episode taking over the open player (auto-play at the end of one, Next) leaves them as they were: still
    /// up for a viewer who just used them, and not over the picture each time an episode ends by itself (#875).
    private func showOnStart(opening: Bool = true) {
        #if os(iOS)
        if playerLayout == .inline, !UserDefaults.standard.bool(forKey: "qaPlayerControls") {
            hideTask?.cancel(); quietStart = true; showsChrome = false
            return
        }
        #endif
        if opening { poke() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        // Kept visible by Settings: the controls stay until the viewer hides them (#2486).
        guard !PlayerControlsVisibility.isOn() else { return }
        #if DEBUG
        // Keep screenshot/interaction QA stable while XCTest waits for AVKit to idle.
        if UserDefaults.standard.bool(forKey: "qaPlayerControls") { return }
        #endif
        #if os(iOS)
        // The controls stay while paused, and while VoiceOver runs, which can't reach controls that have faded out;
        // otherwise they leave about three seconds into playback.
        guard !session.paused, !UIAccessibility.isVoiceOverRunning else { return }
        let delay = PlayerControlsHideDelay.value(fallback: 3.0)
        #else
        let delay = PlayerControlsHideDelay.value(fallback: 3.5)
        #endif
        hideTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            #if os(iOS)
            // Not from under a menu opened from them (#1500): it hung over a bare picture, the glass button it grows
            // out of and back into faded beneath it. They go a few seconds after it closes.
            if OpenMenu.showing { return scheduleHide() }
            #endif
            withAnimation(.smooth(duration: 0.3)) { showsChrome = false }
        }
    }

    #if os(iOS)
    private var playerLayout: MobilePlayerLayout {
        guard let watch else { return .screen }
        return watch.fullScreen ? .pageFullScreen : .inline
    }

    @MainActor private func updateDownloadPortrait(for channel: Channel) {
        guard watch == nil else { return }
        // Only where the player turns the screen: an iPhone's, not iPad's or iPhone Duo's inner display.
        let turns = playerLayout == .screen && PlayerOrientation.available
            && (horizontalSizeClass == .compact || verticalSizeClass == .compact)
        let enabled = turns && UserDefaults.standard.bool(forKey: DownloadPortraitPlayback.key)
        switch downloadPortraitTransition.update(for: channel.url, enabled: enabled) {
        case .portrait: PlayerOrientation.set(landscape: false)
        case .refresh: PlayerOrientation.refresh()
        case nil: break
        }
    }

    /// Back: closes the player; on a watch page, leaves Full Screen, or the page.
    private func exit() {
        guard let watch else { return dismiss() }
        if watch.fullScreen { toggleFullScreen() } else { watch.leave() }
    }

    /// Full Screen turns the phone for a picture wider than tall; a portrait video (a short drama) fills the screen
    /// upright (#3805, #3806). The size is the one shown, turned by the file's track: one stored on its side counts.
    /// Settings' Full Screen Orientation can turn every video one way instead (#6813).
    private func toggleFullScreen() {
        let orientation = FullScreenOrientation.current()
        let landscape = orientation.landscape(pictureLandscape: session.pictureLandscape)
        if watch?.fullScreen == false {
            let size = session.player.currentItem?.presentationSize ?? .zero
            Diagnostics.shared.record(.info, "player", "full screen landscape=\(landscape) orientation=\(orientation.rawValue) presented=\(Int(size.width))x\(Int(size.height))")
        }
        if watch?.fullScreen == false { turnedByHand() }
        watch?.toggleFullScreen(landscape)
        poke()
    }

    /// Full Screen or Rotate pressed as the video starts: someone who does it every time is offered Start in Full Screen.
    private func turnedByHand() {
        guard !countedTurn, !startsFullScreen, PlayerOrientation.available, !session.isLive,
              pictureSince.map({ Date().timeIntervalSince($0) < FullScreenHabit.early }) ?? true else { return }
        countedTurn = true
        if FullScreenHabit.turned() { offersFullScreenStart = true }
    }

    /// A tap on the picture shows the controls, or hides them at once.
    private func toggleChrome() {
        #if DEBUG
        // UI tests tap the picture to reach the controls, which `-qaPlayerControls` keeps up.
        if UserDefaults.standard.bool(forKey: "qaPlayerControls") { return poke() }
        #endif
        guard showsChrome, !quietStart else { return poke() }
        hideTask?.cancel()
        withAnimation(.smooth(duration: 0.25)) { showsChrome = false }
    }

    /// The seek bar is held: the controls stay until it is let go, then count down again.
    private func holdChrome(_ holding: Bool) {
        if holding { showsChrome = true; hideTask?.cancel() } else { scheduleHide() }
    }
    #endif
    #else
    private func poke() {}
    private func showOnStart(opening: Bool = true) {}
    #endif

    /// The next episode or channel of the list it plays from, on the failure screen (#3687).
    private var nextAction: (title: String, symbol: String, perform: () -> Void)? {
        store.step(back: false, from: channel, session: session).map { next in (next.title(back: false), "forward.end.fill", { next.go() }) }
    }
    private var switchLineAction: (() -> Void)? {
        if session.lines.count > 1 {
            let next = (session.line + 1) % session.lines.count
            return { session.choose(line: next) }
        }
        guard let other = store.nextLineChoice(for: channel) else { return nil }
        return {
            session.beginLineSwitch(to: other.flag)
            store.selectEpisode(other, from: channel) { session.lineSwitchFailed($0) }
        }
    }

    @ViewBuilder private var status: some View {
        if let error = session.error {
            #if os(tvOS)
            TVPlaybackFailureView(channelName: channel.name, message: error, details: session.errorDetails ?? "", symbol: session.errorSymbol, backdrop: waitContent,
                                  retry: { retryCatalogPlayback(session, channel: channel, store: store) },
                                  switchLine: switchLineAction,
                                  next: store.step(back: false, from: channel, session: session),
                                  goBack: { dismiss() })
            #elseif os(iOS)
            if playerLayout == .inline {
                // At the top of a watch page: the same words, small, and Try Again / Switch Line; the page has Back.
                VStack(spacing: 8) {
                    Label(L10n.text("Can't play this right now"), systemImage: session.errorSymbol).font(.headline)
                    Text(error).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button { retryCatalogPlayback(session, channel: channel, store: store) } label: {
                            Label(L10n.text("Try Again"), systemImage: "arrow.clockwise")
                        }
                        .controlButton(prominent: true).tint(Brand.accent)
                        if let switchLine = switchLineAction {
                            Button(action: switchLine) {
                                Label(L10n.text("Switch Line"), systemImage: "arrow.triangle.2.circlepath")
                            }
                            .controlButton()
                        }
                    }
                    .appControlSize(.small).padding(.top, 2)
                }
                .foregroundStyle(.white).padding(.horizontal, 24).padding(.top, 36)
                .environment(\.colorScheme, .dark)
            } else {
                // A pause, not an alarm: the artwork stays behind (see waitContent). One column of one width: the
                // symbol on a glass disc as on every other failed page (not in landscape, where the column needs the
                // height), the words, Try Again and the other ways on as buttons of one width (a side-by-side pair cut
                // 下一个频道 short), and Close and the raw error as quiet links at the foot.
                VStack(spacing: 0) {
                    if verticalSizeClass != .compact {
                        StateArt(symbol: session.errorSymbol, tone: .problem, size: 72).padding(.bottom, 20)
                    }
                    Text(L10n.text("Can't play this right now")).font(.title3.weight(.semibold))
                    Text(error).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineSpacing(2)
                        .padding(.top, 8)
                    VStack(spacing: 10) {
                        Button { retryCatalogPlayback(session, channel: channel, store: store) } label: {
                            Label(L10n.text("Try Again"), systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }
                        .controlButton(prominent: true).tint(Brand.accent)
                        mobileFailureAlternatives
                    }
                    .lineLimit(1).appControlSize(.large).padding(.top, verticalSizeClass == .compact ? 16 : 24)
                    HStack(spacing: 8) {
                        Button { exit() } label: { Label(L10n.text("Close"), systemImage: "xmark").mobileFailureLink() }
                            .buttonStyle(.plain)
                        if let details = session.errorDetails, !details.isEmpty {
                            Button { withAnimation(.smooth(duration: 0.25)) { showsErrorDetails.toggle() } } label: {
                                HStack(spacing: 5) {
                                    Text(L10n.text(showsErrorDetails ? "Hide details" : "Show details"))
                                    PlayerIcon.image("chevron.down").font(.caption2.weight(.bold))
                                        .rotationEffect(.degrees(showsErrorDetails ? 180 : 0))
                                }
                                .mobileFailureLink()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 16)
                    if showsErrorDetails, let details = session.errorDetails, !details.isEmpty {
                        ScrollView {
                            Text(details).font(.system(.caption, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
                                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled).padding(14)
                        }
                        .frame(maxHeight: 120)
                        .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous), backed: true)
                        .padding(.top, 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .foregroundStyle(.white)
                .padding(verticalSizeClass == .compact ? 16 : 32)
                // Centred on the screen, not in the safe area: in landscape the home indicator's
                // inset lifted the column half its height, so the title sat against the toolbar
                // and the prompt read as off-centre (#6222). The wait layer already bleeds.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .environment(\.colorScheme, .dark)
                .onChange(of: session.error) { showsErrorDetails = false }
            }
            #else
            ErrorState(title: L10n.text("Can't play this right now"), message: error, details: session.errorDetails ?? "", symbol: session.errorSymbol,
                       retry: { retryCatalogPlayback(session, channel: channel, store: store) },
                       alternate: switchLineAction.map { (L10n.text("Switch Line"), "arrow.triangle.2.circlepath", $0) },
                       next: nextAction, goBack: { dismiss() }, backTitle: L10n.text("Close"))
                .padding(30).frame(maxWidth: 480)
                .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous), backed: true).padding(30)
            #endif
        } else if session.loading || session.buffering {
            #if os(macOS)
            // Top of the frame, clear of the transport bar. Seeks stall briefly; only longer waits show.
            LoadingCard(appearAfter: session.loading ? 0 : 1.5, maxWidth: LoadingCard.compact, breathing: true) { session.loadingProgress }
                .padding(.horizontal, 24).padding(.top, 48)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            #endif
        }
    }

    #if os(iOS)
    /// Under Try Again, as wide: another line, and the next episode or channel (#3687), so a room
    /// or episode that won't connect needn't end the run through the list.
    @ViewBuilder private var mobileFailureAlternatives: some View {
        if let switchLine = switchLineAction {
            Button(action: switchLine) {
                Label(L10n.text("Switch Line"), systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
            }
            .controlButton()
        }
        if let next = store.step(back: false, from: channel, session: session) {
            Button { next.go() } label: { Label(next.title(back: false), systemImage: "forward.end.fill").frame(maxWidth: .infinity) }
                .controlButton().disabled(next.busy)
        }
    }
    #endif

    private var waitContent: PlaybackWaitContent? {
        #if os(tvOS)
        .make(session, channel: channel, store: store, linesHint: false)
        #else
        .make(session, channel: channel, store: store, linesHint: true)
        #endif
    }
}


extension PlaybackWaitContent {
    /// The wait drawn under a player's controls: the artwork while the episode first loads (and behind
    /// an error), the words alone when playback stalls. `linesHint` where the player has the ⋯ menu.
    static func make(_ session: PlaybackSession, channel: Channel, store: Store, linesHint: Bool) -> PlaybackWaitContent? {
        let starting = session.loading || session.error != nil || !session.showsPicture
        guard starting || session.buffering else { return nil }
        let catalog = store.catalog(for: channel)
        let artwork = PlaybackArtwork(poster: catalog?.video.poster ?? channel.historyContext?.poster,
                                      headers: catalog?.video.posterHeaders ?? channel.historyContext?.posterHeaders ?? [:])
        // A catalog episode's other lines are under Episodes (only when it has another: with one line the hint pointed at
        // a list of episodes alone, #3420); a live channel's, in its Channel List.
        let channelLines = catalog == nil && session.lines.count > 1
        let resume = channel.resumePosition
        let hint = linesHint && ((catalog != nil && !store.alternateLines(for: channel).isEmpty) || channelLines)
        // Until the first frame, the wait runs from the episode's start, so a wait view made again (the Mac's player view is
        // remade as the video gets ready) carries on where it was rather than starting over.
        let since = starting && !session.showsPicture ? session.openedAt : nil
        // A stall's words wait 1.5 s, while AVKit's wheel shows first on Apple TV. mpv and AetherEngine play under a
        // stand-in item that never waits (`MPVStandInItem`), so no wheel comes: there, the words come sooner.
        var stallAfter = 1.5
        #if os(tvOS)
        if session.mpv != nil { stallAfter = 0.8 }
        #endif
        var content = PlaybackWaitContent(artwork: artwork, starting: starting, showsWords: session.error == nil, appearAfter: starting ? 0.6 : stallAfter,
                                          since: since, linesInChannelList: channelLines) { [session] elapsed in
            var wait = session.wait(elapsed: elapsed, resume: resume, linesHint: hint)
            wait.linesInChannelList = channelLines
            return wait
        }
        // A start's words leave with its dots (`PlaybackWaitLayer`), after the player has stopped waiting.
        if !starting { content.waits = { [session] in session.buffering || session.loading || !session.showsPicture } }
        return content
    }
}

#if !os(tvOS)
/// The player's title bar: the title, the buttons and Close share one row, the title truncating to leave the others
/// their width; when that would leave the title less than `minimumTitle`, the buttons and Close take a row of their
/// own, right-aligned.
private struct ChromeRow: SwiftUI.Layout {
    var spacing: CGFloat = 12
    var rowSpacing: CGFloat = 10
    /// Between the buttons and Close, as between the buttons themselves.
    var buttonSpacing: CGFloat = 10
    var minimumTitle: CGFloat = 110

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let buttons = subviews[1].sizeThatFits(.unspecified), close = subviews[2].sizeThatFits(.unspecified)
        let tail = tailSize(buttons, close)
        let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width + spacing + tail.width
        if let room = titleRoom(width, tail: tail) {
            let title = subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil))
            return CGSize(width: width, height: max(title.height, tail.height))
        }
        let title = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: title.height + rowSpacing + tail.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let buttons = subviews[1].sizeThatFits(.unspecified), close = subviews[2].sizeThatFits(.unspecified)
        let tail = tailSize(buttons, close)
        if let room = titleRoom(bounds.width, tail: tail) {
            let title = subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil))
            let row = max(title.height, tail.height)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + (row - title.height) / 2), proposal: ProposedViewSize(width: room, height: title.height))
            placeTail(buttons, close, right: bounds.maxX, middle: bounds.minY + row / 2, subviews)
            return
        }
        let title = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: title.height))
        placeTail(buttons, close, right: bounds.maxX, middle: bounds.minY + title.height + rowSpacing + tail.height / 2, subviews)
    }

    /// The buttons and Close side by side.
    private func tailSize(_ buttons: CGSize, _ close: CGSize) -> CGSize {
        CGSize(width: buttons.width + (buttons.width > 0 ? buttonSpacing : 0) + close.width, height: max(buttons.height, close.height))
    }

    private func placeTail(_ buttons: CGSize, _ close: CGSize, right: CGFloat, middle: CGFloat, _ subviews: LayoutSubviews) {
        subviews[2].place(at: CGPoint(x: right - close.width, y: middle - close.height / 2), proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: right - close.width - buttonSpacing - buttons.width, y: middle - buttons.height / 2), proposal: .unspecified)
    }

    private func titleRoom(_ width: CGFloat, tail: CGSize) -> CGFloat? {
        let room = width - tail.width - spacing
        return room >= minimumTitle ? room : nil
    }
}
#endif

#if os(tvOS)
private struct TVPlaybackFailureView: View {
    let channelName: String
    let message: String
    let details: String
    var symbol = "play.slash.fill"
    /// The episode's colours behind the message, as on iPhone; the plain background when there is no artwork.
    var backdrop: PlaybackWaitContent? = nil
    let retry: () -> Void
    var switchLine: (() -> Void)? = nil
    /// The next episode or channel of the list it plays from (#3687).
    var next: PlayerStep? = nil
    let goBack: () -> Void
    @State private var showsDetails = false
    @FocusState private var retryFocused: Bool

    var body: some View {
        ZStack {
            if let backdrop { backdrop.view } else { TVStyle.background.ignoresSafeArea() }
            VStack(spacing: 0) {
                PlayerIcon.image(symbol)
                    .font(.system(size: 96, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .breathingSymbol()
                    .shadow(color: .white.opacity(0.2), radius: 40)
                    .frame(height: 120)
                    .accessibilityHidden(true)
                    .padding(.bottom, 40)
                Text(L10n.text("Can't play this right now"))
                    .font(.system(size: 56, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 18)
                Text(channelName)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color(white: 0.85)).lineLimit(2)
                    .padding(.bottom, 16)
                Text(message)
                    .font(.system(size: 27)).foregroundStyle(Color(white: 0.7))
                    .fixedSize(horizontal: false, vertical: true)
                // Liquid Glass, as every other control on Apple TV: clear at rest, white on focus.
                GlassGroup(spacing: 20) {
                    HStack(spacing: 20) {
                        Button(action: retry) { Label(L10n.text("Try Again"), systemImage: "arrow.clockwise") }.focused($retryFocused)
                        if let switchLine {
                            Button(action: switchLine) { Label(L10n.text("Switch Line"), systemImage: "arrow.triangle.2.circlepath") }
                        }
                        if let next {
                            Button { next.go() } label: { Label(next.title(back: false), systemImage: "forward.end.fill") }.disabled(next.busy)
                        }
                        Button(action: goBack) { Label(L10n.text("Go back"), systemImage: "chevron.backward") }
                        if !details.isEmpty {
                            Button { showsDetails.toggle() } label: { Label(L10n.text(showsDetails ? "Hide details" : "Show details"), systemImage: "info.circle") }
                        }
                    }
                    .controlButton()
                }
                .padding(.top, 48)
                if showsDetails, !details.isEmpty {
                    ScrollView {
                        Text(details)
                            .font(.system(size: 23, design: .monospaced))
                            .foregroundStyle(Color(white: 0.65))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxHeight: 150)
                    .padding(.top, 32)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 1120)
            .padding(64)
        }
        .onAppear { retryFocused = true }
        .onExitCommand(perform: goBack)
    }
}
#endif

#if os(macOS)
private struct NativePlayerView: View {
    let player: AVPlayer
    let comments: [Danmaku]
    @Binding var showsDanmaku: Bool
    var opacity = 0.9
    var revision = ""
    var subtitles: SubtitleCues? = nil
    var body: some View {
        ZStack {
            PlayerSurface(player: player)
            if showsDanmaku && !comments.isEmpty { DanmakuOverlay(player: player, comments: comments, opacity: opacity, revision: revision).ignoresSafeArea() }
            if let subtitles { SubtitleOverlay(cues: subtitles).ignoresSafeArea() }
        }
    }
}
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}
#elseif os(iOS)
/// The iPhone player's rotate button. While it holds landscape the app allows landscape only, so the phone
/// held upright (or Portrait Orientation Lock) doesn't turn it back; the button or closing the player does.
@MainActor enum PlayerOrientation {
    private static var policy = OrientationPolicy()
    static var mask: UIInterfaceOrientationMask {
        switch policy.allowed {
        case .allButUpsideDown: .allButUpsideDown
        case .landscape: .landscape
        case .portrait: .portrait
        }
    }
    static var available: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    static func set(landscape: Bool) {
        apply(policy.set(landscape: landscape))
    }

    /// While the controls are locked, the screen stays the way it is (#10368).
    static func hold(_ hold: Bool) {
        guard available, holding != hold else { return }
        holding = hold
        let landscape = UIApplication.shared.appWindowScene?.effectiveGeometry.interfaceOrientation.isLandscape == true
        if let request = policy.hold(hold ? landscape ? .landscape : .portrait : nil) { apply(request) }
    }
    /// Locked controls: a phone turned upright doesn't leave Full Screen.
    private(set) static var holding = false

    /// Back to portrait (or unlocked on a large display) when the player closes, if landscape was held.
    static func release(forcePortrait: Bool = true) {
        if let request = policy.release(forcePortrait: forcePortrait) { apply(request) }
    }

    /// Re-query the supported orientations without forcing a direction. Unfolding iPhone Duo moves the window to
    /// its inner display; UIKit can leave the app in the outer screen's orientation when nothing was landscape-locked
    /// to release, so ask it to re-evaluate on the fold itself (#3094). Never forces portrait on the inner display.
    static func refresh() { apply(.refresh) }

    /// While a watch page shows, the app stays upright (the page turns to landscape for Full Screen only).
    static func holdPortrait(_ hold: Bool) {
        if let request = policy.holdPortrait(hold) { apply(request) }
    }

    /// While a standalone full-screen player cover is on screen, any watch page underneath must not hold portrait.
    static func setStandalonePlayer(_ active: Bool) {
        if let request = policy.setStandalonePlayer(active) { apply(request) }
    }

    /// Landscape the way the phone is held when it is held sideways. Asked for either landscape, UIKit turned the screen
    /// to one side first and then, following the phone, to the other: turned to the right, a watch page's video went
    /// left and then right (#6694). Held upright (the rotate button), either side, as before. The lock still allows
    /// both (`mask`), so turning the phone over later follows it.
    private static var landscapeFacingDevice: UIInterfaceOrientationMask {
        switch UIDevice.current.orientation {
        // A device turned left shows its interface turned right, and the other way round (UIKit's own naming).
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        default: .landscape
        }
    }

    private static func apply(_ request: OrientationPolicy.Request) {
        guard let scene = UIApplication.shared.appWindowScene else { return }
        // Invalidate the whole controller chain, not only the topmost presented controller (which may be dismissing),
        // in every window of the scene, not only the key one: a sniff page's clear window (`SniffStage`) sits above the
        // app's while a link is found, and its controller's cached upright-only answer refused Full Screen's turn (#5636).
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        let target: UIInterfaceOrientationMask? = switch request {
        case .refresh: nil
        case .landscape: landscapeFacingDevice
        case .portrait: .portrait
        }
        guard let target else { return }
        // UIKit calls the error handler on a background queue. @Sendable keeps it off the main actor;
        // without it Swift 6 checks the closure's main-actor isolation at entry and traps (issue #247).
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { @Sendable error in
            Diagnostics.shared.record(.warning, "player", "Rotation refused: \(error.localizedDescription)")
        }
    }
}
#else
#if os(tvOS)
/// Keeps a tvOS `AVPlayerViewController` and its `PlaybackSession` alive when AVKit auto-dismisses the fullscreen
/// player upon entering Picture in Picture, and restores the player screen when exiting Picture in Picture.
@MainActor private final class TVFloatingPlayback {
    static let shared = TVFloatingPlayback()
    struct Parked {
        let channel: Channel
        let session: PlaybackSession
        let controller: AVPlayerViewController
        let coordinator: NativePlayerView.Coordinator
        var viewDisappeared = false
        var sessionReclaimed = false
        var controllerReclaimed = false
    }
    private(set) var parked: Parked?
    private weak var store: Store?
    private var restoring: ((Bool) -> Void)?

    func park(_ channel: Channel, session: PlaybackSession, controller: AVPlayerViewController,
              coordinator: NativePlayerView.Coordinator, store: Store) {
        if let parked, parked.session !== session { end() }
        parked = Parked(channel: channel, session: session, controller: controller, coordinator: coordinator)
        self.store = store
        follow(session, store: store)
    }

    /// The window plays on into the next episode; one that can't be queued is started when this one ends (#4704).
    private func follow(_ session: PlaybackSession, store: Store) {
        session.onPlaybackEnded = { [weak self, weak store, weak session] in
            guard let self, let store, let session, let channel = self.parked?.channel, self.holds(session) else { return }
            EpisodeHandover.playOn(session, after: channel, store: store) { [weak self] in self?.parked?.channel == $0 } moved: { [weak self] next in
                guard let self else { return }
                self.move(to: next, session: session)
                self.follow(session, store: store)
            } close: { [weak self] in self?.end() }
        }
        session.upcomingEpisode = { [weak self, weak store] in
            guard let store, let channel = self?.parked?.channel else { return nil }
            return await store.upcomingEpisode(after: channel) { [weak self] in self?.parked?.channel == $0 }
        }
        session.onAdvance = { [weak self, weak store, weak session] next in
            guard let self, let parked = self.parked, parked.session === session else { return }
            store?.followFloating(to: next, from: parked.channel)
            self.move(to: next, session: parked.session)
        }
    }

    private func move(to next: Channel, session: PlaybackSession) {
        guard let parked, parked.session === session else { return }
        self.parked = Parked(channel: next, session: parked.session, controller: parked.controller,
                             coordinator: parked.coordinator, viewDisappeared: parked.viewDisappeared,
                             sessionReclaimed: parked.sessionReclaimed, controllerReclaimed: parked.controllerReclaimed)
    }

    func holds(_ session: PlaybackSession) -> Bool { parked?.session === session }

    func holdsController(_ controller: AVPlayerViewController) -> Bool { parked?.controller === controller }

    func parked(for channel: Channel) -> Parked? { parked?.channel == channel ? parked : nil }

    func markDisappeared(_ session: PlaybackSession) {
        guard var parked, parked.session === session else { return }
        parked.viewDisappeared = true
        self.parked = parked
    }

    func takeSession(_ session: PlaybackSession) -> Bool {
        guard var parked, parked.session === session else { return false }
        guard parked.session.error == nil else { end(); return false }
        parked.sessionReclaimed = true
        self.parked = parked
        clearIfReclaimed()
        return true
    }

    func takeController(for player: AVPlayer) -> AVPlayerViewController? {
        guard var parked, parked.session.player === player else { return nil }
        guard parked.session.error == nil else { end(); return nil }
        let controller = parked.controller
        parked.controllerReclaimed = true
        self.parked = parked
        clearIfReclaimed()
        return controller
    }

    private func clearIfReclaimed() {
        guard let parked, parked.sessionReclaimed && parked.controllerReclaimed else { return }
        self.parked = nil
    }

    func restore(controller: AVPlayerViewController, done: @escaping (Bool) -> Void) {
        guard let parked, parked.controller === controller, let store else { return done(true) }
        restoring?(true)
        restoring = done
        if store.playing == parked.channel { store.playing = nil }
        Task { @MainActor [weak self, weak store] in
            await Task.yield()
            guard let self, let store, let current = self.parked, current.controller === controller else {
                self?.finishRestoring(true)
                return
            }
            store.playing = current.channel
            // Safety timeout in case SwiftUI presentation takes longer or skips `viewDidAppear`.
            try? await Task.sleep(for: .seconds(2))
            self.finishRestoring(true)
        }
    }

    func finishRestoring(_ restored: Bool = true) {
        restoring?(restored)
        restoring = nil
    }

    func stopped(controller: AVPlayerViewController) {
        guard let parked, parked.controller === controller, restoring == nil else { return }
        if parked.viewDisappeared {
            end()
        } else {
            self.parked = nil
        }
    }

    func end() {
        guard let parked else { return }
        self.parked = nil
        finishRestoring(false)
        parked.coordinator.readyObservation = nil
        parked.coordinator.aspectObservation = nil
        parked.coordinator.aspectSurface.playerLayer.player = nil
        parked.controller.delegate = nil
        parked.controller.player = nil
        parked.session.enhancer.suspended = false
        parked.session.stop()
    }
}
#endif

/// Sees every press without taking it from AVKit: any button but Back between two Backs calls off Press Back Twice to
/// Stop (#7558). What the press does stays AVKit's.
@MainActor private final class TVPlayerRemote: UIGestureRecognizer {
    weak var bar: TransportBarVisibility?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        if presses.contains(where: { $0.type != .menu }) { bar?.backDeadline = nil }
        state = .failed
    }
}

/// Full screen inside a SwiftUI view that ignores the safe area, the controller is told it has none,
/// and AVKit then lays its bottom controls into the TV's overscan margin, where focus effects are cut
/// off. This restores the title-safe area for the controls; the video and its overlays still fill the screen.
private final class TitleSafePlayerController: AVPlayerViewController {
    private static let titleSafe = UIEdgeInsets(top: 60, left: 80, bottom: 60, right: 80)
    var onAppearInWindow: (@MainActor () -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onAppearInWindow?()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let given = view.safeAreaInsets, extra = additionalSafeAreaInsets
        let wanted = UIEdgeInsets(top: max(0, Self.titleSafe.top - (given.top - extra.top)), left: max(0, Self.titleSafe.left - (given.left - extra.left)),
                                  bottom: max(0, Self.titleSafe.bottom - (given.bottom - extra.bottom)), right: max(0, Self.titleSafe.right - (given.right - extra.right)))
        if wanted != extra { additionalSafeAreaInsets = wanted }
        applyLoadingIndicator()
    }

    /// AVKit's own buffering wheel, which it spins in the middle of the screen over the content overlay. While the wait's
    /// dots or words show (`PlaybackWaitLayer`), they are the loading mark, and the wheel spun over them.
    var hidesLoadingIndicator = false {
        didSet { if hidesLoadingIndicator != oldValue { applyLoadingIndicator() } }
    }
    private weak var loadingIndicator: UIView?
    private func applyLoadingIndicator() {
        guard isViewLoaded else { return }
        if loadingIndicator == nil, hidesLoadingIndicator { loadingIndicator = Self.findLoadingIndicator(in: view) }
        // Its insides, not the view itself: AVKit shows and hides the view as playback waits and goes on.
        loadingIndicator?.subviews.forEach { if $0.isHidden != hidesLoadingIndicator { $0.isHidden = hidesLoadingIndicator } }
    }
    /// A private class (AVLoadingIndicatorView in tvOS 26 and 27); if a later AVKit has none, its wheel just stays.
    private static func findLoadingIndicator(in view: UIView) -> UIView? {
        if NSStringFromClass(type(of: view)).hasSuffix("LoadingIndicatorView") { return view }
        for child in view.subviews { if let found = findLoadingIndicator(in: child) { return found } }
        return nil
    }
}

struct EpisodeAction {
    let name: String
    let busy: Bool
    /// A live channel of the list it was picked from (#1010).
    var channel = false
    let play: @MainActor () -> Void
}

/// A catalog video's episodes by line, for the transport bar's Episodes menu and the info panel's Episodes tab.
struct EpisodeChoices {
    /// Changes when the video or its episodes do: the info panel's tab is made again then.
    let key: String
    let lines: [(flag: String, episodes: [Episode])]
    let labels: [Episode.ID: String]
    let current: Episode.ID?
    let busy: Bool
    let select: @MainActor (Episode) -> Void
    let panel: @MainActor () -> AnyView
}

/// The list a live channel was picked from, as the info panel's Channel List tab (#1010). `key` changes when the
/// tab is made again.
struct ChannelChoices {
    let key: String
    let panel: @MainActor () -> AnyView
    /// The list down the left of the picture (`TVLiveChannelList`), given what closes it.
    let list: @MainActor (_ close: @escaping () -> Void) -> AnyView
}

/// AVPlayerViewController itself, for its transport-bar menu: the Danmaku switch lives there, next to
/// subtitles and audio, where a remote can reach it. Comments draw in the content overlay, under the controls.
private struct NativePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    let comments: [Danmaku]
    @Binding var showsDanmaku: Bool
    var opacity = 0.9
    var revision = ""
    var subtitles: SubtitleCues? = nil
    var qualities: [StreamQuality] = []
    var quality: Int? = nil
    var choose: @MainActor (Int?) -> Void = { _ in }
    /// The qualities the source offers the episode in (原画, 代理…, #2371) and the one playing, in the same Quality menu.
    var sourceQualities: [String] = []
    var sourceQuality: String? = nil
    var chooseSourceQuality: @MainActor (String) -> Void = { _ in }
    /// The item's selectable audio tracks, with `TrackLabel` names (the system Audio menu only shows languages).
    var audioTracks: MediaTracks.Group? = nil
    var selectedAudioTrack: AVMediaSelectionOption? = nil
    var chooseAudioTrack: @MainActor (AVMediaSelectionOption, AVMediaSelectionGroup) -> Void = { _, _ in }
    /// The sound tracks AVKit's own Audio menu can't offer (`PlaybackSession.audioChoices`), and the one playing.
    var audio: [UngroupedAudio.Choice] = []
    var audioChoice: CMPersistentTrackID? = nil
    var chooseAudio: @MainActor (CMPersistentTrackID) -> Void = { _ in }
    var live = false
    /// The neighbouring episodes of a catalog video, as transport-bar buttons beside the menus.
    var previous: EpisodeAction? = nil
    var next: EpisodeAction? = nil
    var waiting: PlaybackWaitContent? = nil
    var enhancer: VideoEnhancer? = nil
    var upscale: Binding<Bool> = .constant(false)
    var smooth: Binding<Bool> = .constant(false)
    var hdr: Binding<Bool> = .constant(false)
    var info: Binding<Bool> = .constant(false)
    /// The speed picked in the Playback Speed menu, which `setSpeed` makes the player's default rate.
    var speed: Float = 1
    /// The fastest the video plays (`PlaybackSession.speedLimit`), or nil.
    var speedLimit: Float? = nil
    var setSpeed: @MainActor (Float) -> Void = { _ in }
    /// Fill Screen: the picture is cropped to the whole screen rather than fitted inside it, as on iPhone.
    var fills: Binding<Bool> = .constant(false)
    var aspect: Binding<PictureAspect> = .constant(.original)
    private var presentation: PicturePresentation {
        PicturePresentation(fill: fills.wrappedValue ? .fill : .fit, aspect: aspect.wrappedValue)
    }
    var danmakuArea: Binding<DanmakuArea> = .constant(.standard)
    /// The danmaku look from Settings › Danmaku, which the transport bar's Danmaku menu sets too (#789).
    @AppStorage(DanmakuStyle.fontSizeKey) private var danmakuFontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.opacityKey) private var danmakuOpacity = DanmakuStyle.standardOpacity
    @AppStorage(DanmakuStyle.speedKey) private var danmakuSpeed = DanmakuStyle.standardSpeed
    @AppStorage(DanmakuStyle.spacingKey) private var danmakuSpacing = DanmakuStyle.standardSpacing
    @AppStorage(DanmakuDensity.key) private var danmakuDensity = DanmakuDensity.standard
    #if os(tvOS)
    /// The saved subtitle styles: a change rebuilds the Subtitle Style menu, so its ticks follow it.
    @AppStorage(SubtitleStyle.key) private var subtitleStyleData: Data?
    @StoredSetting(SubtitleStyle.Slot.secondary.key) private var secondarySubtitleStyleData = Data()
    #endif
    var external: ExternalSubtitles? = nil
    var subtitleTracks: MediaTracks.Group? = nil
    var selectedSubtitle: AVMediaSelectionOption? = nil
    var chooseSubtitle: ((AVMediaSelectionOption?, AVMediaSelectionGroup) -> Void)?
    var secondarySubtitleTracks: [SubtitleCues.SecondaryTrack] = []
    var secondarySubtitleTrack: String? = nil
    var chooseSecondarySubtitleTrack: @MainActor (String?) -> Void = { _ in }
    /// The source's opening or ending credits playing now, offered as AVKit's Skip button (#256).
    var skip: PlaybackSkip? = nil
    var skipSource: @MainActor () -> Void = {}
    /// The video's own intro and outro times, where it keeps any (#808): set from the menu at the place playing.
    var skipping: EpisodeSkipSettings? = nil
    var setSkipping: @MainActor (EpisodeSkipSettings) -> Void = { _ in }
    var markSkip: @MainActor (_ intro: Bool) -> Void = { _ in }
    var onlineSkips = false
    var setOnlineSkips: @MainActor (Bool) -> Void = { _ in }
    /// The part's chapters (Bilibili's 分段章节): a Chapters tab in the info panel, beside Danmaku.
    var chapters: [PlaybackChapter] = []
    private static func speedLabel(_ speed: Float) -> String {
        Double(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
    /// Closes the player on Back until the picture starts. The overlay that takes focus for that loses it
    /// once the transport bar shows (an episode button takes it), and AVKit then keeps the press to itself.
    var exitWhileWaiting: (() -> Void)? = nil
    /// Back with none of AVKit's controls up, which would close the player.
    var backPressed: (@MainActor () -> Void)? = nil
    /// The remote's up and down clicks while a live channel plays bare (#5044, #4538): the channel above or below in its
    /// list. Nil while it loads, for a replay or a list of one: the clicks are AVKit's then.
    var zap: (@MainActor (LiveChannelZap.Direction) -> Void)? = nil
    /// The same clicks on an episode (#10846), by whether they go back. A direction missing here stays AVKit's.
    var episodeSteps: [Bool: @MainActor () -> Void] = [:]
    var episodes: EpisodeChoices? = nil
    var channels: ChannelChoices? = nil
    /// A live channel's lines, for the Lines menu (#679), and the one playing.
    var lines: [String] = []
    var line = 0
    var chooseLine: @MainActor (Int) -> Void = { _ in }
    /// Told when AVKit shows or hides the transport bar, for `titleRow`.
    var transportBar: TransportBarVisibility? = nil
    var replaySeekSession: PlaybackSession? = nil
    /// The session Subtitle & Sound Sync (`SyncPanel`) works on, and whether it has anything to sync now.
    var syncSession: PlaybackSession? = nil
    var syncOffered = false
    var looping = false
    /// The title's logo and the video's tags, over the transport bar while it shows (#758).
    var titleRow: AnyView? = nil
    /// The danmaku picker (#1089): a tab in the player's info panel, so it is there even before any comments load.
    var findDanmaku: (() -> AnyView)? = nil
    var viewers: ViewerDanmakuModel? = nil
    /// The Send Danmaku tab is there: the server takes comments for this video.
    var sendsDanmaku = false
    var position: () -> Double = { 0 }
    var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
    /// While mpv plays the file (`PlaybackSession.mpv`): its picture, under AVKit's controls, and its subtitle and
    /// audio tracks for the bar's menus (the AVPlayer item is only a stand-in, with none of its own).
    var mpvLayer: AVSampleBufferDisplayLayer? = nil
    /// AetherEngine's picture when it plays in mpv's place (`MPVPlayback.engineView`).
    var mpvEngineView: UIView? = nil
    var mpvAudio: [MPVTrack] = []
    var mpvSubtitles: [MPVTrack] = []
    /// The subtitle playing; nil: Off, or a subtitle file.
    var mpvSubtitle: Int? = nil
    var chooseMPVAudio: @MainActor (Int) -> Void = { _ in }
    var chooseMPVSubtitle: @MainActor (Int?) -> Void = { _ in }
    /// The Player Engine menu's pick (`PlaybackSession.switchEngine`).
    var chooseEngine: @MainActor (PlayerEngine) -> Void = { _ in }
    var onWillStartPictureInPicture: (@MainActor (AVPlayerViewController, Coordinator) -> Void)? = nil
    final class Coordinator: NSObject, UIGestureRecognizerDelegate, @preconcurrency AVPlayerViewControllerDelegate {
        var host: UIHostingController<AnyView>?; var listed = ""; var criteria: DisplayCriteriaKeeper?
        /// mpv's picture, at the bottom of the content overlay (`NativePlayerView.mpvLayer`).
        var mpvView: MPVLayerView?
        weak var controller: AVPlayerViewController?
        let aspectSurface = TVAspectSurface()
        var aspectObservation: NSKeyValueObservation?
        var presentation = PicturePresentation()
        var inPictureInPicture = false
        /// The info panel's Danmaku tab, kept so new comments only refresh its list (#4350).
        var danmakuList: UIHostingController<AnyView>?; var danmakuListed = ""
        var exit: (() -> Void)?
        var subtitles: SubtitleCues?
        weak var enhancer: VideoEnhancer?
        var transportBar: TransportBarVisibility?
        var chooseSubtitle: ((AVMediaSelectionOption?, AVMediaSelectionGroup) -> Void)?
        var readyObservation: NSKeyValueObservation?
        var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
        var onWillStartPictureInPicture: (@MainActor (AVPlayerViewController, Coordinator) -> Void)?

        @MainActor func setEnhancer(_ newEnhancer: VideoEnhancer?) {
            guard enhancer !== newEnhancer else { return }
            enhancer?.suspended = false
            enhancer = newEnhancer
            enhancer?.suspended = inPictureInPicture
        }

        @MainActor func updateAspectSurface() {
            let usesFixedAspect = presentation.aspect != .original && !inPictureInPicture && aspectSurface.superview != nil
            aspectSurface.update(presentation: presentation, player: usesFixedAspect ? controller?.player : nil)
        }

        @MainActor func reportDisplayReady() {
            let fixedReady = aspectSurface.playerLayer.player != nil && aspectSurface.playerLayer.isReadyForDisplay
            // Let the native picture show through until the fixed-ratio surface has its first frame.
            aspectSurface.backgroundColor = fixedReady ? .black : .clear
            onReadyForDisplay(fixedReady || controller?.isReadyForDisplay == true)
        }
        /// When the current stall began, for hiding AVKit's wheel once the wait's words come (`appearAfter`).
        private var stalledSince: Date?, timedStall: Date?
        /// Hides AVKit's buffering wheel while the wait draws its own mark: the dots from the start, a stall's words once
        /// they appear. Classic keeps the wheel, as before the dots.
        @MainActor func showWait(_ waiting: PlaybackWaitContent?, in controller: AVPlayerViewController) {
            guard let controller = controller as? TitleSafePlayerController else { return }
            guard let waiting, waiting.showsWords, !LoadingStyle.isClassic else {
                stalledSince = nil
                controller.hidesLoadingIndicator = false
                return
            }
            if waiting.starting {
                stalledSince = nil
                controller.hidesLoadingIndicator = true
                return
            }
            let since = stalledSince ?? waiting.since ?? Date()
            stalledSince = since
            let left = waiting.appearAfter - Date().timeIntervalSince(since)
            controller.hidesLoadingIndicator = left <= 0
            guard left > 0, timedStall != since else { return }
            timedStall = since
            Task { @MainActor [weak self, weak controller] in
                try? await Task.sleep(for: .seconds(left))
                guard let self, self.stalledSince == since else { return }
                controller?.hidesLoadingIndicator = true
            }
        }
        #if os(tvOS)
        func playerViewController(_ playerViewController: AVPlayerViewController, didSelect mediaSelectionOption: AVMediaSelectionOption?,
                                  in mediaSelectionGroup: AVMediaSelectionGroup) {
            chooseSubtitle?(mediaSelectionOption, mediaSelectionGroup)
        }
        #endif
        func playerViewController(_ controller: AVPlayerViewController, willTransitionToVisibilityOfTransportBar visible: Bool,
                                  with coordinator: AVPlayerViewControllerAnimationCoordinator) {
            transportBar?.visible = visible
        }
        // Picture in Picture shows only the player's own picture, so AVPlayer draws the subtitles there and the
        // enhancement surface steps aside instead of processing frames off screen.
        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            Diagnostics.shared.record(.info, "player", "tvOS Picture in Picture will start")
            subtitles?.native = true
            inPictureInPicture = true
            enhancer?.suspended = true
            updateAspectSurface()
            onWillStartPictureInPicture?(controller, self)
        }
        func playerViewControllerDidStartPictureInPicture(_ controller: AVPlayerViewController) {
            Diagnostics.shared.record(.info, "player", "tvOS Picture in Picture did start")
        }
        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            Diagnostics.shared.record(.info, "player", "tvOS Picture in Picture did stop")
            subtitles?.native = false
            inPictureInPicture = false
            enhancer?.suspended = false
            updateAspectSurface()
            #if os(tvOS)
            TVFloatingPlayback.shared.stopped(controller: controller)
            #endif
        }
        func playerViewController(_ controller: AVPlayerViewController, failedToStartPictureInPictureWithError error: any Error) {
            Diagnostics.shared.record(.warning, "player", "tvOS Picture in Picture failed: \(Diagnostics.describe(error))")
            playerViewControllerDidStopPictureInPicture(controller)
        }
        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
            #if os(tvOS)
            Diagnostics.shared.record(.info, "player", "tvOS Picture in Picture restore UI")
            TVFloatingPlayback.shared.restore(controller: playerViewController, done: completionHandler)
            #else
            completionHandler(true)
            #endif
        }
        var backPressed: (@MainActor () -> Void)?
        #if os(tvOS)
        /// Back with the picture bare: AVKit asks before it closes the player. Its own close does nothing to the
        /// screen holding it, so the player closes itself (`backPressed`), or holds the first press (#1907, #2456).
        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            guard let backPressed else { return true }
            MainActor.assumeIsolated { backPressed() }
            return false
        }
        #endif
        let remote = TVPlayerRemote(target: nil, action: nil)
        let back = UITapGestureRecognizer()
        /// Up and down clicks for `NativePlayerView.zap` (#5044). Presses only: a swipe on the touch surface never
        /// reaches them, so swiping down still opens the info panel.
        let zapUp = UITapGestureRecognizer(), zapDown = UITapGestureRecognizer()
        var zap: (@MainActor (LiveChannelZap.Direction) -> Void)?
        var episodeSteps: [Bool: @MainActor () -> Void] = [:]
        /// The Select click with the picture bare: the channel list (`LiveChannelZap.selectKey`).
        let list = UITapGestureRecognizer()
        var showList: (@MainActor () -> Void)?
        override init() {
            super.init()
            back.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            back.delegate = self
            back.addTarget(self, action: #selector(pressedBack))
            let zaps: [(UITapGestureRecognizer, UIPress.PressType)] = [(zapUp, .upArrow), (zapDown, .downArrow), (list, .select)]
            for (recognizer, press) in zaps {
                recognizer.allowedPressTypes = [NSNumber(value: press.rawValue)]
                recognizer.allowedTouchTypes = []
                recognizer.isEnabled = false
                recognizer.delegate = self
            }
            zapUp.addTarget(self, action: #selector(pressedUp))
            zapDown.addTarget(self, action: #selector(pressedDown))
            list.addTarget(self, action: #selector(pressedSelect))
        }
        @objc private func pressedBack() { exit?() }
        @objc private func pressedUp() { zapped(up: true) }
        @objc private func pressedDown() { zapped(up: false) }
        @objc private func pressedSelect() { MainActor.assumeIsolated { showList?() } }
        private func zapped(up: Bool) {
            MainActor.assumeIsolated {
                if let zap { zap(LiveChannelZap.Direction(up: up)) } else { episodeSteps[up]?() }
            }
        }
        private func isZap(_ recognizer: UIGestureRecognizer) -> Bool { recognizer === zapUp || recognizer === zapDown || recognizer === list }
        /// Checked at each click, not only when SwiftUI updates the view: the transport bar and the info panel come and
        /// go without a new body, and a click while they show moves through them as before.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isZap(gestureRecognizer) else { return true }
            return MainActor.assumeIsolated {
                // Skip Intro or Skip Outro over the picture keeps the clicks, so the remote can still reach it.
                let steps = episodeSteps[gestureRecognizer === zapUp] != nil && controller?.contextualActions.isEmpty != false
                return LiveChannelZap.handles(offered: gestureRecognizer === list ? showList != nil : zap != nil || steps, controlsShown: transportBar?.visible == true,
                                       presenting: controller?.presentedViewController != nil)
            }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !isZap(gestureRecognizer)
        }
        /// AVKit's own handling of the press waits for a zap click to fail, so a click that switched the channel
        /// doesn't also bring up the transport bar. Its swipes and other presses are untouched.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard isZap(gestureRecognizer), !isZap(other), other !== back else { return false }
            return MainActor.assumeIsolated {
                let presses = gestureRecognizer.allowedPressTypes
                return other.allowedPressTypes.contains { presses.contains($0) }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Subtitle & Sound Sync over the playing picture, the transport bar out of the way; Menu closes it.
    static func presentSync(_ session: PlaybackSession, start: SyncKind? = nil, from controller: UIViewController) {
        guard controller.presentedViewController == nil else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(SyncPanel(session: session, start: start) { [weak host] in host?.dismiss(animated: true) }
            .syncPanelPlacement(top: 50))
        host.modalPresentationStyle = .overFullScreen
        host.view.backgroundColor = .clear
        controller.present(host, animated: true)
    }

    /// The channel list over the playing picture, the transport bar out of the way; Back or a pick closes it.
    static func presentChannels(_ channels: ChannelChoices, from controller: UIViewController) {
        guard controller.presentedViewController == nil else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = channels.list { [weak host] in host?.dismiss(animated: true) }
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        host.view.backgroundColor = .clear
        controller.present(host, animated: true)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        #if os(tvOS)
        let parkedController = TVFloatingPlayback.shared.takeController(for: player) as? TitleSafePlayerController
        let controller = parkedController ?? TitleSafePlayerController()
        let reusingParked = parkedController != nil
        #else
        let controller = TitleSafePlayerController()
        let reusingParked = false
        #endif
        // SwiftUI's dark scheme does not reach UIKit's own transport-bar menus; without this the
        // system menu flashes white for a frame as it is dismissed over the picture (#3179).
        controller.overrideUserInterfaceStyle = .dark
        DisplayCriteria.playerOpened()
        // Decided before the controller is presented: AVKit refuses the change during playback. Also with "Match
        // Dynamic Range for HDR Only", so that an SDR video leaves the TV's mode alone (#3835), which AVKit can't.
        if VideoEnhancement.canSmooth || VideoEnhancement.supportsHDRConversion || DisplayCriteria.qa || DisplayCriteria.hdrOnly,
           let enhancer {
            context.coordinator.criteria = DisplayCriteriaKeeper(controller: controller, player: player, enhancer: enhancer)
        }
        controller.player = player
        controller.delegate = context.coordinator
        let coordinator = context.coordinator
        coordinator.controller = controller
        coordinator.subtitles = subtitles
        coordinator.inPictureInPicture = reusingParked
        subtitles?.native = reusingParked
        coordinator.setEnhancer(enhancer)
        coordinator.transportBar = transportBar
        coordinator.onReadyForDisplay = onReadyForDisplay
        coordinator.onWillStartPictureInPicture = onWillStartPictureInPicture
        if reusingParked {
            controller.onAppearInWindow = { [weak controller] in
                controller?.onAppearInWindow = nil
                #if os(tvOS)
                TVFloatingPlayback.shared.finishRestoring(true)
                #endif
            }
        }
        coordinator.readyObservation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak coordinator] _, _ in
            Task { @MainActor [weak coordinator] in coordinator?.reportDisplayReady() }
        }
        coordinator.aspectObservation = coordinator.aspectSurface.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak coordinator] _, _ in
            Task { @MainActor [weak coordinator] in coordinator?.reportDisplayReady() }
        }
        let host = UIHostingController(rootView: overlay)
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        // Comments use the whole picture, not the TV's title-safe area.
        host.safeAreaRegions = []
        // The content overlay exists only once the controller's view has loaded.
        controller.loadViewIfNeeded()
        if let container = controller.contentOverlayView {
            let surface = coordinator.aspectSurface
            surface.translatesAutoresizingMaskIntoConstraints = false
            surface.isUserInteractionEnabled = false
            container.addSubview(surface)
            NSLayoutConstraint.activate([surface.leadingAnchor.constraint(equalTo: container.leadingAnchor), surface.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                                         surface.topAnchor.constraint(equalTo: container.topAnchor), surface.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
            controller.addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host.view)
            NSLayoutConstraint.activate([host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                                         host.view.topAnchor.constraint(equalTo: container.topAnchor), host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
            host.didMove(toParent: controller)
        }
        context.coordinator.host = host
        coordinator.remote.bar = transportBar
        coordinator.remote.allowedTouchTypes = []
        coordinator.remote.allowedPressTypes = [UIPress.PressType.select, .menu, .playPause, .upArrow, .downArrow, .leftArrow, .rightArrow]
            .map { NSNumber(value: $0.rawValue) }
        controller.view.addGestureRecognizer(coordinator.remote)
        controller.view.addGestureRecognizer(context.coordinator.back)
        controller.view.addGestureRecognizer(context.coordinator.zapUp)
        controller.view.addGestureRecognizer(context.coordinator.zapDown)
        controller.view.addGestureRecognizer(context.coordinator.list)
        #if DEBUG
        // `-qaSync <seconds>` opens Subtitle & Sound Sync that long after the player opens (`SyncPanel.qaPick`).
        if let syncSession, SyncPanel.qaOpenAfter > 0 {
            Task { @MainActor [weak controller] in
                try? await Task.sleep(for: .seconds(SyncPanel.qaOpenAfter))
                for _ in 0..<40 where !SyncPanel.offered(syncSession) || controller?.view.window == nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                Diagnostics.shared.record(.info, "sync", "qa open offered=\(SyncPanel.offered(syncSession)) window=\(controller?.view.window != nil) presented=\(String(describing: controller?.presentedViewController))")
                if let controller, SyncPanel.offered(syncSession) { Self.presentSync(syncSession, start: SyncPanel.qaKind, from: controller) }
            }
        }
        #endif
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        let coordinator = context.coordinator
        if coordinator.mpvView?.displayLayer !== mpvLayer {
            coordinator.mpvView?.removeFromSuperview()
            coordinator.mpvView = nil
            if let mpvLayer, let container = controller.contentOverlayView {
                let view = MPVLayerView(layer: mpvLayer, engineView: mpvEngineView)
                view.isUserInteractionEnabled = false
                view.frame = container.bounds
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.insertSubview(view, at: 0)
                coordinator.mpvView = view
            }
        }
        mpvLayer?.videoGravity = fills.wrappedValue ? .resizeAspectFill : .resizeAspect
        // Live has no timeline worth scrubbing: keep it at the live edge.
        if controller.requiresLinearPlayback != live { controller.requiresLinearPlayback = live }
        let gravity: AVLayerVideoGravity = fills.wrappedValue ? .resizeAspectFill : .resizeAspect
        if controller.videoGravity != gravity { controller.videoGravity = gravity }
        context.coordinator.setEnhancer(enhancer)
        context.coordinator.presentation = presentation
        context.coordinator.updateAspectSurface()
        context.coordinator.host?.rootView = overlay
        context.coordinator.showWait(waiting, in: controller)
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        context.coordinator.onWillStartPictureInPicture = onWillStartPictureInPicture
        context.coordinator.chooseSubtitle = chooseSubtitle
        context.coordinator.exit = exitWhileWaiting
        context.coordinator.back.isEnabled = exitWhileWaiting != nil
        context.coordinator.backPressed = backPressed
        context.coordinator.zap = zap
        context.coordinator.episodeSteps = episodeSteps
        context.coordinator.zapUp.isEnabled = zap != nil || episodeSteps[true] != nil
        context.coordinator.zapDown.isEnabled = zap != nil || episodeSteps[false] != nil
        // Offered with the up and down clicks: a live channel playing, with others to switch to.
        let opensList = zap != nil && channels != nil && (UserDefaults.standard.object(forKey: LiveChannelZap.selectKey) as? Bool ?? true)
        if opensList, let channels {
            context.coordinator.showList = { [weak controller] in
                if let controller { Self.presentChannels(channels, from: controller) }
            }
        } else {
            context.coordinator.showList = nil
        }
        context.coordinator.list.isEnabled = opensList
        // The episodes, the chapters and the comment list are tabs in the info panel (swipe down), beside the video's own info.
        // Only whether there are comments decides the tabs: a live room's chat adds a comment at a time, and rebuilding
        // every tab for each one reset the panel and lost its focus (#4350). New comments refresh the kept Danmaku tab below.
        // Nor does the comments' timing (`revision` ends with it): each press of the Find Danmaku tab's timing buttons
        // rebuilt the tabs and put the remote back on the first one.
        let track = revision.split(separator: ":").first ?? ""
        let danmakuListed = "\(revision):\(comments.count)"
        let listed = "\(track):\(!comments.isEmpty):\(chapters.map(\.start)):\(episodes?.key ?? ""):\(channels?.key ?? ""):\(findDanmaku != nil && !live):\(sendsDanmaku)"
        if context.coordinator.listed != listed {
            context.coordinator.listed = listed
            context.coordinator.danmakuList = nil
            var tabs: [UIViewController] = []
            if let channels {
                let panel = UIHostingController(rootView: channels.panel())
                panel.title = L10n.text("Channel List")
                panel.sizingOptions = .preferredContentSize
                panel.safeAreaRegions = []
                tabs.append(panel)
            }
            if let episodes {
                let panel = UIHostingController(rootView: episodes.panel())
                panel.title = L10n.text("Episodes")
                // As tall as its content (one row of tiles, with or without the lines beside the title): a set height left
                // a band of empty panel under them.
                panel.sizingOptions = .preferredContentSize
                // No safe-area inset of its own: on an Apple TV the TV's inset pushed the strip down, leaving a gap
                // under the tabs and cutting off the episode titles at its foot.
                panel.safeAreaRegions = []
                tabs.append(panel)
            }
            // Chapters that are AVKit's own markers (PlaybackSession.mark) already have AVKit's Chapters tab; a second
            // one of ours listed them twice.
            if !chapters.isEmpty, player.currentItem?.navigationMarkerGroups.isEmpty ?? true {
                let list = UIHostingController(rootView: PlayerChaptersView(player: player, chapters: chapters))
                list.title = L10n.text("Chapters")
                list.preferredContentSize = CGSize(width: 0, height: 330)
                tabs.append(list)
            }
            if !comments.isEmpty {
                // Capped in the view as well: AVKit can size a tab by its content, and a scroll view's content is all of its
                // rows, so the panel ran thousands of points past the top of the screen, its tabs and the focused row out of
                // sight, and the remote seemed to do nothing (#1836).
                let list = UIHostingController(rootView: AnyView(DanmakuListView(player: player, comments: comments, viewers: viewers).frame(maxHeight: 480)))
                list.title = L10n.text("Danmaku")
                list.preferredContentSize = CGSize(width: 0, height: 480)
                tabs.append(list)
                context.coordinator.danmakuList = list; context.coordinator.danmakuListed = danmakuListed
            }
            if let findDanmaku, !live {
                // Finding danmaku by hand used to open as a fullscreen modal over the player, which covered the video and,
                // on the way back, reloaded the source (#2819, #3243). As a tab in the info panel it sits beside the video
                // instead, and playback is never interrupted; the remote's back press leaves the panel.
                let finder = UIHostingController(rootView: findDanmaku())
                finder.title = L10n.text("Find Danmaku")
                // A strip like the Episodes tab's, sized the same way.
                finder.sizingOptions = .preferredContentSize
                finder.safeAreaRegions = []
                tabs.append(finder)
            }
            if sendsDanmaku, let viewers, !live {
                let composer = UIHostingController(rootView: DanmakuComposer(model: viewers, position: position))
                composer.title = L10n.text("Send Danmaku")
                composer.sizingOptions = .preferredContentSize
                composer.safeAreaRegions = []
                tabs.append(composer)
            }
            controller.customInfoViewControllers = tabs
        } else if let list = context.coordinator.danmakuList, context.coordinator.danmakuListed != danmakuListed {
            // Same tabs, more comments or other times: a new root view of the same type keeps the list's state and focus.
            list.rootView = AnyView(DanmakuListView(player: player, comments: comments, viewers: viewers).frame(maxHeight: 480))
            context.coordinator.danmakuListed = danmakuListed
        }
        let binding = $showsDanmaku
        // AVKit's bar takes about ten buttons in all, its own Subtitles and Audio ones among them, and a ninth custom
        // item pushed those two off the bar, where a remote couldn't reach them at all (#5026, #5037). The controls a
        // viewer reaches while watching stay on the bar; these wait behind More, at its end.
        var items: [UIMenuElement] = []
        var more: [UIMenuElement] = []
        // First on a live channel's bar, for a remote whose Select is left to the bar or a channel that is a replay.
        if let channels {
            items.append(UIAction(title: L10n.text("Channel List"), image: PlayerIcon.uiImage("list.bullet.rectangle")) { [weak controller] _ in
                if let controller { Self.presentChannels(channels, from: controller) }
            })
        }
        if let replaySeekSession {
            items.append(UIAction(title: L10n.text("Playback Position"), image: PlayerIcon.uiImage("slider.horizontal.3")) { [weak controller] _ in
                guard let controller, let duration = replaySeekSession.replayProgressDuration else { return }
                let picker = TVReplaySeekView(duration: duration, position: min(replaySeekSession.replayElapsed, duration),
                                              seek: replaySeekSession.seekReplay, close: { [weak controller] in controller?.dismiss(animated: true) })
                let host = UIHostingController(rootView: picker)
                host.modalPresentationStyle = .overFullScreen
                host.view.backgroundColor = .clear
                controller.present(host, animated: true)
            })
        }
        if !comments.isEmpty {
            let area = danmakuArea
            let areas = DanmakuArea.allCases.map { option in
                UIAction(title: option.title, state: area.wrappedValue == option ? .on : .off) { _ in area.wrappedValue = option }
            }
            // Size, opacity and speed too: on a TV this menu is all a remote reaches while watching (#789).
            let fontSize = $danmakuFontSize, opacity = $danmakuOpacity, speed = $danmakuSpeed
            let sizes = DanmakuStyle.fontSizes(including: danmakuFontSize).map { option in
                UIAction(title: DanmakuStyle.sizeTitle(option), state: abs(option - danmakuFontSize) < 0.001 ? .on : .off) { _ in fontSize.wrappedValue = option }
            }
            let opacities = DanmakuStyle.opacities(including: danmakuOpacity).map { option in
                UIAction(title: DanmakuStyle.percent(option), state: abs(option - danmakuOpacity) < 0.001 ? .on : .off) { _ in opacity.wrappedValue = option }
            }
            let current = DanmakuStyle.clampedSpeed(danmakuSpeed)
            let speeds = DanmakuStyle.speeds(including: danmakuSpeed).map { option in
                UIAction(title: DanmakuStyle.speedTitle(option), state: abs(option - current) < 0.001 ? .on : .off) { _ in speed.wrappedValue = option }
            }
            let spacing = $danmakuSpacing, density = $danmakuDensity, currentSpacing = DanmakuStyle.lineSpacing(danmakuSpacing)
            let spacings = DanmakuStyle.spacings.map { option in
                UIAction(title: DanmakuStyle.spacingTitle(option), state: option == currentSpacing ? .on : .off) { _ in spacing.wrappedValue = option }
            }
            let densities = DanmakuDensity.allCases.map { option in
                UIAction(title: option.title, state: option == danmakuDensity ? .on : .off) { _ in density.wrappedValue = option }
            }
            more.append(UIMenu(title: L10n.text("Danmaku"), image: PlayerIcon.uiImage(DanmakuPreference.symbol), children: [
                UIAction(title: L10n.text("Show Danmaku"), state: showsDanmaku ? .on : .off) { _ in binding.wrappedValue.toggle() },
                UIMenu(title: L10n.text("Danmaku Area"), image: MenuIcon.uiImage("rectangle.tophalf.inset.filled"), children: areas),
                UIMenu(title: L10n.text("Text Size"), image: MenuIcon.uiImage("textformat.size"), children: sizes),
                UIMenu(title: L10n.text("Opacity"), image: MenuIcon.uiImage("circle.lefthalf.filled"), children: opacities),
                UIMenu(title: L10n.text("Scroll Speed"), image: MenuIcon.uiImage("speedometer"), children: speeds),
                UIMenu(title: L10n.text("Line Spacing"), image: MenuIcon.uiImage("arrow.up.and.down"), children: spacings),
                UIMenu(title: L10n.text("Density"), image: MenuIcon.uiImage("line.3.horizontal.decrease"), children: densities),
            ]))
        }
        // The source's qualities first, then the stream's own levels below them in the same menu.
        let chooseSource = chooseSourceQuality, playingSource = sourceQuality
        let sourceOptions: [UIMenuElement] = sourceQualities.count > 1 ? sourceQualities.map { name in
            UIAction(title: name, state: name == playingSource ? .on : .off) { _ in if name != playingSource { chooseSource(name) } }
        } : []
        var streamOptions: [UIMenuElement] = []
        var current = qualities.first { $0.id == quality }?.label ?? L10n.text("Auto")
        if qualities.count > 1 {
            let choose = choose
            streamOptions = [UIAction(title: L10n.text("Auto"), state: quality == nil ? .on : .off) { _ in choose(nil) }]
                + qualities.map { option in UIAction(title: option.label, state: quality == option.id ? .on : .off) { _ in choose(option.id) } }
        }
        if !sourceOptions.isEmpty || !streamOptions.isEmpty {
            var options = sourceOptions.isEmpty ? streamOptions : sourceOptions
            if !sourceOptions.isEmpty {
                current = playingSource ?? current
                if !streamOptions.isEmpty { options.append(UIMenu(title: "", options: .displayInline, children: streamOptions)) }
            }
            items.append(UIMenu(title: L10n.text("Quality") + " · " + current, image: PlayerIcon.uiImage("sparkles.tv"), children: options))
        }
        // The tracks with their format and channels ("English · TrueHD 7.1"): AVKit's own Audio button names them by
        // language alone, so two English tracks look the same there.
        var audioMenu: UIMenu?
        if mpvAudio.count > 1 {
            let chooseMPVAudio = chooseMPVAudio, names = MPVTrack.names(mpvAudio)
            let options = mpvAudio.indices.map { index in
                UIAction(title: names[index], state: mpvAudio[index].selected ? .on : .off) { [id = mpvAudio[index].id] _ in chooseMPVAudio(id) }
            }
            let title = mpvAudio.firstIndex(where: \.selected).map { L10n.text("Audio") + " · " + names[$0] } ?? L10n.text("Audio")
            audioMenu = UIMenu(title: title, image: PlayerIcon.uiImage("speaker.wave.2"), children: options)
        }
        if audio.count <= 1, let audioTracks, audioTracks.options.count > 1 {
            let chooseAudioTrack = chooseAudioTrack
            let selected = selectedAudioTrack
            let options = audioTracks.options.map { option in
                UIAction(title: audioTracks.name(option), state: option == selected ? .on : .off) { _ in
                    chooseAudioTrack(option, audioTracks.group)
                }
            }
            let title = selected.map { L10n.text("Audio") + " · " + audioTracks.name($0) } ?? L10n.text("Audio")
            audioMenu = UIMenu(title: title, image: PlayerIcon.uiImage("speaker.wave.2"), children: options)
        }
        if audio.count > 1 {
            let chooseAudio = chooseAudio
            let options = audio.map { option in UIAction(title: option.label, state: option.id == audioChoice ? .on : .off) { _ in chooseAudio(option.id) } }
            let current = audio.first { $0.id == audioChoice }.map { L10n.text("Audio") + " · " + $0.label } ?? L10n.text("Audio")
            audioMenu = UIMenu(title: current, image: PlayerIcon.uiImage("speaker.wave.2"), children: options)
        }
        // Leave native controls available until we have the item's tracks, and on live AVKit streams.
        let files = live ? nil : external
        #if os(tvOS)
        let languages: [String]? = files != nil && subtitleTracks?.options.isEmpty == false ? [] : nil
        if controller.allowedSubtitleOptionLanguages != languages { controller.allowedSubtitleOptionLanguages = languages }
        #endif
        let subtitlesMenu = subtitlesMenu(files, presenter: controller)
        if let subtitlesMenu { items.append(subtitlesMenu) }
        // The look of the subtitles, changed on the playing video (#3734, #3560). This used to open Settings' editor over
        // the player: a full-screen page takes the player off screen, which stopped the video and loaded it again.
        #if os(tvOS)
        _ = (subtitleStyleData, secondarySubtitleStyleData)
        more.append(TVSubtitleStyleMenu.make(secondary: secondarySubtitleTrack != nil || external?.secondarySelected != nil))
        #endif
        let skipSource = skipSource
        let skips = skip.map { [UIAction(title: $0.title, image: PlayerIcon.uiImage("forward.fill")) { _ in skipSource() }] } ?? []
        if controller.contextualActions.map(\.title) != skips.map(\.title) { controller.contextualActions = skips }
        if let skipping, !live { more.append(SkipTimesMenu.make(skipping, set: setSkipping, mark: markSkip,
                                                                                 online: onlineSkips, setOnline: setOnlineSkips)) }
        if !live {
            let setSpeed = setSpeed, speed = speed
            // Apple TV's menu has never offered 0.25×: keep it from 0.5× up.
            let options = PlaybackSpeed.menuSpeeds().filter { $0 >= 0.5 }.map { rate in UIAction(title: Self.speedLabel(rate), state: rate == speed ? .on : .off) { _ in setSpeed(rate) } }
            // The speed it plays at: 2× when 3× is chosen for a video that can't play faster (`speedLimit`).
            let playing = PlaybackSpeed.playable(speed, limit: speedLimit)
            items.append(UIMenu(title: L10n.text("Playback Speed") + " · " + Self.speedLabel(playing), image: PlayerIcon.uiImage("gauge.with.dots.needle.67percent"), children: options))
        }
        if lines.count > 1 {
            let choose = chooseLine, line = line
            more.append(UIMenu(title: L10n.text("Lines"), image: MenuIcon.uiImage("point.3.connected.trianglepath.dotted"),
                                children: lines.enumerated().map { index, title in
                                    UIAction(title: title, state: index == line ? .on : .off) { _ in choose(index) }
                                }))
        }
        if let previous {
            items.insert(UIAction(title: previous.channel ? L10n.text("Previous Channel") : L10n.text("Previous Episode"), subtitle: previous.name, image: PlayerIcon.uiImage("backward.end.fill"),
                                  attributes: previous.busy ? [.disabled] : []) { _ in previous.play() }, at: 0)
        }
        if let next {
            items.insert(UIAction(title: next.channel ? L10n.text("Next Channel") : L10n.text("Next Episode"), subtitle: next.name, image: PlayerIcon.uiImage("forward.end.fill"),
                                  attributes: next.busy ? [.disabled] : []) { _ in next.play() }, at: previous == nil ? 0 : 1)
        }
        if let episodes {
            // 选集 from the transport bar: line › episode, or the episodes alone when there is one line.
            let select = episodes.select
            func actions(_ list: [Episode]) -> [UIMenuElement] {
                list.map { episode in
                    UIAction(title: EpisodeLabels.displayLabel(episodes.labels[episode.id] ?? EpisodeRow.title(episode.name)),
                             attributes: episodes.busy ? [.disabled] : [],
                             state: episode.id == episodes.current ? .on : .off) { _ in
                        if episode.id != episodes.current { select(episode) }
                    }
                }
            }
            let children: [UIMenuElement] = episodes.lines.count == 1 ? actions(episodes.lines[0].episodes)
                : episodes.lines.map { line in
                    let playing = line.episodes.contains { $0.id == episodes.current }
                    return UIMenu(title: line.flag.isEmpty ? L10n.text("Play") : line.flag, subtitle: "\(line.episodes.count)",
                                  image: playing ? MenuIcon.uiImage("speaker.wave.2.fill") : nil, children: actions(line.episodes))
                }
            let at = (previous == nil ? 0 : 1) + (next == nil ? 0 : 1)
            items.insert(UIMenu(title: L10n.text("Episodes"), image: PlayerIcon.uiImage("rectangle.stack"), children: children), at: at)
        }
        do {
            let upscale = upscale, smooth = smooth, fills = fills, aspect = aspect
            let ratios = PictureAspect.allCases.map { choice in
                UIAction(title: choice.title, state: aspect.wrappedValue == choice ? .on : .off) { _ in aspect.wrappedValue = choice }
            }
            var options: [UIMenuElement] = [
                UIAction(title: L10n.text("Fill Screen"), image: MenuIcon.uiImage("arrow.up.left.and.arrow.down.right"),
                         state: fills.wrappedValue ? .on : .off) { _ in fills.wrappedValue.toggle() },
                UIMenu(title: L10n.text("Picture Aspect Ratio"), image: MenuIcon.uiImage("aspectratio"), options: .singleSelection, children: ratios),
            ]
            if VideoEnhancement.canUpscale {
                options.append(PlayerUpscaling.menuElement(upscale))
            }
            if VideoEnhancement.canSmooth {
                options.append(UIAction(title: L10n.text("Smooth Motion (60 fps)"), state: smooth.wrappedValue ? .on : .off) { _ in smooth.wrappedValue.toggle() })
            }
            if VideoEnhancement.canConvertHDR {
                // Off or a strength (#3882), made as the menu opens so it shows the latest choice.
                options.append(UIDeferredMenuElement.uncached { $0([PlayerHDR.menuElement()]) })
            }
            let enhances = VideoEnhancement.offered
            items.append(UIMenu(title: L10n.text("Picture"), image: PlayerIcon.uiImage(enhances ? "wand.and.sparkles" : "aspectratio"), children: options))
        }
        // Subtitles and sound earlier or later, kept for the show (#6030, #6819, #6620): first under More, where the
        // subtitle files' Delay steps used to be a menu further in. The panel sits over the top of the playing picture.
        if let syncSession, syncOffered, !live {
            more.insert(UIAction(title: L10n.text("Subtitle & Sound Sync"), image: MenuIcon.uiImage("arrow.left.and.right")) { [weak controller] _ in
                if let controller { Self.presentSync(syncSession, from: controller) }
            }, at: 0)
        }
        if let syncSession, !live {
            let isLooping = looping
            more.append(UIAction(title: L10n.text("Loop Playback"), image: MenuIcon.uiImage("repeat.1"),
                                 state: isLooping ? .on : .off) { _ in syncSession.looping.toggle() })
        }
        more.append(SleepTimer.shared.uiMenu(item: .episode, offersEnd: !live))
        if !live {
            let chooseEngine = chooseEngine, engine = PlayerEngine.chosen
            more.append(UIMenu(title: L10n.text("Player Engine") + " · " + engine.title, image: MenuIcon.uiImage("cpu"),
                               children: PlayerEngine.offered.map { option in
                UIAction(title: option.title, state: option == engine ? .on : .off) { _ in chooseEngine(option) }
            }))
        }
        let info = info
        more.append(UIAction(title: L10n.text("Show Video Info"), image: MenuIcon.uiImage("info.circle"),
                             state: info.wrappedValue ? .on : .off) { _ in info.wrappedValue.toggle() })
        let speedOn = UserDefaults.standard.bool(forKey: NetworkSpeedReadout.key)
        more.append(UIAction(title: L10n.text("Show Network Speed"), image: MenuIcon.uiImage("speedometer"),
                             state: speedOn ? .on : .off) { _ in UserDefaults.standard.set(!speedOn, forKey: NetworkSpeedReadout.key) })
        // Our Audio goes on the bar, after subtitles, while the bar has room for it and More: behind More nobody
        // found the track details, only AVKit's language-only list. On a full bar it leads More.
        if let audioMenu {
            if items.count + 2 <= 8 {
                let after = subtitlesMenu.flatMap { menu in items.firstIndex { $0 === menu } }
                items.insert(audioMenu, at: after.map { $0 + 1 } ?? items.count)
            } else {
                more.insert(audioMenu, at: 0)
            }
        }
        // Watch Together: a word to the others without leaving the picture.
        if let room = WatchTogether.transportMenu() {
            if items.count + 2 <= 8 { items.append(room) } else { more.insert(room, at: 0) }
        }
        // One button for all of them: the bar keeps at most eight of its own, so AVKit's Subtitles and Audio stay on it.
        if !more.isEmpty {
            items.append(UIMenu(title: L10n.text("More"), image: PlayerIcon.uiImage("ellipsis.circle"), children: more))
        }
        controller.transportBarCustomMenuItems = items
    }
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        controller.view.removeGestureRecognizer(coordinator.remote)
        coordinator.readyObservation = nil
        coordinator.aspectObservation = nil
        coordinator.aspectSurface.playerLayer.player = nil
        coordinator.criteria?.reset()
        DisplayCriteria.playerClosed()
        #if os(tvOS)
        if TVFloatingPlayback.shared.holdsController(controller) {
            if let host = coordinator.host {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
                coordinator.host = nil
            }
            coordinator.aspectSurface.removeFromSuperview()
            coordinator.mpvView?.removeFromSuperview()
            coordinator.mpvView = nil
            controller.view.removeGestureRecognizer(coordinator.back)
            coordinator.listed = ""
            coordinator.danmakuList = nil
            coordinator.danmakuListed = ""
        }
        #endif
    }

    private func subtitlesMenu(_ files: ExternalSubtitles?, presenter: AVPlayerViewController) -> UIMenu? {
        var primary: [UIMenuElement] = []
        let fileSelected = files?.selected != nil
        var current: String?
        if !mpvSubtitles.isEmpty {
            let choose = chooseMPVSubtitle, names = MPVTrack.names(mpvSubtitles)
            primary.append(UIAction(title: L10n.text("Off"), state: !fileSelected && mpvSubtitle == nil ? .on : .off) { _ in choose(nil) })
            for (track, name) in zip(mpvSubtitles, names) {
                let selected = !fileSelected && track.id == mpvSubtitle
                if selected { current = name }
                primary.append(UIAction(title: name, state: selected ? .on : .off) { [id = track.id] _ in choose(id) })
            }
        } else if let files, let tracks = subtitleTracks, !tracks.options.isEmpty, let choose = chooseSubtitle {
            let group = tracks.group
            if group.allowsEmptySelection {
                primary.append(UIAction(title: L10n.text("Off"), state: !fileSelected && selectedSubtitle == nil ? .on : .off) { _ in choose(nil, group) })
                primary.append(UIAction(title: L10n.text("Auto")) { [weak item = presenter.player?.currentItem] _ in
                    guard let item else { return }
                    files.viewerChoseNative()
                    item.selectMediaOptionAutomatically(in: group)
                })
            }
            for option in tracks.options {
                let selected = !fileSelected && option == selectedSubtitle
                let name = tracks.name(option)
                if selected { current = name }
                primary.append(UIAction(title: name, state: selected ? .on : .off) { _ in choose(option, group) })
            }
        } else if let files {
            primary.append(UIAction(title: L10n.text("Off"), state: fileSelected ? .off : .on) { _ in files.select(nil) })
        } else {
            return nil
        }
        let title = L10n.text("Subtitles") + (current.map { " · " + $0 } ?? "")
        let active = current != nil || fileSelected || files?.secondarySelected != nil || secondarySubtitleTrack != nil
        let image = PlayerIcon.uiImage(active ? "captions.bubble.fill" : "captions.bubble")
        guard let files else { return UIMenu(title: title, image: image, children: primary) }
        primary += Self.subtitleFileChoices(files, slot: .primary)
        var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: primary)]
        children += Self.subtitleFileActions(files, slot: .primary, presenter: presenter)
        children.append(Self.secondaryMenu(files, tracks: secondarySubtitleTracks, selected: secondarySubtitleTrack,
                                           choose: chooseSecondarySubtitleTrack, presenter: presenter))
        return UIMenu(title: title, image: image, children: children)
    }

    private static func secondaryMenu(_ external: ExternalSubtitles, tracks secondaryTracks: [SubtitleCues.SecondaryTrack],
                                      selected secondaryTrack: String?, choose chooseSecondary: @escaping @MainActor (String?) -> Void,
                                      presenter: UIViewController) -> UIMenu {
        var secondary: [UIMenuElement] = [UIAction(title: L10n.text("Off"), state: secondaryTrack == nil && external.secondarySelected == nil ? .on : .off) { _ in chooseSecondary(nil) }]
        secondary += secondaryTracks.map { track in
            UIAction(title: track.title, state: secondaryTrack == track.id ? .on : .off) { _ in chooseSecondary(track.id) }
        }
        secondary += subtitleFileChoices(external, slot: .secondary)
        var secondaryChildren: [UIMenuElement] = [UIMenu(options: .displayInline, children: secondary)]
        secondaryChildren += subtitleFileActions(external, slot: .secondary, hasEmbeddedSelection: secondaryTrack != nil, presenter: presenter)
        return UIMenu(title: L10n.text("Secondary Subtitles"), image: MenuIcon.uiImage("captions.bubble"), children: secondaryChildren)
    }

    private static func subtitleFileChoices(_ external: ExternalSubtitles, slot: ExternalSubtitles.Slot) -> [UIMenuElement] {
        external.entries(in: slot).map { entry in
            switch entry.state {
            case .ready:
                return UIAction(title: entry.title, state: external.selected(in: slot) == entry.id ? .on : .off) { _ in external.select(entry.id, in: slot) }
            case .loading:
                return UIAction(title: L10n.text("%@ (loading)", entry.title), attributes: [.disabled]) { _ in }
            case .failed(let reason):
                return UIAction(title: L10n.text("%@: Try Again", entry.title), subtitle: reason, attributes: entry.canRetry ? [] : [.disabled]) { _ in external.retry(entry.id, in: slot) }
            }
        }
    }

    private static func subtitleFileActions(_ external: ExternalSubtitles, slot: ExternalSubtitles.Slot,
                                           hasEmbeddedSelection: Bool = false, presenter: UIViewController) -> [UIMenuElement] {
        var children: [UIMenuElement] = []
        if external.hasSources || external.onlineState != .idle { children.append(onlineMenu(external, slot: slot, presenter: presenter)) }
        children.append(UIAction(title: L10n.text("Add Subtitles from Address…"), image: MenuIcon.uiImage("link")) { [weak presenter] _ in
            if let presenter { askAddress(external, slot: slot, from: presenter) }
        })
        if external.document(in: slot) != nil || hasEmbeddedSelection {
            let timing = external.timing(in: slot)
            let shift = { (seconds: Double) in
                let current = external.timing(in: slot)
                external.setTiming(SubtitleTiming(delay: current.delay + seconds, scale: current.scale), in: slot)
            }
            var delay: [UIMenuElement] = [
                UIAction(title: String(format: "%+.1f s", -SubtitleTiming.step), attributes: timing.delay <= SubtitleTiming.delays.lowerBound ? [.disabled] : []) { _ in shift(-SubtitleTiming.step) },
                UIAction(title: String(format: "%+.1f s", SubtitleTiming.step), attributes: timing.delay >= SubtitleTiming.delays.upperBound ? [.disabled] : []) { _ in shift(SubtitleTiming.step) },
            ]
            if !timing.isIdentity { delay.append(UIAction(title: L10n.text("Reset")) { _ in external.setTiming(SubtitleTiming(), in: slot) }) }
            // The primary file's timing is in Subtitle & Sound Sync (More); the second line keeps its steps.
            if slot == .secondary {
                children.append(UIMenu(title: L10n.text("Subtitle Delay") + " · " + timing.title, image: MenuIcon.uiImage("clock.arrow.2.circlepath"), children: delay))
            }
            let rates = [UIAction(title: L10n.text("As Made"), state: timing.rate == nil ? .on : .off) { _ in external.setTiming(SubtitleTiming(delay: external.timing(in: slot).delay), in: slot) }]
                + SubtitleTiming.rates.map { rate in
                    UIAction(title: L10n.text("%@ fps", rate.title), state: timing.rate == rate ? .on : .off) { _ in
                        external.setTiming(SubtitleTiming(delay: external.timing(in: slot).delay, scale: rate.scale), in: slot)
                    }
                }
            children.append(UIMenu(title: L10n.text("Frame Rate"), image: MenuIcon.uiImage("film"), children: rates))
        }
        if let document = external.document(in: slot) {
            let encodings = SubtitleEncoding.allCases.map { encoding in
                UIAction(title: encoding.title, state: document.encoding == encoding ? .on : .off) { _ in external.read(as: encoding, in: slot) }
            }
            children.append(UIMenu(title: L10n.text("Text Encoding"), image: MenuIcon.uiImage("textformat"), children: encodings))
            if document.format.isStyled && !ASSRenderer.isAvailable {
                children.append(UIAction(title: L10n.text("ASS styling and effects show as plain text."), attributes: [.disabled]) { _ in })
            }
        }
        return children
    }

    /// Asks for a subtitle file's address (an SRT, WebVTT or ASS file, or a ZIP archive). The text field takes the
    /// remote's keyboard, dictation, or a nearby iPhone's keyboard, which the system offers by itself.
    private static func askAddress(_ external: ExternalSubtitles, slot: ExternalSubtitles.Slot = .primary, from controller: UIViewController) {
        let alert = UIAlertController(title: slot == .secondary ? L10n.text("Add Secondary Subtitles from Address") : L10n.text("Add Subtitles from Address"),
                                      message: L10n.text("An SRT, WebVTT or ASS file, or a ZIP archive of them, up to 8 MB."), preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "https://…"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.accessibilityIdentifier = "subtitles.address"
        }
        alert.addAction(UIAlertAction(title: L10n.text("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("Add"), style: .default) { [weak alert, weak controller] _ in
            external.add(address: alert?.textFields?.first?.text ?? "", to: slot)
            // An address that isn't one is said at once; a download that fails says why in the menu.
            guard let failure = external.importFailure, let controller else { return }
            external.importFailure = nil
            let notice = UIAlertController(title: L10n.text("Subtitles Not Added"), message: failure, preferredStyle: .alert)
            notice.addAction(UIAlertAction(title: L10n.text("OK"), style: .cancel))
            present(notice, over: controller)
        })
        present(alert, over: controller)
    }

    /// The title, season and episode the subtitle search asks for, to correct with the remote's keyboard, dictation or a
    /// nearby iPhone (#10136), as the search sheet's fields do on the other devices. The results come into the menu.
    private static func askSearchWords(_ external: ExternalSubtitles, from controller: UIViewController) {
        let hint = external.hint ?? SubtitleHint(title: "")
        let alert = UIAlertController(title: L10n.text("Edit Search Words"), message: nil, preferredStyle: .alert)
        let fields = [("Title", hint.title), ("Season", hint.season.map(String.init) ?? ""), ("Episode", hint.episode.map(String.init) ?? "")]
        for (index, item) in fields.enumerated() {
            alert.addTextField { field in
                field.placeholder = L10n.text(item.0)
                field.text = item.1
                field.autocorrectionType = .no
                if index > 0 { field.keyboardType = .numberPad }
                field.accessibilityIdentifier = "subtitles.words.\(index)"
            }
        }
        alert.addAction(UIAlertAction(title: L10n.text("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("Search"), style: .default) { [weak alert] _ in
            let words = (alert?.textFields ?? []).map { $0.text ?? "" }
            guard words.count == 3, let edited = hint.edited(title: words[0], season: words[1], episode: words[2]) else { return }
            external.search(edited)
        })
        present(alert, over: controller)
    }

    /// Presents `alert` over the player once nothing else is on top of it. A transport-bar menu is still presented
    /// while the action chosen in it runs (and an alert while its button's handler runs), and UIKit refuses a second
    /// presentation then ("already presenting"), so this waits for it to go, up to three seconds.
    private static func present(_ alert: UIViewController, over controller: UIViewController, tries: Int = 12) {
        var top = controller.view.window?.rootViewController ?? controller
        while let next = top.presentedViewController { top = next }
        if controller.view.isDescendant(of: top.view) || tries == 0 {
            top.present(alert, animated: true)
            return
        }
        Task { @MainActor [weak controller] in
            try? await Task.sleep(for: .milliseconds(250))
            if let controller { present(alert, over: controller, tries: tries - 1) }
        }
    }

    /// Subtitle sources (#576 M2): Search Online, then the results best first as they come in. The search uses the
    /// video's names as the catalog gives them, or the words typed in Edit Search Words (#10136).
    private static func onlineMenu(_ external: ExternalSubtitles, slot: ExternalSubtitles.Slot = .primary, presenter: UIViewController) -> UIMenu {
        var items: [UIMenuElement] = []
        let edit = UIAction(title: L10n.text("Edit Search Words…"), subtitle: external.hint?.title, image: MenuIcon.uiImage("pencil")) { [weak presenter] _ in
            if let presenter { askSearchWords(external, from: presenter) }
        }
        switch external.onlineState {
        case .idle:
            items.append(UIAction(title: L10n.text("Search Online"), image: MenuIcon.uiImage("magnifyingglass")) { _ in external.search() })
            items.append(edit)
        case .noSources:
            items.append(UIAction(title: L10n.text("No subtitle sources are on."), subtitle: L10n.text("Settings › Subtitle Sources"), attributes: [.disabled]) { _ in })
        case .searching, .done:
            // In the viewer's Subtitle Languages, in their order; the rest behind Show All Languages (#6262).
            let arranged = external.arrangedOnline
            let listed = external.showsAllLanguages ? Array(arranged.shown.prefix(12)) + arranged.hidden.prefix(12) : Array(arranged.shown.prefix(12))
            for candidate in listed {
                let subtitle = ([candidate.detail] + candidate.tags).joined(separator: " · ")
                items.append(UIAction(title: candidate.title, subtitle: subtitle, state: external.selected(in: slot) == candidate.id ? .on : .off) { _ in external.download(candidate, to: slot) })
            }
            if !arranged.hidden.isEmpty, !external.showsAllLanguages {
                items.append(UIAction(title: L10n.text("Show All Languages (%@)", String(arranged.hidden.count)), image: MenuIcon.uiImage("globe")) { _ in
                    external.showAllLanguages()
                })
            }
            if external.onlineState == .searching {
                items.append(UIAction(title: L10n.text("Searching…"), attributes: [.disabled]) { _ in })
            } else {
                if external.online.candidates.isEmpty { items.append(UIAction(title: L10n.text("No subtitles found."), attributes: [.disabled]) { _ in }) }
                for source in external.sourceNames {
                    if case .failed(let error)? = external.online.statuses[source.id] {
                        items.append(UIAction(title: source.name, subtitle: error.localizedDescription, attributes: [.disabled]) { _ in })
                    }
                }
                items.append(UIAction(title: L10n.text("Search Again"), image: MenuIcon.uiImage("arrow.clockwise")) { _ in external.search() })
                items.append(edit)
            }
        }
        return UIMenu(title: L10n.text("Online"), options: .displayInline, children: items)
    }
    private var overlay: AnyView {
        let picture = presentation
        return AnyView(ZStack {
            if let enhancer {
                EnhancedVideoSurface(enhancer: enhancer, fills: picture.gravity == .resizeAspectFill,
                                     stretches: picture.gravity == .resize, bleeds: false)
                    .pictureFrame(picture)
                    .clipped()
            }
            if showsDanmaku && !comments.isEmpty { DanmakuOverlay(player: player, comments: comments, opacity: opacity, revision: revision).ignoresSafeArea() }
            if let subtitles { SubtitleOverlay(cues: subtitles, fills: picture.fill == .fill, aspectRatio: picture.aspect.ratio) }
            if let titleRow { titleRow }
            PlaybackWaitLayer(waiting: waiting) { $0.view } stall: { $0.view }
        }
        // In with a fade; out at once, so the first frame replaces the wait with no pause or crossfade.
        .animation(waiting == nil ? nil : .easeInOut(duration: 0.7), value: waiting == nil))
    }
}

/// Presents a fixed-ratio picture below AVKit's controls using the same player and current item.
private final class TVAspectSurface: UIView {
    let playerLayer = AVPlayerLayer()
    private var presentation = PicturePresentation()

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        playerLayer.videoGravity = .resize
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(presentation: PicturePresentation, player: AVPlayer?) {
        if playerLayer.player !== player {
            backgroundColor = .clear
            playerLayer.player = player
        }
        if self.presentation != presentation {
            self.presentation = presentation
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = presentation.frame(in: bounds)
        CATransaction.commit()
    }
}
#endif

#if os(macOS)
/// The size a new playback window takes for its first picture, like IINA's window-size choices. Keep Last Size (the
/// default) is the window's remembered size, given the picture's shape; the next episode and Fill Window turned off keep
/// the size the viewer has whatever this says.
enum MacPlayerWindowSize: String, CaseIterable, Sendable {
    case keep
    case fitScreen
    case half
    case threeQuarters
    case one
    case oneAndQuarter
    case oneAndHalf
    case double
    case triple

    static let key = "macPlayerWindowSize"

    var title: String {
        switch self {
        case .keep: L10n.text("Keep Last Size")
        case .fitScreen: L10n.text("Fit Screen")
        case .half: "0.5×"
        case .threeQuarters: "0.75×"
        case .one: "1×"
        case .oneAndQuarter: "1.25×"
        case .oneAndHalf: "1.5×"
        case .double: "2×"
        case .triple: "3×"
        }
    }

    /// A multiple of the video's pixel size; nil for Keep Last Size and Fit Screen.
    var scale: CGFloat? {
        switch self {
        case .keep, .fitScreen: nil
        case .half: 0.5
        case .threeQuarters: 0.75
        case .one: 1
        case .oneAndQuarter: 1.25
        case .oneAndHalf: 1.5
        case .double: 2
        case .triple: 3
        }
    }
}

/// A real document-style window: playback remains independent of library navigation.
@MainActor final class PlayerWindowController: NSObject, NSWindowDelegate {
    /// One for the app: the player window outlives the library window that opened it.
    static let shared = PlayerWindowController()
    private var window: PlaybackWindow?
    private let session = PlaybackSession()
    private var statusItem: MacPlaybackStatusItem?
    // PiP hides the view without closing the playback window. Keep its remote alive until close.
    private let remote = MacNowPlaying()
    /// Owned here so hiding the window for Picture in Picture never stops it (#2533, #2318, #1847).
    private let pip = DesktopPictureInPicture()
    private var pipWindow = MacPiPWindowState()
    private var onClose: (() -> Void)?
    private weak var store: Store?
    /// The channel the window was given last, so the store setting the same one again doesn't start it over.
    private var presented: Channel?

    /// Opens, changes and closes the window as `store.playing` changes, for as long as the app runs. The library
    /// window did this, so once it was closed while a video played, the episode the queue moved on to never reached
    /// the player window: its Next and episode list did nothing, and auto-play stopped an episode later (#2107).
    func follow(_ store: Store) {
        guard self.store !== store else { return }
        self.store = store
        statusItem = MacPlaybackStatusItem(store: store, video: session)
        track()
    }

    private func track() {
        guard let store else { return }
        let channel = withObservationTracking { store.playing } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
        guard channel != presented else { return }
        if let channel { present(channel, store: store) { [weak store] in store?.playing = nil } } else { close() }
    }

    private func present(_ channel: Channel, store: Store, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let previous = presented
        presented = channel
        let target: PlaybackWindow
        if let window { target = window }
        else {
            target = PlaybackWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
            target.isReleasedWhenClosed = false
            target.delegate = self
            target.contentMinSize = NSSize(width: 480, height: 320)
            target.collectionBehavior = [.fullScreenPrimary]
            target.backgroundColor = .black
            target.titlebarAppearsTransparent = true
            // No separator line under the title bar: in full screen it read as a black strip across the top (#8309).
            target.titlebarSeparatorStyle = .none
            target.titleVisibility = .hidden
            target.isMovableByWindowBackground = true
            target.center()
            target.setFrameAutosaveName("PlaybackWindow")
            target.session = session
            // A new window: its first picture takes the Default Window Size; later ones keep what the viewer has.
            target.sizesFirstPicture = true
            // A cloud drive or local file opens in full screen (#5656); other playback opens as a window, as before.
            target.startsFullScreen = channel.historyContext?.sourceKey == CloudFiles.sourceKey
            window = target
            wirePiP()
        }
        target.title = channel.name
        target.seekHUD.hide()
        session.onRelativeSeek = { [weak target] start, end, duration in
            guard let target, target.isVisible else { return }
            target.seekHUD.show(from: start, to: end, duration: duration)
        }
        // The next episode updates the view in place: a new one would rebuild the player view, a flash between episodes.
        let root = DesktopPlaybackRoot(channel: channel, session: session, pip: pip, window: target, store: store, remote: remote)
        if let host = target.contentView as? DesktopHostingView<DesktopPlaybackRoot> { host.rootView = root }
        else { target.contentView = DesktopHostingView(rootView: root) }
        startCatalogPlayback(session, channel: channel, store: store)
        remote.step = { [weak store, session] back in
            store?.step(back: back, from: channel, session: session)
        }
        remote.start(session, title: channel.name)
        let continuing = isContinuing(channel, after: previous, store: store)
        switch pipWindow.willPresent(continuing: continuing) {
        case .restoreWindow:
            target.makeKeyAndOrderFront(nil)
        case .stopPiPAndShowWindow:
            pip.stop()
            target.makeKeyAndOrderFront(nil)
        case .none, .hideWindow, .exitFullScreenThenHide, .closeWindow:
            break
        }
    }

    /// True when `channel` continues the current playback (the next episode of the same series, or the next file in
    /// the same Cloud Files folder) so Picture in Picture plays on without popping the large window back up (#1847).
    private func isContinuing(_ channel: Channel, after previous: Channel?, store: Store) -> Bool {
        guard let previous else { return false }
        if let scope = channel.skipScope, scope == previous.skipScope { return true }
        if let files = store.filesFolder?.files,
           files.contains(where: { $0.id == channel.id }),
           files.contains(where: { $0.id == previous.id }) { return true }
        return false
    }

    private func wirePiP() {
        pip.subtitles = session.subtitles
        pip.enhancer = session.enhancer
        pip.onDidStart = { [weak self] in
            guard let self, let window = self.window, self.session.error == nil else { return }
            switch self.pipWindow.didStart(windowIsFullScreen: window.styleMask.contains(.fullScreen)) {
            case .hideWindow:
                window.orderOut(nil)
            case .exitFullScreenThenHide:
                window.toggleFullScreen(nil)
            case .none, .restoreWindow, .closeWindow, .stopPiPAndShowWindow:
                break
            }
        }
        pip.onRestore = { [weak self] in
            guard let self else { return }
            if self.pipWindow.willRestore() == .restoreWindow {
                self.window?.applyPictureAspectAfterFullScreen()
                self.window?.makeKeyAndOrderFront(nil)
            }
        }
        pip.onDidStop = { [weak self] in
            guard let self else { return }
            if self.pipWindow.didStop() == .closeWindow {
                self.close()
            }
        }
    }

    private func close() { window?.close() }

    /// Open Player in the menu bar: the window in front, out of the Dock and Picture in Picture.
    func bringForward() {
        guard let window else { return }
        if pipWindow.willPresent(continuing: false) == .stopPiPAndShowWindow { pip.stop() }
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        (sender as? PlaybackWindow)?.resized(to: frameSize) ?? frameSize
    }

    func windowWillStartLiveResize(_ notification: Notification) { window?.startsDrag() }

    /// Full screen is the picture alone: the menu bar and the title bar slide away until the pointer
    /// reaches the top, instead of leaving a black strip across it (#8309).
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        var options = proposedOptions
        options.remove(.hideMenuBar)
        if options.contains(.hideDock) { options.remove(.autoHideDock) }
        else { options.insert(.autoHideDock) }
        return options.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if pipWindow.didExitFullScreen() == .hideWindow { window?.orderOut(nil) }
        else { window?.applyPictureAspectAfterFullScreen() }
    }

    func windowWillClose(_ notification: Notification) {
        presented = nil
        remote.stop()
        pipWindow.windowClosed()
        pip.reset()
        session.stop()
        window?.volumeHUD.hide()
        window?.seekHUD.hide()
        session.onRelativeSeek = nil
        window?.contentView = nil
        window = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor final class PlaybackWindow: NSWindow {
    weak var session: PlaybackSession?
    let volumeHUD = DesktopVolumeHUD()
    let seekHUD = DesktopSeekHUD()

    private var scroll = ScrollAxisLock()
    /// The second click of a double-click went to full screen: its mouse-up is not passed on either.
    private var takesMouseUp = false
    /// A single click on the picture toggles playback. The first click of a double-click does too, so the second click
    /// undoes it before the full-screen toggle: a double-click leaves playback as it found it.
    private var clickToggled = false
    private var clickReset: Task<Void, Never>?
    /// The click brought the window forward (from another app or window): it only does that, as in IINA.
    private var clickActivates = false
    /// Whether the current press began on the bare picture, so a mouse-up that drifts off a control never toggles playback.
    private var clickOnPicture = false
    /// When a finger was last on the window.
    private var touchAt: ContinuousClock.Instant?
    func touched() { touchAt = .now }
    var touchedLately: Bool { touchAt.map { $0.duration(to: .now) < .milliseconds(600) } ?? false }
    /// When the window last became key; the click that made it key can arrive a moment later.
    private var keyAt = ContinuousClock.now

    override func becomeKey() {
        keyAt = .now
        super.becomeKey()
    }

    /// The wheel over the picture sets the volume, as in other players; AVKit's own handling scrubbed the video.
    /// A sideways swipe scrubs, as AVKit's controls did (#874). Over the episode list and other panels it still
    /// scrolls them.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyUp, event.keyCode == 124, arrow.isDown { arrowReleased(skips: true) }
        // A double-click on the picture goes full screen and back, as in QuickTime Player and IINA (#838). Only the second
        // click is taken, down and up. A single click on the picture plays or pauses instead of toggling AVKit's controls.
        if event.type == .leftMouseUp, takesMouseUp { takesMouseUp = false; return }
        // The click macOS makes of a finger's tap, which shows the controls (`ChromeIdle`) and doesn't pause.
        if event.type == .leftMouseDown, touchedLately { clickOnPicture = false; super.sendEvent(event); return }
        if event.type == .leftMouseDown {
            pressedAt = convertPoint(toScreen: event.locationInWindow)
            clickActivates = event.clickCount == 1 && (!isKeyWindow || !NSApp.isActive || keyAt.duration(to: .now) < .milliseconds(300))
            let onPicture = contentView?.hitTest(event.locationInWindow).map(Self.isBarePicture) == true
            // Only the bare picture drags the window by its background: SwiftUI controls like SeekBar hit-test to
            // the hosting view and glass platters to NSGlassEffectView, whose mouseDownCanMoveWindow is true (#2558).
            isMovableByWindowBackground = onPicture
            let bare = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
                && onPicture && event.locationInWindow.y <= contentLayoutRect.maxY
            clickOnPicture = bare
            clickReset?.cancel(); clickReset = nil
            if !bare || event.clickCount > 2 { clickToggled = false }
            if event.clickCount >= 2, bare, clickToggled {
                // The first click of this pair paused or played; put it back before going full screen.
                session?.togglePlayback()
                clickToggled = false
            }
            takesMouseUp = event.clickCount == 2 && bare
            if takesMouseUp { toggleFullScreen(nil); return }
        }
        if event.type == .leftMouseUp, event.clickCount == 1, !clickActivates, clickOnPicture, let session,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           isPictureClick(at: event.locationInWindow), let pressedAt {
            let up = convertPoint(toScreen: event.locationInWindow)
            // A drag of the window ends in a mouse-up too; only a click in place plays or pauses.
            if hypot(up.x - pressedAt.x, up.y - pressedAt.y) < 4 {
                session.togglePlayback()
                clickToggled = true
                clickReset = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    self?.clickToggled = false
                }
                return
            }
        }
        if event.type == .scrollWheel, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let session, let hit = contentView?.hitTest(event.locationInWindow), Self.isPicture(hit),
           let axis = scroll.axis(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, starts: !event.phase.isDisjoint(with: [.began, .mayBegin]),
                       tracked: !event.phase.isEmpty || !event.momentumPhase.isEmpty) {
            if axis == .horizontal { swiped(event, session: session); return }
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.003 : 0.02)
            if delta != 0 {
                session.player.isMuted = false
                session.player.volume = min(1, max(0, session.player.volume + Float(event.isDirectionInvertedFromDevice ? -delta : delta)))
            }
            return
        }
        super.sendEvent(event)
    }

    /// Where a sideways swipe has taken the video so far; nil a moment after it stops.
    private var swipeTarget: Double?
    private var swipeEnd: Task<Void, Never>?

    /// A point of a trackpad's swipe is a quarter of a second, a notch of a wheel two and a half; fingers moving right go
    /// forward, as dragging the playhead right does and as the iPhone player does.
    private func swiped(_ event: NSEvent, session: PlaybackSession) {
        guard session.hasTimeline, !session.isBroadcast else { return }
        let duration = session.mpv?.duration ?? session.player.currentItem?.duration.seconds ?? 0
        guard duration.isFinite, duration > 0 else { return }
        let delta = Double(event.scrollingDeltaX) * (event.hasPreciseScrollingDeltas ? 0.25 : 2.5)
        let seconds = event.isDirectionInvertedFromDevice ? delta : -delta
        guard seconds != 0 else { return }
        let start = swipeTarget ?? session.currentSeconds
        let target = min(max(0, (start.isFinite ? start : 0) + seconds), duration)
        seekHUD.hide()
        swipeTarget = target
        session.seekPlayback(to: target, tolerance: 0.5)
        swipeEnd?.cancel()
        swipeEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.swipeTarget = nil }
        }
    }

    /// The right arrow: a tap skips ahead, held it plays at the hold speed until it is let go (`KeyHold`, #871).
    private var arrow = KeyHold()
    private var arrowWait: Task<Void, Never>?

    private func arrowPressed(repeated: Bool) {
        // A new press while one is still open: its key-up was lost, so the hold it may have started ends first.
        if !repeated, arrow.isDown { arrowReleased(skips: false) }
        guard arrow.press(repeated: repeated) else { return }
        arrowWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(KeyHold.delay))
            guard !Task.isCancelled, let self, self.arrow.wait() else { return }
            // The touch-and-hold speed; its Off (#1149) is for the picture, and the key still plays at the standard one.
            let chosen = (UserDefaults.standard.object(forKey: SpeedBoost.key) as? Double).flatMap { SpeedBoost.isOn($0) ? $0 : nil }
            self.session?.setBoost(Float(SpeedBoost(rate: chosen ?? SpeedBoost.standard).rate))
        }
    }

    private func arrowReleased(skips: Bool) {
        arrowWait?.cancel(); arrowWait = nil
        switch arrow.release() {
        case .tap: if skips { session?.skip(SkipInterval.current()) }
        case .held: session?.setBoost(nil)
        case .stray: break
        }
    }

    /// The key-up goes to whichever window is key by then, so a hold ends here.
    override func resignKey() {
        arrowReleased(skips: false)
        seekHUD.hide()
        super.resignKey()
    }

    private static func isPicture(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let v = current { if v is DesktopVideoNSView { return true }; current = v.superview }
        return false
    }

    /// The picture and not a control over it.
    private static func isBarePicture(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let v = current {
            if v is DesktopVideoNSView { return true }
            if v is NSControl || v is NSVisualEffectView { return false }
            if #available(macOS 26, *), v is NSGlassEffectView { return false }
            current = v.superview
        }
        return false
    }

    /// A click in the picture, not in the title bar: `fullSizeContentView` lays the content under the traffic lights,
    /// so hit-testing alone still finds the picture above `contentLayoutRect`.
    func isPictureClick(at point: NSPoint) -> Bool {
        guard point.y <= contentLayoutRect.maxY else { return false }
        return contentView?.hitTest(point).map(Self.isBarePicture) == true
    }

    /// The picture's size, once known.
    private var videoSize: NSSize?
    var pictureAspect = PictureAspect.original {
        didSet {
            guard pictureAspect != oldValue else { return }
            if styleMask.contains(.fullScreen) { refitsAfterFullScreen = true }
            else if let videoSize { fit(toVideo: videoSize) }
        }
    }
    private var refitsAfterFullScreen = false
    private var displayedVideoSize: NSSize? {
        guard let videoSize else { return nil }
        guard let ratio = pictureAspect.ratio else { return videoSize }
        return NSSize(width: videoSize.height * ratio, height: videoSize.height)
    }

    func applyPictureAspectAfterFullScreen() {
        guard refitsAfterFullScreen else { return }
        refitsAfterFullScreen = false
        if let videoSize { fit(toVideo: videoSize) }
    }

    /// The window is new and its first picture takes the Default Window Size (`MacPlayerWindowSize`).
    var sizesFirstPicture = false
    /// A cloud drive or local file's playback opens in full screen (#5656): a 100 GB remux in a 960×540 window is
    /// awkward, and the viewer asked for the double click to be unnecessary. Consumed on the first picture.
    var startsFullScreen = false
    /// Fill Window (#978): the picture fills whatever shape the window has, so the window resizes freely, to any
    /// shape, as in VLC. Turning it off gives the window the picture's shape again and locks it.
    var fillsFrame = false {
        didSet {
            guard fillsFrame != oldValue else { return }
            if !fillsFrame, let videoSize { fit(toVideo: videoSize) }
        }
    }

    /// Where a drag of the window's edge or corner started, and which edges it moves.
    private var drag: (frame: NSRect, mouse: NSPoint, edges: (left: Bool, right: Bool, bottom: Bool, top: Bool))?

    /// Where the last click went down: AppKit starts a drag only after its first step, by when the pointer has moved.
    private var pressedAt: NSPoint?

    func startsDrag() {
        let mouse = pressedAt ?? NSEvent.mouseLocation, margin: CGFloat = 12
        drag = (frame, mouse, (mouse.x <= frame.minX + margin, mouse.x >= frame.maxX - margin,
                               mouse.y <= frame.minY + margin, mouse.y >= frame.maxY - margin))
    }

    /// The size a drag of the window's edge or corner gives it (`windowWillResize`): the picture's shape (#689), so there
    /// are no black bars to drag away, unless Shift is held, which resizes it freely, to any shape, as in IINA. Shift is
    /// checked on every step, so it can be pressed or let go midway. The window keeps the shape itself, not with
    /// `contentAspectRatio`: AppKit reads that once, when a drag starts.
    func resized(to proposed: NSSize) -> NSSize {
        guard inLiveResize, !styleMask.contains(.fullScreen) else { return proposed }
        let flags = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags)
        if flags.contains(.shift) {
            // AppKit's own Shift-drag keeps the window's shape, so the size comes from the pointer instead.
            guard let drag else { return proposed }
            let mouse = NSEvent.mouseLocation, minimum = frameRect(forContentRect: NSRect(origin: .zero, size: contentMinSize)).size
            var size = drag.frame.size
            if drag.edges.right { size.width += mouse.x - drag.mouse.x } else if drag.edges.left { size.width -= mouse.x - drag.mouse.x }
            if drag.edges.top { size.height += mouse.y - drag.mouse.y } else if drag.edges.bottom { size.height -= mouse.y - drag.mouse.y }
            return NSSize(width: max(minimum.width, size.width.rounded()), height: max(minimum.height, size.height.rounded()))
        }
        guard !fillsFrame, let pictureSize = displayedVideoSize else { return proposed }
        let ratio = pictureSize.width / pictureSize.height
        // Compare against the frame at drag start rather than the current snapped `frame`: AppKit computes `proposed`
        // from the pointer's travel since drag start, so comparing against `frame` oscillated between width-led and
        // height-led on every tick of a corner drag.
        let reference = contentRect(forFrameRect: drag?.frame ?? frame).size
        var size = contentRect(forFrameRect: NSRect(origin: .zero, size: proposed)).size
        guard reference.width > 0, reference.height > 0, size.width > 0, size.height > 0 else { return proposed }
        // The side the drag moves more leads and the other follows: an edge moves one side, a corner both.
        if abs(size.width - reference.width) / reference.width >= abs(size.height - reference.height) / reference.height { size.height = size.width / ratio }
        else { size.width = size.height * ratio }
        let minimum = contentMinSize
        if size.width < minimum.width || size.height < minimum.height {
            let up = max(minimum.width / size.width, minimum.height / size.height)
            size.width *= up; size.height *= up
        }
        return frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: size.width.rounded(), height: size.height.rounded()))).size
    }

    /// Sizes the window to the picture, which `resized(to:)` then keeps while it is resized (#689), so there are no black bars to
    /// drag away. A new window's first picture takes the Default Window Size; otherwise a video of the shape the window
    /// already has leaves the size the viewer chose alone. Full screen and a zoomed window are left as they are, and so
    /// is a window the picture fills (#978).
    func fit(toVideo source: NSSize) {
        guard source.width > 0, source.height > 0, source.width.isFinite, source.height.isFinite else { return }
        videoSize = source
        let sizing = sizesFirstPicture
            ? MacPlayerWindowSize(rawValue: UserDefaults.standard.string(forKey: MacPlayerWindowSize.key) ?? "") ?? .keep
            : .keep
        sizesFirstPicture = false
        guard !fillsFrame, let video = displayedVideoSize else { return }
        guard !styleMask.contains(.fullScreen), !isZoomed, let contentView else { return }
        let current = contentView.bounds.size
        guard current.width > 0, current.height > 0 else { return }
        let ratio = video.width / video.height
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? frame
        let chrome = max(0, frame.height - current.height)
        let room = NSSize(width: visible.width, height: max(0, visible.height - chrome))
        guard room.width > 0, room.height > 0 else { return }
        var width: CGFloat, height: CGFloat
        if sizing == .keep {
            // Keep the width the viewer has, as far as the screen allows, and give it the picture's height.
            if abs(current.width / current.height - ratio) / ratio < 0.01 { return }
            width = min(current.width, visible.width * 0.9)
            height = width / ratio
            let fits = visible.height * 0.9 - chrome
            if height > fits { height = fits; width = height * ratio }
        } else if let scale = sizing.scale {
            // A multiple of the video's own pixel size, as in IINA; shrink it to fit the screen when needed.
            width = video.width * scale
            height = video.height * scale
            if width > room.width || height > room.height {
                let down = min(room.width / width, room.height / height)
                width *= down; height *= down
            }
        } else {
            // Fit Screen: the largest size that keeps the video's shape inside the visible frame.
            width = room.width
            height = width / ratio
            if height > room.height { height = room.height; width = height * ratio }
        }
        let minimum = contentMinSize
        if width < minimum.width || height < minimum.height {
            let up = max(minimum.width / width, minimum.height / height)
            width *= up; height *= up
        }
        var target = frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: width.rounded(), height: height.rounded())))
        if abs(target.width - frame.width) < 1, abs(target.height - frame.height) < 1 { return }
        target.origin = NSPoint(x: frame.midX - target.width / 2, y: frame.midY - target.height / 2)
        target.origin.x = min(max(visible.minX, target.origin.x), max(visible.minX, visible.maxX - target.width))
        target.origin.y = min(max(visible.minY, target.origin.y), max(visible.minY, visible.maxY - target.height))
        setFrame(target, display: true, animate: true)
    }

    private func adjustVolume(by delta: Float) {
        guard let session else { return }
        let next = PlaybackKeyboard.adjustedVolume(current: session.player.volume, muted: session.muted, delta: delta)
        if session.muted && !next.muted { session.player.isMuted = false }
        if next.volume != session.player.volume { session.player.volume = next.volume }
        volumeHUD.show(level: next.muted ? 0 : next.volume, muted: next.muted)
    }

    #if DEBUG
    /// `-qaVolumeKeys <count>`: 18 s after the player opens (its controls hidden by then), Down that many times half a
    /// second apart, so a `-qaWindowSnapshot` at 20 s shows the volume capsule.
    func pressVolumeKeysForQA() {
        let count = UserDefaults.standard.integer(forKey: "qaVolumeKeys")
        guard count > 0 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            for _ in 0..<count {
                self?.adjustVolume(by: -0.05)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    #endif

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Preserve system commands and text/slider editing inside native controls.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !(firstResponder is NSTextView), !(firstResponder is NSSlider) else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 49: session?.togglePlayback()
        case 123: session?.skip(event.modifierFlags.contains(.shift) ? -60 : -10)
        case 124:
            if event.modifierFlags.contains(.shift) { session?.skip(60) } else { arrowPressed(repeated: event.isARepeat) }
        case 126: adjustVolume(by: 0.05)
        case 125: adjustVolume(by: -0.05)
        case 53:
            if styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
            else { return super.performKeyEquivalent(with: event) }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": toggleFullScreen(nil)
            case "m": session?.player.isMuted.toggle()
            default: return super.performKeyEquivalent(with: event)
            }
        }
        return true
    }
}

/// Auto-hiding chrome driven by real pointer movement and key presses (excluding arrow keys, which seek, hold to
/// fast-forward or change volume quietly without bringing up the controls overlay, #2557).
@MainActor @Observable private final class ChromeIdle {
    var visible = true
    private var task: Task<Void, Never>?
    private var monitor: Any?
    private weak var window: NSWindow?

    func attach(_ window: NSWindow) {
        detach()
        self.window = window
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.window else { return }
                // The click and the pointer's jump macOS makes of a finger's tap: `touches` has heard the tap itself.
                if event.type != .keyDown, (self.window as? PlaybackWindow)?.touchedLately == true { return }
                // Ignore synthetic mouse events that carry no movement.
                if event.type == .mouseMoved, abs(event.deltaX) + abs(event.deltaY) < 1 { return }
                if event.type == .keyDown, !PlaybackKeyboard.wakesMacChrome(keyCode: event.keyCode) { return }
                self.poke()
            }
            return event
        }
        menus = [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)].map { name, open in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hold(open, by: .menu) }
            }
        }
        watchTouches(in: window)
        poke()
    }

    /// A finger on a touch display: monitors never hear it (`TouchObserver`). A tap on the picture shows the controls and
    /// puts them away, as on iPhone and iPad, and a double tap goes full screen and back as a double-click does; a finger
    /// anywhere else keeps them up.
    @ObservationIgnored private var touches: TouchObserver?
    @ObservationIgnored private var tappedAt: ContinuousClock.Instant?
    private func watchTouches(in window: NSWindow) {
        let touches = TouchObserver()
        var onPicture = false, wasVisible = false
        touches.began = { [weak self, weak window] point in
            guard let self else { return }
            let window = window as? PlaybackWindow
            window?.touched()
            onPicture = window?.isPictureClick(at: point) == true
            wasVisible = self.visible
            if wasVisible { self.poke() }
        }
        touches.ended = { [weak self, weak window] tap in
            guard let self else { return }
            (window as? PlaybackWindow)?.touched()
            guard tap, onPicture else { self.poke(); return }
            if let tappedAt = self.tappedAt, tappedAt.duration(to: .now) < .seconds(NSEvent.doubleClickInterval) {
                self.tappedAt = nil
                window?.toggleFullScreen(nil)
                self.poke()
            } else {
                self.tappedAt = .now
                if wasVisible { self.hide() } else { self.poke() }
            }
        }
        window.contentView?.addGestureRecognizer(touches)
        self.touches = touches
    }

    func detach() {
        if let touches { touches.view?.removeGestureRecognizer(touches) }
        touches = nil
        task?.cancel(); task = nil
        menus.forEach(NotificationCenter.default.removeObserver); menus = []; holders = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// What holds the controls up until it is let go: hidden, they are gone from the page, with an open menu's button
    /// and a slider in the middle of a drag.
    enum Holder { case seekBar, volume, menu }
    @ObservationIgnored private var holders: Set<Holder> = []
    @ObservationIgnored private var menus: [any NSObjectProtocol] = []
    private var held: Bool { !holders.isEmpty }
    func hold(_ on: Bool, by holder: Holder = .seekBar) {
        if on { holders.insert(holder) } else { holders.remove(holder) }
        poke()
    }

    /// Hides the controls right away (e.g. while holding the right arrow to fast-forward, #2557).
    func hide() {
        task?.cancel(); task = nil
        guard !held, !UserDefaults.standard.bool(forKey: "qaPlayerControls") else { return }
        if visible { withAnimation(.smooth(duration: 0.25)) { visible = false } }
    }

    func poke() {
        if !visible { withAnimation(.smooth(duration: 0.25)) { visible = true } }
        task?.cancel()
        // Kept visible by Settings: the controls stay until the viewer hides them (#2486).
        guard !PlayerControlsVisibility.isOn() else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(PlayerControlsHideDelay.value(fallback: 2.5)))
            // `-qaPlayerControls` keeps them up, for screenshots.
            guard !Task.isCancelled, let self, !self.held, !UserDefaults.standard.bool(forKey: "qaPlayerControls") else { return }
            withAnimation(.smooth(duration: 0.4)) { self.visible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

/// The faster speed while the right arrow is held, at the top as on iPhone. A view of its own, so a hold redraws
/// only this.
private struct DesktopBoostLabel: View {
    let session: PlaybackSession

    var body: some View {
        if let rate = session.boost {
            HStack(spacing: 6) {
                Text(Self.label(rate))
                // Held lower than asked: the connection can't keep up with the faster speed.
                if let wanted = session.boostWanted { Text(Self.label(wanted)).strikethrough().opacity(0.55) }
                PlayerIcon.image("forward.fill")
            }
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .playerSurface(.regular, in: Capsule(), backed: true)
            .padding(.top, 56)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityIdentifier("player.boost")
        }
    }

    private static func label(_ speed: Float) -> String {
        Double(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// Drives the brief volume pill shown when Up/Down keys adjust volume while the controls overlay stays hidden (#2557).
@MainActor @Observable final class DesktopVolumeHUD {
    private(set) var visible = false
    private(set) var level: Float = 1
    private(set) var muted = false
    @ObservationIgnored private var chromeVisible = true
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    static func symbol(level: Float, muted: Bool) -> String {
        if muted || level <= 0 { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    func setChromeVisible(_ shown: Bool) {
        chromeVisible = shown
        if shown { hide() }
    }

    func show(level: Float, muted: Bool) {
        self.level = min(1, max(0, level))
        self.muted = muted
        // The full controls overlay already shows the volume slider; avoid duplicating it.
        guard !chromeVisible else { return }
        if !visible { withAnimation(.smooth(duration: 0.2)) { visible = true } }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.smooth(duration: 0.3)) { self.visible = false }
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        if visible { withAnimation(.smooth(duration: 0.2)) { visible = false } }
    }
}

/// Brief volume indicator over the picture when Up/Down keys change volume without waking the controls overlay.
/// A view of its own, so repeated key presses redraw only this.
private struct DesktopVolumeLabel: View {
    let hud: DesktopVolumeHUD
    let session: PlaybackSession
    let saver: FrameSaver

    /// Under the speed-boost capsule and the Save Frame notice when they show, so the three never cover each other.
    private var top: CGFloat {
        (session.boost == nil ? 56 : 104) + (saver.outcome == nil ? 0 : 72)
    }

    var body: some View {
        ZStack {
            if hud.visible {
                let level = hud.muted ? 0 : hud.level
                HStack(spacing: 10) {
                    PlayerIcon.image(DesktopVolumeHUD.symbol(level: level, muted: hud.muted))
                        .frame(width: 20)
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .frame(width: 112, height: 5)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.white)
                                .frame(width: 112 * CGFloat(level), height: 5)
                                .animation(.easeOut(duration: 0.1), value: level)
                        }
                    Text(Double(level), format: .percent.precision(.fractionLength(0)))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .playerSurface(.regular, in: Capsule(), backed: true)
                .environment(\.colorScheme, .dark)
                .padding(.top, top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("Volume"))
                .accessibilityValue(Text(Double(level), format: .percent.precision(.fractionLength(0))))
                .accessibilityIdentifier("player.volume")
            }
        }
    }
}

/// Mirrors the volume capsule but stays visible even while the transport buttons are showing: a click on those
/// buttons must receive the same feedback as a quiet arrow-key skip.
@MainActor @Observable final class DesktopSeekHUD {
    private(set) var sample: SeekFeedback.Sample?
    @ObservationIgnored private var feedback = SeekFeedback()
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func show(from start: Double, to target: Double, duration: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let next = feedback.record(from: start, to: target, duration: duration, at: now) else { hide(); return }
        withAnimation(.easeOut(duration: 0.15)) { sample = next }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SeekFeedback.interval))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        feedback.reset()
        if sample != nil { withAnimation(.easeOut(duration: 0.25)) { sample = nil } }
    }
}

private struct DesktopSeekLabel: View {
    let hud: DesktopSeekHUD
    let volume: DesktopVolumeHUD
    let session: PlaybackSession
    let saver: FrameSaver

    var body: some View {
        if let sample = hud.sample {
            HStack(spacing: 8) {
                PlayerIcon.image(sample.delta < 0 ? "gobackward" : "goforward")
                Text(sample.text).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .playerSurface(.regular, in: Capsule(), backed: true)
            .environment(\.colorScheme, .dark)
            // Under the same notices as volume, and below the volume pill when both are visible.
            .padding(.top, (session.boost == nil ? 56 : 104) + (saver.outcome == nil ? 0 : 72) + (volume.visible ? 48 : 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("Playback Position"))
            .accessibilityValue(Text(sample.text))
            .accessibilityIdentifier("player.seekFeedback")
        }
    }
}

private struct DesktopPlaybackRoot: View {
    let channel: Channel
    let session: PlaybackSession
    let pip: DesktopPictureInPicture
    let window: PlaybackWindow
    let store: Store
    let remote: MacNowPlaying
    var body: some View {
        DesktopPlaybackView(channel: channel, session: session, pip: pip, window: window).environment(store)
            // Liquid Glass or Classic (`PlayerControlsStyle`), for every button and label in the player.
            .playerControlsStyle()
            // This window has its own root, so it hosts the device's translation too: without it the translated lines were
            // asked for and never answered (#10344).
            .subtitleTranslation()
            .onChange(of: session.paused) { _, _ in remote.refresh(session, title: nil) }
            .onChange(of: session.chosenSpeed) { _, _ in remote.refresh(session, title: nil) }
            .onChange(of: session.boost) { _, _ in remote.refresh(session, title: nil) }
            .onChange(of: session.hasTimeline) { _, _ in remote.refresh(session, title: nil) }
    }
}

private struct DesktopPlaybackView: View {
    @Environment(Store.self) private var store
    let channel: Channel
    @Bindable var session: PlaybackSession
    let pip: DesktopPictureInPicture
    let window: PlaybackWindow
    @State private var fillsFrame = false
    /// Turned by hand (#1912), until another video plays.
    @State private var turn = PictureTurn.none
    /// The ratio for this video, from its orientation bucket once its size locks one (#10776), as on iPhone
    /// and Apple TV; the shared choice until then, and a hand pick is remembered for the bucket.
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false
    @State private var pictureAspect = PictureAspect.shared()
    @State private var aspectLock = AspectOrientationLock()
    private var pictureAspectBinding: Binding<PictureAspect> {
        Binding(get: { pictureAspect }, set: { aspect in
            pictureAspect = aspect
            aspectLock.pickedByHand(aspect)
            if aspectByOrientation, let orientation = aspectLock.orientation {
                PictureAspect.remember(aspect, for: orientation)
            } else {
                UserDefaults.standard.set(aspect.rawValue, forKey: PictureAspect.key)
            }
        })
    }
    private func aspectSizeArrived(_ size: CGSize) {
        guard aspectByOrientation, let event = aspectLock.sizeArrived(size) else { return }
        switch event {
        case .apply(let orientation): pictureAspect = PictureAspect.remembered(for: orientation)
        case .remember(let orientation, let aspect): PictureAspect.remember(aspect, for: orientation)
        }
    }
    @State private var floats = false
    @State private var idle = ChromeIdle()
    /// The seek bar's position and the frame over its handle, as on iPhone.
    @State private var clock = PlayerClock()
    /// The seek bar held: the middle buttons and the logo's row make way for the frame over the handle, as on iPhone.
    @State private var scrubbing = false
    /// The speed picked for this title (#3813), which the session can change as an episode begins.
    private var speed: Float { session.chosenSpeed }
    @StoredSetting(SkipInterval.key) private var skipInterval = SkipInterval.standard
    @StoredSetting(PlayerButtons.skipKey) private var showsSkipButton = false
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    /// The time and battery in full screen, where the menu bar with its own is hidden (#3327).
    @StoredSetting(PlayerStatusBadge.macKey) private var showsStatus = false
    @StoredSetting(PlayerStatusBadge.alwaysKey) private var alwaysShowsStatus = false
    @StoredSetting(PlayerStatusBadge.topLeftKey) private var statusOnTopLeft = false
    @State private var fullScreen = false
    /// The time and battery are kept in the top-left corner, so the speed line goes under them there
    /// instead of staying top-right, as on iPhone (#11832).
    private var speedUnderStatusOnLeft: Bool {
        fullScreen && showsStatus && alwaysShowsStatus && statusOnTopLeft && !showsChrome && !pip.active
    }
    /// Save Frame in the options (#1342).
    @State private var frames = FrameSaver()
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @State private var showsDanmakuList = false
    @State private var showsDanmakuSettings = false
    @State private var writesDanmaku = false
    @State private var showsSubtitleSettings = false
    @State private var showsSkip = false
    /// The TV sign-in that plays this Quark or UC file's original instead of the drive's compressed copy.
    @State private var tvSignIn: CloudDriveQRLogin.Drive?
    @State private var showsEpisodes = false
    /// Subtitle & Sound Sync (`SyncPanel`), over the picture at the top.
    @State private var showsSync = false
    @State private var showsChannels = false
    /// The live channel's program guide (#4170).
    @State private var showsGuide = false
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    /// Devices with Yingxia open, for the Play On button; and the one the video was sent to.
    @State private var tvBrowser = PlayOnBrowser()
    @State private var playingOn: String?

    /// Stops the TV and carries on here from where it reached (#749).
    private func playHereFromTV() {
        Task {
            let reached = await CastController.shared.stop()
            playingOn = nil
            if let reached, reached > 0, !session.isBroadcast { await session.seekPlaybackAndWait(to: reached) }
            if session.paused { session.togglePlayback() }
        }
    }
    @State private var importsSubtitleFile = false
    @State private var asksSubtitleAddress = false
    @State private var searchesSubtitles = false
    @State private var subtitleSlot = ExternalSubtitles.Slot.primary

    private var showsChrome: Bool { idle.visible || session.error != nil }
    private var waitContent: PlaybackWaitContent? {
        guard var content = PlaybackWaitContent.make(session, channel: channel, store: store, linesHint: true) else { return nil }
        let episodes = $showsEpisodes, channels = $showsChannels, inChannelList = content.linesInChannelList
        content.openLines = { if inChannelList { channels.wrappedValue = true } else { episodes.wrappedValue = true } }
        return content
    }
    /// Play, skip and the seek bar: not while the video loads, failed, or plays elsewhere.
    private var showsTransport: Bool { !session.loading && session.error == nil && playingOn == nil && !pip.active }
    private var seekable: Bool { session.hasTimeline && !session.isBroadcast }
    /// The next episode or channel of the list it plays from, on the failure screen (#3687).
    private var nextAction: (title: String, symbol: String, perform: () -> Void)? {
        store.step(back: false, from: channel, session: session).map { next in (next.title(back: false), "forward.end.fill", { next.go() }) }
    }
    private var switchLineAction: (() -> Void)? {
        if session.lines.count > 1 {
            let next = (session.line + 1) % session.lines.count
            return { session.choose(line: next) }
        }
        guard let other = store.nextLineChoice(for: channel) else { return nil }
        return {
            session.beginLineSwitch(to: other.flag)
            store.selectEpisode(other, from: channel) { session.lineSwitchFailed($0) }
        }
    }

    var body: some View {
        let picture = PicturePresentation(fill: fillsFrame ? .fill : .fit, aspect: pictureAspect)
        ZStack(alignment: .top) {
            ZStack {
                Color.black
                DesktopVideoView(player: session.player, presentation: picture, turn: turn, pip: pip) { session.setDisplayReady($0) }
                    .contextMenu { optionsContextMenu }
                    .onChange(of: channel.id) { turn = .none }
                // The mpv engine's picture, when it plays the file instead of AVPlayer (`MPVPlayback`).
                if let mpv = session.mpv { MPVSurface(playback: mpv, gravity: picture.gravity).pictureFrame(picture).allowsHitTesting(false) }
                // Over the picture and under everything else, and the mouse goes through them to the picture, whose
                // click plays or pauses (PlaybackWindow), except the wait line hint (#5117).
                Group {
                    EnhancedVideoSurface(enhancer: session.enhancer, fills: picture.gravity == .resizeAspectFill,
                                         stretches: picture.gravity == .resize, bleeds: false)
                        .pictureFrame(picture)
                        .clipped()
                        // It draws the picture upright: turned (#1912), the player's own shows.
                        .opacity(turn == .none ? 1 : 0)
                        .allowsHitTesting(false)
                    PlaybackWaitLayer(waiting: waitContent) { $0.view } stall: { $0.view }
                }
                // In with a fade; out through the dots as the video comes in (DotLeave).
                .animation(waitContent == nil ? nil : .easeInOut(duration: 0.7), value: waitContent == nil)
                if showsDanmaku && !session.danmaku.isEmpty { DanmakuOverlay(player: session.player, comments: session.danmaku, opacity: session.danmakuOpacity, revision: session.danmakuRevision, engine: session.mpv).ignoresSafeArea() }
                SubtitleOverlay(cues: session.subtitles, fills: fillsFrame, aspectRatio: picture.aspect.ratio).ignoresSafeArea()
                if pip.active { pipPlaceholder }
                // Over the logo and the seek bar while they show.
                SourceSkipButton(session: session, bottom: showsChrome && showsTransport ? 176 : 40)
                    .animation(.smooth(duration: 0.25), value: showsChrome)
                // The intro just skipped (with Undo) and the outro countdown (with Cancel), as the phone and iPad show them (#6042).
                if session.skipNotice != nil, !pip.active, playingOn == nil {
                    SkipNoticeView(session: session, bottom: showsChrome && showsTransport ? 176 : 40)
                        .animation(.smooth(duration: 0.25), value: showsChrome)
                }
                DesktopBoostLabel(session: session)
                // With Always Show on, the time and battery stay in the corner while the controls are hidden; while they
                // show, the top row has them (#3327, #3061).
                Group {
                    if fullScreen && showsStatus && alwaysShowsStatus && !showsChrome && !pip.active && playingOn == nil {
                        PlayerStatusCorner()
                            .padding(.top, 14).padding(statusOnTopLeft ? .leading : .trailing, 16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: statusOnTopLeft ? .topLeading : .topTrailing)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: showsChrome)
                DesktopVolumeLabel(hud: window.volumeHUD, session: session, saver: frames)
                if !pip.active, playingOn == nil, session.error == nil, !session.loading, seekable {
                    DesktopSeekLabel(hud: window.seekHUD, volume: window.volumeHUD, session: session, saver: frames)
                }
                FrameSaverNotice(saver: frames, top: 60)
                // Under the top row of buttons, and with them: it goes when they do, so the picture is the viewer's
                // again (#1446).
                Group {
                    if showsPlaybackInfo && session.error == nil && session.showsPicture && playingOn == nil && showsChrome {
                        PlaybackInfoPanel(session: session)
                            .padding(.leading, 16).padding(.top, 60)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .transition(.opacity)
                    } else if playingOn == nil {
                        // The drive gave its transcoded copy, not the file: said once, as it starts. Not over the
                        // info panel, which has the same line.
                        DriveCopyNotice(session: session, top: showsChrome ? 60 : 16)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: showsChrome)
                .animation(.smooth(duration: 0.25), value: session.playerNotice)
                if !showsEpisodes, session.error == nil { EpisodeFailureNotice(top: showsChrome ? 60 : 16) }
                // The network speed line (#2261): the top corner across from the info panel, under the buttons while they show.
                // With the controls hidden and Always Show keeping the time and battery in a corner, it sits under
                // them on that side instead of on them, as on iPhone (#7944, #11832).
                if NetworkSpeedReadout.shows(shown: showsNetworkSpeed, always: alwaysShowsNetworkSpeed,
                                              controls: showsChrome) && session.error == nil && playingOn == nil {
                    PlaybackSpeedReadout(session: session)
                        .padding(speedUnderStatusOnLeft ? .leading : .trailing, 16)
                        .padding(.top, showsChrome || (fullScreen && showsStatus && alwaysShowsStatus && !pip.active) ? 60 : 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: speedUnderStatusOnLeft ? .topLeading : .topTrailing)
                        .animation(.easeOut(duration: 0.2), value: showsChrome)
                }
                // Over the picture, clear of the subtitles at the bottom, which the viewer watches while syncing.
                Group {
                    if showsSync && session.error == nil && playingOn == nil {
                        SyncPanel(session: session) { showsSync = false }
                            .syncPanelPlacement(top: showsChrome ? 60 : 16)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.3), value: showsSync)
                #if DEBUG
                // `-qaSync <seconds>` opens Subtitle & Sound Sync that long after the player opens (`SyncPanel.qaPick`).
                .task {
                    guard SyncPanel.qaOpenAfter > 0 else { return }
                    try? await Task.sleep(for: .seconds(SyncPanel.qaOpenAfter))
                    if !Task.isCancelled, SyncPanel.offered(session) { showsSync = true }
                }
                #endif
                if let error = session.error {
                    ErrorState(title: L10n.text("Can't play this right now"), message: error, details: session.errorDetails ?? "", symbol: session.errorSymbol,
                               retry: { retryCatalogPlayback(session, channel: channel, store: store) },
                               alternate: switchLineAction.map { (L10n.text("Switch Line"), "arrow.triangle.2.circlepath", $0) },
                               next: nextAction)
                        .padding(28).frame(maxWidth: 460)
                        .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous), backed: true).padding()
                        .environment(\.colorScheme, .dark)
                }
                if let playingOn {
                    Color.black
                    if CastController.shared.device?.name == playingOn {
                        CastPanel { playHereFromTV() }
                    } else {
                        PlayOnPlaceholder(receiver: playingOn) {
                            self.playingOn = nil
                            if session.paused { session.togglePlayback() }
                        }
                    }
                }
            }
            controls
                .opacity(showsChrome ? 1 : 0)
                .allowsHitTesting(showsChrome)
            WatchTogetherPlayer(channel: channel, session: session, controls: showsChrome, top: 60, bottom: 170)
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .onChange(of: showsDanmaku) { _, value in session.catalogDanmaku.enabled = value }
        .onChange(of: session.catalogDanmaku.enabled) { _, value in showsDanmaku = value }
        .onChange(of: floats) { _, value in window.level = value ? .floating : .normal }
        .onChange(of: fillsFrame, initial: true) { _, value in window.fillsFrame = value }
        .onChange(of: pictureAspect, initial: true) { _, value in window.pictureAspect = value }
        // The next video decides its orientation bucket afresh (#10776).
        .onChange(of: channel.id) { _, _ in aspectLock.reset(); pictureAspect = PictureAspect.shared() }
        .onChange(of: session.showsPicture ? session.subtitles.pictureSize : .zero, initial: true) { _, size in
            aspectSizeArrived(size)
        }
        // Each picture that appears (the next episode too) shapes the window; the size arrives a moment after it.
        .task(id: session.showsPicture) {
            guard session.showsPicture else { return }
            // A cloud drive or local file's first picture takes the window into full screen (#5656), before the
            // size fit below gives up on a window that is already full screen.
            if window.startsFullScreen, !window.styleMask.contains(.fullScreen), session.error == nil {
                window.startsFullScreen = false
                window.toggleFullScreen(nil)
            }
            for _ in 0..<30 {
                if let size = session.player.currentItem?.presentationSize, size.width > 0, size.height > 0 {
                    window.fit(toVideo: size)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
        }
        .onChange(of: showsChrome) { _, value in
            setTrafficLights(visible: value)
            window.volumeHUD.setChromeVisible(value)
            if !value, window.firstResponder is NSSlider { window.makeFirstResponder(nil) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification, object: window)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification, object: window)) { _ in fullScreen = false }
        // Fast-forwarding with the right arrow: keep the controls out of the way, as on iPad (#2557).
        .onChange(of: session.boost != nil) { _, boosting in if boosting { idle.hide() } }
        // The seek bar follows whichever engine plays (`MPVPlayback`).
        .onChange(of: session.mpv.map(ObjectIdentifier.init)) { _, _ in
            window.seekHUD.hide()
            if let mpv = session.mpv { clock.attach(mpv) } else { clock.attach(session.player) }
        }
        .onChange(of: showsTransport) { _, shown in if !shown { window.seekHUD.hide() } }
        .onChange(of: seekable) { _, shown in if !shown { window.seekHUD.hide() } }
        .onChange(of: scrubbing) { _, held in if held { window.seekHUD.hide() } }
        .onAppear {
            floats = window.level == .floating; idle.attach(window); window.volumeHUD.setChromeVisible(showsChrome); tvBrowser.start(); CastController.shared.refresh()
            fullScreen = window.styleMask.contains(.fullScreen)
            #if DEBUG
            // `-qaPlayerFullScreen 1`: drawn as in full screen without taking over the screen, for window snapshots.
            if UserDefaults.standard.bool(forKey: "qaPlayerFullScreen") { fullScreen = true }
            window.pressVolumeKeysForQA()
            #endif
            // As on iOS: attach to the engine already playing, not always AVPlayer.
            if let mpv = session.mpv { clock.attach(mpv) } else { clock.attach(session.player) }
            pip.subtitles = session.subtitles
            pip.enhancer = session.enhancer
        }
        // Played here again (Space, say): the other device no longer has it to itself.
        .onChange(of: session.paused) { _, paused in
            guard !paused else { return }
            // The next episode is opening on its way to the TV (#11807): its local start doesn't call the cast off.
            guard CastController.shared.pendingNext == nil else { return }
            playingOn = nil
            if CastController.shared.device != nil { Task { await CastController.shared.stop() } }
        }
        // The next episode follows the last one to the TV it ended on (#11807), controls showing or not.
        .castCarryOn(channel: channel, session: session, sent: { playingOn = $0 }, failed: { playingOn = nil })
        .playerEpisodesSheet(isPresented: $showsEpisodes, channel: channel)
        .playerChannelsSheet(isPresented: $showsChannels, channel: channel, session: session)
        .playerGuideSheet(isPresented: $showsGuide, channel: channel, session: session)
        .sheet(isPresented: $showsDanmakuList) {
            DanmakuListView(player: session.player, comments: session.danmaku, viewers: session.viewerDanmaku) { showsDanmakuList = false }
                .danmakuListPresentation()
        }
        .sheet(isPresented: $showsDanmakuSettings) {
            CatalogDanmakuSettingsView(model: session.catalogDanmaku, channelName: channel.name).playerSheet()
        }
        .sheet(isPresented: $writesDanmaku) { DanmakuComposer(model: session.viewerDanmaku, position: { session.currentSeconds }) { writesDanmaku = false } }
        .sheet(isPresented: $showsSubtitleSettings) { SubtitleSettingsSheet() }
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: session).environment(store) }
        .driveTVSignIn($tvSignIn) {}
        // Do not stop PiP here: hiding the window for Picture in Picture (`orderOut`) must leave the floating window
        // playing (#2533, #2318). `PlayerWindowController.windowWillClose` stops PiP when the window actually closes.
        .onDisappear { idle.detach(); window.volumeHUD.hide(); tvBrowser.stop(); CastController.shared.detach(advancing: store.playing != nil); clock.detach() }
        .subtitleImport(files: $importsSubtitleFile, address: $asksSubtitleAddress, search: $searchesSubtitles, subtitles: session.externalSubtitles, slot: subtitleSlot)
        // A subtitle file dropped on the video shows on it (#576).
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(ExternalSubtitles.handles)
            files.forEach { session.externalSubtitles.add(file: $0) }
            return !files.isEmpty
        }
    }

    // MARK: Controls

    /// The iPhone player's controls (MobilePlayerView), drawn by the app rather than AVKit: the buttons at the top, play
    /// and skip in the middle, and at the foot the title's logo and the video's tags over a seek bar, with the volume,
    /// the episode buttons and Full Screen beside its time. AVKit's own bar repeated the skip buttons with ±15 s ones of
    /// its own and had no room for the logo.
    private var controls: some View {
        ZStack {
            // Scrims, so white controls read over a bright picture.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: 110)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 200)
            }
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                // Opacity and hit testing alone leave the Mac's current tooltip over the picture. Remove the
                // buttons with their help, but keep the logo and seek bar (whose disappearance releases a drag).
                if showsChrome { topRow }
                Spacer(minLength: 0)
                if showsTransport {
                    infoRow.opacity(scrubbing ? 0 : 1).animation(.easeOut(duration: 0.15), value: scrubbing)
                    bottomRow.padding(.horizontal, 16).padding(.bottom, 14)
                }
            }
            if showsChrome && showsTransport { centerRow.opacity(scrubbing ? 0 : 1).animation(.easeOut(duration: 0.15), value: scrubbing) }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    /// The title beside the traffic lights, and the buttons in one glass capsule, as on iPhone: AirPlay (or Play On),
    /// Picture in Picture, the catalog's actions, danmaku and the options.
    private var topRow: some View {
        HStack(spacing: 10) {
            Text(channel.name).font(.headline).lineLimit(1)
                .shadow(color: .black.opacity(0.6), radius: 4)
                .padding(.leading, 86)
                .allowsHitTesting(false)
            Spacer(minLength: 12)
            // Full screen hides the menu bar and its clock and battery: the player shows its own, as on iPhone (#3327).
            if fullScreen && showsStatus {
                PlayerStatusBadge(grouped: false).shadow(color: .black.opacity(0.6), radius: 4)
            }
            HStack(spacing: 2) {
                // With Yingxia found on an Apple TV or Mac, or a DLNA TV on the network, Play On holds those; on
                // the Mac its menu has no AirPlay item (the iPhone's does), so AirPlay stays beside it rather
                // than vanishing the moment a receiver is found.
                if tvBrowser.receivers.isEmpty && CastController.shared.devices.isEmpty {
                    DesktopAirPlayButton(player: session.player)
                        .frame(width: 34, height: 34)
                        .playerBarButton()
                        .help(L10n.text("AirPlay"))
                } else {
                    PlayOnButton(channel: channel, session: session, browser: tvBrowser) { receiver in
                        session.pausePlayback()
                        playingOn = receiver
                    }
                    DesktopAirPlayButton(player: session.player)
                        .frame(width: 34, height: 34)
                        .playerBarButton()
                        .help(L10n.text("AirPlay"))
                }
                if pip.supported {
                    barButton(pip.active ? "pip.exit" : "pip.enter", L10n.text("Picture in Picture")) { pip.toggle() }
                        .disabled(!pip.possible && !pip.active)
                }
                CatalogPlaybackActions(channel: channel, session: session)
                DesktopDanmakuMenu(session: session, hasDanmaku: !session.danmaku.isEmpty, showsDanmakuList: $showsDanmakuList,
                                   showsDanmakuSettings: $showsDanmakuSettings, writesDanmaku: $writesDanmaku)
                    .equatable()
                if PlayerButtons.offersSkipSettings(enabled: showsSkipButton, canSkip: session.canSkip, isLive: session.isLive) {
                    barButton("arrow.right.to.line", L10n.text("Skip intro / outro")) { showsSkip = true }
                        .accessibilityIdentifier("player.skipButton")
                }
                optionsMenu
            }
            .chromeGroup(inset: 2)
        }
        .padding(.top, 10).padding(.trailing, 10)
    }

    private var centerRow: some View {
        HStack(spacing: 24) {
            if seekable {
                let step = SkipInterval.seconds(skipInterval)
                Button { session.skip(-step); idle.poke() } label: { PlayerIcon.image(SkipInterval.symbol(forward: false, seconds: step)) }
                    .buttonStyle(PlayerCircleStyle(size: 52))
                    .help(L10n.text("Back %@ seconds", String(Int(step))))
                    .accessibilityLabel(L10n.text("Back %@ seconds", String(Int(step))))
            }
            Button { session.togglePlayback() } label: {
                PlayerIcon.image(session.paused ? "play.fill" : "pause.fill").contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PlayerCircleStyle(size: 68))
            .help(L10n.text("Play / Pause (Space)"))
            .accessibilityLabel(L10n.text(session.paused ? "Play" : "Pause"))
            .accessibilityIdentifier("player.playPause")
            if seekable {
                let step = SkipInterval.seconds(skipInterval)
                Button { session.skip(step); idle.poke() } label: { PlayerIcon.image(SkipInterval.symbol(forward: true, seconds: step)) }
                    .buttonStyle(PlayerCircleStyle(size: 52))
                    .help(L10n.text("Forward %@ seconds", String(Int(step))))
                    .accessibilityLabel(L10n.text("Forward %@ seconds", String(Int(step))))
            }
        }
    }

    /// Over the seek bar, as on iPhone: the title's logo on the left and the video's tags on the right, which show the
    /// video's info or hide it (#520).
    private var infoRow: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                VideoSleepTimerCountdown()
                PlayerTitleLogo(channel: channel)
            }
            Spacer(minLength: 0)
            if showsTags {
                PlaybackBadges(session: session, active: showsChrome) {
                    withAnimation(.smooth(duration: 0.25)) { showsPlaybackInfo.toggle() }
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 2)
    }

    @ViewBuilder private var bottomRow: some View {
        if session.isBroadcast {
            HStack {
                Text(L10n.text("LIVE")).font(.caption.weight(.bold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.red, in: Capsule())
                Spacer(minLength: 0)
                accessory
            }
        } else if session.hasTimeline {
            // Held, the bar keeps the controls up (`ChromeIdle.hold`).
            SeekBar(clock: clock, moving: showsChrome && !session.paused, hold: { scrubbing = $0; idle.hold($0) }, sought: { idle.poke() },
                    marks: session.chapters.map(\.start),
                    // Where the intro ends and the outro starts while skipping is on (#4420).
                    skipMarks: session.canSkip ? session.skipSettings.barMarks(duration: clock.duration, episode: session.skipEpisode) : []) { accessory }
                // Gone mid-drag (the next episode began): what made way for the frame comes back.
                .onDisappear { scrubbing = false; idle.hold(false) }
        } else if let duration = session.replayProgressDuration {
            HStack(alignment: .bottom) {
                ReplayProgressBar(session: session, duration: duration, hold: { idle.hold($0) })
                accessory
            }
        } else {
            HStack {
                Spacer(minLength: 0)
                accessory
            }
        }
    }

    /// At the right of the time: the volume, then Previous, the speed, Episodes and Next in one capsule (Previous and Next
    /// at its two ends, as on iPhone, #1113), and Full Screen on its own.
    @ViewBuilder private var accessory: some View {
        if showsChrome { accessoryButtons }
    }

    private var accessoryButtons: some View {
        let previous = store.step(back: true, from: channel, session: session)
        let next = store.step(back: false, from: channel, session: session)
        let episodes = PlayerEpisodesSheet.offered(for: channel, in: store)
        let channels = PlayerChannelsSheet.offered(for: channel, session: session, in: store)
        let guide = PlayerGuideSheet.offered(for: channel, in: store)
        let backToLive = PlayerBackToLiveButton<EmptyView>.offered(for: channel, in: store)
        return HStack(spacing: 12) {
            volumeControl
            if seekable || previous != nil || next != nil || episodes || channels || guide || backToLive {
                HStack(spacing: 0) {
                    if let previous {
                        Button { previous.go() } label: { PlayerIcon.image("backward.end.fill") }
                            .buttonStyle(PlayerCircleStyle(size: 36))
                            .disabled(previous.busy)
                            .help(previous.name)
                            .accessibilityLabel(previous.title(back: true))
                    }
                    if seekable { speedButton }
                    if episodes {
                        PlayerEpisodesButton(channel: channel, isPresented: $showsEpisodes) {
                            labeled(PlayerEpisodesSheet.symbol, L10n.text("Episodes"))
                        }
                        .buttonStyle(.plain)
                    }
                    if channels {
                        PlayerChannelsButton(channel: channel, session: session, isPresented: $showsChannels) {
                            labeled(PlayerChannelsSheet.symbol, L10n.text("Channel List"))
                        }
                        .buttonStyle(.plain)
                    }
                    if guide {
                        PlayerGuideButton(channel: channel, isPresented: $showsGuide) {
                            labeled(PlayerGuideSheet.symbol, L10n.text("Program Guide"))
                        }
                        .buttonStyle(.plain)
                    }
                    if backToLive {
                        PlayerBackToLiveButton(channel: channel) {
                            labeled("dot.radiowaves.left.and.right", L10n.text("Back to Live"))
                        }
                        .buttonStyle(.plain)
                    }
                    if let next {
                        Button { next.go() } label: { PlayerIcon.image("forward.end.fill") }
                            .buttonStyle(PlayerCircleStyle(size: 36))
                            .disabled(next.busy)
                            .help(next.name)
                            .accessibilityLabel(next.title(back: false))
                    }
                }
                .chromeGroup()
            }
            Button { window.toggleFullScreen(nil) } label: {
                // Inward arrows once the window fills the screen, as on iPhone and iPad (#7049).
                PlayerIcon.image(fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(PlayerCircleStyle(size: 36))
            .help(L10n.text("Enter / Exit Full Screen") + " (F)")
            .accessibilityLabel(L10n.text("Enter / Exit Full Screen"))
        }
    }

    private func labeled(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            PlayerIcon.image(symbol)
            Text(title)
        }
        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
        .padding(.horizontal, 12).frame(height: 36)
        .contentShape(Capsule())
    }

    /// Mute and the volume, the same player.volume the wheel and the arrow keys change; dragging it also unmutes.
    private var volumeControl: some View { DesktopVolumeControl(session: session, hold: { idle.hold($0, by: .volume) }) }

    private static func speedLabel(_ speed: Float) -> String {
        Double(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    /// The speed, by the seek bar: a click lists them all, from a quarter to four times.
    private var speedButton: some View {
        let playing = PlaybackSpeed.playable(speed, limit: session.speedLimit)
        // Says so when the video can't play as fast as some of the speeds (`PlaybackSession.speedLimit`).
        let title = session.speedLimit.map { L10n.text("This video plays at up to %@", Self.speedLabel($0)) } ?? L10n.text("Playback Speed")
        return Menu {
            Picker(title, selection: Binding(get: { speed }, set: { session.setSpeed($0) })) {
                ForEach(PlaybackSpeed.menuSpeeds(), id: \.self) { Text(Self.speedLabel($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(Self.speedLabel(playing))
                // Slower than chosen: the video can't play that fast.
                if playing < speed { Text(Self.speedLabel(speed)).strikethrough().opacity(0.55) }
            }
            .font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .frame(minWidth: 36).padding(.horizontal, 6).frame(height: 36)
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .help(title)
        .accessibilityLabel(L10n.text("Playback Speed"))
        .accessibilityValue(Self.speedLabel(playing))
    }

    private var pipPlaceholder: some View {
        VStack(spacing: 14) {
            PlayerIcon.image("pip").font(.system(size: 48, weight: .light))
            Text(L10n.text("Playing in Picture in Picture")).font(.callout)
        }
        .foregroundStyle(.white.opacity(0.6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func barButton(_ symbol: String, _ label: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PlayerIcon.image(symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 34, height: 34).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .playerBarButton()
        .help(help ?? label)
        .accessibilityLabel(label)
    }

    private var optionsMenu: some View {
        DesktopOptionsMenu(channel: channel, session: session, window: window, frames: frames, playsElsewhere: playingOn != nil,
                           fillsFrame: $fillsFrame, turn: $turn, pictureAspect: pictureAspectBinding, floats: $floats, showsSkip: $showsSkip, showsSubtitleSettings: $showsSubtitleSettings, showsSync: $showsSync,
                           importsSubtitleFile: $importsSubtitleFile, asksSubtitleAddress: $asksSubtitleAddress, searchesSubtitles: $searchesSubtitles, subtitleSlot: $subtitleSlot, tvSignIn: $tvSignIn)
            .equatable()
    }

    private var optionsContextMenu: some View {
        DesktopOptionsMenu(channel: channel, session: session, window: window, frames: frames, playsElsewhere: playingOn != nil,
                           fillsFrame: $fillsFrame, turn: $turn, pictureAspect: pictureAspectBinding, floats: $floats, showsSkip: $showsSkip, showsSubtitleSettings: $showsSubtitleSettings, showsSync: $showsSync,
                           importsSubtitleFile: $importsSubtitleFile, asksSubtitleAddress: $asksSubtitleAddress, searchesSubtitles: $searchesSubtitles, subtitleSlot: $subtitleSlot, tvSignIn: $tvSignIn,
                           asContextMenu: true)
            .equatable()
    }

    private func setTrafficLights(visible: Bool) {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.animator().alphaValue = visible ? 1 : 0
        }
    }
}

/// The danmaku in a menu of its own, as on iPhone. Equal to itself while nothing it is built from changes, as
/// `DesktopOptionsMenu` is: in a live room every chat message evaluates the player again (#846).
private struct DesktopDanmakuMenu: View, Equatable {
    let session: PlaybackSession
    /// Whether there are comments at all, not the comments: those change with every message.
    let hasDanmaku: Bool
    @Binding var showsDanmakuList: Bool
    @Binding var showsDanmakuSettings: Bool
    @Binding var writesDanmaku: Bool
    @AppStorage(DanmakuPreference.key) private var showsDanmaku = true
    @AppStorage(DanmakuArea.key) private var danmakuArea = DanmakuArea.standard

    nonisolated static func == (a: Self, b: Self) -> Bool { a.session === b.session && a.hasDanmaku == b.hasDanmaku }

    var body: some View {
        Menu {
            Toggle(L10n.text("Show Danmaku"), isOn: $showsDanmaku)
            SendDanmakuButton(model: session.viewerDanmaku) { writesDanmaku = true }
            DanmakuFindButton(session: session) { showsDanmakuSettings = true }
            Picker(L10n.text("Danmaku Area"), selection: $danmakuArea) {
                ForEach(DanmakuArea.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            DanmakuStylePickers(model: session.catalogDanmaku)
            Button(L10n.text("Danmaku List…")) { showsDanmakuList = true }.disabled(!hasDanmaku)
        } label: {
            PlayerIcon.image(DanmakuPreference.symbol(shown: showsDanmaku)).font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34).contentShape(Circle())
        }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .playerBarButton()
            .help(L10n.text("Danmaku"))
            .accessibilityLabel(L10n.text("Danmaku"))
    }
}

/// The Mac player's options menu, as a view of its own that is equal to itself while nothing it shows changes. In a
/// live room every chat message evaluates the player's body again; built again with it, an open menu shut the submenu
/// under the pointer, so Quality, Text Size and the others flickered and couldn't be picked (#846).
private struct DesktopOptionsMenu: View, Equatable {
    @Environment(Store.self) private var store
    let channel: Channel
    let session: PlaybackSession
    let window: PlaybackWindow
    let frames: FrameSaver
    /// The video plays on another screen (Play On, AirPlay): there is no frame here to save.
    let playsElsewhere: Bool
    @Binding var fillsFrame: Bool
    @Binding var turn: PictureTurn
    @Binding var pictureAspect: PictureAspect
    @Binding var floats: Bool
    @Binding var showsSkip: Bool
    @Binding var showsSubtitleSettings: Bool
    @Binding var showsSync: Bool
    @Binding var importsSubtitleFile: Bool
    @Binding var asksSubtitleAddress: Bool
    @Binding var searchesSubtitles: Bool
    @Binding var subtitleSlot: ExternalSubtitles.Slot
    @Binding var tvSignIn: CloudDriveQRLogin.Drive?
    var asContextMenu = false
    @AppStorage(VideoEnhancement.smoothKey) private var smoothsVideo = false
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    @StoredSetting(PlayerStatusBadge.macKey) private var showsStatus = false
    @StoredSetting(BatteryPercentage.key) private var batteryPercentage = false
    @StoredSetting(ConnectionStatus.key) private var showsNetworkType = false
    @StoredSetting(PlayerStatusBadge.alwaysKey) private var alwaysShowsStatus = false
    @StoredSetting(PlayerStatusBadge.topLeftKey) private var statusOnTopLeft = false

    /// The bindings and settings reach the menu by themselves; only these decide what it is built from.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.session === b.session && a.window === b.window && a.frames === b.frames && a.channel == b.channel
            && a.playsElsewhere == b.playsElsewhere && a.asContextMenu == b.asContextMenu
    }

    var body: some View {
        if asContextMenu {
            menuItems
        } else {
            Menu { menuItems } label: {
                PlayerIcon.image("slider.horizontal.3").font(.system(size: 14, weight: .medium))
                    .frame(width: 34, height: 34).contentShape(Circle())
            }
            // A borderless menu drew its icon at the leading edge of the circle; a plain one keeps it centred.
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .playerBarButton()
            .help(L10n.text("Playback Options"))
            .accessibilityLabel(L10n.text("Playback Options"))
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        @Bindable var session = session
        Toggle(L10n.text("Loop Playback"), isOn: $session.looping)
        // A series' intro and outro (#1488), with the player's other settings.
        if session.canSkip, !session.isLive {
            SkipTimesMenuButton(session: session) { showsSkip = true }
            Toggle(L10n.text("Look Up Intro and Outro Times Online"), isOn: $session.looksUpSkipsOnline)
        }
        if WatchTogether.shared.offers(channel, store: store) || WatchTogether.shared.covers(channel) {
            Button(L10n.text("Watch Together")) { WatchTogether.shared.open(playing: channel, at: session.currentSeconds, store: store) }
                .accessibilityIdentifier("player.watchTogether")
        }
        SleepTimerMenu(item: .episode, offersEnd: !session.isLive)
        Toggle(L10n.text("Fill Window"), isOn: $fillsFrame)
        // A quarter turn clockwise each time (#1912). Not for the mpv engine's picture, which draws itself.
        if session.mpv == nil {
            Button(L10n.text("Rotate")) { turn = turn.next }.accessibilityIdentifier("player.turnPicture")
        }
        Picker(L10n.text("Picture Aspect Ratio"), selection: $pictureAspect) {
            ForEach(PictureAspect.allCases, id: \.self) { aspect in
                Text(aspect.title).tag(aspect)
            }
        }
        .pickerStyle(.menu)
        Toggle(L10n.text("Float on Top"), isOn: $floats)
        Toggle(L10n.text("Show Video Info"), isOn: $showsPlaybackInfo)
        Toggle(L10n.text("Show Network Speed"), isOn: $showsNetworkSpeed)
        if showsNetworkSpeed {
            Toggle(L10n.text("Always Show"), isOn: $alwaysShowsNetworkSpeed)
        }
        Toggle(L10n.text("Show Video Tags"), isOn: $showsTags)
        // Only in full screen, where the menu bar's clock and battery are hidden (#3327).
        Toggle(L10n.text("Show Time and Battery in Full Screen"), isOn: $showsStatus)
        if showsStatus {
            Toggle(L10n.text("Battery Percentage"), isOn: $batteryPercentage)
            Toggle(L10n.text("Show Network Type"), isOn: $showsNetworkType)
            Toggle(L10n.text("Always Show"), isOn: $alwaysShowsStatus)
            if alwaysShowsStatus {
                Toggle(L10n.text("Show on Top Left"), isOn: $statusOnTopLeft)
            }
        }
        if VideoEnhancement.canUpscale { PlayerUpscalerMenu() }
        if VideoEnhancement.canSmooth { Toggle(L10n.text("Smooth Motion (60 fps)"), isOn: $smoothsVideo) }
        if VideoEnhancement.canConvertHDR { PlayerHDRMenu() }
        // The source's qualities (原画, 代理…, #2371) and the stream's own.
        if PlayerQualityItems.offered(channel, session) {
            Menu(L10n.text("Quality")) { PlayerQualityItems(channel: channel, session: session) }
        }
        // A Quark or UC file playing as the drive's compressed copy: its TV sign-in plays the original.
        if session.playsDriveCopy, let drive = DriveTVSignIn.offered(for: channel) {
            Section(L10n.text("Playing a compressed copy")) {
                Button { tvSignIn = drive } label: { Label(L10n.text("Play Original Quality…"), menuIcon: "tv") }
            }
        }
        // Audio with full TrackLabel details: AVPlayerView's own menu names tracks by language alone, so several
        // Chinese tracks all read "中文" (#2204).
        MediaAudioMenus(session: session)
        if !session.isLive { PlayerEngineMenu(session: session) }
        // Subtitles and sound earlier or later, kept for the show (#6030, #6819, #6620).
        if SyncPanel.offered(session) { Button { showsSync = true } label: { Label(L10n.text("Subtitle & Sound Sync"), menuIcon: "arrow.left.and.right") } }
        Menu(L10n.text("Subtitles")) {
            MacSubtitleFiles(session: session, addFile: { subtitleSlot = $0; importsSubtitleFile = true },
                             addAddress: { subtitleSlot = $0; asksSubtitleAddress = true },
                             searchOnline: { subtitleSlot = $0; searchesSubtitles = true })
            if !session.isLive && session.syncSubtitles != .none { Button { showsSync = true } label: { Label(L10n.text("Subtitle & Sound Sync"), menuIcon: "arrow.left.and.right") } }
            Divider()
            // Size, place and opacity on the playing video (#6578); More… opens the whole editor.
            PlayerSubtitleStyleMenu(secondary: session.secondarySubtitleTrack != nil || session.externalSubtitles.secondarySelected != nil) {
                showsSubtitleSettings = true
            }
        }
        // The frame on screen, to the Pictures folder at the video's own size (#1342).
        Button(L10n.text("Save Frame")) { frames.save(session.player, title: channel.name) }
            .disabled(!session.showsPicture || frames.busy || playsElsewhere)
            .accessibilityIdentifier("player.saveFrame")
        Divider()
        Button(L10n.text("Enter / Exit Full Screen")) { window.toggleFullScreen(nil) }
        Button(L10n.text("Retry")) { retryCatalogPlayback(session, channel: channel, store: store) }
        Divider()
        Text(L10n.text("Space: Play / Pause"))
        Text(L10n.text("← / →: Seek 10s · Shift: 60s"))
        Text(L10n.text("↑ / ↓: Volume · M: Mute · F: Full Screen"))
    }
}

/// Embedded tracks and external files share one menu in both Mac player windows.
private struct MacSubtitleFiles: View {
    let session: PlaybackSession
    let addFile: (ExternalSubtitles.Slot) -> Void
    let addAddress: (ExternalSubtitles.Slot) -> Void
    let searchOnline: (ExternalSubtitles.Slot) -> Void
    var body: some View {
        EmbeddedSubtitlePicker(session: session)
        ExternalSubtitleMenu(subtitles: session.externalSubtitles, addFile: { addFile(.primary) },
                             addAddress: { addAddress(.primary) }, searchOnline: { searchOnline(.primary) })
        Menu(L10n.text("Secondary Subtitles")) {
            SecondarySubtitlePicker(session: session)
            ExternalSubtitleMenu(subtitles: session.externalSubtitles, slot: .secondary, hasEmbeddedSelection: session.secondarySubtitleTrack != nil,
                                 addFile: { addFile(.secondary) }, addAddress: { addAddress(.secondary) },
                                 searchOnline: { searchOnline(.secondary) })
        }
    }
}

/// The Mac player's picture: a player layer with no controls of AVKit's, as on iPhone; the app draws them
/// (`DesktopPlaybackView.controls`). AVPlayerView's controls repeated the app's, and its Picture in Picture can't be
/// started from a button of the app's own.
private struct DesktopVideoView: NSViewRepresentable {
    let player: AVPlayer
    let presentation: PicturePresentation
    let turn: PictureTurn
    let pip: DesktopPictureInPicture
    var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
    @MainActor final class Coordinator {
        weak var pip: DesktopPictureInPicture?
        var observation: NSKeyValueObservation?
        var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
        weak var layer: AVPlayerLayer?
        func watch(_ layer: AVPlayerLayer) {
            guard self.layer !== layer else { return }
            self.layer = layer
            observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, change in
                let ready = change.newValue ?? false
                Task { @MainActor [weak self] in self?.onReadyForDisplay(ready) }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> DesktopVideoNSView {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        let view = DesktopVideoNSView()
        view.presentation = presentation
        view.turn = turn
        view.playerLayer.player = player
        context.coordinator.pip = pip
        pip.attach(view.playerLayer)
        context.coordinator.watch(view.playerLayer)
        return view
    }
    func updateNSView(_ view: DesktopVideoNSView, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.presentation = presentation
        view.turn = turn
        context.coordinator.pip = pip
        context.coordinator.watch(view.playerLayer)
    }
    static func dismantleNSView(_ view: DesktopVideoNSView, coordinator: Coordinator) {
        coordinator.observation = nil
        if coordinator.pip?.active != true { view.playerLayer.player = nil }
    }
}

/// Hosts the Mac player's SwiftUI controls: `mouseDownCanMoveWindow` is false so dragging SwiftUI controls like
/// `SeekBar` doesn't move the window along with them (#2558). `DesktopVideoNSView` returns true, so dragging the bare
/// picture still moves the window.
private final class DesktopHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

/// The video surface fills the window for mouse input even when the picture has black bars.
private final class DesktopVideoNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var presentation = PicturePresentation() {
        didSet { if presentation != oldValue { needsLayout = true } }
    }
    var turn = PictureTurn.none {
        didSet { if turn != oldValue { needsLayout = true } }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Laid out upright in the turned space, then turned about the middle (#1912).
        let size = presentation.frame(in: CGRect(origin: .zero, size: turn.area(in: bounds.size))).size
        playerLayer.setAffineTransform(.identity)
        playerLayer.bounds = CGRect(origin: .zero, size: size)
        playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        playerLayer.setAffineTransform(CGAffineTransform(rotationAngle: turn.angle))
        let gravity = presentation.gravity
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
        CATransaction.commit()
    }
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Picture in Picture from the top row's button, of the player layer on screen.
@MainActor @Observable private final class DesktopPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    let supported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) var possible = false
    private(set) var active = false
    /// Picture in Picture shows only the layer's own picture, so AVPlayer draws the subtitles there.
    @ObservationIgnored var subtitles: SubtitleCues?
    /// Suspended while PiP runs so the enhancement surface doesn't draw or process frames off screen.
    @ObservationIgnored var enhancer: VideoEnhancer?
    @ObservationIgnored var onDidStart: (() -> Void)?
    @ObservationIgnored var onRestore: (() -> Void)?
    @ObservationIgnored var onDidStop: (() -> Void)?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    func attach(_ layer: AVPlayerLayer) {
        guard supported else { return }
        if let controller {
            if controller.contentSource?.playerLayer !== layer, !controller.isPictureInPictureActive {
                controller.contentSource = .init(playerLayer: layer)
            }
            return
        }
        let controller = AVPictureInPictureController(contentSource: .init(playerLayer: layer))
        controller.delegate = self
        observation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor [weak self] in self?.possible = possible }
        }
        self.controller = controller
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive { controller.stopPictureInPicture() } else { controller.startPictureInPicture() }
    }

    func stop() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    func reset() {
        stop()
        observation = nil
        controller?.delegate = nil
        controller = nil
        possible = false
        active = false
        subtitles?.native = false
        enhancer?.suspended = false
        onDidStart = nil
        onRestore = nil
        onDidStop = nil
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.active = true
            self?.subtitles?.native = true
            self?.enhancer?.suspended = true
        }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.onDidStart?()
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            active = false
            subtitles?.native = false
            enhancer?.suspended = false
            onDidStop?()
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                               restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor [weak self] in
            self?.onRestore?()
            done(true)
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let detail = Diagnostics.describe(error)
        Task { @MainActor [weak self] in
            self?.active = false
            self?.subtitles?.native = false
            self?.enhancer?.suspended = false
            Diagnostics.shared.record(.warning, "player", "Picture in Picture failed: \(detail)")
        }
    }
}

/// AirPlay in the top row: the system's route picker, drawn white and borderless like the buttons beside it.
private struct DesktopAirPlayButton: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = player
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.setRoutePickerButtonColor(.white.withAlphaComponent(0.7), for: .normalHighlighted)
        view.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        view.setRoutePickerButtonColor(.controlAccentColor.withAlphaComponent(0.7), for: .activeHighlighted)
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// The Mac player's mute button and volume slider. A view of its own, so a drag redraws only this capsule and not the
/// whole bar of controls around it on every step. While dragging, the knob follows the pointer from its own state:
/// `PlaybackSession.volume` catches up only after a hop to the main actor, and reading it back made the knob trail
/// the pointer and jump.
private struct DesktopVolumeControl: View {
    let session: PlaybackSession
    let hold: (Bool) -> Void
    @State private var dragged: Float?

    var body: some View {
        let level = dragged ?? (session.muted ? 0 : session.volume)
        HStack(spacing: 0) {
            Button { session.player.isMuted.toggle() } label: {
                PlayerIcon.image(DesktopVolumeHUD.symbol(level: level, muted: dragged == nil && session.muted))
            }
            .buttonStyle(PlayerCircleStyle(size: 36))
            .help(L10n.text("Mute (M)"))
            .accessibilityLabel(L10n.text("Mute (M)"))
            Slider(value: Binding(
                get: { dragged ?? (session.muted ? 0 : session.volume) },
                set: { level in
                    dragged = level
                    if session.player.isMuted { session.player.isMuted = false }
                    session.player.volume = level
                }
            ), in: 0...1, onEditingChanged: { editing in hold(editing); if !editing { dragged = nil } })
            .controlSize(.small)
            // White like the controls around it, not the accent colour.
            .tint(.white)
            .frame(width: 80)
            .padding(.trailing, 14)
            .help(L10n.text("Volume"))
            .accessibilityLabel(L10n.text("Volume"))
        }
        .chromeGroup()
    }
}
#endif

#if !os(tvOS)
/// Automatic, or one of the stream's qualities, best first.
struct QualityPicker: View {
    let session: PlaybackSession
    var body: some View {
        Picker(L10n.text("Quality"), selection: Binding(get: { session.quality ?? 0 }, set: { session.choose(quality: $0 == 0 ? nil : $0) })) {
            Text(L10n.text("Auto")).tag(0)
            ForEach(session.qualities) { Text($0.label).tag($0.id) }
        }
        .pickerStyle(.inline)
    }
}

/// The Audio menus for the Mac options menu (#2204): the item's own tracks with `TrackLabel` details, or the choices a
/// file offers that AVFoundation can't switch between (#428). iPhone and iPad have the same in their own menu.
struct MediaAudioMenus: View {
    let session: PlaybackSession

    var body: some View {
        if PlayerAudioPicker.offered(session) {
            Menu(L10n.text("Audio")) { PlayerAudioPicker(session: session) }
        }
    }
}

/// The sound tracks to choose between, as one inline picker: mpv's tracks while it plays a file with more than one,
/// else the choices a file offers that AVFoundation can't switch between (#428, #1694), else the item's audible media
/// selection group. The Mac's Audio submenu and the player panel's Audio page (`PlayerPanel`) both show it.
struct PlayerAudioPicker: View {
    let session: PlaybackSession

    static func offered(_ session: PlaybackSession) -> Bool {
        if let mpv = session.mpv, mpv.audioTracks.count > 1 { return true }
        return session.audioChoices.count > 1 || (session.mediaTracks.audio?.options.count ?? 0) > 1
    }

    var body: some View {
        if let mpv = session.mpv, mpv.audioTracks.count > 1 {
            MPVAudioPicker(session: session, playback: mpv)
        } else if session.audioChoices.count > 1 {
            Picker(L10n.text("Audio"), selection: Binding(get: { session.audioChoice }, set: { if let id = $0 { session.chooseAudio(id) } })) {
                ForEach(session.audioChoices) { Text($0.label).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        } else if let audio = session.mediaTracks.audio, audio.options.count > 1 {
            Picker(L10n.text("Audio"), selection: Binding(get: { session.mediaTracks.selected(in: audio) },
                                                          set: { if let option = $0 { session.chooseAudioTrack(option, in: audio.group) } })) {
                ForEach(audio.options, id: \.self) { Text(audio.name($0)).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
        }
    }
}
#endif

/// What the player's Previous and Next buttons do: an episode of the video playing, or the file
/// beside the playing one in its Cloud Files folder. Next plays from the queue once it waits there.
struct PlayerStep {
    let name: String
    let busy: Bool
    /// A live channel of the list it was picked from, not an episode or a file (#1010).
    var channel = false
    let go: @MainActor () -> Void

    func title(back: Bool) -> String {
        switch (channel, back) {
        case (true, true): L10n.text("Previous Channel")
        case (true, false): L10n.text("Next Channel")
        case (false, true): L10n.text("Previous Episode")
        case (false, false): L10n.text("Next Episode")
        }
    }
}

extension Store {
    func step(back: Bool, from channel: Channel, session: PlaybackSession) -> PlayerStep? {
        guard channel.replay == nil else { return nil }
        if let episode = back ? previousEpisode(before: channel) : nextEpisode(after: channel) {
            return PlayerStep(name: episode.name, busy: resolvingEpisode != nil) { [weak self] in
                if back || !session.playUpcoming() { self?.selectEpisode(episode, from: channel) }
            }
        }
        if let file = back ? previousFile(before: channel) : nextFile(after: channel) {
            return PlayerStep(name: file.name, busy: false) { [weak self] in
                if back || !session.playUpcoming() { self?.playing = file }
            }
        }
        if let other = lineup(for: channel)?.neighbor(of: channel, back: back) {
            return PlayerStep(name: other.name, busy: false, channel: true) { [weak self] in self?.playing = other }
        }
        if let neighbor = musicVideoNeighbor(back: back, from: channel) {
            return PlayerStep(name: neighbor.item.title, busy: resolvingMusicVideo) { [weak self] in
                self?.stepMusicVideo(back: back, from: channel)
            }
        }
        return nil
    }
}

/// Re-resolves a failed catalog episode from its source when Try Again is tapped (getting a fresh link or waking a
/// plugin's loopback server, #1642), and falls back to restarting the current channel otherwise.
@MainActor private func retryCatalogPlayback(_ session: PlaybackSession, channel: Channel, store: Store) {
    if !store.retryPlayback(for: channel, session: session, fallback: {
        startCatalogPlayback(session, channel: channel, store: store)
    }) {
        startCatalogPlayback(session, channel: channel, store: store)
    }
}

/// Shared setup leaves the native AVKit controls and Bilibili resolution intact.
/// `resuming`: the session already plays the channel (back from Picture in Picture), and only its links to the store are
/// made again.
@MainActor func startCatalogPlayback(_ session: PlaybackSession, channel: Channel, store: Store, resuming: Bool = false) {
    session.recordCachedPlayback = { [weak store] channel, position, duration in
        store?.recordCachedPlayback(channel, position: position, duration: duration)
    }
    session.history = store.playbackHistory
    // The video page's TMDB match names the video for subtitle sources (#576 M2).
    session.externalSubtitles.tmdbKey = { [weak store] channel in
        store?.catalog(for: channel).map { TMDBMatchStore.key(source: $0.client.site.key, video: $0.video.id) }
    }
    session.skipMatchKey = { [weak store] channel in
        if let catalog = store?.catalog(for: channel) {
            return TMDBMatchStore.key(source: catalog.client.site.key, video: catalog.video.id)
        }
        guard let context = channel.historyContext,
              let client = store?.historyClient(PlaybackHistoryEntry(context: context, position: 0, duration: 0, updatedAt: Date())) else { return nil }
        // History keeps the original source key; a merged subscription may have renamed its site's cache key.
        return TMDBMatchStore.key(source: client.site.key, video: context.videoID)
    }
    session.skipDefaults = store.playbackDefaults
    // Trakt check-ins (#2957) belong to the main profile, the one whose library syncs (#1456).
    session.scrobblesToTrakt = store.profile.isMain
    session.catalogDanmaku.enabled = UserDefaults.standard.object(forKey: DanmakuPreference.key) == nil
        || UserDefaults.standard.bool(forKey: DanmakuPreference.key)
    if !resuming { session.start(channel, livePlaylist: store.liveLineup?.position(of: channel) != nil) }
    session.onPlaybackEnded = { [weak store, weak session] in
        guard channel.replay == nil, let store, store.autoPlayNext else { return }
        #if os(iOS) || os(tvOS)
        if let session { EpisodeHandover.hold(session, after: channel) }
        #endif
        if store.musicVideoNeighbor(back: false, from: channel) != nil {
            store.stepMusicVideo(back: false, from: channel)
            return
        }
        let file = store.nextFile(after: channel)
        let next = store.nextEpisode(after: channel)
        // Apple TV always returns to the detail page at the end (#8293); iPhone, iPad and the Mac with Return to Video
        // Page at End on (#1827).
        #if os(tvOS)
        let returns = true
        #else
        let returns = PlaybackEndReturn.isOn()
        #endif
        let episodeOfPage = store.catalog(for: channel).map { catalog in
            channel.historyContext?.episode(in: catalog.playlist.episodes) != nil
        } == true
        let leaves = PlaybackEndReturn.leaves(returnsAtEnd: returns, live: session?.isLive, stillPlaying: store.playing == channel,
                                              episodeOfPage: episodeOfPage)
        // A video playlist played in order (#6024) goes on to its next entry once this one is done.
        let playlist = store.videoPlaylists.step(afterEnding: channel.historyContext, hasNextEpisode: next != nil,
                                                 isPlayable: { store.playsInPlaylist($0) })
        let decision = PlaybackEnd.decision(hasNextFile: file != nil, hasNextEpisode: next != nil,
                                            autoPlayNext: store.autoPlayNext, leavesAtEnd: leaves, playlist: playlist)
        #if os(iOS) || os(tvOS)
        // Left for another app, the video is in the window iOS opened by itself: it has to stay up for the next one (#4704).
        if decision != .exit, decision != .stay, UIApplication.shared.applicationState != .active { session?.keepsLastFrame = true }
        #endif
        switch decision {
        case .nextFile: if let file { store.playing = file }
        case .nextEpisode: if let next { store.selectEpisode(next, from: channel) }
        case .nextInPlaylist: if case .next(let item) = playlist { store.playPlaylistEntry(item) }
        // The last episode of this season ended: a next season that is a title of its own plays on (#11888),
        // and only when there is none does the player return to the page it opened from (the detail page):
        // Apple TV (#8293), or another player with Return to Video Page at End on (#1827). An iPhone watch
        // page shows its cover again. A playlist played in order keeps its own ending.
        case .exit, .stay:
            let leaves = decision == .exit
            if playlist == .notPlaylist {
                Task { [weak store] in
                    guard let store, await !store.playNextSeason(after: channel), leaves, store.playing == channel else { return }
                    store.playing = nil
                }
            } else if leaves {
                store.playing = nil
            }
        }
    }
    // Near the end the next episode is resolved and queued, so it plays on without stopping to load.
    // Not an episode or file of a playlist played in order (#6024): its next entry follows it, not the title's next episode.
    session.playsOn = { [weak store] in
        channel.replay == nil && store?.autoPlayNext == true && store?.videoPlaylists.endsAtItem(channel.historyContext) != true
    }
    // A short episode's next one is resolved while it plays (#1021), once its own start is out of the way and its
    // length is known.
    Task { [weak store, weak session] in
        for _ in 0..<6 {
            try? await Task.sleep(for: .seconds(5))
            guard let store, let session, store.playing == channel else { return }
            if session.duration > 0 { return store.resolveNextAhead(after: channel, duration: session.duration) }
        }
    }
    // Check both the short episode's early prefix and the full, skip-aware precache on the same tick.
    Task { [weak store, weak session] in
        while let store, let session, store.playing == channel, store.precacheNext {
            store.precacheNextAhead(after: channel, position: session.position, duration: session.duration,
                                    skip: session.skipSettings, bytesPerSecond: session.transfer.required)
            try? await Task.sleep(for: .seconds(StreamPrecache.checkInterval))
        }
    }
    session.upcomingEpisode = { [weak store] in await store?.upcomingEpisode(after: channel) }
    session.onAdvance = { [weak store] next in store?.advance(to: next, from: channel) }
    // A link that expires while it plays gets a fresh one from the source (`LinkRenewal`).
    session.renewLink = { [weak store] playing in await store?.renewedChannel(for: playing) }
    // A plugin source's cached detail list can name a link bound to a share token the plugin has since replaced
    // (`PlaybackDetailRefresh`): when that link fails, let the player ask for the detail list to be read again.
    if let catalog = store.catalog(for: channel), catalog.client.site.type == 3 || catalog.client.site.type == 4 {
        session.detailLinkRefresh = { [weak store] playing in await store?.refreshedDetailChannel(for: playing) }
    } else {
        session.detailLinkRefresh = nil
    }
    session.restartPlugin = { [weak store] playing in await store?.restartPlugin(for: playing) ?? false }
    session.onUnplayableFile = { [weak store, weak session] in
        guard let store, let other = store.transcodedLine(for: channel) else { return nil }
        store.selectEpisode(other, from: channel) { session?.lineSwitchFailed($0) }
        return other.flag
    }
    session.onFallbackLine = { [weak store, weak session] in
        guard let store, let session else { return nil }
        return store.switchToFallbackLine(from: channel, session: session)
    }
    if let context = channel.historyContext, let next = store.nextEpisode(after: channel),
       let catalog = store.catalog(for: channel) {
        session.catalogDanmaku.prefetch(PlaybackHistoryContext(origin: context.origin, site: catalog.client.site,
            video: catalog.video, episode: next))
    }
}

/// The info panel in a corner of the picture (Settings → Show Video Info, off by default): the video and audio
/// format, the picture's size and frame rate, and the stream's bitrate beside what arrives. It exists only while
/// the switch is on, and reads the playing item once a second, as the session's own sampling does.
struct PlaybackInfoPanel: View {
    let session: PlaybackSession
    @State private var info = PlaybackInfo()
    @State private var sampler = PlaybackInfoSampler()
    /// Hide Video Info After (#3035): seconds it stays each time it shows, 0 for as long as it shows.
    @StoredSetting(PlaybackInfoHide.key) private var hideAfter = 0.0
    @State private var expired = false

    private struct Row: Identifiable { let id: String; let text: String }

    #if os(tvOS)
    /// The playing file's or episode's name, at the top of the Apple TV panel (#9596). None for a live channel.
    private var fileName: String {
        guard !session.isLive, let channel = session.castChannel else { return "" }
        return EpisodeFileInfo.playingName(episode: channel.historyContext?.episodeName, url: channel.url) ?? ""
    }
    #endif

    var body: some View {
        #if os(tvOS)
        let titleRow = [Row(id: "doc.text", text: fileName)]
        #else
        let titleRow: [Row] = []
        #endif
        let rows = (titleRow + [Row(id: "film", text: info.video ?? ""), Row(id: "waveform", text: info.audio ?? ""),
                    Row(id: "speedometer", text: info.network() ?? ""),
                    // The file's size, where it's known (#3636).
                    Row(id: "doc", text: info.file() ?? ""),
                    // A drive's transcoded copy plays, not the file: what the file had is gone (Dolby Vision, HDR).
                    Row(id: "icloud.slash", text: info.driveCopy ?? ""),
                    // A reminder that this play won't be in the history (#3021).
                    Row(id: "eye.slash", text: !Incognito.remembers(playing: session.castChannel?.historyContext) ? L10n.text("Incognito: not saved to history") : "")]).filter { !$0.text.isEmpty }
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            ForEach(rows) { row in
                HStack(spacing: Metrics.spacing * 2.5) {
                    PlayerIcon.image(row.id).foregroundStyle(.white.opacity(0.75)).frame(width: Metrics.icon)
                    Text(row.text).lineLimit(1).truncationMode(row.id == "doc.text" ? .middle : .tail)
                }
            }
        }
        .frame(maxWidth: Metrics.maxWidth, alignment: .leading)
        .font(.system(size: Metrics.font, weight: .medium)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, Metrics.padding * 1.3).padding(.vertical, Metrics.padding)
        // The text alone, over the picture (#5376): the tinted slab and its outline read as a box on the video, and
        // these lines are a corner readout, not a card. Over a white scene one soft shadow left them unreadable, so a
        // tight dark edge draws each letter's outline and a wider halo dims what is right behind it, as subtitles do.
        // The lines change once a second, so the shadows are drawn that often, not with every frame of the video.
        .shadow(color: .black, radius: Metrics.edge)
        .shadow(color: .black.opacity(0.8), radius: Metrics.edge * 2.5, y: Metrics.edge)
        .shadow(color: .black.opacity(0.55), radius: Metrics.edge * 8)
        .drawingGroup()
        .opacity(rows.isEmpty || expired ? 0 : 1)
        .animation(.smooth(duration: 0.25), value: rows.map(\.id))
        .animation(.smooth(duration: 0.4), value: expired)
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.info")
        .task {
            let shown = ContinuousClock.now
            while !Task.isCancelled {
                // Gone after the chosen time: nothing more is read until it shows again.
                if hideAfter > 0, ContinuousClock.now - shown >= .seconds(hideAfter) { expired = true; return }
                await refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() async {
        guard let next = await sampler.sample(session) else { return }
        if next != info { info = next }
    }

    private enum Metrics {
        #if os(tvOS)
        static let font: CGFloat = 21, spacing: CGFloat = 6, padding: CGFloat = 14, icon: CGFloat = 28, edge: CGFloat = 1.4
        static let maxWidth: CGFloat? = 960
        #else
        static let font: CGFloat = 11.5, spacing: CGFloat = 3, padding: CGFloat = 8, icon: CGFloat = 15, edge: CGFloat = 0.8
        static let maxWidth: CGFloat? = nil
        #endif
    }
}

/// Settings › Playback › Show Network Speed (#2261, #6831): what arrives and what the video plays at, on one small line
/// in a corner of the picture, apart from the full Video Info. It reads the session's own once-a-second transfer
/// sample (every engine fills it), so it asks the network for nothing and redraws at most once a second.
struct PlaybackSpeedReadout: View {
    let session: PlaybackSession
    /// Joined to the time and battery on one line (`PlayerStatusCorner`): the corner's own size and weight, so
    /// the line reads as one readout (#11228).
    var joined = false
    @State private var text: String?

    var body: some View {
        Text(text ?? " ")
            .font(.system(size: joined ? 13 : Metrics.font, weight: joined ? .semibold : .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(joined ? 1 : 0.92))
            .lineLimit(1)
            // Each letter outlined, as the info panel's lines are (#5376): readable over a white scene without a box.
            .shadow(color: .black, radius: Metrics.edge)
            .shadow(color: .black.opacity(0.7), radius: Metrics.edge * 4)
            .opacity(text == nil ? 0 : 1)
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(false)
            .accessibilityIdentifier("player.networkSpeed")
            .task {
                while !Task.isCancelled {
                    let transfer = session.transfer
                    let next = NetworkSpeedReadout.text(bitrate: transfer.required.map { $0 * 8 }, download: transfer.bytesPerSecond, local: transfer.local)
                    if next != text { text = next }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }

    private enum Metrics {
        #if os(tvOS)
        static let font: CGFloat = 21, edge: CGFloat = 1.4
        #else
        static let font: CGFloat = 11.5, edge: CGFloat = 0.8
        #endif
    }
}

/// The video's tags over the seek bar, as MiraPlay shows them: "HW  H265  HDR10  4K  24FPS" (#520, #519). Plain
/// white type on the controls' scrim by default, or capsules in the style chosen in Settings (#3935); read once a
/// second while the controls show. On iPhone a tap shows the full info panel (the bitrate, the sound and the download
/// speed) or hides it; on Apple TV they only show (#758).
struct PlaybackBadges: View {
    @Environment(\.playbackTagChange) private var change
    let session: PlaybackSession
    /// The controls show: only then is the playing item read.
    let active: Bool
    var action: (() -> Void)? = nil
    @State private var sampler = PlaybackInfoSampler()
    @State private var tags: [PlaybackInfo.Tag] = []
    @StoredSetting(PlaybackTagStyle.lookKey) private var look = PlaybackTagStyle.Look.badges.rawValue
    @StoredSetting(PlaybackTagStyle.sizeKey) private var size = PlaybackTagStyle.Size.standard.rawValue
    @StoredSetting(PlaybackTagStyle.hiddenKey) private var hidden = ""
    /// Whether each badge sits on its glass tile (#6480); read through `PlaybackTagStyle.badgeBackground`.
    @StoredSetting(PlaybackTagStyle.badgeBackgroundKey) private var badgeBackground = true
    /// A badge pack's address: its pictures show in place of the tags in the badges look (#6001).
    @StoredSetting(BadgePack.addressKey) private var badgePack = BadgePack.defaultAddress
    @State private var badges: [BadgePack.Badge] = []
    /// The pack and text `badges` were matched for: they are matched again only when either changes.
    @State private var matched: String?

    private var style: PlaybackTagStyle {
        // The look in force (PlaybackTagStyle.look): no saved look keeps the default pack's badges, as before
        // badges were a look of their own. Reading the settings redraws the row when any of them changes; the
        // tiles' switch is read as Settings reads it, so a value a switch can't hold keeps the tiles on both.
        _ = look; _ = badgePack; _ = badgeBackground
        let effective = PlaybackTagStyle.look(stored: UserDefaults.standard.string(forKey: PlaybackTagStyle.lookKey),
                                               badgeAddress: UserDefaults.standard.string(forKey: BadgePack.addressKey))
        return PlaybackTagStyle(look: effective, size: .init(rawValue: size) ?? .standard, hidden: PlaybackTagStyle.hidden(hidden),
                                badgeBackground: PlaybackTagStyle.badgeBackground(UserDefaults.standard.object(forKey: PlaybackTagStyle.badgeBackgroundKey)))
            .changed(by: change)
    }

    var body: some View {
        let shown = style.shown(tags)
        let pictures = style.look == .badges && !badgePack.isEmpty ? badges : []
        content(shown, pictures)
            .opacity(shown.isEmpty && pictures.isEmpty && !Incognito.shared.covers(.video) ? 0 : 1)
            .animation(.smooth(duration: 0.25), value: shown)
            .animation(.smooth(duration: 0.25), value: pictures)
            .task(id: active) {
                while active && !Task.isCancelled {
                    if let info = await sampler.sample(session) {
                        if info.tags != tags { tags = info.tags }
                        await matchBadges(info)
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }

    /// The pack's badges for the playing video, matched off the main thread, and only when its names or tags change.
    private func matchBadges(_ info: PlaybackInfo) async {
        let address = badgePack.trimmingCharacters(in: .whitespacesAndNewlines)
        guard style.look == .badges, !address.isEmpty, let url = URL(string: address) else {
            if !badges.isEmpty { badges = [] }
            matched = nil
            return
        }
        let channel = session.castChannel
        let sound = info.audioCodec.flatMap { TrackLabel.format(subType: $0, channels: info.channels ?? 0) }
        let text = BadgePack.text(episode: channel?.historyContext?.episodeName ?? channel?.name, line: channel?.historyContext?.episodeFlag,
                                  address: channel?.url, tags: info.tags.map(\.text), sound: sound)
        let key = address + "\n" + text
        guard key != matched, let found = await BadgePacks.shared.badges(url, for: text), !Task.isCancelled else { return }
        guard !Task.isCancelled, address == badgePack.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        matched = key
        if found != badges { badges = found }
    }

    @ViewBuilder private func row(_ shown: [PlaybackInfo.Tag], _ pictures: [BadgePack.Badge]) -> some View {
        if pictures.isEmpty {
            PlaybackTagRow(tags: shown, style: style, incognito: Incognito.shared.covers(.video))
        } else {
            PlaybackBadgeRow(badges: pictures, tags: shown, style: style, incognito: Incognito.shared.covers(.video))
        }
    }

    @ViewBuilder private func content(_ shown: [PlaybackInfo.Tag], _ pictures: [BadgePack.Badge]) -> some View {
        if let action {
            Button(action: action) {
                row(shown, pictures).padding(.vertical, 6).padding(.leading, 6).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Show Video Info"))
            .accessibilityValue(pictures.isEmpty ? shown.map(\.text).joined(separator: " ") : pictures.map(\.name).joined(separator: " "))
            .accessibilityIdentifier("player.badges")
        } else {
            row(shown, pictures).allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("player.badges")
        }
    }
}

/// A badge pack's pictures in a row, each about as tall as a tag's capsule, in place of the tags. `tags` stand
/// in when not one picture loads (its host blocked or down): the row stayed blank (#8545). Each picture sits on its
/// own tile while `style.badgeTiles`; with Settings › Video Tag Style › Badge Background off (#6480), the pictures
/// alone, with the shadow Classic controls give them and the same spacing.
struct PlaybackBadgeRow: View {
    let badges: [BadgePack.Badge]
    let tags: [PlaybackInfo.Tag]
    let style: PlaybackTagStyle
    var incognito = false
    /// The pictures that didn't load, or not yet: one that comes late takes its place back, and the others are asked
    /// for again while the row shows. One slow moment left the plain tags up for as long as the row stayed (#9806).
    @State private var missing: Set<URL> = []

    var body: some View {
        Group {
            if badges.allSatisfy({ missing.contains($0.image) }) {
                PlaybackTagRow(tags: tags, style: style, incognito: incognito)
            } else {
                row
            }
        }
        .task(id: missing) { await retry() }
    }

    /// Drops these pictures from memory and from the saved copies, so the next row that draws them asks for them
    /// again (Refresh Badge Pack, #6386).
    static func forget(_ pictures: [URL]) {
        for url in pictures {
            BadgePicture.cache.removeObject(forKey: url as NSURL)
            BadgePictures.forget(url)
            TMDBArtwork.forget(url)
        }
    }

    /// Every half minute while pictures are missing; nothing runs once all are here.
    private func retry() async {
        while !missing.isEmpty {
            try? await Task.sleep(for: .seconds(30))
            for url in missing {
                guard !Task.isCancelled else { return }
                if await BadgePicture.load(url) != nil { arrived(url) }
            }
        }
    }

    private func arrived(_ url: URL) {
        guard missing.contains(url) else { return }
        withAnimation(.easeOut(duration: 0.3)) { _ = missing.remove(url) }
    }

    private var row: some View {
        let scale = style.scale
        // Each badge on its own small tile, apart from the others (spacing 0: tiles never blend);
        // glass, unless Classic controls or the tiles turned off, where the tile is just the picture and its shadow.
        return GlassGroup(spacing: 0) {
            HStack(spacing: Metrics.spacing * scale) {
                if incognito {
                    PlayerIcon.image("eye.slash").font(.system(size: Metrics.height * 0.6 * scale, weight: .semibold))
                        .shadow(color: .black.opacity(0.5), radius: 3)
                        .accessibilityLabel(AppSection.incognito.title).accessibilityIdentifier("player.incognito")
                }
                ForEach(badges, id: \.self) { badge in
                    BadgePicture(url: badge.image, height: Metrics.height * scale, scale: scale, tile: style.badgeTiles,
                                 missing: missing.contains(badge.image), onMissing: { missing.insert(badge.image) }, onArrived: { arrived(badge.image) })
                        .accessibilityLabel(badge.name)
                }
            }
        }
        // Over a picture, dark glass in light mode too (Settings' preview): light glass washed the badges out.
        // Classic controls have no glass to darken; the scheme only reaches the glass tile.
        .environment(\.colorScheme, .dark)
    }

    /// A badge's picture without its transparent margins (BadgePack.ink), so every badge's picture is `height` tall;
    /// thin tips (BadgePack.tips: HDR10's star, a "p"'s descender) stand out of that height into the tile's padding.
    private struct BadgePicture: View {
        let url: URL
        let height: CGFloat
        let scale: Double
        /// Glass behind the picture (`PlaybackTagStyle.badgeTiles`).
        let tile: Bool
        /// Counted as not here; asked for again when that ends.
        let missing: Bool
        let onMissing: () -> Void
        /// Called once the picture is here, however late.
        let onArrived: () -> Void
        @State private var trimmed: Trimmed?
        final class Trimmed {
            let image: CGImage, top: CGFloat, bottom: CGFloat
            init(_ image: CGImage, top: CGFloat, bottom: CGFloat) { self.image = image; self.top = top; self.bottom = bottom }
        }
        /// The picture at `url`, from its saved copy when there is one (`BadgePictures`, #10032), decoded at the
        /// row's size. A saved copy that doesn't decode is dropped, so the retry fetches it again instead of
        /// serving the same broken bytes for good.
        static func load(_ url: URL) async -> CGImage? {
            guard let data = await BadgePictures.data(for: url) else { return nil }
            let picture = await Task.detached(priority: .utility) { decode(data) }.value
            guard let picture else {
                BadgePictures.forget(url)
                return nil
            }
            return picture
        }

        private nonisolated static func decode(_ data: Data) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 384, kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }

        /// Trimmed pictures by address, so a row reappearing draws them on its first frame.
        static let cache: NSCache<NSURL, Trimmed> = {
            let cache = NSCache<NSURL, Trimmed>()
            cache.countLimit = 64
            return cache
        }()
        var body: some View {
            Group {
                // The tile shows with its picture: no empty glass while it loads.
                if let shown = trimmed ?? Self.cache.object(forKey: url as NSURL) {
                    Image(decorative: shown.image, scale: 1).resizable().scaledToFit()
                        .frame(height: height * (1 + shown.top + shown.bottom))
                        // The band where the whole picture would be: the tips stand above and below it.
                        .offset(y: height * (shown.bottom - shown.top) / 2)
                        .frame(height: height)
                        .padding(.horizontal, Metrics.tileInset * scale).padding(.vertical, Metrics.tileInset * 0.6 * scale)
                        .modifier(BadgeTile(shows: tile, corner: Metrics.corner * scale))
                } else {
                    Color.clear.frame(width: 0, height: height)
                }
            }
            .task(id: [url.absoluteString, missing ? "missing" : ""]) {
                guard !missing, trimmed == nil, Self.cache.object(forKey: url as NSURL) == nil else { return }
                // The controls hide after a few seconds, long before a blocked host times out. The download goes on
                // without this view, so a slow picture is there the next time.
                let late = Task {
                    try await Task.sleep(for: .seconds(2))
                    onMissing()
                }
                let picture = await Task { await Self.load(url) }.value
                late.cancel()
                guard let picture else { return onMissing() }
                // Tips reach no further than the tile's padding.
                let limit = Double(Metrics.tileInset * 0.6 / Metrics.height)
                let (ink, tips) = await Task.detached(priority: .utility) { () -> (CGImage, (top: Double, bottom: Double)) in
                    let ink = BadgePack.ink(picture)
                    return (ink, BadgePack.tips(ink, limit: limit))
                }.value
                let shown = Trimmed(ink, top: tips.top, bottom: tips.bottom)
                Self.cache.setObject(shown, forKey: url as NSURL)
                trimmed = shown
                onArrived()
            }
        }
    }

    /// The glass tile behind a badge, or, with the tiles off (#6480), no surface at all: the picture keeps its
    /// padding, so the row is as wide as with tiles and nothing moves when the switch flips, and the shadow
    /// Classic controls draw under it, so a white badge still reads over a bright frame.
    private struct BadgeTile: ViewModifier {
        let shows: Bool
        let corner: CGFloat
        @ViewBuilder func body(content: Content) -> some View {
            if shows {
                content.playerSurface(.regular, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            } else {
                content.shadow(color: .black.opacity(0.55), radius: 3, y: 1)
            }
        }
    }

    private enum Metrics {
        // The pictures' drawn height (BadgePicture trims their margins; thin tips stand into the tile's vertical
        // padding, `tileInset * 0.6`), a little taller than the tags' capitals, and the tile around each
        // (glass, or just the padding under Classic controls).
        #if os(tvOS)
        static let height: CGFloat = 24, spacing: CGFloat = 10, tileInset: CGFloat = 10, corner: CGFloat = 10
        #else
        static let height: CGFloat = 13, spacing: CGFloat = 5, tileInset: CGFloat = 6, corner: CGFloat = 6
        #endif
    }
}

/// The tags in a row, drawn in `style`: also the preview in Settings.
struct PlaybackTagRow: View {
    let tags: [PlaybackInfo.Tag]
    let style: PlaybackTagStyle
    var incognito = false

    var body: some View {
        let scale = style.scale
        let boxed = style.look == .capsules || style.look == .colors
        HStack(spacing: (boxed ? Metrics.boxedSpacing : Metrics.spacing) * scale) {
            // First, while incognito is on: this play isn't remembered (#3021).
            if incognito {
                Label(AppSection.incognito.title, systemImage: "eye.slash").accessibilityIdentifier("player.incognito")
                    .modifier(TagBox(look: style.look, tint: .gray, scale: scale))
            }
            ForEach(tags, id: \.self) { tag in
                Text(tag.text).modifier(TagBox(look: style.look, tint: Self.tint(tag.kind), scale: scale))
            }
        }
        .font(.system(size: Metrics.font * scale, weight: .semibold)).monospacedDigit()
        // Upright, the row shares its width with the title logo and the tags truncated one by one
        // ("H2…", "25…", #7214): shrink the type to fit before truncating. Where the row fits
        // (sideways, tvOS, Settings' preview) nothing changes.
        .lineLimit(1).minimumScaleFactor(0.6)
    }

    /// A kind's capsule in the colorful style.
    static func tint(_ kind: PlaybackTagStyle.Kind) -> Color {
        switch kind {
        case .decoding: .green
        case .range: .orange
        case .codec: .blue
        case .resolution: .purple
        case .frameRate: .teal
        case .bitrate: .pink
        case .fileSize: .indigo
        }
    }

    private struct TagBox: ViewModifier {
        let look: PlaybackTagStyle.Look
        let tint: Color
        let scale: Double
        func body(content: Content) -> some View {
            switch look {
            case .plain, .badges:
                content.shadow(color: .black.opacity(0.6), radius: 3)
            case .capsules:
                content
                    .padding(.horizontal, Metrics.padding * scale).padding(.vertical, Metrics.padding * 0.4 * scale)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 1))
            case .colors:
                content
                    .padding(.horizontal, Metrics.padding * scale).padding(.vertical, Metrics.padding * 0.4 * scale)
                    .background(tint.opacity(0.85).gradient, in: Capsule())
                    .shadow(color: .black.opacity(0.3), radius: 2)
            }
        }
    }

    private enum Metrics {
        #if os(tvOS)
        static let font: CGFloat = 24, spacing: CGFloat = 22, boxedSpacing: CGFloat = 10, padding: CGFloat = 14
        #else
        static let font: CGFloat = 13, spacing: CGFloat = 12, boxedSpacing: CGFloat = 6, padding: CGFloat = 7
        #endif
    }
}

/// The title's logo at the bottom left of the picture, as MiraPlay and Apple TV's player show it (#520, #758): TMDB's,
/// when the video's page found the title there. A video played without opening its page (from search, history or
/// Continue Watching) asks TMDB here as its page would, and the answer is saved for the page too.
struct PlayerTitleLogo: View {
    let channel: Channel
    /// A phone held upright: a smaller logo.
    var compact = false
    @Environment(Store.self) private var store
    @State private var tmdb = TMDBLookup()
    /// The logo of a match older than the week `prepare` trusts: a title's logo doesn't change, and the video's page
    /// may not have asked again (on Apple TV the 11-07 match of a show played on 11-26 gave no logo at all).
    @State private var keptLogo: URL?
    @State private var aspect: CGFloat?

    var body: some View {
        #if os(tvOS)
        let box = CGSize(width: 440, height: 120)
        #else
        let box = compact ? CGSize(width: 150, height: 40) : CGSize(width: 220, height: 56)
        #endif
        // A view even before there is a logo, so the lookup below runs.
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(width: 0, height: 0)
            if let logo = tmdb.details?.logo ?? keptLogo {
                let size = Self.fit(aspect ?? 3, in: box)
                TMDBArtwork(url: logo, maxPixels: 800, fill: false, aspect: $aspect)
                    .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.45), radius: 6)
                    .opacity(aspect == nil ? 0 : 1)
                    .animation(.smooth(duration: 0.3), value: aspect == nil)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
        .task(id: store.catalog(for: channel)?.video.id ?? savedKey) {
            keptLogo = nil
            // A fresh lookup for each video: the last one's match stayed (its phase kept a new lookup from running,
            // and a video without a catalog or a match left it alone), so the player showed the logo of something
            // played before (#8245).
            tmdb = TMDBLookup()
            if store.catalog(for: channel) == nil, let savedKey, TMDBMatch.enabled {
                // A saved episode has no catalog, and lost its title here (#10881): what its page found is on this device.
                if !(await tmdb.prepare(key: savedKey)) { keptLogo = await TMDBMatchStore.shared.kept(for: savedKey)?.details?.logo }
                return
            }
            guard let catalog = store.catalog(for: channel), TMDBLookup.applies(to: catalog.client.site) else { return }
            let key = TMDBMatchStore.key(source: catalog.client.site.key, video: catalog.video.id)
            guard !(await tmdb.prepare(key: key)) else { return }
            // One without a logo is asked for again, as the title's page would.
            if let logo = await TMDBMatchStore.shared.kept(for: key)?.details?.logo { keptLogo = logo; return }
            let site = catalog.client.site
            let request = TMDBMatch.Request(video: catalog.video, listVideo: catalog.video,
                                            source: TMDBMatch.SourceRef(key: site.key, name: site.name))
            guard !TMDBMatch.labeledNotOnTMDB(request) else { return }
            await tmdb.run(key: key, request: request)
        }
    }

    /// Where the match of a saved episode's title is kept (`DownloadShow.tmdbKey`).
    private var savedKey: String? {
        guard channel.url.scheme == DownloadLibrary.scheme, let item = channel.url.host().flatMap(DownloadLibrary.shared.item(id:)) else { return nil }
        return TMDBMatchStore.key(source: item.source.siteKey, video: item.source.videoID)
    }

    /// Wide logos fill the width, tall ones the height.
    static func fit(_ aspect: CGFloat, in box: CGSize) -> CGSize {
        let aspect = max(aspect, 0.5)
        return aspect >= box.width / box.height ? CGSize(width: box.width, height: box.width / aspect)
            : CGSize(width: box.height * aspect, height: box.height)
    }
}

#if os(tvOS)
/// Whether AVKit's transport bar shows, as its delegate is told: the title row over it shows only then.
@MainActor @Observable final class TransportBarVisibility {
    var visible = false {
        didSet { backDeadline = nil }
    }
    var backDeadline: ContinuousClock.Instant?

    /// Only consecutive presses on the bare picture count. Check the clock even if the UI task ran late.
    func confirmStop(now: ContinuousClock.Instant = .now) -> Bool {
        if let backDeadline, now < backDeadline {
            self.backDeadline = nil
            return true
        }
        backDeadline = now.advanced(by: .seconds(TVBack.twiceWindow))
        return false
    }
}

/// Over the transport bar while it shows, as on iPhone (#758, #520): the title's logo on the left, beside the scrubber's
/// buttons, and the video's tags on the right, over those buttons. The time sits in a top corner (#3424, #7942). It draws in
/// the content overlay, under AVKit's controls and menus, and takes no focus.
struct TVPlayerTitleRow: View {
    let channel: Channel
    let session: PlaybackSession
    let transportBar: TransportBarVisibility
    @StoredSetting(TVPlayerClock.alwaysKey) private var alwaysShowsClock = false
    @StoredSetting(TVPlayerClock.Mode.key) private var clockMode = ""
    @StoredSetting(TVPlayerClock.Corner.key) private var clockCorner = TVPlayerClock.Corner.topRight.rawValue
    @StoredSetting(PlayerHourlyClock.key) private var hourlyShowsClock = false

    var body: some View {
        let shows = transportBar.visible && session.showsPicture && session.error == nil
        ZStack {
            if shows, let duration = session.replayProgressDuration {
                ReplayProgressBar(session: session, duration: duration)
                    .padding(.bottom, Metrics.replayBottom)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            PlayerTitleLogo(channel: channel)
                .opacity(shows ? 1 : 0)
                .padding(.bottom, Metrics.logoBottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            PlaybackBadges(session: session, active: shows)
                .opacity(shows ? 1 : 0)
                .padding(.bottom, Metrics.tagsBottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            TimelineView(.everyMinute) { context in
                // As the status bar shows it: no AM or PM.
                Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: Metrics.font, weight: .semibold)).monospacedDigit()
                    .shadow(color: .black.opacity(0.6), radius: 3)
                    .padding(.top, Metrics.clockTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: TVPlayerClock.Corner(stored: clockCorner) == .topLeft ? .topLeading : .topTrailing)
                    // Off, with the controls, or kept on the picture while they are hidden, as chosen (#7942,
                    // #10915), or on the hour alone (#7925) unless the clock is off; the rest of the row still
                    // comes and goes with the transport bar.
                    .opacity(session.showsPicture && session.error == nil
                             && (TVPlayerClock.Mode(stored: clockMode, always: alwaysShowsClock).shows(controls: transportBar.visible)
                                 || (TVPlayerClock.Mode(stored: clockMode, always: alwaysShowsClock) != .off
                                     && PlayerHourlyClock.shows(enabled: hourlyShowsClock, at: context.date))) ? 1 : 0)
                    .animation(.easeInOut(duration: 0.3), value: transportBar.visible)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 80)
        .animation(.easeInOut(duration: 0.3), value: shows)
        .allowsHitTesting(false)
    }

    /// From the screen's foot (the overlay ignores the safe area): AVKit's button row over the scrubber spans about
    /// 215 to 280 points up, inside the 80-point title-safe sides.
    private enum Metrics {
        static let logoBottom: CGFloat = 230, tagsBottom: CGFloat = 296, replayBottom: CGFloat = 360
        /// The clock's distance from the top, inside the title-safe area.
        static let clockTop: CGFloat = 60
        static let font: CGFloat = 24
    }
}

private struct TVReplaySeekView: View {
    let duration: Double
    @State var position: Double
    let seek: (Double) -> Void
    let close: () -> Void

    var body: some View {
        Button {
            seek(position)
            close()
        } label: {
            VStack(alignment: .leading, spacing: 24) {
                Text(L10n.text("Playback Position")).font(.title2)
                ProgressView(value: position, total: duration) {
                    Text(ReplayProgressBar.times(position, duration)).monospacedDigit()
                }
                Text(L10n.text("Press Left or Right to adjust. Press Select to seek.")).font(.callout)
            }
            .padding(32)
            .frame(maxWidth: 960)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.85))
        .ignoresSafeArea()
        .onExitCommand(perform: close)
        .onMoveCommand { direction in
            switch direction {
            case .left: position = max(0, position - 10)
            case .right: position = min(duration, position + 10)
            case .up: position = min(duration, position + 60)
            case .down: position = max(0, position - 60)
            @unknown default: break
            }
        }
    }
}
#endif

/// A programme clock for replay streams that do not report a finite duration.
struct ReplayProgressBar: View {
    let session: PlaybackSession
    let duration: Double
    var hold: (Bool) -> Void = { _ in }
    @State private var editing = false
    @State private var target: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let position = target ?? min(session.replayElapsed, duration)
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.times(position, duration)).font(.footnote.monospacedDigit().weight(.medium))
                #if os(tvOS)
                ProgressView(value: position, total: duration)
                #else
                if session.canSeekReplay {
                    Slider(value: Binding(get: { target ?? min(session.replayElapsed, duration) }, set: { seconds in
                        if editing { target = seconds } else { session.seekReplay(to: seconds) }
                    }), in: 0...duration) {
                        Text(L10n.text("Playback Position"))
                    } onEditingChanged: { active in
                        editing = active
                        hold(active)
                        if !active, let target {
                            session.seekReplay(to: target)
                            self.target = nil
                        }
                    }
                    .labelsHidden()
                } else {
                    ProgressView(value: position, total: duration)
                }
                #endif
            }
            .progressViewStyle(.linear)
            .tint(.white)
            .accessibilityLabel(L10n.text("Playback Position"))
            .accessibilityValue(Self.times(position, duration))
            .accessibilityIdentifier("player.replayProgress")
        }
        .onDisappear { if editing { hold(false) } }
    }

    static func times(_ position: Double, _ duration: Double) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = duration >= 3600 ? .hourMinuteSecond : .minuteSecond
        return "\(Duration.seconds(position).formatted(.time(pattern: pattern))) / \(Duration.seconds(duration).formatted(.time(pattern: pattern)))"
    }
}

/// Reads what `PlaybackInfo` holds from the playing item: the info panel and the tags over the seek bar each keep one
/// and ask it once a second while they show.
@MainActor final class PlaybackInfoSampler {
    private let formats = PlaybackFormats()
    /// The measured frame rate held for the item last read (`PlaybackInfo.steadyFrameRate`).
    private var measuredRate: (item: ObjectIdentifier, rate: Double?)?

    /// Nil while the item changes under the read; an empty info without an item.
    func sample(_ session: PlaybackSession) async -> PlaybackInfo? {
        // mpv's file, not the stand-in AVKit's player holds (`MPVStandInItem`).
        if let mpv = session.mpv { return Self.info(mpv.media, session: session) }
        guard let item = session.player.currentItem else { return PlaybackInfo() }
        let tracks = item.tracks.filter(\.isEnabled)
        let video = tracks.first { $0.assetTrack?.mediaType == .video }
        let audio = tracks.first { $0.assetTrack?.mediaType == .audio }
        let picture = await formats.describe(video?.assetTrack)
        let sound = await formats.describe(audio?.assetTrack)
        let drawn = await DrawnFrames.rate(video.map { [$0] } ?? [])
        guard !Task.isCancelled, session.player.currentItem === item else { return nil }
        var next = PlaybackInfo()
        let size = item.presentationSize
        next.width = Int(size.width.rounded()); next.height = Int(size.height.rounded())
        if next.width == 0 || next.height == 0 { next.width = picture?.width ?? 0; next.height = picture?.height ?? 0 }
        next.videoCodec = picture?.codec
        next.transferFunction = picture?.transferFunction
        next.hardwareDecoding = picture?.codec.map(Self.decodesInHardware)
        next.dolbyVisionProfile = picture?.dolbyVisionProfile
        if let asset = item.asset as? AVURLAsset {
            next.droppedDolbyVisionProfile = Remux.droppedDolbyVision(asset.url)
            next.dolbyVisionLayer = Remux.dolbyVisionSource(asset.url)?.layer
        }
        // The track's own rate; the measured one (a stream that declares none) wanders around it. A streamed MP4 can
        // declare about 1 fps (a 4K drama showed "1FPS"): no video plays that slowly, so then the measured one.
        let held = measuredRate?.item == ObjectIdentifier(item) ? measuredRate?.rate : nil
        let measured = PlaybackInfo.steadyFrameRate(measured: drawn, held: held)
        measuredRate = (ObjectIdentifier(item), measured)
        let declaredRate = picture?.frameRate.flatMap { $0 >= 5 ? $0 : nil }
        next.frameRate = declaredRate ?? measured
        // Smooth Motion's in-between frames reach the screen at its grid's rate (#519).
        let enhancement = session.enhancer.status
        if enhancement.smoothing {
            let source = enhancement.sourceRate > 0 ? enhancement.sourceRate : next.frameRate ?? 0
            next.smoothedFrameRate = VideoEnhancer.outputRate(source: source, matching: false)
        }
        // Named only while it really upscales or converts the frames on screen (#3646).
        next.upscaler = enhancement.upscaling ? enhancement.upscaler?.tag : nil
        next.convertedToHDR = enhancement.converting
        if let asset = item.asset as? AVURLAsset { next.fileSize = fileSize(of: asset.url, in: session) }
        next.audioCodec = sound?.codec
        next.sampleRate = sound?.sampleRate
        next.channels = sound?.channels
        // The session's measured rate (the variant's, or the decoded media's), else what the file's tracks declare.
        let declared = (picture?.dataRate ?? 0) + (sound?.dataRate ?? 0)
        next.bitrate = session.transfer.required.map { $0 * 8 } ?? (declared > 0 ? declared : nil)
        next.download = session.transfer.bytesPerSecond
        next.local = session.transfer.local
        next.driveCopy = session.driveCopy?.summary
        return next
    }

    /// The tags of the file mpv plays, from what mpv reports (`MPVPlayback.Media`).
    private static func info(_ media: MPVPlayback.Media, session: PlaybackSession) -> PlaybackInfo {
        var next = PlaybackInfo()
        guard media.width > 0 else { return next }
        func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
        let videos = ["hevc": "hvc1", "h264": "avc1", "av1": "av01", "vp9": "vp09", "vp8": "vp08", "mpeg2video": "mp2v", "mpeg4": "mp4v"]
        let audios = ["aac": "aac ", "ac3": "ac-3", "eac3": "ec-3", "mp3": ".mp3", "mp2": ".mp2", "flac": "fLaC", "opus": "opus", "alac": "alac"]
        next.width = media.width; next.height = media.height
        next.frameRate = media.frameRate
        next.videoCodec = media.videoCodec.map { videos[$0].map(code) ?? code(String($0.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)) }
        next.transferFunction = ["pq": "SMPTE_ST_2084_PQ", "hlg": "ITU_R_2100_HLG"][media.gamma ?? ""]
        next.hardwareDecoding = media.hardware
        next.audioCodec = media.audioCodec.map { audios[$0].map(code) ?? code(String($0.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)) }
        next.channels = media.channels
        next.sampleRate = media.sampleRate
        next.fileSize = media.fileSize
        next.dolbyVisionProfile = media.dolbyVisionProfile
        next.droppedDolbyVisionProfile = media.droppedDolbyVisionProfile
        next.dolbyVisionLayer = media.dolbyVisionLayer
        next.dolbyVisionComposed = media.dolbyVisionComposed
        next.bitrate = session.transfer.required.map { $0 * 8 }
        next.download = session.transfer.bytesPerSecond
        next.local = session.transfer.local
        next.driveCopy = session.driveCopy?.summary
        return next
    }

    /// The playing file's size (#3636), worked out once per address: at once for a download, a file here, a drive's
    /// file or a repackaged one; a web server's file is asked about once in the background (`PlaybackFileSize.ask`),
    /// and the tags show it from the next sample on. Live streams and playlists are never asked.
    private var sized: (url: URL, bytes: Int64?)?
    private var sizing: Task<Void, Never>?

    private func fileSize(of url: URL, in session: PlaybackSession) -> Int64? {
        if let sized, sized.url == url { return sized.bytes }
        sizing?.cancel()
        let channel = session.castChannel
        var bytes: Int64?
        // A saved episode: everything it saved (an HLS download is many files).
        if let channel, channel.url.scheme == DownloadLibrary.scheme, let id = channel.url.host(),
           let item = DownloadLibrary.shared.item(id: id), item.size > 0 { bytes = item.size }
        bytes = bytes ?? PlaybackFileSize.known(url)
        sized = (url, bytes)
        if bytes == nil, !session.isLive, PlaybackFileSize.asks(url) {
            let headers = channel?.headers ?? [:]
            sizing = Task { [weak self] in
                let asked = await PlaybackFileSize.ask(url, headers: headers)
                guard let self, !Task.isCancelled, self.sized?.url == url else { return }
                self.sized = (url, asked)
            }
        }
        return bytes
    }

    private static var hardware: [UInt32: Bool] = [:]

    /// Whether VideoToolbox has a hardware decoder for the format here: HEVC and H.264 on every device, AV1 from the
    /// A17 Pro and M3 on. Dolby Vision asks for its base layer's codec.
    static func decodesInHardware(_ code: UInt32) -> Bool {
        if let known = hardware[code] { return known }
        let base: CMVideoCodecType = switch code {
        case 0x6476_6831, 0x6476_6865, 0x6865_7631: kCMVideoCodecType_HEVC   // dvh1, dvhe, hev1
        case 0x6476_6131, 0x6476_6176, 0x6176_6333: kCMVideoCodecType_H264   // dva1, dvav, avc3
        case 0x6461_7631: 0x6176_3031                                        // dav1: AV1 (av01)
        default: code
        }
        let supported = VTIsHardwareDecodeSupported(base)
        hardware[code] = supported
        return supported
    }
}

/// The formats of the tracks playing, loaded once per track: a stream's tracks change only when its variant does.
@MainActor private final class PlaybackFormats {
    struct Format {
        var codec: UInt32?
        var transferFunction: String?
        /// From the sample description's dvcC/dvvC/dvwC box: profile 8 rides on an hvc1 entry.
        var dolbyVisionProfile: Int?
        var width = 0, height = 0
        var frameRate: Double?
        var sampleRate: Double?
        var channels: Int?
        /// Bits per second the track declares.
        var dataRate: Double?
    }
    private var known: [(track: AVAssetTrack, format: Format)] = []

    func describe(_ track: AVAssetTrack?) async -> Format? {
        guard let track else { return nil }
        if let hit = known.first(where: { $0.track === track }) { return hit.format }
        // Asset tracks load their values from any thread.
        nonisolated(unsafe) let asked = track
        guard let format = await Self.read(asked) else { return nil }
        // The video and audio tracks playing now, and the ones before a variant switch.
        known = Array(([(track, format)] + known).prefix(4))
        return format
    }

    /// Off the main thread, which waited up to a second for the media server here.
    private nonisolated static func read(_ track: AVAssetTrack) async -> Format? {
        guard let (descriptions, frameRate, dataRate) = try? await track.load(.formatDescriptions, .nominalFrameRate, .estimatedDataRate) else { return nil }
        var format = Format()
        if let description = descriptions.first {
            format.codec = CMFormatDescriptionGetMediaSubType(description)
            format.transferFunction = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            if let atoms = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any] {
                let box = ["dvcC", "dvvC", "dvwC"].lazy.compactMap { atoms[$0] }.first
                let config = box as? Data ?? (box as? [Data])?.first
                format.dolbyVisionProfile = config.flatMap(PlaybackInfo.dolbyVisionProfile(config:))
            }
            if CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video {
                let dimensions = CMVideoFormatDescriptionGetDimensions(description)
                format.width = Int(dimensions.width); format.height = Int(dimensions.height)
            }
            if let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                format.sampleRate = stream.mSampleRate > 0 ? stream.mSampleRate : nil
                format.channels = stream.mChannelsPerFrame > 0 ? Int(stream.mChannelsPerFrame) : nil
            }
        }
        format.frameRate = frameRate > 0 ? Double(frameRate) : nil
        format.dataRate = dataRate > 0 ? Double(dataRate) : nil
        return format
    }
}

#if os(tvOS)
/// Apple TV's Chapters tab in the player's info panel (swipe down): the part's chapters as a row of frames with their
/// start and title, as Bilibili's TV clients list parts; the one playing is marked. Choosing one plays from its start.
struct PlayerChaptersView: View {
    let player: AVPlayer
    let chapters: [PlaybackChapter]
    @State private var now: Double = 0
    @FocusState private var focused: Int?

    private var playing: Int? { chapters.lastIndex { $0.start <= now + 0.5 } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        Button {
                            player.seek(to: CMTime(seconds: chapter.start, preferredTimescale: 600))
                            player.play()
                        } label: { tile(chapter, number: index + 1, current: index == playing) }
                            .buttonStyle(.borderless)
                            .focused($focused, equals: index)
                            .id(index)
                            .accessibilityIdentifier("player.chapter")
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 28)
            }
            .scrollClipDisabled()
            .defaultFocus($focused, playing ?? 0)
            .task {
                now = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
                if let playing { proxy.scrollTo(playing, anchor: .center) }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let time = player.currentTime().seconds
                    if time.isFinite { now = time }
                }
            }
        }
    }

    private func tile(_ chapter: PlaybackChapter, number: Int, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Color.white.opacity(0.08).aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    if let image = chapter.image {
                        PosterImage(url: image, headers: Bilibili.imageHeaders)
                    } else {
                        Text("\(number)").font(.system(size: 54, weight: .bold)).foregroundStyle(.white.opacity(0.35))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Text(EpisodeSkipSettings.formatTime(chapter.start)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous)).padding(8)
                }
                .hoverEffect(.highlight)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if current { PlayerIcon.image("play.fill").font(.system(size: 18)).foregroundStyle(BilibiliMark.pink) }
                Text(chapter.title.isEmpty ? L10n.text("Chapter %lld", number) : chapter.title)
                    .font(.system(size: 24, weight: current ? .semibold : .regular)).lineLimit(2)
                    .foregroundStyle(current ? BilibiliMark.pink : .white)
            }
        }
        .frame(width: 320)
    }
}
#endif

#if !os(tvOS)
/// Save Frame in the player's options (#1342, #1332): the frame on screen at the video's own size, to Photos on iPhone and
/// iPad and to the Pictures folder on the Mac, for a wallpaper, say. It is taken from the decoded picture, not the
/// screen, so the controls, danmaku and subtitles stay out of it, and an HDR frame is saved as HDR.
@MainActor @Observable final class FrameSaver {
    enum Outcome: Equatable {
        case saved(String)
        case failed(String)
    }
    private(set) var busy = false
    /// Said over the picture for a moment.
    private(set) var outcome: Outcome?
    @ObservationIgnored private var clearTask: Task<Void, Never>?

    func save(_ player: AVPlayer, title: String) {
        guard !busy, let item = player.currentItem else { return }
        busy = true
        let position = item.currentTime().seconds
        Task {
            var result = Outcome.failed(L10n.text("Couldn't save this frame"))
            if let frame = await Self.frame(of: item, paused: player.rate == 0) {
                nonisolated(unsafe) let pixels = frame
                let encoded = await Task.detached(priority: .userInitiated) { Self.encode(pixels) }.value
                if let encoded { result = await Self.keep(encoded.data, named: Self.fileName(title, at: position, type: encoded.type)) }
            }
            busy = false
            show(result)
        }
    }

    private func show(_ result: Outcome) {
        withAnimation(.easeOut(duration: 0.2)) { outcome = result }
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { outcome = nil }
        }
    }

    /// The frame showing now, from an output added for this one ask and taken off again. A paused video decodes nothing
    /// new for it, so the same moment is asked for once more.
    private static func frame(of item: AVPlayerItem, paused: Bool) async -> CVPixelBuffer? {
        let output = AVPlayerItemVideoOutput(outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            // The source's own colors and range (HDR too), not a conversion to HD video's.
            AVVideoAllowWideColorKey: true,
        ])
        let place = item.currentTime().seconds
        item.keepingPlace { item.add(output) }
        defer { item.keepingPlace { item.remove(output) } }
        // A freshly added output has nothing buffered yet, and item.currentTime() is the playhead, not a time
        // the output can necessarily hand a frame back for — asking for it returns nil intermittently (#4195),
        // especially while playing. Map the current host time onto the item's timeline instead, the way the
        // enhancement renderer and the 27.x compatibility probe do, and only copy when a frame is ready.
        for attempt in 0..<30 {
            // Back at the start for a moment (`keepingPlace`): not the frame asked for.
            if place > 1, item.currentTime().seconds < 0.5 { try? await Task.sleep(for: .milliseconds(50)); continue }
            let mapped = output.itemTime(forHostTime: CACurrentMediaTime())
            if mapped.isValid, output.hasNewPixelBuffer(forItemTime: mapped),
               let buffer = output.copyPixelBuffer(forItemTime: mapped, itemTimeForDisplay: nil) { return buffer }
            // The mapped time can run ahead of what a paused or just-seeked item has buffered. Fall back to
            // the playhead, which is where that frame is timed, so neither timing loses the grab.
            if let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) { return buffer }
            // A paused item decodes nothing new for a fresh output, so nudge the decoder once to make it
            // produce the frame under the playhead.
            if attempt == 2, paused { await item.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// HEIF in the frame's own color space: 10 bits for HDR (PQ or HLG), else 8. JPEG where HEIF can't be written.
    nonisolated private static func encode(_ buffer: CVPixelBuffer) -> (data: Data, type: String)? {
        let image = DolbyVisionFrames(dimension: 64).image(buffer) ?? CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
        let hdr: CFString? = transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String ? CGColorSpace.itur_2100_PQ
            : transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ? CGColorSpace.itur_2100_HLG : nil
        if let hdr, let space = CGColorSpace(name: hdr), let data = try? context.heif10Representation(of: image, colorSpace: space, options: [:]) {
            return (data, "heic")
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let quality = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]
        if let data = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: quality) { return (data, "heic") }
        return context.jpegRepresentation(of: image, colorSpace: space, options: quality).map { ($0, "jpg") }
    }

    /// `Title 12.34.heic`: the video's name and where in it the frame is.
    private static func fileName(_ title: String, at seconds: Double, type: String) -> String {
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard seconds.isFinite, seconds >= 0 else { return "\(name.isEmpty ? "Yingxia" : name).\(type)" }
        let whole = Int(seconds)
        let time = whole >= 3600 ? String(format: "%d.%02d.%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d.%02d", whole / 60, whole % 60)
        return "\(name.isEmpty ? "Yingxia" : name) \(time).\(type)"
    }

    #if os(iOS)
    private static func keep(_ data: Data, named name: String) async -> Outcome {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { return .failed(L10n.text("Allow Yingxia to add photos in Settings, then try again.")) }
        do {
            try await addToPhotos(data, named: name)
            return .saved(L10n.text("Saved to Photos"))
        } catch {
            return .failed(L10n.text("Couldn't save this frame"))
        }
    }

    /// Photos runs the change on its own queue: the closure must not belong to the main actor.
    nonisolated private static func addToPhotos(_ data: Data, named name: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
        }
    }
    #else
    private static func keep(_ data: Data, named name: String) async -> Outcome {
        guard let folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first else {
            return .failed(L10n.text("Couldn't save this frame"))
        }
        var url = folder.appending(path: name)
        let stem = url.deletingPathExtension().lastPathComponent, type = url.pathExtension
        var copy = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "\(stem) \(copy).\(type)"); copy += 1
        }
        do {
            try data.write(to: url, options: .atomic)
            return .saved(L10n.text("Saved to Pictures"))
        } catch {
            return .failed(L10n.text("Couldn't save this frame"))
        }
    }
    #endif
}

/// What Save Frame did, over the picture for a moment.
struct FrameSaverNotice: View {
    let saver: FrameSaver
    var top: CGFloat = 24

    var body: some View {
        Group {
            if let outcome = saver.outcome {
                let (text, symbol) = switch outcome {
                case .saved(let text): (text, "checkmark.circle.fill")
                case .failed(let text): (text, "exclamationmark.triangle.fill")
                }
                Label(text, systemImage: symbol)
                    .font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .playerSurface(.regular, in: Capsule(), backed: true)
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, 24)
                    .padding(.top, top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("player.frameSaved")
            }
        }
        #if os(iOS)
        .sensoryFeedback(trigger: saver.outcome) { _, new in
            switch new {
            case .saved?: .success
            case .failed?: .error
            case nil: nil
            }
        }
        #endif
    }
}
#endif

#if os(iOS)
private extension View {
    /// Close and Show Details at the foot of the player's failure screen: small glass capsules, quieter than its buttons.
    func mobileFailureLink() -> some View {
        font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .playerSurface(.regular.interactive(), in: Capsule(), backed: true).contentShape(Capsule())
    }
}
#endif


#if os(macOS)
/// The video on the Mac's Now Playing surface: the Control Centre module and the keyboard's play/pause key
/// (#4310). iOS has `VideoNowPlaying`; macOS never registered any remote targets, so those keys did nothing.
/// Only the transport commands are handled — artwork is left to the system — and the targets live exactly as
/// long as the player screen does.
@MainActor final class MacNowPlaying {
    private var targets: [(MPRemoteCommand, Any)] = []
    private var jumps: NSObjectProtocol?
    /// The player's Previous and Next (`Store.step`) for the channel on screen, for the keyboard's previous and next
    /// keys (#5412); set again whenever the channel changes.
    var step: ((_ back: Bool) -> PlayerStep?)?

    func start(_ session: PlaybackSession, title: String) {
        guard targets.isEmpty else {
            // The desktop window reuses its session for subsequent episodes.
            refresh(session, title: title)
            return
        }
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackSession) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self, weak session] _ in
                MainActor.assumeIsolated {
                    guard let session else { return .noActionableNowPlayingItem }
                    action(session)
                    self?.refresh(session, title: nil)
                    return .success
                }
            }
            targets.append((command, target))
        }
        on(commands.playCommand) { if $0.paused { $0.togglePlayback() } }
        on(commands.pauseCommand) { $0.pausePlayback() }
        on(commands.togglePlayPauseCommand) { $0.togglePlayback() }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        on(commands.skipForwardCommand) { $0.skip(SkipInterval.current()) }
        on(commands.skipBackwardCommand) { $0.skip(-SkipInterval.current()) }
        // ⏮ and ⏭ on the keyboard: the previous or next episode, file or channel, as the player's own buttons.
        for back in [true, false] {
            let command = back ? commands.previousTrackCommand : commands.nextTrackCommand
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let step = self?.step?(back), !step.busy else { return .noSuchContent }
                    step.go()
                    return .success
                }
            }
            targets.append((command, target))
        }
        // A seek from the scrubber or the keyboard moves the clock the system extrapolates from the last rate.
        jumps = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self, weak session] note in
            let jumped = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let session, let item = session.player.currentItem, jumped == ObjectIdentifier(item) else { return }
                self?.refresh(session, title: nil)
            }
        }
        refresh(session, title: title)
    }

    /// `title` nil keeps the one shown, as on iOS.
    func refresh(_ session: PlaybackSession, title: String?) {
        guard !targets.isEmpty else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = title == nil ? (center.nowPlayingInfo ?? [:]) : [:]
        if let title { info[MPMediaItemPropertyTitle] = title }
        info[MPNowPlayingInfoPropertyPlaybackRate] = session.paused ? 0.0 : Double(session.boost ?? (session.mpv == nil ? session.player.rate : session.chosenSpeed))
        let commands = MPRemoteCommandCenter.shared()
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        let elapsed = session.currentSeconds
        if elapsed.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        if session.hasTimeline, let duration = session.mpv?.duration ?? session.player.currentItem?.duration.seconds, duration.isFinite {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        center.nowPlayingInfo = info
        if #available(macOS 10.15, *) { center.playbackState = session.paused ? .paused : .playing }
    }

    func stop() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        step = nil
        if let jumps { NotificationCenter.default.removeObserver(jumps) }
        jumps = nil
        // Closed from the app, music may hear of it first and have its song back there already: leave that.
        guard MusicRemoteControl.shared?.active != true else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        if #available(macOS 10.15, *) { center.playbackState = .stopped }
    }
}
#endif

#if os(macOS)
/// The episode Next, or the end of this one, asked for and its source couldn't give, said over the picture for a moment as
/// on iPhone: only the episode list said so, and the button seemed to do nothing (#11871).
struct EpisodeFailureNotice: View {
    @Environment(Store.self) private var store
    let top: CGFloat
    @State private var asked = ""
    @State private var reason: String?
    var body: some View {
        ZStack {
            if let reason {
                VStack(spacing: 3) {
                    Label(L10n.text("Couldn't play %@", EpisodeRow.title(asked)), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(reason).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous), backed: true)
                .frame(maxWidth: 640).padding(.horizontal, 24).padding(.top, top)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("player.episodeFailure")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .onChange(of: store.resolvingEpisode?.name) { _, name in if let name { asked = name } }
        .onChange(of: store.episodeError) { _, error in withAnimation(.easeOut(duration: 0.2)) { reason = error } }
        .task(id: reason) {
            guard reason != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { reason = nil }
        }
    }
}
#endif

/// Said once as a drive's transcoded copy starts, for a few seconds at the top of the picture: the drive gave its copy,
/// not the file, and why ("Quark only gave its transcoded copy: it refused the original (download size limit).").
struct DriveCopyNotice: View {
    let session: PlaybackSession
    var top: CGFloat = 16
    var body: some View {
        if let notice = session.playerNotice {
            HStack(spacing: 10) {
                PlayerIcon.image("icloud.slash").foregroundStyle(.orange)
                Text(notice).fixedSize(horizontal: false, vertical: true)
            }
            #if os(tvOS)
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 24).padding(.vertical, 14)
            #else
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            #endif
            .foregroundStyle(.white)
            .playerSurface(.regular, in: Capsule(), backed: true)
            .frame(maxWidth: 640)
            .padding(.horizontal, 20).padding(.top, top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
            .allowsHitTesting(false)
            .accessibilityIdentifier("player.driveCopyNotice")
        }
    }
}

extension EnvironmentValues {
    /// What a player layout changes about the tags over the seek bar.
    @Entry var playbackTagChange: PlaybackTagStyle.Change?
}
