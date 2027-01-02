import SwiftUI
import AVKit
import TVCore
#if !os(tvOS)
import Network
#endif
#if os(macOS)
import IOKit.ps
#endif
#if os(iOS)
import MediaPlayer

/// The iPhone and iPad player. The picture plays in a layer of our own and every control is drawn here: AVKit's
/// controls on iOS keep AirPlay and volume in a row of their own above anything laid over them and take no buttons
/// of ours, so the title, our buttons, AirPlay and Picture in Picture couldn't share one row. Back and the title sit
/// on the left of the top row, the buttons on the right, play and skip in the middle, and the seek bar at the bottom.
struct MobilePlayerView: View {
    let channel: Channel
    let session: PlaybackSession
    /// The player screen's: it goes with the session when the video carries on in Picture in Picture after the screen
    /// closes (`FloatingPlayback`).
    let pip: PictureInPicture
    @Binding var showsDanmaku: Bool
    @Binding var upscalesVideo: Bool
    @Binding var smoothsVideo: Bool
    @AppStorage(VideoEnhancement.hdrKey) private var convertsToHDR = false
    var waiting: PlaybackWaitContent?
    /// Whether the controls show. The player screen runs the timer that hides them.
    let chromeVisible: Bool
    /// A tap on the picture shows or hides the controls.
    let toggleChrome: () -> Void
    /// A control was used: the controls stay up a while longer.
    let poke: () -> Void
    /// The seek bar is held (true) or let go (false): the controls stay up until it is let go.
    let hold: (Bool) -> Void
    let close: () -> Void
    /// The whole screen, or the top of an iPhone watch page.
    var layout: MobilePlayerLayout = .screen
    /// On a watch page: Full Screen, or back to the page.
    var toggleFullScreen: (() -> Void)? = nil
    /// In an iPad page, whose own Back stays above it, the inline player's first button stops the video instead.
    var stopsInline = false
    /// The viewer turned the picture to landscape with a button or a double tap (`FullScreenHabit`).
    var turnedByHand: () -> Void = {}

    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var decidedCacheOrientation = false
    /// The system volume last seen, so a hardware volume press can be told from the first reading (#7062).
    @State private var lastOutputVolume: Float?
    /// Where the sound went at that reading: headphones and speakers each keep their own volume.
    @State private var lastOutputRoute: [String] = []
    @State private var clock = PlayerClock()
    private var tracks: MediaTracks { session.mediaTracks }
    @State private var importsSubtitleFile = false
    @State private var asksSubtitleAddress = false
    @State private var searchesSubtitles = false
    /// The TV sign-in that plays this Quark or UC file's original instead of the drive's compressed copy.
    @State private var tvSignIn: CloudDriveQRLogin.Drive?
    @State private var subtitleSlot = ExternalSubtitles.Slot.primary
    @State private var nowPlaying = VideoNowPlaying.shared
    /// Save Frame in the options (#1342).
    @State private var frames = FrameSaver()
    /// Fit, Fill or Stretch; kept for the next video, as other players do.
    /// The global size, for titles without their own (#8257).
    @StoredSetting(VideoFill.key) private var globalVideoFill = VideoFill.fit
    @StoredSetting(PictureAspect.key) private var globalPictureAspect = PictureAspect.original
    /// A ratio for landscape videos and another for portrait ones (#10776).
    @StoredSetting(PictureAspect.byOrientationKey) private var aspectByOrientation = false
    /// This video's orientation bucket, locked by its first known size (#10776).
    @State private var aspectLock = AspectOrientationLock()
    /// This title's size: its remembered one, else the global.
    @State private var videoFill = VideoFill.fit
    @State private var pictureAspect = PictureAspect.original
    /// The picture pinched past Fill and moved (#4378), over Fit's gravity; nil shows it at the Picture Size. This
    /// video's alone, at this player size: never kept.
    @State private var zoom: PictureZoom?
    /// The pinch under way: the zoom it began at and where the fingers were.
    @State private var pinchStart: (zoom: PictureZoom, at: CGPoint)?
    /// One finger moving the zoomed picture: where it was.
    @State private var moveStart: CGSize?
    /// When the first tap of a possible double tap landed on the zoomed picture.
    @State private var zoomTapAt: Double?
    /// The picture's area, as the gestures see it: what the zoom scales and moves within.
    @State private var pictureArea: CGSize = .zero
    /// The time and battery in the full-screen controls (#996).
    @StoredSetting(PlayerStatusBadge.key) private var showsStatus = true
    @StoredSetting(BatteryPercentage.key) private var batteryPercentage = false
    /// The time and battery kept on the picture while the controls are hidden (#3061, #2089).
    @StoredSetting(PlayerStatusBadge.alwaysKey) private var alwaysShowsStatus = false
    /// The corner readout by itself on the hour (#7925), without Always Show.
    @StoredSetting(PlayerStatusBadge.hourlyKey) private var hourlyShowsStatus = false
    @StoredSetting(PlayerStatusBadge.transparentKey) private var transparentStatus = false
    @StoredSetting(PlayerStatusBadge.compactKey) private var compactStatus = false
    @StoredSetting(PlayerStatusBadge.topLeftKey) private var statusOnTopLeft = false
    @StoredSetting(PlayerControlsStyle.key) private var controlsStyle = PlayerControlsStyle.glass.rawValue
    /// Settings › Playback › New Player Controls: the UIKit controls (`PlayerControlsController`), on unless turned off.
    @StoredSetting(NewPlayerControls.key) private var newControls = NewPlayerControls.standard
    @StoredSetting(SkipInterval.key) private var skipInterval = SkipInterval.standard
    @StoredSetting(PictureSeek.spanKey) private var slideSeekSpan = PictureSeek.span
    /// The speed picked for this title (#3813), which the session can change as an episode begins.
    private var speed: Float { session.chosenSpeed }
    /// The global ratio for this video: its orientation bucket's once the size has locked one (#10776),
    /// else the shared choice both buckets started from.
    private var globalAspect: PictureAspect {
        guard aspectByOrientation, let orientation = aspectLock.orientation else { return globalPictureAspect }
        return PictureAspect.remembered(for: orientation)
    }
    /// Loads this title's remembered picture size, else the global (#8257). A title's own ratio suppresses
    /// its orientation bucket: it was picked for this title, not for every video of its shape (#10776).
    private func loadTitlePicture() {
        if let scope = channel.skipScope, let own = TitlePicture.picture(for: scope, defaults: store.playbackDefaults) {
            videoFill = own.fill; pictureAspect = own.aspect; aspectLock.suppress()
        } else { videoFill = globalVideoFill; pictureAspect = globalAspect }
    }
    /// The global size changed elsewhere (Settings): follow it unless this title has its own (#8257).
    private func syncGlobalPicture() {
        if let scope = channel.skipScope, TitlePicture.picture(for: scope, defaults: store.playbackDefaults) != nil { return }
        videoFill = globalVideoFill; pictureAspect = globalAspect
    }
    /// The picture's size arrived: the first whole one locks this video's orientation bucket and applies
    /// its ratio, unless the viewer already picked by hand, whose pick the bucket learns instead (#10776).
    private func aspectSizeArrived(_ size: CGSize) {
        guard aspectByOrientation, let event = aspectLock.sizeArrived(size) else { return }
        switch event {
        case .apply(let orientation):
            if channel.skipScope.flatMap({ TitlePicture.picture(for: $0, defaults: store.playbackDefaults) }) == nil {
                pictureAspect = PictureAspect.remembered(for: orientation)
            }
        case .remember(let orientation, let aspect):
            PictureAspect.remember(aspect, for: orientation)
        }
    }
    private func rememberTitlePicture() {
        // No title to key on (live, a loose file): the size is the global one, as before (#8257).
        guard let scope = channel.skipScope else {
            globalVideoFill = videoFill; globalPictureAspect = pictureAspect; return
        }
        TitlePicture.remember(fill: videoFill, aspect: pictureAspect, for: scope,
                              globalFill: globalVideoFill, globalAspect: globalAspect, defaults: store.playbackDefaults)
    }

    /// User picks save explicitly; load/sync assign the state directly and never save (#8257).
    private func pickVideoFill(_ fill: VideoFill) { videoFill = fill; rememberTitlePicture() }
    private func pickPictureAspect(_ aspect: PictureAspect) {
        pictureAspect = aspect
        // By hand, so no bucket is applied over it; with the bucket known, the pick is that shape's ratio
        // from now on, and the title follows the bucket rather than pinning its own (#10776).
        aspectLock.pickedByHand(aspect)
        if aspectByOrientation, let orientation = aspectLock.orientation {
            PictureAspect.remember(aspect, for: orientation)
        }
        rememberTitlePicture()
    }
    private var videoFillBinding: Binding<VideoFill> { Binding(get: { videoFill }, set: { pickVideoFill($0) }) }
    private var pictureAspectBinding: Binding<PictureAspect> { Binding(get: { pictureAspect }, set: { pickPictureAspect($0) }) }
    @State private var showsDanmakuList = false
    @State private var showsDanmakuSettings = false
    @State private var writesDanmaku = false
    @State private var showsSubtitleSettings = false
    @State private var showsSkip = false
    /// Subtitle & Sound Sync (`SyncPanel`): over the picture at the top in full screen, a sheet under a watch page's player.
    @State private var showsSync = false
    @State private var syncStart: SyncKind?
    @State private var showsEpisodes = false
    /// Change Source's list of the other sources (#3981).
    @State private var showsSources = false
    @State private var showsChannels = false
    /// The live channel's program guide (#4170).
    @State private var showsGuide = false
    private var waitingWithLines: PlaybackWaitContent? {
        guard var content = waiting else { return nil }
        let episodes = $showsEpisodes, channels = $showsChannels, inChannelList = content.linesInChannelList
        content.openLines = {
            withAnimation(.snappy(duration: 0.3)) { if inChannelList { channels.wrappedValue = true } else { episodes.wrappedValue = true } }
        }
        // The wait's words keep off the controls' bottom rows while they show, the first load's as well as a stall's
        // (`PlaybackWaitContent.controlsTop`, #8439).
        if let top = PlaybackWaitPlacement.wordsTop(controlsShow: chromeVisible && !locked, bottomRows: showsTransport,
                                                     topRowBottom: Double(topRowBottom)) {
            content.controlsTop = CGFloat(top)
        }
        return content
    }
    /// The player panel (`PlayerPanel`): open, the page it opened on, and the sheet or prompt it asked for as it closed.
    @State private var showsPanel = false
    @State private var panelStart: PlayerPanelPage?
    @State private var panelAction: PlayerPanelAction?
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
    /// Touching and holding the picture plays faster while the finger is down, or after sliding down kept it.
    @State private var boost: SpeedBoost?
    /// A kept speed's label fades a few seconds after it shows (#4328); see `revealBoostLabel`.
    @State private var boostLabelFaded = false
    @State private var boostFadeTask: Task<Void, Never>?
    /// The slide hint under a held speed fades a few seconds in (#9622); see `revealBoostLabel`.
    @State private var boostHintFaded = false
    @State private var boostHintTask: Task<Void, Never>?
    @State private var keyboardBoost = false
    @State private var holding = false
    /// The seek bar's handle is held: the row above it, the middle buttons and the lock make way for the frame from
    /// that point (#1600), which reaches them on an iPhone held sideways.
    @State private var scrubbingBar = false
    @StoredSetting(SpeedBoost.key) private var holdSpeed = SpeedBoost.standard
    @AppStorage(PlaybackInfo.key) private var showsPlaybackInfo = false
    @StoredSetting(NetworkSpeedReadout.key) private var showsNetworkSpeed = false
    @StoredSetting(NetworkSpeedReadout.alwaysKey) private var alwaysShowsNetworkSpeed = NetworkSpeedReadout.alwaysStandard
    /// The full-screen top row's height, which the info panel keeps clear of while the controls show.
    @State private var topRowHeight: CGFloat = 44
    /// Where the full-screen top row ends, from the top of the screen (the wait's words go under it).
    @State private var topRowBottom: CGFloat = 0
    /// Double taps on a side skip (YouTube); the run's total shows on that side for a moment.
    @State private var taps = PictureTaps()
    @State private var skipped: (forward: Bool, total: Double)?
    @State private var skippedTask: Task<Void, Never>?
    /// A single tap waits `PictureTaps.interval` for a second tap before toggling the controls (#2148).
    @State private var tapTask: Task<Void, Never>?
    /// Sliding sideways across the picture: where the slide began.
    @State private var swipeStart: Double?
    /// How far the seek swipe had moved at its last step: each step adds its own distance at the speed it moved (#2580).
    @State private var swipeMoved: CGFloat = 0
    /// The slide began with the controls up: their own seek bar follows it, held up as a drag on it holds it (#4272).
    @State private var swipeOnBar = false
    /// The frame above the handle while sliding or dragging (#4280); off, only the bar and the time show.
    @StoredSetting(ScrubPreview.thumbnailsKey) private var scrubThumbnails = true
    /// Sliding up or down: the brightness on the left, the volume on the right, from where the slide began.
    @StoredSetting(PictureLevel.key) private var slidesLevels = true
    /// Or going to the next or the previous episode, where there is one (`PictureSlide`).
    @StoredSetting(PictureSlide.episodesKey) private var slidesEpisodes = false
    @StoredSetting(PictureSlide.rightEpisodesKey) private var slidesRightEpisodes = false
    /// An episode slide is under way, and what it says so far.
    @State private var slidingEpisodes = false
    @State private var episodeSlide: EpisodeSlide?
    @State private var channelSlide = LiveChannelSlide()
    @State private var edgeSlide = EdgeBackSlide()
    @State private var slidingChannel = false
    /// What two taps do (#3360): play or pause as it starts (#1745), so the sides don't skip.
    @StoredSetting(PictureDoubleTap.key) private var doubleTapChoice = PictureDoubleTap.standard()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// The double tap's action here: Full Screen where there is a page to go back to, or a picture to turn
    /// (a standalone player — live TV among them — is already full screen, and turning it is its full screen,
    /// #8692), Seek only with a timeline (not live TV); otherwise none, so a double tap never pauses unless
    /// Play/Pause is chosen (#3880).
    private var doubleTap: PictureDoubleTap {
        doubleTapChoice.effective(canToggleFullScreen: toggleFullScreen != nil || canRotate, canSeek: seekable || !showsTransport,
                                  playingElsewhere: playingOn != nil)
    }
    /// The picture can be turned, as the rotate button turns it. Hiding that button doesn't take the gesture
    /// with it, so this doesn't ask `showsRotateButton`.
    private var canRotate: Bool {
        !inline && PlayerOrientation.available && (horizontalSizeClass == .compact || verticalSizeClass == .compact)
    }
    /// Two taps on a side skip right now: Seek is chosen, and the picture takes taps (not cast, not floating,
    /// and not under VoiceOver, which can't reach the tap zones).
    private var tapsSkip: Bool { doubleTap == .seek && !pip.active && !voiceOver }
    /// Which buttons the controls show (#3358), and the Save Frame button across from the lock (#2182).
    @StoredSetting(PlayerButtons.airPlayKey) private var showsAirPlayButton = true
    @StoredSetting(PlayerButtons.pictureSizeKey) private var showsPictureSizeButton = false
    @StoredSetting(PlayerButtons.pictureAspectKey) private var showsPictureAspectButton = false
    @StoredSetting(PlayerButtons.danmakuKey) private var showsDanmakuButton = true
    @AppStorage(DanmakuArea.key) private var danmakuArea = DanmakuArea.standard
    @StoredSetting(PlayerButtons.subtitlesKey) private var showsSubtitlesButton = true
    @StoredSetting(PlayerButtons.speedKey) private var showsSpeedButton = true
    @StoredSetting(PlayerButtons.episodesKey) private var showsEpisodesButton = true
    @StoredSetting(PlayerButtons.rotateKey) private var showsRotateButton = true
    @StoredSetting(PlayerButtons.saveFrameKey) private var showsSaveFrameButton = false
    @StoredSetting(PlayerButtons.favoriteKey) private var showsFavoriteButton = false
    @StoredSetting(PlayerButtons.sourceKey) private var showsSourceButton = false
    @StoredSetting(PlayerButtons.skipKey) private var showsSkipButton = false
    @StoredSetting(PlayerButtons.audioKey) private var showsAudioButton = false
    @StoredSetting(MiniProgress.key) private var showsMiniProgress = false
    @StoredSetting(TimeBesideBar.key) private var timeBesideBar = false
    @StoredSetting(FinishTime.key) private var showsFinishTime = false
    /// Leaving the app keeps the sound playing instead of floating the picture (#2968).
    @StoredSetting(BackgroundSound.key) private var playsSoundInBackground = false
    /// The lock button's edge (#1922), the tags over the seek bar (#1534) and Picture in Picture (#1731), from Settings.
    @StoredSetting(LockButtonSide.key) private var lockSide = LockButtonSide.left.rawValue
    @StoredSetting(PlaybackTags.key) private var showsTags = true
    @StoredSetting(PlaybackTags.alwaysKey) private var alwaysShowsTags = false
    @StoredSetting(TitleArtwork.alwaysKey) private var alwaysShowsTitleArtwork = false
    @StoredSetting(PlaybackTags.bottomLeftKey) private var tagsOnBottomLeft = false
    @StoredSetting(PlaybackTags.cornerKey) private var tagsCornerChoice = ""
    private var tagsCorner: PlaybackTags.Corner {
        PlaybackTags.Corner(rawValue: tagsCornerChoice) ?? (tagsOnBottomLeft ? .bottomLeft : .bottomRight)
    }
    @StoredSetting(PictureInPicturePreference.key) private var allowsPictureInPicture = true
    /// Locking the device pauses the video even with either of those on (#8520). Off unless turned on.
    @StoredSetting(LockPause.key) private var pausesOnLock = false
    /// Pauses non-live playback while the player's settings panel is open (#9089). Off unless turned on.
    @StoredSetting("player.pauseOnSettings") private var pausesOnSettings = false
    @State private var pausedForPanel = false
    /// The playing episode's title, and the episode it is of (`readEpisodeTitle`).
    @State private var episodeTitle: String?
    @State private var titledEpisode: String?
    /// Paused by leaving the app with Picture in Picture and Play Sound in Background both off (#6454), or by
    /// locking the device with Pause When Locked on (#8520): coming back plays on, as the viewer left it.
    @State private var pausedWhenLeft = false
    /// Audio Only for this sitting (`AudioOnlyPlayback`): the picture is put away and only the sound
    /// plays, here, locked and with the app left. Not a setting: the next episode keeps it, and a
    /// player screen made again starts with its picture.
    @State private var audioOnly = false
    @State private var level: (volume: Bool, start: Double, value: Double)?
    @State private var leveling = false
    @State private var levelTask: Task<Void, Never>?
    /// The system's volume slider, on screen only around a slide, which keeps the system's own volume overlay away.
    @State private var systemVolume = MusicVolumeSlider.SystemSlider()
    @State private var mountsVolume = false
    @State private var keyboardVolume: Double?
    /// The screen's brightness before the first slide changed it, put back when the player closes.
    @State private var brightnessBefore: CGFloat?
    /// Full screen, the controls and every touch on the picture can be locked, so a hand on the screen doesn't skip or
    /// pause. A tap then shows the lock button alone for a moment.
    @State private var locked = false
    /// Incremented on each touch-triggered skip forward/back to fire a soft haptic (#9231).
    @State private var skipHaptic = 0
    @State private var showsLock = false
    @State private var lockTask: Task<Void, Never>?
    /// The episode that Next, or the end of this one, asked for and its source couldn't give: said over the picture for
    /// a moment. Only the options menu and the episode list said so, and the button seemed to do nothing (#865).
    @State private var episodeFailure: EpisodeFailure?
    @State private var episodeFailureTask: Task<Void, Never>?
    @State private var askedEpisode = ""

    @StoredSetting(PictureShift.key) private var pictureShift = 0.0
    private var presentation: PicturePresentation { PicturePresentation(fill: videoFill, aspect: pictureAspect) }
    /// How the picture is drawn: as pinched, else moved up or down at Fill (#5120), which is the state a pinch to Fill
    /// and a slide reach, so the subtitles follow it and no gap shows past the picture's edges.
    private var shownZoom: PictureZoom? {
        if let zoom { return zoom }
        guard videoFill == .fill, !inline, !pip.active, playingOn == nil else { return nil }
        return PictureShift.zoom(pictureShift, picture: zoomPictureSize, in: pictureArea)
    }
    /// Where the picture rests at `fill`, as a zoom: a pinch starts and ends there.
    private func restingZoom(_ fill: VideoFill) -> PictureZoom {
        guard fill == .fill else { return PictureZoom() }
        return (inline ? nil : PictureShift.zoom(pictureShift, picture: zoomPictureSize, in: pictureArea)) ?? PictureZoom(scale: fillScale)
    }

    /// The picture and what is drawn over it; `playbackView` adds the rest. In one expression the compiler gave up on them.
    private var pictureView: some View {
        let resting = shownZoom
        let picture = resting == nil ? presentation : PicturePresentation(fill: .fit, aspect: pictureAspect)
        // Boxed: unoptimized, each modifier below kept its own copy of the whole ZStack on the stack (512 KB), and with
        // the controls under it a Debug build ran past the iPhone main thread's 1 MB as playback started (12-02).
        return AnyView(ZStack {
            PlayerLayerView(player: session.player, gravity: picture.gravity, zoomed: resting != nil, pip: pip) { session.setDisplayReady($0) }
                .pictureFrame(picture)
                .pictureZoom(resting).playerBleed(!inline)
                // Picture in Picture shows only the player's layer, so AVPlayer draws the subtitles there and the
                // ML enhancer steps aside while PiP runs.
                .onChange(of: pip.active) { _, active in session.subtitles.native = active }
                // Nor while only the sound plays in the background (#2968), or in Audio Only: there is
                // no screen to draw on.
                .onChange(of: pip.active || scenePhase == .background || audioOnly) { _, away in session.enhancer.suspended = away }
                // Playing in its window or on another device: the seek bar's preview opens no second reader (#1600).
                .onChange(of: pip.active || playingOn != nil, initial: true) { _, away in clock.streamPreviews = !away }
                .onChange(of: scrubThumbnails, initial: true) { _, on in clock.makesPreviews = on }
                .onChange(of: AudioOnlyPlayback.startsPictureInPictureWhenLeaving(allowed: allowsPictureInPicture,
                                                                                   backgroundSound: playsSoundInBackground,
                                                                                   audioOnly: audioOnly), initial: true) { _, starts in
                    pip.startsWhenLeaving = starts
                }
                // A video player's sound stops with the app unless asked to go on; the picture's layer stays, so it
                // is there again on return. Audio Only asks for this video alone, without the setting.
                .onChange(of: AudioOnlyPlayback.keepsSoundInBackground(backgroundSound: playsSoundInBackground, audioOnly: audioOnly),
                          initial: true) { _, on in
                    session.player.audiovisualBackgroundPlaybackPolicy = on ? .continuesIfPossible : .automatic
                }
                // Audio Only and the floating window are two answers to leaving: choosing the sound
                // closes the window, and the window's button goes away while the sound alone plays.
                // mpv drops its video track (`MPVPlayback.setAudioOnly`); AVPlayer's layer stays under
                // the placeholder, so the picture is there at once when Audio Only goes off.
                .onChange(of: audioOnly) { _, on in
                    if on, pip.active { pip.toggle() }
                    session.mpv?.setAudioOnly(on)
                    Diagnostics.shared.record(.info, "player", "Audio Only \(on ? "on" : "off") engine=\(session.mpv?.engine.rawValue ?? "avplayer")")
                }
                // With none of them on, leaving the app or locking the phone pauses the video (#6454): `.automatic` alone
                // let it play on as background sound, Dynamic Island and all. A floating window, a cast or AirPlay
                // carries on, and a video the viewer had already paused stays paused on return. Through
                // `pausePlayback`, so the mpv engine pauses too, not only AVPlayer.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        guard AudioOnlyPlayback.pausesWhenLeaving(pictureInPictureAllowed: allowsPictureInPicture,
                                                                  backgroundSound: playsSoundInBackground, audioOnly: audioOnly,
                                                                  pictureInPictureActive: pip.active,
                                                                  playingElsewhere: playingOn != nil || session.player.isExternalPlaybackActive,
                                                                  paused: session.paused) else { return }
                        pausedWhenLeft = true
                        session.pausePlayback()
                    } else if phase == .active, pausedWhenLeft {
                        pausedWhenLeft = false
                        if session.paused { session.togglePlayback() }
                    }
                }
                // With Pause When Locked on, locking pauses too when the sound or the window would carry on (#8520).
                // iOS says so only as protected data going away (a device with a passcode, a moment after the screen
                // goes dark). Paused by leaving the app already, there's nothing to do.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    // Audio Only was chosen for listening with the screen locked: it stands over
                    // Pause When Locked for this video, or locking would end what it was turned on for.
                    guard !audioOnly else { return }
                    let moment = LockPause.Moment(isOn: pausesOnLock, playing: !session.paused, away: scenePhase != .active,
                                                  playingElsewhere: playingOn != nil || session.player.isExternalPlaybackActive)
                    guard case .pauses = LockPause.outcome(moment) else { return }
                    pausedWhenLeft = true
                    session.pausePlayback()
                    Diagnostics.shared.record(.info, "player", "Paused on lock pip=\(pip.active)")
                }
                .onChange(of: presentation, initial: true) { _, picture in ExternalDisplay.shared.presentation = picture }
            // The mpv engine's picture, when it plays the file instead of AVPlayer (`MPVPlayback`).
            if let mpv = session.mpv {
                MPVSurface(playback: mpv, gravity: picture.gravity)
                    .pictureFrame(picture)
                    .pictureZoom(resting).playerBleed(!inline)
                    .allowsHitTesting(false)
            }
            // The enhanced picture covers the layer's own, under everything else.
            // Bled outside the zoom's clip, as the layer is, so the clip is the whole screen's and not the safe area's.
            EnhancedVideoSurface(enhancer: session.enhancer, fills: picture.gravity == .resizeAspectFill,
                                 stretches: picture.gravity == .resize, bleeds: false)
                .pictureFrame(picture)
                .pictureZoom(resting).playerBleed(!inline)
            if showsDanmaku {
                // In a view of its own, the only one that reads the comments: a live room's chat adds some every moment,
                // and read here they ran this whole body again each time, which rebuilt an open options menu — it jumped
                // back to its top and flickered while it was scrolled (#4501, #5041, #5010).
                PlayerDanmakuLayer(session: session)
                    // Across the whole width, but below the Dynamic Island and above the home indicator when upright.
                    .playerBleed(!inline, edges: .horizontal)
            }
            // Fill and zoom keep Fit's text size and use the visible part of the picture for placement (#4187).
            SubtitleOverlay(cues: session.subtitles, fills: videoFill == .fill, stretches: presentation.stretchesToScreen,
                            keepsFitSize: true, zoom: resting, aspectRatio: pictureAspect.ratio)
                .playerBleed(!inline)
            if pip.supported {
                PictureInPictureFeedChoice(session: session, pip: pip, showsDanmaku: showsDanmaku)
            }
            // The artwork, and the video coming in through its dots (PlaybackWaitLayer).
            if inline {
                // On a watch page: the cover across the player, blurred, as before it started; the full-screen
                // player keeps its own wait.
                PlaybackWaitLayer(waiting: waiting) { waiting in
                    WatchCoverBackdrop(poster: waiting.artwork.poster, headers: waiting.artwork.headers, loading: session.error == nil)
                } stall: { waiting in
                    WaitSpinner(status: waiting.state)
                }
            }
            if pip.active { pipPlaceholder }
            Group {
                if audioOnly, !pip.active {
                    ListeningScreen(title: channel.name, artwork: nowPlayingArtwork, compact: inline, behindControls: chromeVisible && !locked)
                        .playerBleed(!inline)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: audioOnly)
            if playingOn != nil { Color.black.playerBleed(!inline) }
            // A tap on the picture shows or hides the controls; a tap on a control keeps them up (see `rows`).
            // Two taps on a side skip, touching and holding plays faster, and sliding sideways seeks.
            pictureGestures
            .playerBleed(!inline)
            // A zoom is for one shape of the player: turned, or resized in Split View, it goes back to the Picture Size.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if abs(size.width - pictureArea.width) > 1 || abs(size.height - pictureArea.height) > 1 { zoom = nil; pinchStart = nil; moveStart = nil }
                pictureArea = size
                applyQAZoom()
            }
            // Moved to its new frame at once, not animated with a watch page going full screen: on iOS 26 the animated
            // move left the UIKit view's host with a shifted bounds origin, and no tap reached the recognizers after
            // it, so the controls never came back and there was no way out but leaving the app (#729, #766, #767).
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
            // The full-screen wait over the gestures: everything but the line hint lets touches through (#5117).
            // Not over the PiP or Play On placeholders, which covered it when it sat under them.
            if !inline && !pip.active && playingOn == nil {
                PlaybackWaitLayer(waiting: waitingWithLines) { $0.view } stall: { $0.view }.playerBleed(true)
            }
            if mountsVolume {
                MusicVolumeSlider.HiddenVolumeView(system: systemVolume).frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
                    .onAppear { if let keyboardVolume { systemVolume.set(keyboardVolume) } }
            }
            boostLabel
            statusCorner
            tagsCornerView
            titleArtworkCornerView
            skippedLabel
            swipeLabel
            levelLabel
            episodeSlideLabel
            LiveChannelSlideCard(slide: channelSlide, inline: inline)
            EdgeBackMark(slide: edgeSlide).playerBleed(!inline)
            episodeFailureLabel
            FrameSaverNotice(saver: frames, top: inline ? (chromeVisible ? 58 : 10) : chromeVisible ? 112 : 24)
                .animation(.easeOut(duration: 0.2), value: chromeVisible)
            if let playingOn {
                if CastController.shared.device?.name == playingOn {
                    // Never taller than the player itself: a taller panel stretches the stack and lifts the
                    // controls' top row into the status bar on a watch page (#5770).
                    CastPanel(compact: inline) { playHereFromTV() }
                        .frame(maxHeight: inline ? max(pictureArea.height, 1) : .infinity)
                } else {
                    PlayOnPlaceholder(receiver: playingOn) {
                        self.playingOn = nil
                        if session.paused { session.togglePlayback() }
                    }
                }
            }
            // Part of the controls (#1446): below their top row, and gone with them, so the picture is the viewer's
            // again a few seconds after a tap. On a watch page, too small for both, the controls take its corner and
            // it comes back with the bare picture.
            if showsPlaybackInfo && session.error == nil && session.showsPicture && !pip.active && playingOn == nil
                // On the inline/small player the panel shows whenever the controls are hidden — including
                // during a seek, when the swipe label (or the tap-skip overlay, or the scrubber) is already
                // over the small picture (#3397). Hide it while any seek is in progress there.
                && (inline ? !chromeVisible && swipeStart == nil && skipped == nil && !scrubbingBar : chromeVisible && !locked) {
                PlaybackInfoPanel(session: session)
                    .padding(inline ? 8 : 16)
                    .padding(.top, inline ? 0 : topRowHeight + 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            } else if !pip.active && playingOn == nil {
                // The drive gave its transcoded copy, not the file: said once, as it starts. Not over the info panel,
                // which has the same line.
                DriveCopyNotice(session: session, top: inline ? 8 : topRowHeight + 12)
                    .animation(.smooth(duration: 0.25), value: session.playerNotice)
            }
            // The network speed line (#2261): the top corner across from the info panel, under the top row while the
            // controls show, and up in the corner while they don't. Always Show off (#7642), it goes with the
            // controls instead, as the time, battery and Video Info do.
            if NetworkSpeedReadout.shows(shown: showsNetworkSpeed, always: alwaysShowsNetworkSpeed,
                                          controls: chromeVisible && !locked)
                && session.error == nil && !pip.active && playingOn == nil && !(compactCorner && (!chromeVisible || locked)) {
                PlaybackSpeedReadout(session: session)
                    .padding(inline ? 8 : 16)
                    // Under the time and battery when Always Show keeps them in the corner, on whichever
                    // side Show on Top Left puts them (#11832).
                    .padding(.top, inline ? 0 : chromeVisible && !locked ? topRowHeight + 12
                             : showsStatus && alwaysShowsStatus ? 40 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: speedUnderStatusOnLeft && (!chromeVisible || locked) ? .topLeading : .topTrailing)
                    .animation(.smooth(duration: 0.25), value: chromeVisible)
            }
            // Faded out, the controls take no touches (a view at opacity 0 isn't hit). Hit testing isn't turned off as they
            // fade: on iOS 17 that closes a menu opened from them, so the Subtitles menu shut 3 s after the last tap (#1449).
            // The wait's fades below are the wait layer's: in them the controls' rows crossfaded from the seek bar's form to the
            // loading form, so Next Episode showed the step buttons twice, and the old play button over the dots (#5119).
            // Behind the docked panel they hide and take no taps; they come back as it closes.
            // Two sets of controls while people try the new one (`usesNewControls`).
            if usesNewControls {
                PlayerControlsView(clock: clock, state: controlsState, actions: controlsActions, leaves: controlLeaves,
                                   picture: NewPlayerControls.ownsPicture ? pictureGestures : nil)
                    // It fades its own parts. Animated by SwiftUI with a watch page going full screen, a UIKit view here stopped
                    // taking touches (#729), as the gestures above would.
                    .transaction { $0.animation = nil }
                    .background {
                        // Esc closes the panel while it is open (`PlayerPanel`), not the player under it.
                        Button("", action: close).keyboardShortcut(showsPanel || panelDocked ? nil : .cancelAction).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                    }
            } else {
                controls.animation(nil, value: waiting == nil).animation(nil, value: waiting?.starting)
                    // They fade in as they fade out (#4530), as the new controls do: a tap showed them at once. Only the
                    // opacity: the rows inside must not animate with it (#5119).
                    .animation(.easeInOut(duration: 0.25)) { $0.opacity(chromeVisible && !locked && !panelDocked ? 1 : 0) }
                    .allowsHitTesting(!locked && !panelDocked)
                if !inline && !panelDocked { lockButton }
                if !inline && !panelDocked && showsSaveFrameButton { saveFrameButton }
            }
            // Over both sets of controls, which take the touches under them.
            Group {
                if audioOnly, !pip.active, !locked, !chromeVisible, !panelDocked, playingOn == nil, session.error == nil, waiting == nil {
                    ListeningControls(compact: inline, offersEnd: !session.isLive) { audioOnly = false }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: chromeVisible)
            .animation(.easeInOut(duration: 0.35), value: audioOnly)
            // With the controls hidden, a mini progress bar along the bottom edge, so playback and buffering
            // stay readable over the bare picture (#8240, #7799). It stands over both sets of controls, so
            // the previous player and the new one (Beta) behave the same; a slide across the picture brings
            // its own slim bar instead, and live, casting, PiP and a watch page keep the edge clear.
            if showsMiniProgress && !inline && !panelDocked && !pip.active && playingOn == nil && seekable && showsTransport
                && (!chromeVisible || locked) && swipeStart == nil && !scrubbingBar {
                MiniProgressBar(clock: clock, playing: !session.paused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .playerBleed(true, edges: [.horizontal, .bottom])
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: chromeVisible)
            }
            // Over everything, under the top row while it shows: the subtitles at the bottom stay in view.
            Group {
                if showsSync && !inline {
                    SyncPanel(session: session, start: syncStart) { showsSync = false }
                        .syncPanelPlacement(top: chromeVisible && !locked ? topRowHeight + 8 : 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: showsSync)
            // The player panel docked beside the picture (`PlayerPanel`); upright and on a watch page it is a sheet.
            if showsPanel && !panelInSheet {
                // `zIndex`: a view on its way out is drawn under the ones that stay. The closing panel went behind the
                // picture at once and showed only beside it, a strip by the Dynamic Island (#9778).
                PlayerPanelBackdrop(close: closePanel).transition(.opacity).zIndex(1)
                PlayerPanelDock(close: closePanel) { panel(docked: true) }
                    .transition(.move(edge: .trailing)).zIndex(1)
            }
            // The live channels in the same place (#7302): in landscape their sheet covered the whole picture.
            if showsChannels && !panelInSheet {
                PlayerPanelBackdrop(close: closeChannels).transition(.opacity).zIndex(1)
                PlayerPanelDock(close: closeChannels) { PlayerChannelsSheet(channel: channel, session: session, undock: closeChannels) }
                    .transition(.move(edge: .trailing)).zIndex(1)
            }
            // The episodes beside the picture too (#9165, #5531): their page-sized sheet covered it whole in
            // landscape, so choosing an episode meant losing sight of the one playing.
            if showsEpisodes && !panelInSheet {
                PlayerPanelBackdrop(close: closeEpisodes).transition(.opacity).zIndex(1)
                PlayerPanelDock(close: closeEpisodes) { PlayerEpisodesSheet(channel: channel, undock: closeEpisodes) }
                    .transition(.move(edge: .trailing)).zIndex(1)
            }
        }
        // Liquid Glass or Classic (`PlayerControlsStyle`), for every button and label in the player.
        .playerControlsStyle())
        // In with a fade; out at once, so the first frame replaces the wait with no pause or crossfade.
        .animation(waiting == nil ? nil : .easeInOut(duration: 0.7), value: waiting == nil)
        .animation(waiting?.starting == true ? .easeInOut(duration: 0.4) : nil, value: waiting?.starting)
        // A player of its own screen turns once, when its picture's size is known: a download to its picture's shape, as
        // before, and with Settings' Full Screen Orientation on Landscape or Portrait (#6813) any video that way.
        // Portrait Playback for Offline Downloads has turned a download upright already; the rotate button, once
        // pressed, decides for the rest of the player.
        .onChange(of: session.showsPicture ? session.subtitles.pictureSize : .zero, initial: true) { _, size in
            let orientation = FullScreenOrientation.current()
            let download = channel.url.scheme == DownloadLibrary.scheme
            guard !decidedCacheOrientation, layout == .screen, download || orientation != .automatic,
                  !DownloadPortraitPlayback.startsPortrait(for: channel.url),
                  PlayerOrientation.available, horizontalSizeClass == .compact || verticalSizeClass == .compact,
                  size.width > 0, size.height > 0 else { return }
            decidedCacheOrientation = true
            if let landscape = orientation.screenPlayerLandscape(pictureSize: size, download: download) {
                PlayerOrientation.set(landscape: landscape)
            }
        }
        // The seek bar follows whichever engine plays (`MPVPlayback`).
        .onChange(of: session.mpv.map(ObjectIdentifier.init)) { _, _ in
            if let mpv = session.mpv { clock.attach(mpv) } else { clock.attach(session.player) }
            // The next episode may play in another engine: Audio Only, chosen for the sitting, follows it.
            if audioOnly { session.mpv?.setAudioOnly(true) }
        }
        .onAppear { loadTitlePicture() }
        .onChange(of: channel.skipScope) { _, _ in loadTitlePicture() }
        // The next video decides its bucket afresh: its shape may be the other one (#10776).
        .onChange(of: channel.id) { _, _ in aspectLock.reset(); loadTitlePicture() }
        .onChange(of: session.showsPicture ? session.subtitles.pictureSize : .zero, initial: true) { _, size in
            aspectSizeArrived(size)
        }
        .onChange(of: globalVideoFill) { _, _ in syncGlobalPicture() }
        .onChange(of: globalPictureAspect) { _, _ in syncGlobalPicture() }
        .onChange(of: aspectByOrientation) { _, _ in syncGlobalPicture() }
        .onAppear {
            // Whichever engine is already playing: `onChange` above only fires when the engine changes, so a
            // screen shown again over an mpv/AetherEngine session (back from Picture in Picture, say) attached
            // the seek bar to the empty AVPlayer and it sat at 0 until the next episode.
            if let mpv = session.mpv { clock.attach(mpv) } else { clock.attach(session.player) }
            nowPlaying.start(session)
            nowPlaying.update(title: channel.name, session: session)
            tvBrowser.start()
            CastController.shared.refresh()
            if let chosen = PlayerBrightness.chosen, let screen, brightnessBefore == nil {
                brightnessBefore = screen.brightness; screen.brightness = chosen
            }
            #if DEBUG
            qaSlide()
            #endif
        }
        .onDisappear {
            #if os(iOS)
            PlayerOrientation.hold(false)
            #endif
            cancelPendingTap()
            clock.detach()
            // Floating in Picture in Picture, the video plays on and keeps Now Playing (`FloatingPlayback.end`
            // stops it when the window closes); closing the screen alone must not take the Lock Screen away.
            nowPlaying.release(session, keepsPlaying: FloatingPlayback.shared.holds(session))
            // Audio Only ends with the screen: the engine gets its picture back and AVPlayer goes
            // back to what the setting says, so a session kept for Picture in Picture is as it was.
            if audioOnly {
                session.mpv?.setAudioOnly(false)
                session.player.audiovisualBackgroundPlaybackPolicy = playsSoundInBackground ? .continuesIfPossible : .automatic
            }
            tvBrowser.stop(); CastController.shared.detach(advancing: store.playing != nil)
            // After the cast detach above, which restores the idle timer it saved (#7481).
            UIApplication.shared.isIdleTimerDisabled = false
            if let brightnessBefore { screen?.brightness = brightnessBefore }
        }
    }

    private var playbackView: some View {
        pictureView
        // The picture plays in a layer of our own, so nothing holds auto-lock off while it plays
        // (#7481): hold it while playing or loading, let it go on pause or failure.
        // In Audio Only the screen may lock as a music app's does: the sound carries on locked.
        .onChange(of: !session.paused && session.error == nil && !audioOnly, initial: true) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
        }
        // Played here again (the Lock Screen, say): the other device no longer has it to itself.
        .onChange(of: session.paused) { _, paused in
            guard !paused else { return }
            // The next episode is opening on its way to the TV (#11807): its local start doesn't call the cast off.
            guard CastController.shared.pendingNext == nil else { return }
            if let boost, boost.locked { session.setBoost(Float(boost.rate)) }
            playingOn = nil
            // Played here again (the Lock Screen, say): the TV stops, as Play Here would.
            if CastController.shared.device != nil { Task { await CastController.shared.stop() } }
        }
        // The next episode follows the last one to the TV it ended on (#11807), controls showing or not.
        .castCarryOn(channel: channel, session: session, sent: { playingOn = $0 }, failed: { playingOn = nil })
        .onChange(of: nowPlayingState, initial: true) { nowPlaying.update(title: channel.name, session: session) }
        // The hardware volume buttons ask for sound, as sliding on the picture does: a muted video unmutes
        // (#7062, #8716). The first reading is only remembered, so Start Muted still starts muted.
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { volume in
            // Plugging in headphones changes the reading too, without a button pressed: only the same route's counts.
            let route = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
            if let last = lastOutputVolume, last != volume, route == lastOutputRoute, session.muted { session.player.isMuted = false }
            lastOutputVolume = volume
            lastOutputRoute = route
        }
        .onChange(of: nowPlayingArtwork, initial: true) { _, artwork in nowPlaying.show(artwork, session: session) }
        .sensoryFeedback(trigger: episodeSlide?.ready) { _, ready in ready == true ? .selection : nil }
        // Pausing ends the faster speed in the session; another episode or quality plays at the chosen one.
        .onChange(of: session.boost == nil) { _, ended in if ended, boost?.locked != true { boost = nil; keyboardBoost = false } }
        // A kept speed carries into the next episode (#4626); one that wasn't kept ends here.
        .onChange(of: clock.item) {
            if let boost, boost.locked { session.setBoost(Float(boost.rate)) } else { endBoost() }
        }
        .onChange(of: zoomOwner) { old, new in zoomOwnerChanged(from: old, to: new) }
        .onChange(of: store.resolvingEpisode?.name) { _, name in
            if let name { askedEpisode = name; showEpisodeFailure(nil) }
        }
        .onChange(of: store.episodeError) { _, reason in showEpisodeFailure(reason) }
        .sensoryFeedback(trigger: boost) { old, new in
            guard let new else { return nil }
            guard let old else { return .impact(weight: .light) }
            return new.locked != old.locked ? .impact(weight: .medium) : new.rate != old.rate ? .selection : nil
        }
    }

    var body: some View {
        playbackView
        #if DEBUG
        // `-qaLockedBoost <rate>`: four seconds in, plays at that speed kept, as sliding down during a hold does (#4328).
        .task {
            // `-qaPlayerLandscape 1`: turned to landscape, as the rotate button does, for screenshots.
            if UserDefaults.standard.bool(forKey: "qaPlayerLandscape"), PlayerOrientation.available { PlayerOrientation.set(landscape: true) }
            let rate = UserDefaults.standard.double(forKey: "qaLockedBoost")
            guard rate > 0 else { return }
            try? await Task.sleep(for: .seconds(4))
            for _ in 0..<40 where !boosts { try? await Task.sleep(for: .milliseconds(500)) }
            guard boosts else { return }
            var kept = SpeedBoost(rate: rate)
            kept.moved(x: 0, y: SpeedBoost.lockDistance)
            boost = kept
            session.setBoost(Float(kept.rate))
        }
        #endif
        .sensoryFeedback(.impact(weight: .medium), trigger: locked)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: skipHaptic)
        // Full screen, the status bar stays hidden, controls or not: with it came the Dynamic Island's Now Playing
        // activity over the picture each time the controls showed (#1149). The controls have the time and battery of
        // their own (`statusBadge`, `titleStatus`), so a long video doesn't hide the time (#901). A watch page shows
        // the status bar above it.
        .statusBarHidden(!inline)
        // A failure, or a watch page's player back from full screen, has controls to reach.
        .onChange(of: session.error != nil || inline) { _, unlock in if unlock { setLocked(false) } }
        .modifier(MobilePlayerKeyboard(enabled: keyboardEnabled, canPlay: showsTransport,
                                       canSeek: seekable, canBoost: boosts && !holding, item: clock.item.map(ObjectIdentifier.init),
                                       action: keyboardAction))
        .subtitleImport(files: $importsSubtitleFile, address: $asksSubtitleAddress, search: $searchesSubtitles, subtitles: session.externalSubtitles, slot: subtitleSlot)
        .playerEpisodesSheet(isPresented: Binding(get: { showsEpisodes && panelInSheet }, set: { if !$0 { showsEpisodes = false } }), channel: channel)
        .playerSourcesSheet(isPresented: $showsSources, channel: channel)
        .playerChannelsSheet(isPresented: Binding(get: { showsChannels && panelInSheet }, set: { if !$0 { showsChannels = false } }), channel: channel, session: session)
        .playerGuideSheet(isPresented: $showsGuide, channel: channel, session: session)
        #if DEBUG
        // `-qaPlayerGuide <seconds>` opens the program guide that long after each channel starts, for screenshots (#4170).
        .task(id: channel.id) {
            let delay = UserDefaults.standard.double(forKey: "qaPlayerGuide")
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { showsGuide = true }
        }
        // `-qaSync <seconds>` opens Subtitle & Sound Sync that long after the player opens (`SyncPanel.qaPick`).
        .task {
            let delay = SyncPanel.qaOpenAfter
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled, SyncPanel.offered(session) { openSync(SyncPanel.qaKind) }
        }
        // `-qaPlayerPanel <seconds>` opens the player panel (`PlayerPanel`) that long after the player opens, for screenshots;
        // `-qaPlayerPanelPage danmaku` on that page. `-qaPlayerFloat <seconds>` starts Picture in Picture, as its button does.
        .task {
            let float = UserDefaults.standard.double(forKey: "qaPlayerFloat")
            if float > 0 { try? await Task.sleep(for: .seconds(float)); if !Task.isCancelled { pip.toggle() } }
            let delay = UserDefaults.standard.double(forKey: "qaPlayerPanel")
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { openPanel(UserDefaults.standard.string(forKey: "qaPlayerPanelPage") == "danmaku" ? .danmaku : nil) }
        }
        // `-qaPlayerSkip <seconds>` opens the intro and outro sheet that long after the player opens, for screenshots.
        .task {
            let delay = UserDefaults.standard.double(forKey: "qaPlayerSkip")
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { showsSkip = true }
        }
        #endif
        .sheet(isPresented: $showsDanmakuList) {
            DanmakuListView(player: session.player, comments: session.danmaku, viewers: session.viewerDanmaku) { showsDanmakuList = false }
                .danmakuListPresentation().environment(store)
        }
        #if DEBUG
        .onChange(of: session.viewerDanmaku.sends) { _, open in
            if open, UserDefaults.standard.string(forKey: "qaDanmakuSend") != nil { writesDanmaku = true }
        }
        #endif
        // Clear, over the playing picture: only the bar above the keyboard shows.
        .fullScreenCover(isPresented: $writesDanmaku) {
            DanmakuComposer(model: session.viewerDanmaku, position: { session.currentSeconds }) { writesDanmaku = false }.playerSheetStatusBar()
        }
        .sheet(isPresented: $showsDanmakuSettings) {
            CatalogDanmakuSettingsView(model: session.catalogDanmaku, channelName: channel.name).playerSheet().environment(store)
        }
        .sheet(isPresented: $showsSkip) { EpisodeSkipSettingsView(session: session).playerSheet().environment(store) }
        .sheet(isPresented: $showsSubtitleSettings) { SubtitleSettingsSheet().playerSheetStatusBar() }
        .sheet(isPresented: Binding(get: { showsPanel && panelInSheet }, set: { if !$0 { closePanel() } }), onDismiss: runPanelAction) {
            panel(docked: false)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .playerSheet()
                .environment(store)
        }
        // A watch page's player is too small to hold the panel: it sits in a sheet under the picture instead.
        .sheet(isPresented: Binding(get: { showsSync && inline }, set: { if !$0 { showsSync = false } })) {
            SyncPanel(session: session, start: syncStart) { showsSync = false }
                .padding(12)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled)
                .presentationBackground(.clear)
        }
        .driveTVSignIn($tvSignIn) {}
        .environment(\.playerHidesStatusBar, !inline)
        // A sheet or prompt over the player holds the controls, as the seek bar does while held (#2341).
        .task(id: EpisodeTitleRead(episode: channel.historyContext?.episodeID, shown: chromeVisible)) { await readEpisodeTitle() }
        .onChange(of: presentationOpen) { _, open in
            hold(open)
            if !open { resumeAfterPanel() }
        }
        // Played by hand with the panel open: a pause after that is the viewer's own.
        .onChange(of: session.paused) { _, paused in if !paused { pausedForPanel = false } }
    }

    // MARK: Hardware keyboard

    private var keyboardEnabled: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && scenePhase == .active && !locked && !pip.active && playingOn == nil
            && !importsSubtitleFile && !asksSubtitleAddress && !searchesSubtitles && !showsEpisodes && !showsChannels && !showsGuide
            && !showsDanmakuList && !writesDanmaku && !showsDanmakuSettings && !showsSubtitleSettings && !showsSkip && !showsSync && !showsPanel && !showsSources && !WatchTogether.shared.chatOpen
    }

    /// A sheet or prompt opened from the controls: the controls stay until it closes, then count down again (#2341).
    /// The hide timer only knows the context menu (`OpenMenu`); a sheet over the player left the controls to fade
    /// under it, so the viewer came back to a bare picture. The same set the hardware keyboard treats as "something
    /// is presented" (`keyboardEnabled`).
    private var presentationOpen: Bool {
        showsDanmakuList || writesDanmaku || showsDanmakuSettings || showsSubtitleSettings || showsSkip || showsSync || showsEpisodes || showsChannels || showsGuide
            || importsSubtitleFile || asksSubtitleAddress || searchesSubtitles || tvSignIn != nil || showsPanel || showsSources
    }

    private func keyboardAction(_ action: PlaybackKeyboard.Action) {
        cancelPendingTap()
        switch action {
        case .playPause: session.togglePlayback(); poke()
        case .seek(let seconds): session.skip(seconds); poke()
        case .mute: session.player.isMuted.toggle(); poke()
        case .beginBoost:
            guard boosts, !holding else { return }
            let started = SpeedBoost(rate: SpeedBoost.isOn(holdSpeed) ? holdSpeed : SpeedBoost.standard)
            keyboardBoost = true
            boost = started
            session.setBoost(Float(started.rate))
            hideChrome()
        case .endBoost: if keyboardBoost { endBoost() }
        case .volume(let delta):
            // Use the same system volume as a swipe, including the first press before MPVolumeView is mounted.
            let current = level.flatMap { $0.volume ? $0.value : nil } ?? Double(AVAudioSession.sharedInstance().outputVolume)
            let value = min(1, max(0, current + delta))
            keyboardVolume = value
            mountsVolume = true
            systemVolume.set(value)
            session.player.isMuted = false
            level = (true, current, value)
            hideChrome()
            levelTask?.cancel()
            levelTask = Task {
                try? await Task.sleep(for: .seconds(0.8))
                guard !Task.isCancelled else { return }
                level = nil; mountsVolume = false; keyboardVolume = nil
            }
        case .waitForHold: break
        }
        nowPlaying.update(title: channel.name, session: session)
    }

    /// What the Lock Screen's Now Playing shows, besides the position the system runs on from the rate.
    private struct NowPlayingState: Equatable {
        var title: String
        var paused: Bool
        var live: Bool
        var timeline: Bool
        var duration: Double
        var speed: Float
        var boost: Float?
    }

    private var nowPlayingState: NowPlayingState {
        NowPlayingState(title: channel.name, paused: session.paused, live: session.isBroadcast, timeline: session.hasTimeline,
                        duration: clock.duration, speed: speed, boost: session.boost)
    }

    /// The poster the waiting screen shows, for the Lock Screen and Control Center.
    private var nowPlayingArtwork: PlaybackArtwork {
        let catalog = store.catalog(for: channel)
        return PlaybackArtwork(poster: catalog?.video.poster ?? channel.historyContext?.poster,
                               headers: catalog?.video.posterHeaders ?? channel.historyContext?.posterHeaders ?? [:])
    }

    // MARK: Taps and slides

    private func tapped(_ x: CGFloat, _ width: CGFloat) {
        // Locked, a tap shows (or hides) the lock button and nothing else: no controls, no skip, no pause.
        if locked {
            if showsLock { withAnimation(.easeOut(duration: 0.2)) { showsLock = false } } else { flashLock() }
            return
        }
        tapTask?.cancel(); tapTask = nil
        // Zoomed (#4378), two taps anywhere put the picture back, whatever two taps do otherwise; one waits for a
        // second before showing or hiding the controls.
        if zoom != nil {
            taps.cancel()
            let now = ProcessInfo.processInfo.systemUptime
            if let zoomTapAt, now - zoomTapAt <= PictureTaps.interval {
                self.zoomTapAt = nil
                unzoom()
                return
            }
            zoomTapAt = now
            tapTask = Task {
                try? await Task.sleep(for: .seconds(PictureTaps.interval))
                guard !Task.isCancelled else { return }
                tapTask = nil; zoomTapAt = nil
                let showing = !chromeVisible
                toggleChrome()
                if showing { clearLabels() }
            }
            return
        }
        zoomTapAt = nil
        // No double tap to wait for: the controls come and go on the first tap.
        if doubleTap == .off {
            taps.cancel()
            let showing = !chromeVisible
            toggleChrome()
            if showing { clearLabels() }
            return
        }
        let zone = PictureTaps.zone(x: x, width: width, seekable: doubleTap == .seek && seekable && showsTransport && !pip.active)
        switch taps.tap(at: ProcessInfo.processInfo.systemUptime, in: zone, step: SkipInterval.seconds(skipInterval)) {
        case .wait:
            tapTask = Task {
                try? await Task.sleep(for: .seconds(PictureTaps.interval))
                guard !Task.isCancelled, taps.settle() else { return }
                tapTask = nil
                let showing = !chromeVisible
                toggleChrome()
                if showing { clearLabels() }
            }
        case .togglePlayback:
            if doubleTap == .fullScreen, let toggleFullScreen { toggleFullScreen() }
            else if doubleTap == .fullScreen {
                rotateByHand()
            } else { session.togglePlayback() }
        case .skip(let seconds, let total, _):
            // Hidden whether the controls were up or not.
            hideChrome()
            session.skip(seconds)
            skipHaptic += 1
            nowPlaying.update(title: channel.name, session: session)
            withAnimation(.snappy(duration: 0.25)) { skipped = (seconds > 0, total) }
            skippedTask?.cancel()
            skippedTask = Task {
                try? await Task.sleep(for: .seconds(PictureTaps.streak + 0.1))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { skipped = nil } }
            }
        }
    }

    // MARK: Zoom (#4378)

    private var zoomPictureSize: CGSize {
        let source = session.subtitles.pictureSize
        guard source.width > 0, source.height > 0, let ratio = pictureAspect.ratio else { return source }
        return CGSize(width: ratio, height: 1)
    }

    /// Fill's scale over Fit for this picture in this player.
    private var fillScale: CGFloat { PictureZoom.fillScale(picture: zoomPictureSize, in: pictureArea) }

    /// A pinch zooms the picture as the fingers move, about the point between them, and comes to rest on Fit or Fill
    /// unless it ends well past Fill (`PictureZoom.rest`), so the quick pinch to Fill and back still works.
    private func pinched(_ phase: PictureGestures.Pinch) {
        guard !locked else { return }
        switch phase {
        case .began(let at, let area):
            cancelPendingTap()
            moveStart = nil
            if area.width > 0, area.height > 0 { pictureArea = area }
            let picture = zoomPictureSize
            // Stretched, before the picture's size is known, floating or on another device, a pinch only switches
            // between Fit and Fill, as before.
            guard !presentation.stretchesToScreen, picture.width > 0, picture.height > 0, !pip.active, playingOn == nil else { pinchStart = nil; return }
            // From Fill, the same picture over Fit's gravity, so the pinch can take it either way.
            let start = zoom ?? restingZoom(videoFill)
            zoom = start
            pinchStart = (start, at)
        case .changed(let scale, let at):
            guard let pinchStart else { return }
            zoom = pinchStart.zoom.pinched(by: scale, from: pinchStart.at, to: at, picture: zoomPictureSize, in: pictureArea)
        case .ended(let scale):
            guard let start = pinchStart?.zoom, let zoom else {
                guard abs(scale - 1) > 0.1 else { return }
                withAnimation(.easeInOut(duration: 0.25)) { pickVideoFill(scale > 1 ? .fill : .fit) }
                return
            }
            pinchStart = nil
            switch zoom.rest(after: start, fill: fillScale) {
            case .zoomed: break
            // Back to where it began: Fill's scale, or Fit's at the Picture Size it has.
            case .unchanged: unzoom(to: start.scale > 1.001 ? .fill : nil)
            case .fit: unzoom(to: .fit)
            case .fill: unzoom(to: .fill)
            }
        }
    }

    /// Eases the zoomed picture to `fill`'s (the Picture Size's when nil), then hands it back to the layer's gravity.
    private func unzoom(to fill: VideoFill? = nil) {
        let target = fill ?? videoFill
        let end = restingZoom(target)
        withAnimation(.snappy(duration: 0.25)) { zoom = end } completion: {
            // Unless another pinch took it meanwhile.
            guard zoom == end, pinchStart == nil else { return }
            zoom = nil
            if let fill { pickVideoFill(fill) }
        }
    }

    /// What a zoomed picture belongs to: another video, another Picture Size or Picture in Picture puts it back.
    private struct ZoomOwner: Equatable {
        var item: ObjectIdentifier?
        var presentation: PicturePresentation
        var floating: Bool
        var picture: CGSize
    }

    private var zoomOwner: ZoomOwner {
        ZoomOwner(item: clock.item.map(ObjectIdentifier.init), presentation: presentation, floating: pip.active, picture: session.subtitles.pictureSize)
    }

    private func zoomOwnerChanged(from old: ZoomOwner, to new: ZoomOwner) {
        if old.item != new.item || old.presentation != new.presentation || new.floating && !old.floating {
            zoom = nil
            pinchStart = nil
            moveStart = nil
        }
        applyQAZoom()
    }

    /// `-qaPictureZoom <scale>,<x>,<y>` (DEBUG) zooms the picture `scale` times Fill once its size is known, moved
    /// `x` and `y` of the way (-1...1) to its edges: the state a pinch and a slide reach, for screenshots.
    private func applyQAZoom() {
        #if DEBUG
        guard zoom == nil, let value = UserDefaults.standard.string(forKey: "qaPictureZoom"), QAZoomApplied.area != pictureArea else { return }
        let picture = zoomPictureSize
        let parts = value.split(separator: ",").compactMap { Double($0) }
        guard picture.width > 0, pictureArea.width > 0, let scale = parts.first else { return }
        QAZoomApplied.area = pictureArea
        let fit = PictureZoom.fitted(picture, in: pictureArea), zoomed = fillScale * scale
        let spare = CGSize(width: max(0, fit.width * zoomed - pictureArea.width) / 2, height: max(0, fit.height * zoomed - pictureArea.height) / 2)
        let x = parts.count > 1 ? parts[1] : 0, y = parts.count > 2 ? parts[2] : 0
        zoom = PictureZoom(scale: zoomed, offset: CGSize(width: spare.width * x, height: spare.height * y)).clamped(picture: picture, in: pictureArea)
        #endif
    }

    private func cancelPendingTap() {
        tapTask?.cancel(); tapTask = nil; zoomTapAt = nil
        taps.cancel()
    }

    private func keepChrome() {
        cancelPendingTap()
        poke()
    }

    /// A gesture's label has the picture to itself: the controls make way, unless loading or a failure keeps them up.
    private func hideChrome() {
        if chromeVisible && showsTransport { toggleChrome() }
    }

    /// The controls a tap brings up replace the labels a skip or a slide leaves for a moment.
    private func clearLabels() {
        skippedTask?.cancel(); skipped = nil
        guard !leveling else { return }
        levelTask?.cancel(); level = nil; mountsVolume = false
    }

    private var screen: UIScreen? { UIApplication.shared.appWindowScene?.screen }

    private func swiped(_ phase: PictureGestures.Swipe) {
        if locked, case .began = phase { return }
        switch phase {
        case .began(.move):
            cancelPendingTap()
            moveStart = zoom?.offset
        case .moved(let moved, _, _) where moveStart != nil:
            guard let moveStart, var zoom else { return }
            zoom.offset = CGSize(width: moveStart.width + moved.width, height: moveStart.height + moved.height)
            self.zoom = zoom.clamped(picture: zoomPictureSize, in: pictureArea)
        case .ended where moveStart != nil:
            moveStart = nil
        case .began(.seek):
            cancelPendingTap()
            guard showsTransport, seekable, clock.duration > 0, !pip.active else { return }
            let start = clock.currentPosition
            swipeStart = start
            swipeMoved = 0
            // The same soft tap as taking hold of the seek bar's handle (#4838).
            skipHaptic += 1
            clock.scrub(to: start)
            // The position on a progress bar, not only as numbers (#4272): the controls' own seek bar when they are up
            // (the buttons around it make way, as for a drag on it), otherwise a slim one at the bottom (`swipeLabel`).
            if chromeVisible {
                swipeOnBar = true
                scrubbingBar = true
                hold(true)
            }
        case .began(.episode):
            cancelPendingTap()
            slidingEpisodes = true
            hideChrome()
        case .began(.channel):
            cancelPendingTap()
            slidingChannel = true
            channelSlide.begin()
            hideChrome()
        case .moved(let moved, let size, let velocity) where slidingChannel:
            channelSlide.move(moved.width, velocity: velocity.width, width: size.width, from: channel, in: store.lineup(for: channel))
        case .ended where slidingChannel:
            slidingChannel = false
            if let other = channelSlide.end() { store.playing = other }
        case .cancelled where slidingChannel:
            slidingChannel = false
            channelSlide.cancel()
        case .moved(let moved, let size, let velocity) where slidingEpisodes:
            slideEpisode(moved: moved.height, velocity: velocity.height, height: size.height)
        case .ended where slidingEpisodes:
            let slide = episodeSlide
            endEpisodeSlide()
            if let slide, slide.ready, let step = episodeStep(back: slide.back), !step.busy { step.go() }
        case .cancelled:
            endEpisodeSlide()
            // A cancelled seek swipe lets go of the bar like an ended one: the scrub stayed and the controls with it.
            if swipeStart != nil {
                swipeStart = nil
                clock.endScrub()
                if swipeOnBar {
                    swipeOnBar = false
                    scrubbingBar = false
                    hold(false)
                }
            }
        case .began(let slide):
            cancelPendingTap()
            let volume = slide == .volume
            guard volume || screen != nil else { return }
            keyboardVolume = nil
            let start = volume ? Double(AVAudioSession.sharedInstance().outputVolume) : Double(screen?.brightness ?? 0)
            if !volume, brightnessBefore == nil { brightnessBefore = screen?.brightness }
            levelTask?.cancel()
            if volume { mountsVolume = true }
            withAnimation(.easeOut(duration: 0.15)) { level = (volume, start, start) }
            leveling = true
            hideChrome()
        case .moved(let moved, let size, let velocity):
            if let swipeStart {
                // Step by step from where the scrub is, each step at its own speed's span: the whole swipe measured
                // with the current speed jumped back toward the start as a fast flick slowed down (#2580).
                let span = PictureSeek.span(for: velocity.width, base: slideSeekSpan), step = moved.width - swipeMoved
                swipeMoved = moved.width
                let from = clock.scrubbing ?? swipeStart
                let target = PictureSeek.target(from: from, moved: step, width: size.width, duration: clock.duration, span: span)
                // Chapters and either end tick, as they do under the seek bar's handle (#4838).
                if ScrubPreview.ticks(from: from, to: target, marks: session.chapters.map(\.start), duration: clock.duration) { UISelectionFeedbackGenerator().selectionChanged() }
                clock.scrub(to: target,
                            secondsPerPoint: PictureSeek.secondsPerPoint(width: size.width, duration: clock.duration, span: span))
            } else if leveling, var level {
                let old = level.value
                level.value = PictureLevel.value(from: level.start, moved: moved.height, height: size.height)
                // One tick as the volume or the brightness reaches either end.
                if old != level.value, level.value <= 0 || level.value >= 1 { UISelectionFeedbackGenerator().selectionChanged() }
                self.level = level
                // Sliding the volume asks for sound, as the keyboard's volume keys do: a muted video unmutes (#8716).
                if level.volume { systemVolume.set(level.value); session.player.isMuted = false } else { screen?.brightness = CGFloat(level.value); PlayerBrightness.choose(level.value) }
            }
        case .ended:
            if swipeStart != nil {
                swipeStart = nil
                clock.endScrub()
                nowPlaying.update(title: channel.name, session: session)
                if swipeOnBar {
                    swipeOnBar = false
                    scrubbingBar = false
                    hold(false)
                }
            }
            if leveling {
                leveling = false
                levelTask = Task {
                    try? await Task.sleep(for: .seconds(0.8))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.25)) { level = nil }
                    mountsVolume = false
                }
            }
        }
    }

    private struct EpisodeSlide: Equatable {
        var back: Bool
        /// The episode it goes to; nil past the first or the last one.
        var name: String?
        /// A live channel rather than an episode.
        var channel = false
        /// Letting go now goes there.
        var ready: Bool
    }

    /// The episode, the file of a drive's folder or the live channel (#8343) before or after this one.
    private func episodeStep(back: Bool) -> PlayerStep? { store.step(back: back, from: channel, session: session) }

    private func slideEpisode(moved: CGFloat, velocity: CGFloat, height: CGFloat) {
        guard abs(moved) >= 12 else { return withAnimation(.easeOut(duration: 0.15)) { episodeSlide = nil } }
        let back = moved > 0, step = episodeStep(back: back)
        let slide = EpisodeSlide(back: back, name: step?.name, channel: step?.channel == true,
                                 ready: step?.busy == false && PictureSlide.goesBack(moved: moved, velocity: velocity, height: height) == back)
        if slide != episodeSlide { withAnimation(.easeOut(duration: 0.15)) { episodeSlide = slide } }
    }

    private func endEpisodeSlide() {
        slidingEpisodes = false
        withAnimation(.easeOut(duration: 0.2)) { episodeSlide = nil }
    }

    /// Where an episode slide goes, brighter once letting go goes there.
    @ViewBuilder private var episodeSlideLabel: some View {
        if let episodeSlide {
            VStack(spacing: 3) {
                Label(L10n.text(episodeSlide.name == nil ? (episodeSlide.back ? "This is the first episode" : "This is the last episode")
                                : episodeSlide.channel ? (episodeSlide.back ? "Previous Channel" : "Next Channel")
                                : episodeSlide.back ? "Previous Episode" : "Next Episode"),
                      systemImage: episodeSlide.back ? "chevron.down" : "chevron.up")
                    .font(.subheadline.weight(.semibold))
                if let name = episodeSlide.name { Text(episodeSlide.channel ? name : EpisodeRow.title(name)).font(.caption).lineLimit(1) }
            }
            .foregroundStyle(.white)
            .opacity(episodeSlide.ready ? 1 : 0.6)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous), backed: true)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.episodeSlide")
        }
    }

    /// The brightness or the volume a slide up or down sets: one slim bar at the top, in the middle. On either side it was
    /// under the finger (#11526, #10440, #10552) or read as the other setting (#8272, #8886, #7864); here no hand is ever
    /// over it, whichever side slides and however the phone is held. Short and at the edge, so the picture stays clear
    /// (#3046, #2843).
    @ViewBuilder private var levelLabel: some View {
        if let level {
            let length: CGFloat = inline ? 96 : 148
            HStack(spacing: 10) {
                PlayerIcon.image(level.volume ? Self.volumeSymbol(level.value) : "sun.max.fill")
                    .frame(width: 22, height: 20)
                Capsule().fill(.white.opacity(0.28)).frame(width: length, height: 5)
                    .overlay(alignment: .leading) { Rectangle().fill(.white).frame(width: length * level.value) }
                    .clipShape(Capsule())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, inline ? 6 : 8)
            .playerSurface(.regular, in: Capsule(), backed: true)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text(level.volume ? "Volume" : "Brightness"))
            .accessibilityValue(Text(level.value, format: .percent.precision(.fractionLength(0))))
            .accessibilityIdentifier("player.level")
            .padding(.top, inline ? 10 : upright ? 8 : 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private static func volumeSymbol(_ value: Double) -> String {
        value <= 0 ? "speaker.slash.fill" : value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private struct EpisodeFailure: Equatable {
        var name: String
        var reason: String
    }

    /// The episode list says it itself, and a player that stopped with an error shows that instead.
    private func showEpisodeFailure(_ reason: String?) {
        episodeFailureTask?.cancel()
        guard let reason, !showsEpisodes, session.error == nil else {
            if episodeFailure != nil { withAnimation(.easeOut(duration: 0.3)) { episodeFailure = nil } }
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { episodeFailure = EpisodeFailure(name: askedEpisode, reason: reason) }
        episodeFailureTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { episodeFailure = nil }
        }
    }

    /// At the top, where the faster speed shows: below the top row when the controls are up.
    @ViewBuilder private var episodeFailureLabel: some View {
        if let episodeFailure {
            VStack(spacing: 3) {
                Label(L10n.text("Couldn't play %@", EpisodeRow.title(episodeFailure.name)), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(episodeFailure.reason).font(.caption).lineLimit(2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .playerSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous), backed: true)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 24)
            .padding(.top, inline ? (chromeVisible ? 58 : 10) : chromeVisible ? 112 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeOut(duration: 0.2), value: chromeVisible)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.episodeFailure")
        }
    }

    /// How far a run of double taps skipped, on its side.
    @ViewBuilder private var skippedLabel: some View {
        if let skipped {
            // A small circle like the lock button, with the skip symbol carrying the seconds (#2751). A big disc
            // plus a separate "+10 s" caption covered too much of the picture on iPhone.
            PlayerIcon.image(SkipInterval.symbol(forward: skipped.forward, seconds: skipInterval))
                .font(.playerGlyph)
                .frame(width: 24, height: 24)
                .symbolEffect(.bounce, value: skipped.total)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .playerSurface(.regular, in: Circle(), backed: true)
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: skipped.forward ? .trailing : .leading)
            .padding(.horizontal, 48)
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.8, anchor: skipped.forward ? .trailing : .leading).combined(with: .opacity))
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("player.tapSkip")
            .accessibilityValue("\(skipped.forward ? "+" : "-")\(Int(skipped.total))")
        }
    }

    /// Where a slide across the picture will seek to, with the controls hidden: a slim bar at the bottom and, above its
    /// handle, the frame there and the time (#4272, #4269, #4280), as in Bilibili. A big panel in the middle of the
    /// picture covered what was being watched.
    @ViewBuilder private var swipeLabel: some View {
        if let swipeStart, !swipeOnBar {
            SlideScrubBar(clock: clock, start: swipeStart, marks: skipMarks, compact: inline)
                .padding(inline ? 8 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("player.swipeSeek")
                .accessibilityValue("\(Int(clock.scrubbing ?? swipeStart))")
        }
    }

    /// Where the intro ends and the outro starts while skipping is on for this video (#4420), marked on the bar.
    private var skipMarks: [Double] {
        session.canSkip ? session.skipSettings.barMarks(duration: clock.duration, episode: session.skipEpisode) : []
    }

    #if DEBUG
    /// `-qaSlideTo <seconds>`: a slide across the picture held at that place, `-qaSlideDelay` seconds (8 by default)
    /// after the player appears, as a finger would hold it (#4272). A simulator has no way to drive the pan.
    private func qaSlide() {
        let target = UserDefaults.standard.double(forKey: "qaSlideTo")
        guard target > 0 else { return }
        let delay = UserDefaults.standard.object(forKey: "qaSlideDelay") == nil ? 8 : UserDefaults.standard.double(forKey: "qaSlideDelay")
        Task {
            try? await Task.sleep(for: .seconds(delay))
            swiped(.began(.seek))
            if swipeStart != nil { clock.scrub(to: min(target, clock.duration)) }
        }
    }
    #endif

    // MARK: Lock

    /// On the left edge, halfway down, as in Bilibili, or on the right when Settings says so (#1922): with the controls
    /// while unlocked, alone for a moment after a tap while locked.
    @ViewBuilder private var lockButton: some View {
        let visible = locked ? showsLock : chromeVisible && showsTransport && !scrubbingBar
        let right = LockButtonSide.side(lockSide) == .right
        Button {
            setLocked(!locked)
        } label: {
            // Locked, the button says what it undoes: with every control hidden, a bare padlock left people stuck
            // in a player that seemed frozen (#729, #731).
            HStack(spacing: 8) {
                PlayerIcon.image(locked ? "lock.fill" : "lock.open.fill").font(.playerGlyph).frame(width: 24, height: 24)
                    .contentTransition(.symbolEffect(.replace))
                if locked { Text(L10n.text("Unlock Controls")).font(.subheadline.weight(.semibold)).fixedSize() }
            }
        }
        .modifier(LockButtonStyle(locked: locked))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(L10n.text(locked ? "Unlock Controls" : "Lock Controls"))
        .accessibilityIdentifier("player.lock")
        .padding(right ? .trailing : .leading, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .trailing : .leading)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(.easeOut(duration: 0.2), value: visible)
    }

    /// Save Frame on the edge across from the lock, as in Bilibili (#2182), when turned on in Settings: the options
    /// menu's Save Frame is three taps away and hides the picture while open. With the controls only, never while
    /// locked.
    @ViewBuilder private var saveFrameButton: some View {
        let visible = !locked && chromeVisible && showsTransport && !scrubbingBar
        let right = LockButtonSide.side(lockSide) == .left
        // On a phone in landscape the Skip Intro / Outro capsule (bottom-trailing, raised 176 pt
        // while the controls show) lands on this button's mid-edge spot on the right (#7920):
        // step up out of its way while the offer is up. Taller screens keep the centred spot,
        // where the capsule sits well below it.
        let dodgesSkip = right && verticalSizeClass == .compact && session.skipOffer != nil
        Button {
            frames.save(session.player, title: channel.name)
            keepChrome()
        } label: {
            PlayerIcon.image("camera").font(.playerGlyph).frame(width: 24, height: 24)
        }
        .chromeButton()
        .disabled(!session.showsPicture || frames.busy || playingOn != nil)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(L10n.text("Save Frame"))
        .accessibilityIdentifier("player.saveFrameButton")
        .padding(right ? .trailing : .leading, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .trailing : .leading)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .offset(y: dodgesSkip ? -72 : 0)
        .animation(.easeOut(duration: 0.2), value: visible)
        .animation(.easeOut(duration: 0.2), value: dodgesSkip)
    }

    private func setLocked(_ lock: Bool) {
        guard lock != locked else { return }
        cancelPendingTap()
        lockTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { locked = lock }
        #if os(iOS)
        PlayerOrientation.hold(lock)
        #endif
        if lock {
            // The picture to itself; the lock button stays a moment to show where it is.
            endBoost()
            hideChrome()
            clearLabels()
            flashLock()
        } else {
            showsLock = false
            if !chromeVisible { toggleChrome() } else { poke() }
        }
    }

    private func flashLock() {
        withAnimation(.easeOut(duration: 0.2)) { showsLock = true }
        lockTask?.cancel()
        lockTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { showsLock = false }
        }
    }

    // MARK: Touch and hold

    /// Only while a video with a timeline plays here.
    private var boosts: Bool { showsTransport && seekable && !session.paused && !pip.active }

    private func held(_ phase: PictureGestures.Hold) {
        switch phase {
        case .began:
            guard boosts, !locked, SpeedBoost.isOn(holdSpeed) else { return }
            cancelPendingTap()
            keyboardBoost = false
            // A new hold replaces a kept speed: it ends with the finger unless slid down again.
            let started = SpeedBoost(rate: holdSpeed)
            boost = started; holding = true
            session.setBoost(Float(started.rate))
            // The picture to itself, as in YouTube and Douyin.
            hideChrome()
        case .moved(let offset):
            guard holding, var moved = boost else { return }
            moved.moved(x: offset.width, y: offset.height)
            guard moved != boost else { return }
            if moved.rate != boost?.rate { session.setBoost(Float(moved.rate)) }
            boost = moved
        case .ended:
            guard holding else { return }
            holding = false
            if boost?.locked != true { endBoost() }
        }
    }

    private func endBoost() {
        boost = nil; holding = false; keyboardBoost = false
        session.setBoost(nil)
    }

    /// The faster speed at the top, as in Douyin and YouTube; once kept, a tap on it goes back to the chosen speed.
    @ViewBuilder private var boostLabel: some View {
        if let boost {
            let rate = session.boost ?? Float(boost.rate)
            VStack(spacing: 8) {
                Button(action: endBoost) {
                    HStack(spacing: 6) {
                        if boost.locked { PlayerIcon.image("lock.fill") }
                        Text(Self.speedLabel(rate))
                        // Held lower than asked: the video or the connection can't keep up with the faster speed.
                        if let wanted = session.boostWanted { Text(Self.speedLabel(wanted)).strikethrough().opacity(0.55) }
                        PlayerIcon.image("forward.fill")
                    }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    // A plain tint, not glass: it sits over the picture for the whole hold, where a blur redraws
                    // every frame, and its blur coming and going hitched the picture as a hold began and ended (#1457).
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(boost.locked)
                .accessibilityLabel(L10n.text("Back to Normal Speed"))
                .accessibilityValue(Self.speedLabel(rate))
                .accessibilityIdentifier("player.boost")
                if session.boostWanted != nil {
                    Text(session.boostAtLimit ? L10n.text("This video plays at up to %@", Self.speedLabel(rate)) : L10n.text("Slowed down to keep up with the connection"))
                        .font(.caption).shadow(color: .black.opacity(0.6), radius: 4)
                        .accessibilityHidden(true)
                } else if holding && !boost.locked {
                    Text(L10n.text("Slide sideways to change the speed, or down to keep it"))
                        .font(.caption).shadow(color: .black.opacity(0.6), radius: 4)
                        .opacity(boostHintFaded ? 0 : 1)
                        .animation(.easeOut(duration: 0.4), value: boostHintFaded)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            // A kept speed fades about three seconds after it shows, so it doesn't sit over the picture (#4328). The
            // controls bring it back while they show (a tap on it still goes back to normal speed), and so does a new
            // speed or keeping it. While held it stays: the finger is still choosing.
            .opacity(level != nil || boost.locked && !holding && boostLabelFaded && !(chromeVisible && !locked) ? 0 : 1)
            .animation(.easeOut(duration: 0.4), value: boostLabelFaded)
            .onChange(of: boost.locked, initial: true) { revealBoostLabel() }
            .onChange(of: holding) { revealBoostLabel() }
            .onChange(of: rate) { revealBoostLabel() }
            .onChange(of: session.boostWanted) { revealBoostLabel() }
            // Below the top row when the controls show.
            .padding(.top, inline ? (chromeVisible ? 58 : 10) : chromeVisible ? 112 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeOut(duration: 0.2), value: chromeVisible)
            .transition(.opacity)
        }
    }

    /// Shows a kept speed's label again, and fades it three seconds later (#4328). While the speed is held,
    /// only the slide hint under it fades, a few seconds in or after the speed last changed (#9622).
    private func revealBoostLabel() {
        boostFadeTask?.cancel()
        boostLabelFaded = false
        boostHintTask?.cancel()
        boostHintFaded = false
        if holding, boost?.locked != true {
            boostHintTask = Task {
                try? await Task.sleep(for: .seconds(SpeedBoost.hintSeconds))
                guard !Task.isCancelled else { return }
                boostHintFaded = true
            }
        }
        guard boost?.locked == true, !holding else { return }
        boostFadeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            boostLabelFaded = true
        }
    }

    /// The speed line sits under the time and battery on the left when Show on Top Left puts them there
    /// (#11832): with Compact Corner Readout off the two are separate lines, and the speed stayed in the
    /// top-right corner while the time went to the top-left.
    private var speedUnderStatusOnLeft: Bool {
        !inline && showsStatus && alwaysShowsStatus && statusOnTopLeft
    }

    /// The speed line joins the time and battery in the corner (#7551): only with both kept on the picture.
    private var compactCorner: Bool {
        compactStatus && showsStatus && alwaysShowsStatus && showsNetworkSpeed && alwaysShowsNetworkSpeed && !inline && session.error == nil
    }

    /// With Always Show on, the time and battery stay in the top corner while the controls are hidden (#3061, #2089);
    /// with Show Time on the Hour they come up by themselves for the first minute of each hour (#7925).
    /// While the controls show, their own readout has it, so there are never two.
    @ViewBuilder private var statusCorner: some View {
        if showsStatus && (alwaysShowsStatus || hourlyShowsStatus) && !inline && !pip.active && playingOn == nil
            && (!chromeVisible || locked) {
            TimelineView(.everyMinute) { context in
                if alwaysShowsStatus || PlayerHourlyClock.shows(enabled: hourlyShowsStatus, at: context.date) {
                    PlayerStatusCorner(speed: compactCorner ? session : nil)
                        .padding(.horizontal, 16).padding(.top, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: statusOnTopLeft ? .topLeading : .topTrailing)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
    }

    /// With Always Show Video Tags on, the tags stay in their corner while the controls are hidden (#6850, #10248).
    /// While the controls show, their own row over the seek bar has them, so there are never two. At the bottom on a
    /// phone held sideways they sit low, just over the mini progress bar at the screen's foot rather than above the
    /// home indicator, so they cover less of the picture and its subtitles (#9546); upright, the screen's round
    /// corner would cut them.
    @ViewBuilder private var tagsCornerView: some View {
        if showsTags && alwaysShowsTags && !inline && !pip.active && playingOn == nil && (!chromeVisible || locked) {
            PlaybackBadges(session: session, active: true)
                .padding(.horizontal, 20)
                .padding(tagsCorner.isTop ? .top : .bottom, tagsCorner.isTop ? (tagsUnderStatus ? 44 : 16) : phoneSideways ? 8 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: tagsCorner.isTop ? (tagsCorner.isLeft ? .topLeading : .topTrailing)
                                                   : (tagsCorner.isLeft ? .bottomLeading : .bottomTrailing))
                .playerBleed(phoneSideways && !tagsCorner.isTop, edges: .bottom)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// With Always Show Title Artwork on, the title's logo stays at the bottom left while the controls are
    /// hidden (#11037), as the tags can in their corner. While the controls show, their row over the seek bar
    /// has it, so there are never two. Sideways it sits low, just over the mini progress bar at the screen's
    /// foot, as the tags do (#9546); upright, the screen's round corner would cut it.
    @ViewBuilder private var titleArtworkCornerView: some View {
        if TitleArtwork.showsOnBarePicture(always: alwaysShowsTitleArtwork, controls: chromeVisible && !locked)
            && !inline && !pip.active && !audioOnly && playingOn == nil && session.error == nil && session.showsPicture {
            PlayerTitleLogo(channel: channel, compact: verticalSizeClass != .compact && horizontalSizeClass == .compact)
                .padding(.horizontal, 20)
                // Above the tags when they are always shown in the same corner.
                .padding(.bottom, (phoneSideways ? 8 : 16) + (showsTags && alwaysShowsTags && tagsCorner == .bottomLeft ? 32 : 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .playerBleed(phoneSideways, edges: .bottom)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// The time and battery (`statusCorner`) are kept in the same top corner: the tags sit under them.
    private var tagsUnderStatus: Bool {
        showsStatus && (alwaysShowsStatus || hourlyShowsStatus) && statusOnTopLeft == tagsCorner.isLeft
    }
    private var phoneSideways: Bool { UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact }

    /// Play, skip and the seek bar wait for the stream: while it connects or after it fails, only the top row shows —
    /// except while loading with no timeline yet, when the bottom row's step buttons (full screen included) show.
    /// While casting, the TV's controls take the place of the paused local player's (#6139).
    private var showsTransport: Bool { playingOn == nil && !session.loading && session.error == nil }
    /// At the top of a watch page: smaller controls, and the page has the title.
    private var inline: Bool { layout == .inline }
    private var seekable: Bool { session.hasTimeline && !session.isBroadcast }
    /// Previous and Next Channel stand in the middle, and a slide sideways changes the channel.
    private var channelSteps: Bool { !seekable && playingOn == nil && session.error == nil && store.lineup(for: channel) != nil }

    private var controls: some View {
        ZStack {
            // Scrims, so white controls read over a bright picture.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom).frame(height: inline ? 70 : 150)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).frame(height: inline ? 80 : 150)
            }
            .playerBleed(!inline)
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                topRow
                Spacer(minLength: 0)
                if showsTransport {
                    if !inline { infoRow.opacity(scrubbingBar ? 0 : 1).animation(.easeOut(duration: 0.15), value: scrubbingBar) }
                    bottomRow
                } else if playingOn == nil && session.loading && !session.hasTimeline {
                    // The seek bar has nothing to seek yet, but the step buttons already work: show the
                    // bottom row's no-timeline form so full screen is reachable while the stream connects (#2678).
                    bottomRow
                }
            }
            .padding(inline ? 8 : 16)
            if showsTransport { centerRow.opacity(scrubbingBar ? 0 : 1).animation(.easeOut(duration: 0.15), value: scrubbingBar) }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Top row

    /// One row when it fits; on a phone held upright, Back and the buttons share the first row and the title has the
    /// next one to itself, as in YouTube's player.
    @ViewBuilder private var topRow: some View {
        if inline {
            HStack(spacing: 8) {
                Button(action: close) { PlayerIcon.image(stopsInline ? "xmark" : "chevron.backward").font(.playerGlyph).frame(width: 24, height: 24) }
                    .chromeButton(reach: 8)
                    .accessibilityLabel(L10n.text(stopsInline ? "Stop" : "Back"))
                    .accessibilityIdentifier("player.close")
                Spacer(minLength: 0)
                toolbar(audio: false).chromeGroup()
            }
            .simultaneousGesture(TapGesture().onEnded { keepChrome() })
        } else {
            screenTopRow
        }
    }

    /// Both old and new controls use the same current channel. A collection named for its first video shouldn't
    /// keep that name at the start of the title marquee after the next, independently named video begins (#9012).
    private var playerTitle: PlayerTitleText {
        guard let context = channel.historyContext else { return PlayerTitleText(name: channel.name) }
        guard channel.url.scheme != DownloadLibrary.scheme, !CloudFiles.isFile(channel.url),
              let catalog = store.catalog(for: channel), catalog.video.name == context.videoName else {
            return context.playerTitleText(keepsFileName: CloudFiles.isFile(channel.url))
        }
        return context.playerTitleText(linesNamedAfterFirstEpisode: catalog.linesNamedAfterFirstEpisode,
                                       label: catalog.labels[context.episodeID],
                                       episodeTitle: titledEpisode == context.episodeID ? episodeTitle : nil)
    }

    /// The episode's title from what this device keeps of the video's TMDB match (#9446), without asking for it.
    private func readEpisodeTitle() async {
        guard TMDBMatch.enabled, let context = channel.historyContext, titledEpisode != context.episodeID,
              let catalog = store.catalog(for: channel), TMDBLookup.applies(to: catalog.client.site),
              let episode = context.episode(in: catalog.video.episodes) else { return }
        let line = catalog.playlist.episodes(for: episode.flag)
        guard let index = line.firstIndex(where: { $0.id == episode.id }) else { return }
        let key = TMDBMatchStore.key(source: catalog.client.site.key, video: catalog.video.id)
        let title = await TMDBMatchStore.shared.episodeTitle(for: key, at: index, of: line.map(\.name), line: episode.flag)
        guard !Task.isCancelled, let title else { return }
        episodeTitle = title
        titledEpisode = context.episodeID
    }
    /// Read again when the controls show: the match may have come while the episode played.
    private struct EpisodeTitleRead: Equatable { let episode: String?, shown: Bool }

    private var screenTopRow: some View {
        PlayerTopBar(fitsButtons: offersAudioButton) {
            // The way out takes a touch that only comes near it (#1149): 64 points around its 44-point circle.
            Button(action: close) { PlayerIcon.image("chevron.backward").font(.playerGlyph).frame(width: 24, height: 24) }
                .chromeButton(reach: 10)
                .accessibilityLabel(L10n.text("Back"))
                .accessibilityIdentifier("player.close")
                // Esc closes the panel while it is open (`PlayerPanel`), not the player under it.
                .keyboardShortcut(showsPanel || panelDocked ? nil : .cancelAction)
            // An iPhone held upright has the time and battery at the end of the title's row, where the status bar was:
            // in the buttons' capsule they'd push Back down beside the title.
            HStack(spacing: 12) {
                PlayerTitle(title: playerTitle,
                            shown: chromeVisible && !locked && !panelDocked)
                if titleStatus { Spacer(minLength: 0); PlayerStatusBadge(grouped: false) }
            }
            .shadow(color: .black.opacity(0.6), radius: 4)
            screenButtons
        }
        .simultaneousGesture(TapGesture().onEnded { keepChrome() })
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topRowHeight = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topRowBottom = $0 }
    }

    /// A live channel's heart, pinned beside Picture in Picture while Settings › Player Buttons › Favorite is on (#6587).
    private var showsFavorite: Bool { session.isLive && showsFavoriteButton }

    /// The full-screen buttons in their capsule, after the time and battery where they show.
    @ViewBuilder private var screenButtons: some View {
        if offersAudioButton {
            ViewThatFits(in: .horizontal) {
                screenButtonsGroup(audio: true).fixedSize()
                // All optional buttons can fill a narrow split-view player. Keep the Audio shortcut reachable on
                // a second line instead of clipping the toolbar or shrinking existing tap targets (#8974).
                VStack(alignment: .trailing, spacing: 8) {
                    screenButtonsGroup(audio: false)
                    audioButton
                }
                .fixedSize()
            }
        } else {
            screenButtonsGroup(audio: false)
        }
    }

    private func screenButtonsGroup(audio: Bool) -> some View {
        HStack(spacing: 0) {
            if statusBadge { PlayerStatusBadge() }
            toolbar(audio: audio)
        }
        .chromeGroup()
    }

    /// The time and battery at the start of the full-screen buttons (#996): on iPad, and on an iPhone held sideways.
    private var statusBadge: Bool { showsStatus && !inline && !upright }
    /// On an iPhone held upright, at the end of the title's row.
    private var titleStatus: Bool { showsStatus && !inline && upright }
    private var upright: Bool { horizontalSizeClass == .compact && verticalSizeClass == .regular }

    /// Over the seek bar, as in MiraPlay: the title's logo on the left and the video's tags on the right (#520).
    private var infoRow: some View {
        HStack(alignment: .bottom, spacing: 12) {
            titleWithCountdown(compact: verticalSizeClass != .compact && horizontalSizeClass == .compact)
            Spacer(minLength: 0)
            if showsTags {
                PlaybackBadges(session: session, active: chromeVisible) {
                    withAnimation(.smooth(duration: 0.25)) { showsPlaybackInfo.toggle() }
                    keepChrome()
                }
            }
        }
        .padding(.bottom, 2)
    }

    /// Shared by the classic and UIKit controls so the remaining time is visible in both.
    private func titleWithCountdown(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            VideoSleepTimerCountdown()
            PlayerTitleLogo(channel: channel, compact: compact)
        }
        .allowsHitTesting(false)
    }

    /// The top capsule (12-18): Cast, Picture in Picture and Settings, which opens the player panel (`PlayerPanel`). What
    /// is set rather than touched while watching lives in the panel; Danmaku, Subtitles, Speed and Rotate are by the seek
    /// bar (`stepButtons`). Picture Size, Picture Aspect Ratio and a live channel's heart can still be pinned here from
    /// Settings › Player Buttons, before Picture in Picture. The buttons share one glass capsule (`chromeGroup`).
    ///
    /// Boxed, with its larger groups boxed inside: as one type, the row's buttons made a generic type deep enough that a
    /// Debug build on an iPhone ran out of its 1 MB main-thread stack building it, and playing anything crashed.
    private func toolbar(audio: Bool) -> AnyView {
        AnyView(HStack(spacing: 0) {
            // Muted (Start Muted, or the keyboard): the way back to sound stands in the top row until tapped,
            // as in the new controls (#7062, #8716). The classic controls had no such button.
            if session.muted {
                Button { session.player.isMuted = false } label: {
                    PlayerIcon.image("speaker.slash.fill").font(.playerGlyph).frame(width: 24, height: 24)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text("Unmute"))
                .accessibilityIdentifier("player.unmute")
            }
            // With Yingxia found on an Apple TV or Mac, one menu holds those and AirPlay. Hiding the AirPlay button
            // (#3358) leaves that menu: it is how a video reaches those devices.
            if tvBrowser.receivers.isEmpty && CastController.shared.devices.isEmpty {
                if showsAirPlayButton {
                    AirPlayButton(presenting: airPlayPresenting)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            } else {
                PlayOnButton(channel: channel, session: session, browser: tvBrowser, hold: airPlayPresenting) { receiver in
                    session.pausePlayback()
                    playingOn = receiver
                }
            }
            // Pinned from Settings › Player Buttons (off unless turned on): the Picture Size and Picture
            // Aspect Ratio menus (#5305, #6923, #9155). Both are in the panel's tiles and Picture page too.
            if !inline { AnyView(Group {
                if showsPictureSizeButton {
                    // A menu of the sizes, as Picture Aspect Ratio beside it (#9155): cycling one tap at a
                    // time meant tapping past the size wanted and around again.
                    Menu {
                        Picker(L10n.text("Picture Size"), selection: videoFillBinding) {
                            ForEach(VideoFill.allCases, id: \.self) { fill in
                                Text(fill.title).tag(fill)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        PlayerIcon.image(videoFill.symbol).font(.playerGlyph).frame(width: 24, height: 24)
                    }
                    .menuOrder(.fixed)
                    .chromeButton().buttonBorderShape(.circle)
                    .accessibilityLabel(L10n.text("Picture Size"))
                    .accessibilityValue(videoFill.title)
                    .accessibilityIdentifier("player.videoFillButton")
                }
                if showsPictureAspectButton {
                    Menu {
                        pictureAspectPicker
                    } label: {
                        PlayerIcon.image("aspectratio").font(.playerGlyph).frame(width: 24, height: 24)
                    }
                    .menuOrder(.fixed)
                    .chromeButton().buttonBorderShape(.circle)
                    .accessibilityLabel(L10n.text("Picture Aspect Ratio"))
                    .accessibilityValue(pictureAspect.title)
                    .accessibilityIdentifier("player.pictureAspectButton")
                }
            }) }
            // A live channel kept from the picture itself (#6587); the panel's Like tile does the same.
            if showsFavorite, !WatchTogether.shared.isLent(channel) {
                Button { store.toggleFavorite(channel) } label: {
                    PlayerIcon.image(store.isFavorite(channel) ? "heart.fill" : "heart")
                        .font(.playerGlyph).frame(width: 24, height: 24)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text(store.isFavorite(channel) ? "Remove %@ from favorites" : "Add %@ to favorites", channel.name))
                .accessibilityIdentifier("player.favorite")
                .accessibilityAddTraits(store.isFavorite(channel) ? [.isSelected] : [])
            }
            if pip.supported && allowsPictureInPicture && !audioOnly {
                Button { pip.toggle() } label: {
                    PlayerIcon.image(pip.active ? "pip.exit" : "pip.enter").font(.playerGlyph).frame(width: 24, height: 24)
                }
                .chromeButton()
                .disabled(!pip.canStart)
                .accessibilityLabel(L10n.text("Picture in Picture"))
                .accessibilityIdentifier("player.pip")
            }
            if offersSourceButton {
                Button { showsSources = true } label: {
                    PlayerIcon.image("arrow.triangle.branch").font(.playerGlyph).frame(width: 24, height: 24)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text("Change Source"))
                .accessibilityIdentifier("player.sourceButton")
            }
            if offersSkipButton {
                Button { showsSkip = true } label: {
                    PlayerIcon.image("arrow.right.to.line").font(.playerGlyph).frame(width: 24, height: 24)
                }
                .chromeButton()
                .accessibilityLabel(L10n.text("Skip intro / outro"))
                .accessibilityIdentifier("player.skipButton")
            }
            if audio { audioButton }
            settingsButton
        })
    }

    private var audioButton: some View {
        Button { openPanel(.audio) } label: {
            PlayerIcon.image("speaker.wave.2").font(.playerGlyph).frame(width: 24, height: 24)
        }
        .chromeButton()
        .accessibilityLabel(L10n.text("Audio"))
        .accessibilityIdentifier("player.audio")
    }

    /// Opens the player panel. Filled while Sharper Picture, Smooth Motion or SDR to HDR is on, as the gear was.
    private var settingsButton: some View {
        Button { openPanel() } label: {
            PlayerIcon.image(pictureSwitches && (upscalesVideo || smoothsVideo || convertsToHDR) ? "gearshape.fill" : "gearshape")
                .font(.playerGlyph).frame(width: 24, height: 24)
        }
        .chromeButton()
        .accessibilityLabel(L10n.text("Settings"))
        .accessibilityIdentifier("player.options")
    }

    // MARK: New controls (UIKit)

    /// A swipe in from the left edge: back to the page under full screen, or out of the player.
    private func edgeSwiped(_ phase: PictureGestures.EdgeBack) {
        switch phase {
        case .moved(let x, let velocity, let point, let inset):
            cancelPendingTap()
            edgeSlide.move(x, velocity: velocity, y: point.y, inset: inset)
        case .ended:
            guard edgeSlide.end() else { return }
            if layout == .pageFullScreen, let toggleFullScreen { toggleFullScreen() } else { close() }
        case .cancelled: edgeSlide.cancel()
        }
    }

    private var pictureGestures: PictureGestures {
        let leaves = !inline && !locked && !panelDocked
        let edge: ((PictureGestures.EdgeBack) -> Void)? = leaves ? { edgeSwiped($0) } : nil
        return PictureGestures(tap: tapped, hold: held, swipe: swiped, levels: slidesLevels,
                        episodes: { right in (slidesEpisodes || slidesRightEpisodes && right) && (episodeStep(back: false) != nil || episodeStep(back: true) != nil) }, channels: { channelSteps && !pip.active }, moves: zoom != nil,
                        edgeBack: edge,
                        pinch: pinched)
    }

    /// Before iOS 26 SwiftUI's host of a UIKit view keeps the touches its view doesn't want, so the new controls take the
    /// picture's gestures themselves. Whatever else under them takes a touch (a slow load's line hint, the casting panel)
    /// would never get it: the previous controls show then. Not for Video Info, which takes no touches: opening or closing
    /// it swapped the whole set of controls, and the title's logo and the video tags loaded and faded in again (#9636).
    private var usesNewControls: Bool {
        guard newControls else { return false }
        guard NewPlayerControls.ownsPicture else { return true }
        return waiting == nil && playingOn == nil && !pip.active && session.error == nil
    }

    private var statusShown: Bool { showsStatus && !inline }
    /// Change Source, pinned from Settings › Player Buttons (#5262): only where the panel has it too.
    private var offersSourceButton: Bool { showsSourceButton && !inline && PlayerSourcesSheet.offered(for: channel, in: store) }

    /// A settings action belongs next to the gear, rather than widening the crowded seek row.
    private var offersSkipButton: Bool {
        !inline && PlayerButtons.offersSkipSettings(enabled: showsSkipButton, canSkip: session.canSkip, isLive: session.isLive)
    }

    /// The direct route to the same Audio page as Settings, only while it actually has multiple tracks (#8974);
    /// off unless turned on in Settings › Playback › Player Buttons.
    private var offersAudioButton: Bool { showsAudioButton && !inline && playingOn == nil && PlayerAudioPicker.offered(session) }

    /// What the controls show (`PlayerControlsController`, UIKit).
    private var controlsState: PlayerControlsState {
        var state = PlayerControlsState()
        state.shown = chromeVisible; state.locked = locked; state.lockFlash = showsLock; state.docked = panelDocked
        state.inline = inline; state.upright = upright; state.stops = inline && stopsInline
        state.classic = controlsStyle == PlayerControlsStyle.classic.rawValue
        state.lockOnRight = LockButtonSide.side(lockSide) == .right
        state.scrubbing = scrubbingBar
        state.video = channel.id
        state.title = playerTitle
        if PlayerLayoutLibrary.shared.playing != nil { state.poster = nowPlayingArtwork }
        state.showsStatus = statusShown
        state.devices = !(tvBrowser.receivers.isEmpty && CastController.shared.devices.isEmpty)
        state.airPlay = showsAirPlayButton
        // Pinned from Settings › Player Buttons (off unless turned on, #5305, #6923, #6587).
        if !inline {
            state.fill = showsPictureSizeButton ? videoFill : nil
            state.aspect = showsPictureAspectButton ? pictureAspect : nil
        }
        if session.isLive && showsFavoriteButton && !WatchTogether.shared.isLent(channel) { state.favorite = .init(on: store.isFavorite(channel), channel: channel.name) }
        if pip.supported && allowsPictureInPicture { state.pip = .init(active: pip.active, canStart: pip.canStart) }
        if audioOnly { state.pip = nil }
        state.source = offersSourceButton
        state.skipSettings = offersSkipButton
        state.audio = offersAudioButton
        // Filled while Sharper Picture, Smooth Motion or SDR to HDR is on.
        state.settingsFilled = pictureSwitches && (upscalesVideo || smoothsVideo || convertsToHDR)
        state.transport = showsTransport
        state.paused = session.paused
        state.muted = session.muted
        // Without skip buttons where two taps on a side already skip (#2061).
        state.skipStep = seekable && !tapsSkip ? SkipInterval.seconds(skipInterval) : nil
        state.channelSteps = channelSteps
        state.showsTags = showsTags
        state.live = session.isLive
        // While loading with no timeline yet the step buttons already work, so full screen is reachable (#2678).
        if showsTransport || (playingOn == nil && session.loading && !session.hasTimeline) {
            state.bottom = session.isBroadcast ? .live : session.hasTimeline ? .timeline : session.replayProgressDuration.map { .replay($0) } ?? .connecting
        }
        state.timeBeside = timeBesideBar && !inline
        if state.bottom == .timeline {
            state.seek = SeekBarView.State(visible: state.visible, playing: !session.paused, marks: session.chapters.map(\.start), skipMarks: skipMarks,
                                           sliding: swipeOnBar, slideStart: swipeOnBar ? swipeStart : nil,
                                           previewLength: inline ? SlideScrubBar.compactPreview : 160, classic: state.classic,
                                           timeBeside: state.timeBeside, showsFinish: showsFinishTime && !session.isLive,
                                           rate: Double(session.boost ?? PlaybackSpeed.playable(speed, limit: session.speedLimit)))
        }
        // On a watch page the episodes are listed under the picture, so only Speed and Full Screen show.
        // A live video keeps Next and the lists in the small player too (#6022).
        if !inline || session.isLive {
            if !channelSteps, let previous = store.step(back: true, from: channel, session: session) { state.previous = .init(title: previous.title(back: true), busy: previous.busy) }
            if !channelSteps, let next = store.step(back: false, from: channel, session: session) { state.next = .init(title: next.title(back: false), busy: next.busy) }
            state.episodes = PlayerEpisodesSheet.offered(for: channel, in: store)
            state.channels = PlayerChannelsSheet.offered(for: channel, session: session, in: store)
            state.guide = PlayerGuideSheet.offered(for: channel, in: store)
            state.backToLive = PlayerBackToLiveButton<EmptyView>.offered(for: channel, in: store)
        }
        if !inline {
            state.danmaku = showsDanmakuButton ? showsDanmaku : nil
            state.subtitles = showsSubtitlesButton ? subtitlesShow : nil
            if showsSaveFrameButton {
                // Up out of the Skip Intro / Outro capsule's way on a phone in landscape (#7920).
                state.saveFrame = .init(enabled: session.showsPicture && !frames.busy && playingOn == nil,
                                        dodges: !state.lockOnRight && verticalSizeClass == .compact && session.skipOffer != nil)
            }
        }
        // Hidden in Settings › Player Buttons (#5025).
        if !showsEpisodesButton { state.episodes = false }
        // The speed keeps its place while the next episode loads, too (#5364). A replay never offers it.
        if showsSpeedButton && !session.isBroadcast && (session.hasTimeline || (session.loading && session.replayProgressDuration == nil)) {
            // A kept boost is the speed playing, so the button says that (#4622).
            state.speed = .init(chosen: speed, playing: session.boost ?? PlaybackSpeed.playable(speed, limit: session.speedLimit), boosted: session.boost != nil, limit: session.speedLimit)
        }
        state.rotated = rotates ? verticalSizeClass == .compact : nil
        state.fullScreen = toggleFullScreen == nil ? nil : layout == .pageFullScreen
        return state
    }

    private var subtitlesShow: Bool {
        session.externalSubtitles.selected != nil || session.mpv.map { $0.selectedSubtitle != nil }
            ?? (tracks.legible.flatMap { tracks.selected(in: $0) } != nil)
    }

    private var controlsActions: PlayerControlsActions {
        var actions = PlayerControlsActions()
        actions.close = close
        actions.keep = keepChrome
        actions.settings = { openPanel() }
        actions.source = { showsSources = true }
        actions.skipSettings = { showsSkip = true }
        actions.audio = { openPanel(.audio) }
        actions.pickFill = { pickVideoFill($0) }
        actions.pickAspect = pickPictureAspect
        actions.favorite = { store.toggleFavorite(channel) }
        actions.pip = { pip.toggle() }
        actions.playPause = { session.togglePlayback() }
        actions.skip = { session.skip($0); sought() }
        actions.previous = { store.step(back: true, from: channel, session: session)?.go() }
        actions.next = { store.step(back: false, from: channel, session: session)?.go() }
        actions.episodes = { withAnimation(.snappy(duration: 0.3)) { showsEpisodes = true } }
        actions.channels = { withAnimation(.snappy(duration: 0.3)) { showsChannels = true } }
        actions.guide = { showsGuide = true }
        actions.backToLive = { if let live = store.liveChannel(for: channel) { store.playing = live } }
        actions.unmute = { session.player.isMuted = false }
        actions.danmakuMenu = danmakuMenu
        actions.subtitles = { openPanel(.subtitles) }
        actions.rotate = rotateByHand
        actions.fullScreen = { toggleFullScreen?() }
        actions.lock = { setLocked(!locked) }
        actions.saveFrame = { frames.save(session.player, title: channel.name) }
        actions.sought = sought
        // Dragging holds the controls up itself.
        actions.hold = { if $0 { cancelPendingTap() }; scrubbingBar = $0; hold($0) }
        actions.holdChrome = airPlayPresenting
        actions.speedMenu = speedMenu
        actions.topRow = { topRowHeight = $0; topRowBottom = $1 }
        return actions
    }

    private func airPlayPresenting(_ on: Bool) {
        pip.presentingRoutePicker = on
        hold(on)
    }

    private var controlLeaves: PlayerControlsController.Leaves {
        func leaf(_ view: some View) -> AnyView {
            AnyView(view.foregroundStyle(.white).environment(\.colorScheme, .dark).environment(\.chromeGrouped, true)
                .environment(\.classicPlayerControls, controlsStyle == PlayerControlsStyle.classic.rawValue).environment(store))
        }
        return .init(status: leaf(PlayerStatusBadge()),
                     titleStatus: leaf(PlayerStatusBadge(grouped: false).shadow(color: .black.opacity(0.6), radius: 4)),
                     playOn: leaf(PlayOnButton(channel: channel, session: session, browser: tvBrowser, hold: airPlayPresenting) { receiver in
                         session.pausePlayback()
                         playingOn = receiver
                     }.simultaneousGesture(TapGesture().onEnded { keepChrome() })),
                     logo: leaf(titleWithCountdown(compact: upright)),
                     tags: leaf(PlaybackBadges(session: session, active: chromeVisible) {
                         withAnimation(.smooth(duration: 0.25)) { showsPlaybackInfo.toggle() }
                         keepChrome()
                     }),
                     replay: leaf(ReplayProgressBar(session: session, duration: session.replayProgressDuration ?? 0, hold: hold)))
    }

    /// The speed button's menu, from a quarter to four times. Picking a speed ends a kept hold speed: left in place, it came
    /// back over the picked speed at the next pause/play or episode. With fine control on it lists the usual speeds and
    /// opens the fine speed's slider on the panel's speed page (#5363).
    private func speedMenu() -> [UIMenuElement] {
        let slider = PlaybackSpeed.fineControlEnabled()
        // In their own order, the speed playing among them: moving it to the front put it at the menu's far end
        // after every pick, and the next change meant hunting for the neighbours it had left (#11213).
        let speeds = slider ? FineSpeedSlider.menuSpeeds(playing: speed) : PlaybackSpeed.menuSpeeds()
        var elements: [UIMenuElement] = []
        if let limit = session.speedLimit {
            elements.append(UIAction(title: L10n.text("This video plays at up to %@", Self.speedLabel(limit)), attributes: .disabled) { _ in })
        }
        elements.append(UIMenu(options: [.displayInline, .singleSelection], children: speeds.map { value in
            UIAction(title: Self.speedLabel(value), state: value == speed ? .on : .off) { _ in endBoost(); session.setSpeed(value) }
        }))
        if slider {
            elements.append(UIAction(title: L10n.text("Fine Playback Speed…"), image: MenuIcon.uiImage("slider.vertical.3"),
                                     identifier: .init("player.fineSpeed")) { _ in openPanel(.speed) })
        }
        return elements
    }

    /// The danmaku button's menu (`danmakuItems` is the same for the controls drawn in SwiftUI).
    private func danmakuMenu() -> [UIMenuElement] {
        cancelPendingTap()
        var elements: [UIMenuElement] = []
        func add(_ title: String, _ symbol: String, _ id: String, off: Bool = false, _ action: @escaping () -> Void) {
            elements.append(UIAction(title: L10n.text(title), image: MenuIcon.uiImage(symbol), identifier: .init(id),
                                     attributes: off ? .disabled : []) { _ in action() })
        }
        elements.append(UIMenu(options: .displayInline, children: [
            UIAction(title: L10n.text("Show Danmaku"), image: MenuIcon.uiImage("text.bubble"), identifier: .init("player.showDanmaku"),
                     state: showsDanmaku ? .on : .off) { _ in showsDanmaku.toggle() },
            UIAction(title: DanmakuArea.full.title, image: MenuIcon.uiImage("rectangle.fill"),
                     identifier: .init("player.danmakuArea.full"),
                     state: showsDanmaku && danmakuArea == .full ? .on : .off) { _ in
                danmakuArea = .full
                showsDanmaku = true
            },
            UIAction(title: DanmakuArea.half.title, image: MenuIcon.uiImage("rectangle.tophalf.inset.filled"),
                     identifier: .init("player.danmakuArea.half"),
                     state: showsDanmaku && danmakuArea == .half ? .on : .off) { _ in
                danmakuArea = .half
                showsDanmaku = true
            },
        ]))
        if session.viewerDanmaku.sends { add("Send Danmaku…", "paperplane", "player.sendDanmaku") { writesDanmaku = true } }
        if !session.isLive { add("Find Danmaku…", "magnifyingglass", "player.findDanmaku") { showsDanmakuSettings = true } }
        add("Danmaku List…", "list.bullet.rectangle", "player.danmakuList", off: session.danmaku.isEmpty) { showsDanmakuList = true }
        add("Danmaku Settings…", "slider.horizontal.3", "player.danmakuSettings") { openPanel(.danmaku) }
        return elements
    }

    @ViewBuilder private var danmakuItems: some View {
        Toggle(isOn: $showsDanmaku) { Label(L10n.text("Show Danmaku"), menuIcon: "text.bubble") }
            .accessibilityIdentifier("player.showDanmaku")
        Button {
            danmakuArea = .full
            showsDanmaku = true
        } label: {
            Label(DanmakuArea.full.title, menuIcon: showsDanmaku && danmakuArea == .full ? "checkmark" : "rectangle.fill")
        }
        .accessibilityIdentifier("player.danmakuArea.full")
        Button {
            danmakuArea = .half
            showsDanmaku = true
        } label: {
            Label(DanmakuArea.half.title, menuIcon: showsDanmaku && danmakuArea == .half ? "checkmark" : "rectangle.tophalf.inset.filled")
        }
        .accessibilityIdentifier("player.danmakuArea.half")
        Divider()
        SendDanmakuButton(model: session.viewerDanmaku) { writesDanmaku = true }
        if !session.isLive {
            Button { showsDanmakuSettings = true } label: { Label(L10n.text("Find Danmaku…"), menuIcon: "magnifyingglass") }
        }
        Button { showsDanmakuList = true } label: { Label(L10n.text("Danmaku List…"), menuIcon: "list.bullet.rectangle") }
            .disabled(session.danmaku.isEmpty)
        Button { openPanel(.danmaku) } label: { Label(L10n.text("Danmaku Settings…"), menuIcon: "slider.horizontal.3") }
    }

    /// Whether the panel has the smoothing, upscaling or SDR to HDR switches (iPhone and iPad on OS 26).
    private var pictureSwitches: Bool { VideoEnhancement.offered }

    private var pictureAspectPicker: some View {
        Picker(L10n.text("Picture Aspect Ratio"), selection: pictureAspectBinding) {
            ForEach(PictureAspect.allCases, id: \.self) { aspect in
                Text(aspect.title).tag(aspect)
            }
        }
        .pickerStyle(.inline)
    }

    private func openSync(_ kind: SyncKind?) {
        syncStart = kind
        showsSync = true
    }

    private static func speedLabel(_ speed: Float) -> String { PlayerSpeedPicker.label(speed) }
    /// The speed button's menu. Picking a speed ends a kept hold speed: left in place, it came back over the picked speed
    /// at the next pause/play or episode. With fine control on it lists the usual speeds and opens the fine speed's
    /// slider on the panel's speed page (#5363).
    private var speedPicker: some View {
        PlayerSpeedPicker(session: session, choose: { endBoost(); session.setSpeed($0) },
                          offersSlider: true, openSlider: { openPanel(.speed) })
    }

    // MARK: Player panel

    /// Docked beside the picture on an iPad and an iPhone held sideways; a sheet on an iPhone held upright and under a
    /// watch page's player, which are too narrow for the picture and the panel side by side.
    private var panelInSheet: Bool { inline || upright }
    /// The panel, the channel list or the episodes docked and open: the controls hide behind it and take no taps.
    private var panelDocked: Bool { (showsPanel || showsChannels || showsEpisodes) && !panelInSheet }

    private func closeChannels() { withAnimation(.snappy(duration: 0.3)) { showsChannels = false } }

    private func closeEpisodes() { withAnimation(.snappy(duration: 0.3)) { showsEpisodes = false } }

    private func openPanel(_ page: PlayerPanelPage? = nil) {
        cancelPendingTap()
        if pausesOnSettings, !session.isLive, !session.paused {
            session.pausePlayback()
            pausedForPanel = true
        }
        panelStart = page
        withAnimation(.snappy(duration: 0.3)) { showsPanel = true }
    }

    private func closePanel() {
        guard showsPanel else { return }
        withAnimation(.snappy(duration: 0.3)) { showsPanel = false }
        // The sheet runs it once it has gone (`onDismiss`); docked, nothing is in the way.
        if !panelInSheet { runPanelAction() }
    }

    /// Plays on once the panel has closed, and the sheet it opened too (#9089).
    private func resumeAfterPanel() {
        guard pausedForPanel, panelAction == nil else { return }
        pausedForPanel = false
        if session.paused { session.togglePlayback() }
    }

    /// A sheet or prompt the panel asked for: the panel closes first.
    private func performPanel(_ action: PlayerPanelAction) {
        panelAction = action
        closePanel()
    }

    private func runPanelAction() {
        guard let action = panelAction else { return }
        panelAction = nil
        switch action {
        case .episodes: withAnimation(.snappy(duration: 0.3)) { showsEpisodes = true }
        case .sources: showsSources = true
        case .sendDanmaku: writesDanmaku = true
        case .danmakuList: showsDanmakuList = true
        case .danmakuSettings: showsDanmakuSettings = true
        case .subtitleSettings: showsSubtitleSettings = true
        case .skipTimes: showsSkip = true
        // Lining up subtitles or sound needs the video playing.
        case .sync(let kind): openSync(kind); resumeAfterPanel()
        case .addSubtitleFile(let slot): subtitleSlot = slot; importsSubtitleFile = true
        case .addSubtitleAddress(let slot): subtitleSlot = slot; asksSubtitleAddress = true
        case .searchSubtitles(let slot): subtitleSlot = slot; searchesSubtitles = true
        case .tvSignIn(let drive): tvSignIn = drive
        }
    }

    private func panel(docked: Bool) -> some View {
        PlayerPanel(channel: channel, session: session, inline: inline, docked: docked, start: panelStart,
                    showsDanmaku: $showsDanmaku, smoothsVideo: $smoothsVideo, audioOnly: $audioOnly,
                    videoFill: videoFillBinding, pictureAspect: pictureAspectBinding, frames: frames,
                    canSaveFrame: playingOn == nil && !audioOnly, canAudioOnly: playingOn == nil,
                    setSpeed: { endBoost(); session.setSpeed($0) }, perform: performPanel, close: closePanel)
    }

    // MARK: Middle and bottom

    /// The middle row: play/pause, with skip buttons beside it — unless two taps on a side already skip (#2061),
    /// in which case the buttons would only duplicate the gesture. Inline, at the top of a watch page, the skip
    /// buttons were left out entirely (#3207): smaller ones, as the play button already shrinks there.
    private var centerRow: some View {
        HStack(spacing: channelSteps ? 28 : 20) {
            if channelSteps { channelStepButton(back: true) }
            if seekable && !tapsSkip {
                let step = SkipInterval.seconds(skipInterval)
                Button { session.skip(-step); skipHaptic += 1; sought() } label: { PlayerIcon.image(SkipInterval.symbol(forward: false, seconds: step)) }
                    .buttonStyle(PlayerCircleStyle(size: inline ? 40 : 52))
                    .accessibilityLabel(L10n.text("Back %@ seconds", String(Int(step))))
            }
            Button { session.togglePlayback() } label: {
                // Swapped as the music player's is.
                PlayerIcon.image(session.paused ? "play.fill" : "pause.fill").contentTransition(.symbolEffect(.replace))
            }
                .buttonStyle(PlayerCircleStyle(size: inline ? 50 : 68))
                .accessibilityLabel(L10n.text(session.paused ? "Play" : "Pause"))
                .accessibilityIdentifier("player.playPause")
            if seekable && !tapsSkip {
                let step = SkipInterval.seconds(skipInterval)
                Button { session.skip(step); skipHaptic += 1; sought() } label: { PlayerIcon.image(SkipInterval.symbol(forward: true, seconds: step)) }
                    .buttonStyle(PlayerCircleStyle(size: inline ? 40 : 52))
                    .accessibilityLabel(L10n.text("Forward %@ seconds", String(Int(step))))
            }
            if channelSteps { channelStepButton(back: false) }
        }
        .simultaneousGesture(TapGesture().onEnded { keepChrome() })
    }

    private func channelStepButton(back: Bool) -> some View {
        Button { store.step(back: back, from: channel, session: session)?.go() } label: { PlayerIcon.image(back ? "backward.end.fill" : "forward.end.fill") }
            .buttonStyle(PlayerCircleStyle(size: inline ? 40 : 52))
            .accessibilityLabel(L10n.text(back ? "Previous Channel" : "Next Channel"))
            .accessibilityIdentifier(back ? "player.previousChannel" : "player.nextChannel")
    }

    /// The buttons by the seek bar (12-18): what is touched while watching, in two capsules. Previous and Next stand
    /// at the lists capsule's two ends, as on the Mac, with the lists between them (Episodes, or a live channel's
    /// Channel List, Program Guide and Back to Live); Danmaku, Subtitles, Speed and Rotate follow. Beside each other,
    /// a tap meant for one changed the episode the other way (#11216, #1113). Full Screen is a circle of its own,
    /// apart, as in YouTube's and Bilibili's players
    /// (#1217, #1222). On a watch page the episodes are listed under the picture, so only Speed and Full Screen show.
    /// Beside the time while there is room; on an iPhone held upright, a row of their own under the seek bar.
    @ViewBuilder private var stepButtons: some View {
        // A live video keeps Next and the lists in the small player too (#6022): switching channels took going to full
        // screen first. Any other video's episodes are on the page under it.
        let listsHere = !inline || session.isLive
        let previous = listsHere && !channelSteps ? store.step(back: true, from: channel, session: session) : nil
        let next = listsHere && !channelSteps ? store.step(back: false, from: channel, session: session) : nil
        let episodes = listsHere && showsEpisodesButton && PlayerEpisodesSheet.offered(for: channel, in: store)
        let channels = listsHere && PlayerChannelsSheet.offered(for: channel, session: session, in: store)
        let guide = listsHere && PlayerGuideSheet.offered(for: channel, in: store)
        let backToLive = listsHere && PlayerBackToLiveButton<EmptyView>.offered(for: channel, in: store)
        // The speed keeps its place while the next episode loads, too: without it the capsule shrank for
        // the load and grew back when the timeline arrived (#5364). A replay never offers it.
        let speeds = showsSpeedButton && !session.isBroadcast && (session.hasTimeline || (session.loading && session.replayProgressDuration == nil))
        let danmaku = !inline && showsDanmakuButton
        let subtitles = !inline && showsSubtitlesButton
        let lists = previous != nil || next != nil || episodes || channels || guide || backToLive
        let settings = danmaku || subtitles || speeds || rotates
        // Upright, a live channel's or a replay's list buttons keep only their symbols, or the row ran past the screen
        // (#4170).
        let tight = upright && (session.isLive || backToLive)
        if lists || settings || toggleFullScreen != nil {
            HStack(spacing: 8) {
                if lists {
                    // One glass capsule, as the top row's buttons (`chromeGroup`).
                    HStack(spacing: 0) {
                        if let previous {
                            Button { previous.go() } label: { PlayerIcon.image("backward.end.fill") }
                                .buttonStyle(PlayerCircleStyle(size: 36))
                                .disabled(previous.busy)
                                .accessibilityLabel(previous.title(back: true))
                                .accessibilityIdentifier("player.previous")
                        }
                        if episodes {
                            PlayerEpisodesButton(channel: channel, isPresented: $showsEpisodes.animation(.snappy(duration: 0.3))) {
                                HStack(spacing: 6) {
                                    PlayerIcon.image(PlayerEpisodesSheet.symbol)
                                    Text(L10n.text("Episodes"))
                                }
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).frame(height: 36)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if channels {
                            PlayerChannelsButton(channel: channel, session: session, isPresented: $showsChannels.animation(.snappy(duration: 0.3))) {
                                HStack(spacing: 6) {
                                    PlayerIcon.image(PlayerChannelsSheet.symbol)
                                    if !tight { Text(L10n.text("Channel List")) }
                                }
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).frame(height: 36)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if guide {
                            PlayerGuideButton(channel: channel, isPresented: $showsGuide) {
                                HStack(spacing: 6) {
                                    PlayerIcon.image(PlayerGuideSheet.symbol)
                                    if !tight { Text(L10n.text("Program Guide")) }
                                }
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).frame(height: 36)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if backToLive {
                            PlayerBackToLiveButton(channel: channel) {
                                HStack(spacing: 6) {
                                    PlayerIcon.image("dot.radiowaves.left.and.right")
                                    Text(L10n.text("Back to Live"))
                                }
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 12).frame(height: 36)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if let next {
                            Button { next.go() } label: { PlayerIcon.image("forward.end.fill") }
                                .buttonStyle(PlayerCircleStyle(size: 36))
                                .disabled(next.busy)
                                .accessibilityLabel(next.title(back: false))
                        }
                    }
                    .chromeGroup()
                }
                // A row of their own: the lists at its start, the rest at its end.
                if buttonsOwnRow { Spacer(minLength: 0) }
                if settings {
                    HStack(spacing: 0) {
                        if danmaku { danmakuButton }
                        if subtitles { subtitlesButton }
                        if speeds { speedButton }
                        if rotates { rotateButton }
                    }
                    .chromeGroup()
                }
                if let toggleFullScreen {
                    let full = layout == .pageFullScreen
                    // The system's own full-screen arrows, as AVKit and Photos show them; filling the screen, they point inward.
                    Button(action: toggleFullScreen) {
                        PlayerIcon.image(full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15, weight: .semibold))
                    }
                        .buttonStyle(PlayerCircleStyle(size: 36))
                        .accessibilityLabel(L10n.text(full ? "Exit Full Screen" : "Full Screen"))
                        .accessibilityIdentifier("player.fullScreen")
                }
            }
            .simultaneousGesture(TapGesture().onEnded { keepChrome() })
        }
    }

    /// An iPhone held upright: the buttons have a row of their own under the seek bar, which leaves the time too little
    /// room beside it. A live channel has no seek bar, so its LIVE badge keeps them company.
    private var buttonsOwnRow: Bool { upright && !inline && !session.isBroadcast }

    /// Turns the picture even with Portrait Orientation Lock on, the way the system's own rotation can't. Only on a
    /// phone-sized screen: iPhone Duo's inner display (regular both ways) ignores orientations.
    private var rotates: Bool { canRotate && showsRotateButton }

    private func rotateByHand() {
        decidedCacheOrientation = true
        let landscape = verticalSizeClass != .compact
        if landscape { turnedByHand() }
        PlayerOrientation.set(landscape: landscape)
    }

    private var rotateButton: some View {
        let landscape = verticalSizeClass == .compact
        return Button {
            rotateByHand()
        } label: {
            PlayerIcon.image(landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
        }
        .buttonStyle(PlayerCircleStyle(size: 36))
        .accessibilityLabel(L10n.text(landscape ? "Rotate to Portrait" : "Rotate to Landscape"))
        .accessibilityIdentifier("player.rotate")
    }

    /// Danmaku: a tap opens the menu (owner, 12-29), where showing or hiding the comments comes first. A slash
    /// crosses the mark while they are hidden.
    private var danmakuButton: some View {
        Menu { danmakuItems } label: {
            PlayerIcon.image(DanmakuPreference.symbol(shown: showsDanmaku))
        }
        .menuOrder(.fixed)
        // The round shape the menu collapses back into (#11236), as in the UIKit controls.
        .menuStyle(.button).buttonStyle(PlayerCircleStyle(size: 36)).buttonBorderShape(.circle).menuIndicator(.hidden)
        .accessibilityLabel(L10n.text("Danmaku"))
        .accessibilityValue(L10n.text(showsDanmaku ? "On" : "Off"))
        .accessibilityIdentifier("player.danmaku")
    }

    /// Subtitles (#3650): the panel on its Subtitles page, with the tracks, files, style and sync. Filled and orange
    /// while subtitles show (#10220), as the danmaku mark is uncrossed while comments do: white filled and white
    /// outline read the same at a glance.
    private var subtitlesButton: some View {
        let showing = session.externalSubtitles.selected != nil || session.mpv.map { $0.selectedSubtitle != nil }
            ?? (tracks.legible.flatMap { tracks.selected(in: $0) } != nil)
        return Button { openPanel(.subtitles) } label: {
            PlayerIcon.image(showing ? "captions.bubble.fill" : "captions.bubble")
                .foregroundStyle(showing ? Color.orange : Color.white)
        }
        .buttonStyle(PlayerCircleStyle(size: 36))
        .accessibilityLabel(L10n.text("Subtitles"))
        .accessibilityIdentifier("player.subtitlesMenu")
    }

    /// The speed, by the seek bar: a tap lists them all, from a quarter to four times. At normal speed it says "Speed"
    /// (倍速), as video apps label it: a bare "1×" didn't read as a button, so 1.25× seemed missing (#3939).
    private var speedButton: some View {
        // A kept boost is the speed playing, so the button says that (#4622).
        let playing = session.boost ?? PlaybackSpeed.playable(speed, limit: session.speedLimit)
        return Menu { speedPicker } label: {
            HStack(spacing: 4) {
                Text(playing == 1 && speed == 1 ? L10n.text("Speed") : Self.speedLabel(playing))
                // Slower than chosen: the video can't play that fast (`PlaybackSession.speedLimit`).
                if session.boost == nil, playing < speed { Text(Self.speedLabel(speed)).strikethrough().opacity(0.55) }
            }
            .font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .frame(minWidth: 36).padding(.horizontal, 6).frame(height: 36)
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).buttonBorderShape(.capsule).menuIndicator(.hidden)
        .accessibilityLabel(L10n.text("Playback Speed"))
        .accessibilityValue(Self.speedLabel(playing))
        .accessibilityIdentifier("player.speed")
    }

    @ViewBuilder private var bottomRow: some View {
        if session.isBroadcast {
            HStack {
                Text(L10n.text("LIVE")).font(.caption.weight(.bold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.red, in: Capsule())
                Spacer(minLength: 0)
                stepButtons
            }
        } else if session.hasTimeline {
            VStack(spacing: 8) {
                // Dragging holds the controls up itself (`hold`); a tap gesture here would compete with the scrubber's drag.
                SeekBar(clock: clock, moving: chromeVisible && !session.paused, hold: { if $0 { cancelPendingTap() }; scrubbingBar = $0; hold($0) }, sought: sought,
                        marks: session.chapters.map(\.start), skipMarks: skipMarks, sliding: swipeOnBar,
                        slideStart: swipeOnBar ? swipeStart : nil,
                        previewLength: inline ? SlideScrubBar.compactPreview : 160) { if !buttonsOwnRow { stepButtons } }
                    // Gone mid-drag (the next episode began): what made way for the frame comes back.
                    .onDisappear { scrubbingBar = false }
                if buttonsOwnRow {
                    stepButtons.opacity(scrubbingBar ? 0 : 1).animation(.easeOut(duration: 0.15), value: scrubbingBar)
                }
            }
        } else if let duration = session.replayProgressDuration {
            if buttonsOwnRow {
                VStack(spacing: 8) {
                    ReplayProgressBar(session: session, duration: duration, hold: hold)
                    stepButtons
                }
            } else {
                HStack(alignment: .bottom) {
                    ReplayProgressBar(session: session, duration: duration, hold: hold)
                    stepButtons
                }
            }
        } else if buttonsOwnRow {
            // Loading with no timeline yet (#2678): the buttons sit where they will be under the seek bar, so they
            // neither drop nor jump when it arrives (#5364).
            VStack(spacing: 8) {
                Color.clear.frame(height: SeekBar<EmptyView>.height)
                stepButtons
            }
        } else {
            // Loading with no timeline yet (#2678): the buttons sit where the seek bar's time row will put
            // them, at its height, so they neither drop nor jump when the bar arrives (#5364).
            HStack(alignment: .top) {
                Spacer(minLength: 0)
                stepButtons
            }
            .frame(height: SeekBar<EmptyView>.height, alignment: .top)
        }
    }

    /// The position moved by a button or the seek bar: the Lock Screen follows.
    private func sought() {
        keepChrome()
        nowPlaying.update(title: channel.name, session: session)
    }

    private var pipPlaceholder: some View {
        VStack(spacing: 14) {
            PlayerIcon.image("pip").font(.system(size: 48, weight: .light))
            Text(L10n.text("Playing in Picture in Picture")).font(.callout)
        }
        .foregroundStyle(.white.opacity(0.6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .playerBleed(!inline)
    }
}

/// The comments over the picture. Only this view reads them, so a live room's chat redraws it alone, not the player with
/// its open menus (#4501, #5041, #5010).
private struct PlayerDanmakuLayer: View {
    let session: PlaybackSession

    var body: some View {
        let comments = session.danmaku
        if !comments.isEmpty {
            DanmakuOverlay(player: session.player, comments: comments, opacity: session.danmakuOpacity, revision: session.danmakuRevision, engine: session.mpv)
        }
    }
}

/// Chooses what Picture in Picture shows (`PictureInPictureSource`). In a view of its own, as the comments are read here
/// too: a live room's chat runs only this small body again, not the player's.
private struct PictureInPictureFeedChoice: View {
    let session: PlaybackSession
    let pip: PictureInPicture
    let showsDanmaku: Bool

    private struct Choice: Equatable {
        let source: PictureInPictureSource
        let mpv: ObjectIdentifier?
        let showsDanmaku: Bool
    }

    var body: some View {
        let source = PictureInPictureSource.choose(mpv: session.mpv != nil,
                                                   appSubtitles: session.subtitles.needsClock || session.secondarySubtitles.needsClock,
                                                   danmaku: showsDanmaku && !session.danmaku.isEmpty)
        Color.clear.frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: Choice(source: source, mpv: session.mpv.map(ObjectIdentifier.init), showsDanmaku: showsDanmaku), initial: true) { _, choice in
                pip.show(choice.source, session: session, showsDanmaku: choice.showsDanmaku)
            }
    }
}

/// Danmaku List, off while there are no comments: whether there are any is read here rather than in the player's body,
/// and not at all while the menu is open, when the value frozen as it opened stands (`PlayerMenuFreeze`).
struct PlayerDanmakuListButton: View {
    let session: PlaybackSession
    let frozenEmpty: Bool?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label(L10n.text("Danmaku List"), menuIcon: "list.bullet.rectangle") }
            .disabled(frozenEmpty ?? session.danmaku.isEmpty)
    }
}

/// The top of an iPhone watch page before the picture: the cover filling the width, blurred, under a spinner.
/// While nothing is starting, the whole cover shows clear over that blur.
struct WatchCoverBackdrop: View {
    let poster: URL?
    var headers: [String: String] = [:]
    var loading = true
    var clear = false
    /// What the wait has to say, by how long it has run (see `WaitSpinner`).
    var status: (@MainActor (TimeInterval) -> PlaybackWait)? = nil
    @State private var aspect: CGFloat?
    var body: some View {
        ZStack {
            Color.black
            PosterImage(url: poster, headers: headers, symbol: nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                .blur(radius: 24).scaleEffect(1.2)
                .overlay(Color.black.opacity(0.35))
                .accessibilityHidden(true)
            if clear, poster != nil {
                PosterImage(url: poster, headers: headers, aspect: $aspect)
                    .aspectRatio(aspect ?? 2.0 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    .padding(.vertical, 14)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            if loading {
                if LoadingStyle.isClassic {
                    WaitSpinner(status: status)
                } else {
                    // The chosen pattern's dots across the player while it waits, as in full screen.
                    BreathingField(pattern: .current)
                    WaitSpinner(status: status, mark: false)
                }
            }
        }
        .animation(.easeOut(duration: 0.3), value: clear)
        .clipped()
    }
}

/// The breathing dots first (`BreathingDots`, in place of a spinner); once the wait has run `PlaybackWait.detailsAfter`,
/// its line and small print along the bottom, so the dots stay where they were.
struct WaitSpinner: View {
    var status: (@MainActor (TimeInterval) -> PlaybackWait)?
    /// Off where the player's own dots already fill the picture.
    var mark = true
    @State private var started = Date()
    var body: some View {
        ZStack {
            if mark {
                if LoadingStyle.isClassic { ProgressView().appControlSize(.large).tint(.white) }
                else { BreathingDots(size: 40, color: .white) }
            }
            if let status {
                TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(started))
                    let speaks = elapsed >= PlaybackWait.detailsAfter
                    VStack(spacing: 5) {
                        if speaks {
                            let wait = status(elapsed)
                            Text(wait.message).font(.footnote.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                            WaitDetails(detail: wait.detail, steps: Array(wait.steps.suffix(2)))
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .animation(.smooth(duration: 0.45), value: speaks)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// Whether a menu is open: SwiftUI's `Menu` opens UIKit's context menu, whose container joins the window while it
/// shows. Read only when the player's controls are about to fade (#1500). The container is not always a subview of
/// the window itself, so looking only at the window's own subviews can miss it, and the menu shut a few seconds
/// after the last tap (#2341): the whole subtree is walked instead.
@MainActor enum OpenMenu {
    static var showing: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains { window in
            !window.isHidden && containsContextMenu(in: window)
        }
    }

    private static func containsContextMenu(in view: UIView) -> Bool {
        for subview in view.subviews where !subview.isHidden {
            if String(describing: type(of: subview)).contains("ContextMenuContainer") { return true }
            if containsContextMenu(in: subview) { return true }
        }
        return false
    }
}

/// Where the iPhone and iPad player is drawn.
enum MobilePlayerLayout {
    /// A screen of its own (the full-screen player).
    case screen
    /// The top of an iPhone watch page, under the status bar, or an iPad page's banner.
    case inline
    /// A watch page's player filling the screen; Back returns to the page.
    case pageFullScreen
}

/// The player at the top of an iPhone watch page (`VideoDetailView`).
struct WatchPlayback {
    /// Filling the screen, or at the top of the page.
    var fullScreen: Bool
    /// Full Screen, or back to the page. True when the picture is wider than tall, so the phone turns.
    var toggleFullScreen: (_ landscape: Bool) -> Void
    /// Back, out of the page; in an iPad's page, which keeps its own Back (`stops`), the end of the video.
    var leave: () -> Void
    var stops = false
    /// The picture, or an error, has taken the place of the wait: the page's cover can go.
    var started: (Bool) -> Void = { _ in }
    /// The page's player, so the cover over it can say how its wait goes.
    var opened: (PlaybackSession) -> Void = { _ in }
}

/// The full-screen player sets the app's appearance; one at the top of a page sets only its own.
struct PlayerScheme: ViewModifier {
    let ownsScreen: Bool
    func body(content: Content) -> some View {
        if ownsScreen { content.preferredColorScheme(.dark) } else { content.environment(\.colorScheme, .dark) }
    }
}

extension View {
    /// Under the status bar and the home indicator on a screen of its own; inside its frame at the top of a page,
    /// where reaching into the safe area would run the picture under the status bar. One view either way: a branch
    /// for each made a watch page going full screen build the picture's layer anew, and Picture in Picture stayed
    /// with the old one, off screen, so it couldn't start (#652).
    func playerBleed(_ bleeds: Bool, edges: Edge.Set = .all) -> some View {
        ignoresSafeArea(edges: bleeds ? edges : [])
    }

    /// The picture pinched larger and moved (#4378), kept inside the player's frame (a watch page's, too). Always
    /// applied, at 1 when not zoomed, so the picture's layer is never built anew (#652).
    func pictureZoom(_ zoom: PictureZoom?) -> some View {
        scaleEffect(zoom?.scale ?? 1).offset(zoom?.offset ?? .zero).clipped()
    }
}

#endif

// Shared with the Mac player, which draws the same controls (DesktopPlaybackView).
#if !os(tvOS)

/// The position and the length in a capsule over a scrubber the width of the screen, as in YouTube's player, and
/// scrubbing as in Telegram's: while dragged, only the bar, the time and a frame from that point (above the handle)
/// follow the finger, and the video seeks once, when the finger lifts. Seeking the playing video along with the finger
/// left it stuttering behind. A view of its own, so only it redraws as the position moves.
struct SeekBar<Accessory: View>: View {
    /// The height of the time's row, which the accessory shares: the episode buttons are 36 points round.
    static var timeRow: CGFloat { 36 }
    /// The whole bar: the time's row, the gap under it, and the bar's own row.
    static var height: CGFloat { timeRow + 6 + 32 }
    let clock: PlayerClock
    /// Playing with the controls showing: the bar follows the player every frame.
    let moving: Bool
    let hold: (Bool) -> Void
    let sought: () -> Void
    /// Where the chapters start, in seconds: the handle ticks as it crosses one (#1600).
    var marks: [Double] = []
    /// Where the intro ends and the outro starts while skipping is on (#4420): a small dot on the bar at each.
    var skipMarks: [Double] = []
    /// A slide across the picture is scrubbing (#4272): the bar shows it as if held, with the frame above the handle.
    var sliding = false
    /// Where that slide began (#5527): the capsule says how far it has moved, as the slim bar with the
    /// controls hidden does. Nil for a drag on the bar itself.
    var slideStart: Double? = nil
    /// The longer side of the frame above the handle: smaller in a watch page's player (#4272, #4280).
    var previewLength: CGFloat = 160
    /// At the right of the time: the episode buttons.
    @ViewBuilder let accessory: () -> Accessory
    /// Where a drag began: the time at the handle and the point the finger or mouse moves from.
    @State private var drag: (position: Double, location: CGPoint)?
    /// Slower scrubbing while the finger moves away from the bar: half, a quarter and a tenth of the speed (Telegram).
    @State private var fineness = 1.0
    /// Counts the chapter starts and ends of the video the handle has reached, one tick each (`ScrubPreview.ticks`).
    @State private var ticks = 0
    @State private var width: CGFloat = 0
    @State private var timeWidth: CGFloat = 0

    var body: some View {
        // While it plays, as often as the handle moves (`frameInterval`); paused, held or hidden, only when the clock changes.
        let follows = moving && clock.scrubbing == nil
        TimelineView(.animation(minimumInterval: Self.frameInterval(duration: clock.duration, width: width), paused: !follows)) { _ in
            bar(clock.scrubbing ?? (follows ? clock.currentPosition : clock.position))
        }
        // Outside the bar, which is one accessibility element. Gone while scrubbing, when the time grows with the
        // scrubbing speed's label and the finger is there to scrub.
        .overlay(alignment: .topTrailing) {
            if drag == nil && !sliding { accessory().frame(height: Self.timeRow).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.15), value: drag == nil && !sliding)
        .sensoryFeedback(.selection, trigger: fineness)
        // The handle taken hold of, then a tick at each chapter and at either end (#1600): nothing while it only slides.
        .sensoryFeedback(trigger: drag != nil) { _, held in held ? .impact(flexibility: .soft, intensity: 0.6) : nil }
        .sensoryFeedback(.selection, trigger: ticks)
    }

    /// How often the playing bar is drawn: each time its handle moves about half a point, at most 60 times a second, and
    /// at least twice a second for the time beside it. A film's handle moves a tenth of a point a second, and the bar
    /// was drawn on every frame of a 120 Hz screen while the controls showed (#1428).
    static func frameInterval(duration: Double, width: CGFloat) -> Double {
        guard duration.isFinite, duration > 0, width > 0 else { return 0.5 }
        return min(0.5, max(1.0 / 60, duration / Double(width) / 2))
    }

    private func bar(_ position: Double) -> some View {
        // The handle's place comes from the width layout actually gives the bar, not the width remembered
        // from the last geometry change: paused, the TimelineView above doesn't redraw across a rotation,
        // and the remembered width stayed the portrait one on a landscape bar — the fill stopped halfway
        // at 87% played, the times right, until rotating again forced a redraw (#6350). The remembered
        // width still serves the drag maths and the frame interval.
        GeometryReader { proxy in
            content(position, width: proxy.size.width)
        }
        .frame(height: Self.height)
    }

    private func content(_ position: Double, width: CGFloat) -> some View {
        let duration = clock.duration
        let value = min(max(0, position), duration)
        let x = duration > 0 ? width * value / duration : 0
        let held = drag != nil || sliding
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(Self.format(value) + " / " + Self.format(duration))
                if sliding, let slideStart {
                    let moved = value - slideStart
                    Text((moved < 0 ? "\u{2212}" : "+") + Self.format(abs(moved))).foregroundStyle(.white.opacity(0.75))
                }
                if let speed = Self.fineLabel(fineness) { Text(speed).foregroundStyle(.white.opacity(0.75)) }
            }
            // Held, the time is what the finger is aiming at, too small to read in the corner (#11532): it grows and rides
            // above the handle, under the frame there, and goes back to its corner on release.
            .font((held ? Font.title3 : .footnote).monospacedDigit().weight(held ? .semibold : .medium))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, held ? 13 : 10).padding(.vertical, 5)
            .playerSurface(.regular, in: Capsule())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timeWidth = $0 }
            .frame(height: Self.timeRow)
            .offset(x: held ? min(max(0, x - timeWidth / 2), max(0, width - timeWidth)) : 0)
            .animation(ContinuousMotion.settle, value: held)
            .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                // The played part is an overlay, so it never sizes the bar: at the very end it is the bar's whole
                // measured width, and as a child it held the bar (and the watch page around it) at the landscape
                // width after leaving Full Screen (#1008).
                Capsule().fill(.white.opacity(0.25)).frame(height: held ? 6 : 4)
                    .overlay {
                        BufferedTrack(ranges: clock.bufferedRanges, duration: duration).fill(.white.opacity(0.65))
                            .clipShape(Capsule()).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: max(0, x)) }
                ProgressBarMark.marks(skipMarks, duration: duration, width: width)
                Circle().fill(.white)
                    .frame(width: held ? 24 : 14, height: held ? 24 : 14)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .offset(x: x - (held ? 12 : 7))
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { self.width = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { changed($0, value: value, duration: duration) }
                .onEnded { ended($0) })
            .animation(.spring(duration: 0.3, bounce: 0.3), value: held)
        }
        // The frame at the finger, above the time, centred on the handle and kept on screen.
        .overlay(alignment: .topLeading) {
            if held, let preview = clock.preview {
                // Sized here rather than by the overlay, which offered the bar's own height: the frame then sat on
                // the bar and its handle, not above them. An upright video's frame is as tall as a wide one's is wide.
                let size = Self.previewSize(width: preview.width, height: preview.height, length: previewLength)
                Image(decorative: preview, scale: 1).resizable()
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.8), lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 6)
                    .offset(x: min(max(0, x - size.width / 2), max(0, width - size.width)), y: -size.height - 8)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.12), value: held && clock.preview != nil)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Playback Position"))
        .accessibilityValue(Self.format(value))
        .accessibilityIdentifier("player.seek")
        .accessibilityAdjustableAction { direction in
            let step = SkipInterval.current()
            clock.seek(to: min(max(0, value + (direction == .increment ? step : -step)), duration), tolerance: SeekTolerance.skip(step))
            sought()
        }
    }

    private func changed(_ gesture: DragGesture.Value, value: Double, duration: Double) {
        guard duration > 0, width > 0 else { return }
        if drag == nil {
            let start = gesture.startLocation
            #if os(macOS)
            // Start under the mouse (#6102), unless it took hold of the 14-point handle midway up the 32-point row.
            let onHandle = hypot(start.x - width * value / duration, start.y - 16) <= 7
            let position = onHandle ? value : duration * Double(min(max(0, start.x / width), 1))
            #else
            // From where the video is, wherever the finger lands (YouTube, Telegram). A tap still jumps (see `ended`).
            let position = value
            #endif
            drag = (position, start)
            hold(true)
            clock.scrub(to: position, secondsPerPoint: duration / Double(width))
        }
        guard let begin = drag else { return }
        let away = abs(gesture.location.y - begin.location.y)
        let wanted = away > 150 ? 0.1 : away > 100 ? 0.25 : away > 50 ? 0.5 : 1
        if wanted != fineness {
            // Carry on from here at the new speed, so the handle doesn't jump.
            fineness = wanted
            drag = (clock.scrubbing ?? begin.position, gesture.location)
            return
        }
        let moved = Double((gesture.location.x - begin.location.x) / width) * duration * fineness
        let target = min(max(0, begin.position + moved), duration)
        if ScrubPreview.ticks(from: clock.scrubbing ?? begin.position, to: target, marks: marks, duration: duration) { ticks += 1 }
        clock.scrub(to: target, secondsPerPoint: duration / Double(width) * fineness)
    }

    private func ended(_ gesture: DragGesture.Value) {
        guard drag != nil else { return }
        #if !os(macOS)
        // A tap on the bar, with no slide, goes to that point. On the Mac the press already did, and the shortest drag counts.
        if hypot(gesture.translation.width, gesture.translation.height) < 6, width > 0, clock.duration > 0 {
            clock.scrub(to: clock.duration * Double(min(max(0, gesture.startLocation.x / width), 1)), secondsPerPoint: clock.duration / Double(width))
        }
        #endif
        drag = nil
        fineness = 1
        hold(false)
        clock.endScrub()
        sought()
    }

    /// The preview's size in points: the frame's shape, `length` wide for a wide picture and `length` tall for an
    /// upright one.
    static func previewSize(width: Int, height: Int, length: CGFloat = 160) -> CGSize {
        guard width > 0, height > 0 else { return CGSize(width: length, height: (length * 9 / 16).rounded()) }
        let scale = length / CGFloat(max(width, height))
        return CGSize(width: (CGFloat(width) * scale).rounded(), height: (CGFloat(height) * scale).rounded())
    }

    static func fineLabel(_ fineness: Double) -> String? {
        switch fineness {
        case 0.5: L10n.text("Half-Speed Scrubbing")
        case 0.25: L10n.text("Quarter-Speed Scrubbing")
        case ..<0.25: L10n.text("Fine Scrubbing")
        default: nil
        }
    }

    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.isFinite ? max(0, seconds) : 0)
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// Where the intro ends or the outro starts on a progress bar (#4420): a small dark dot in a white ring, as in the
/// reporter's player, under the handle.
struct ProgressBarMark: View {
    static let size: CGFloat = 8

    var body: some View {
        Circle().fill(.black.opacity(0.55))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .frame(width: Self.size, height: Self.size)
            .allowsHitTesting(false)
    }

    /// Each of `marks` (seconds) at its place on a bar `width` points long, in a ZStack aligned to the bar's leading edge.
    static func marks(_ marks: [Double], duration: Double, width: CGFloat) -> some View {
        ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
            if duration > 0, width > 0, mark > 0, mark < duration {
                ProgressBarMark().offset(x: width * mark / duration - size / 2)
            }
        }
    }
}

#endif

#if os(iOS)

/// A slide across the picture with the controls hidden (#4272, #4269): a slim bar along the bottom and, above its
/// handle and kept inside the picture, the frame there (Settings › Playback › Scrub Preview Thumbnails) and the time
/// in a small capsule, as in Bilibili and SenPlayer. Smaller in a watch page's player (#4280).
struct SlideScrubBar: View {
    /// The longer side of the frame in a watch page's player; the full-screen one is the seek bar's 160.
    static let compactPreview: CGFloat = 112
    let clock: PlayerClock
    /// Where the slide began.
    let start: Double
    var marks: [Double] = []
    /// In a watch page's player.
    let compact: Bool
    @State private var width: CGFloat = 0
    @State private var bubble: CGFloat = 0

    var body: some View {
        let duration = clock.duration
        let target = min(max(0, clock.scrubbing ?? start), duration)
        let x = duration > 0 ? width * target / duration : 0
        let moved = target - start
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            VStack(spacing: compact ? 4 : 6) {
                if let preview = clock.preview {
                    let size = SeekBar<EmptyView>.previewSize(width: preview.width, height: preview.height, length: compact ? Self.compactPreview : 160)
                    let corner: CGFloat = compact ? 6 : 8
                    Image(decorative: preview, scale: 1).resizable()
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: corner))
                        .overlay(RoundedRectangle(cornerRadius: corner).stroke(.white.opacity(0.8), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 6)
                        .transition(.opacity)
                }
                HStack(spacing: 6) {
                    Text(SeekBar<EmptyView>.format(target) + " / " + SeekBar<EmptyView>.format(duration))
                    Text((moved < 0 ? "\u{2212}" : "+") + SeekBar<EmptyView>.format(abs(moved))).foregroundStyle(.white.opacity(0.7))
                }
                // As on the seek bar (#11532): the time a slide is aiming at, large enough to read mid-slide.
                .font((compact ? Font.headline : .title3).monospacedDigit().weight(.semibold))
                .padding(.horizontal, compact ? 8 : 10).padding(.vertical, compact ? 3 : 5)
                .playerSurface(.regular, in: Capsule(), backed: true)
            }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bubble = $0 }
            .offset(x: min(max(0, x - bubble / 2), max(0, width - bubble)))
            // The track from the width layout gives it, as the seek bar's is (#6350): the remembered width
            // can lag a rotation, and the fill then stops short of the handle's real place.
            GeometryReader { proxy in
                let laid = proxy.size.width
                let handle = duration > 0 ? laid * target / duration : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.3)).frame(height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: max(0, handle)) }
                    ProgressBarMark.marks(marks, duration: duration, width: laid)
                    Circle().fill(.white).frame(width: 10, height: 10)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .offset(x: handle - 5)
                }
                .frame(maxWidth: .infinity, minHeight: 10)
            }
            .frame(height: 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.12), value: clock.preview != nil)
    }
}

/// The mini progress bar along the bottom edge while the controls are hidden (#8240, #7799): the seek bar's
/// colours without its handle or time — what has played in white, what is buffered much paler behind it, so the two
/// tell apart on so thin a line (#9547). A dark backing keeps the three shades apart over a bright picture too. It
/// follows the clock as the seek bar does, drawn each time the fill moves about half a point and not at
/// all while paused, so a hidden-controls film costs no per-frame work.
struct MiniProgressBar: View {
    let clock: PlayerClock
    let playing: Bool
    @State private var width: CGFloat = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: SeekBar<EmptyView>.frameInterval(duration: clock.duration, width: width),
                                paused: !playing)) { _ in
            bar(playing ? clock.currentPosition : clock.position)
        }
    }

    private func bar(_ position: Double) -> some View {
        // From the width layout actually gives it, not the remembered one, as the seek bar's fill is (#6350).
        GeometryReader { proxy in
            let duration = clock.duration
            let value = min(max(0, position), max(0, duration))
            ZStack(alignment: .leading) {
                Rectangle().fill(.black.opacity(0.45))
                Rectangle().fill(.white.opacity(0.25))
                BufferedTrack(ranges: clock.bufferedRanges, duration: duration).fill(.white.opacity(0.45))
                Rectangle().fill(.white)
                    .frame(width: duration > 0 ? proxy.size.width * value / duration : 0)
            }
        }
        .frame(height: 3)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

#endif

#if os(iOS)

/// The video's name in the full-screen top row (#4859). The row has one line for it between Back and the buttons, so a
/// long name, often a file name with the episode at its end, was cut at the end while watching. While the controls show,
/// a name longer than its line moves sideways through that line and back (`TitleScroll`): the start held, the move, the
/// end held, the way back. It moves inside the line's own frame and is clipped to it, so it never runs under the
/// buttons' capsule or the time and battery. The cut one-line name stays in the layout, hidden, so the row is measured
/// and arranged as before, and VoiceOver reads the whole name from it.
///
/// The controls hide 3 s after the last touch, sooner than most rounds take, so the time a round has run is kept while
/// they hide and goes on when they show again: each tap shows more of the name instead of its start again. A new name,
/// or a line of another width (the phone turned, the status moving into the row), starts from the beginning. With
/// Reduce Motion the name stays still, cut at its end as before.
private struct PlayerTitle: View {
    let title: PlayerTitleText
    /// The controls show: the name moves only while it can be seen.
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    /// The line's width, and the whole name's on one line.
    @State private var room: CGFloat = 0
    @State private var whole: CGFloat = 0
    /// Seconds of rounds run while the controls showed before, and when the present showing started.
    @State private var played: Double = 0
    @State private var since: Date?
    /// The episode or file name after the video's name, smaller and gray, so the video's name leads (#9446, #9621).
    private var styled: AttributedString {
        var name = AttributedString(title.name), tail = AttributedString(title.tail)
        name.font = .headline
        tail.font = .subheadline
        tail.foregroundColor = .white.opacity(0.65)
        return name + tail
    }

    private var scroll: TitleScroll? {
        reduceMotion ? nil : TitleScroll(titleWidth: Double(whole), shownWidth: Double(room))
    }
    private var moving: Bool { shown && scroll != nil }

    var body: some View {
        Text(styled).lineLimit(1)
            .accessibilityLabel(title.whole)
            .opacity(scroll == nil ? 1 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .background {
                // The whole name on one line, measured and never drawn.
                Text(styled).lineLimit(1).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { whole = $0 }
            }
            .overlay {
                if let scroll {
                    // Ticks only while the controls show; hidden, it keeps the last frame.
                    TimelineView(.animation(paused: since == nil)) { context in
                        let moved = CGFloat(scroll.offset(at: elapsed(at: context.date)))
                        Color.clear.overlay(alignment: .leading) {
                            Text(styled).lineLimit(1).fixedSize()
                                .offset(x: direction == .rightToLeft ? moved : -moved)
                        }
                        .clipped()
                    }
                    // The cut name under it already tells VoiceOver the whole name.
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: moving, initial: true) { _, isMoving in
                if isMoving {
                    since = .now
                } else if let start = since {
                    played += Date.now.timeIntervalSince(start)
                    since = nil
                }
            }
            .onChange(of: scroll) { _, _ in restart() }
            .onChange(of: title) { _, _ in restart() }
    }

    private func elapsed(at date: Date) -> Double {
        played + (since.map { date.timeIntervalSince($0) } ?? 0)
    }

    private func restart() {
        played = 0
        if since != nil { since = .now }
    }
}

/// The top row's three parts: Back, the title and the buttons. All in one row while the title keeps `minimumTitle`;
/// otherwise Back and the buttons share the first row and the title has the next one to itself. On a screen too
/// narrow even for Back beside the buttons, the buttons take the first row alone and Back goes beside the title.
private struct PlayerTopBar: SwiftUI.Layout {
    var spacing: CGFloat = 12
    var rowSpacing: CGFloat = 10
    var minimumTitle: CGFloat = 160
    var fitsButtons = false

    private enum Arrangement { case oneRow, titleBelow, buttonsAlone }

    private func arrangement(_ width: CGFloat, back: CGSize, buttons: CGSize) -> Arrangement {
        if back.width + spacing + minimumTitle + spacing + buttons.width <= width { return .oneRow }
        return back.width + spacing + buttons.width <= width ? .titleBelow : .buttonsAlone
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let back = subviews[0].sizeThatFits(.unspecified)
        let width = proposal.width ?? back.width + subviews[1].sizeThatFits(.unspecified).width + subviews[2].sizeThatFits(.unspecified).width + 2 * spacing
        let buttons = subviews[2].sizeThatFits(fitsButtons ? ProposedViewSize(width: width, height: nil) : .unspecified)
        func title(_ room: CGFloat) -> CGSize { subviews[1].sizeThatFits(ProposedViewSize(width: room, height: nil)) }
        switch arrangement(width, back: back, buttons: buttons) {
        case .oneRow:
            let title = title(width - back.width - buttons.width - 2 * spacing)
            return CGSize(width: width, height: max(back.height, buttons.height, title.height))
        case .titleBelow:
            return CGSize(width: width, height: max(back.height, buttons.height) + rowSpacing + title(width).height)
        case .buttonsAlone:
            return CGSize(width: width, height: buttons.height + rowSpacing + max(back.height, title(width - back.width - spacing).height))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let back = subviews[0].sizeThatFits(.unspecified)
        let buttons = subviews[2].sizeThatFits(fitsButtons ? ProposedViewSize(width: bounds.width, height: nil) : .unspecified)
        /// Places a subview with its vertical centre at `middle`; the title gets `room` and truncates to it.
        func place(_ index: Int, x: CGFloat, middle: CGFloat, room: CGFloat? = nil) {
            let size = index == 2 ? buttons
                : room.map { subviews[index].sizeThatFits(ProposedViewSize(width: $0, height: nil)) } ?? subviews[index].sizeThatFits(.unspecified)
            subviews[index].place(at: CGPoint(x: x, y: middle - size.height / 2), proposal: ProposedViewSize(width: size.width, height: size.height))
        }
        switch arrangement(bounds.width, back: back, buttons: buttons) {
        case .oneRow:
            place(0, x: bounds.minX, middle: bounds.midY)
            place(1, x: bounds.minX + back.width + spacing, middle: bounds.midY, room: bounds.width - back.width - buttons.width - 2 * spacing)
            place(2, x: bounds.maxX - buttons.width, middle: bounds.midY)
        case .titleBelow:
            let row = max(back.height, buttons.height)
            place(0, x: bounds.minX, middle: bounds.minY + row / 2)
            place(2, x: bounds.maxX - buttons.width, middle: bounds.minY + row / 2)
            let title = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            place(1, x: bounds.minX, middle: bounds.minY + row + rowSpacing + title.height / 2, room: bounds.width)
        case .buttonsAlone:
            place(2, x: bounds.maxX - buttons.width, middle: bounds.minY + buttons.height / 2)
            let room = bounds.width - back.width - spacing
            let row = max(back.height, subviews[1].sizeThatFits(ProposedViewSize(width: room, height: nil)).height)
            let middle = bounds.minY + buttons.height + rowSpacing + row / 2
            place(0, x: bounds.minX, middle: middle)
            place(1, x: bounds.minX + back.width + spacing, middle: middle, room: room)
        }
    }
}

#endif

// Shared with the Mac player, which draws the same controls (DesktopPlaybackView).
#if !os(tvOS)

/// A round glass button of the given size, for play and skip in the middle of the picture.
struct PlayerCircleStyle: ButtonStyle {
    var size: CGFloat
    @Environment(\.isEnabled) private var enabled
    @Environment(\.chromeGrouped) private var grouped
    @Environment(\.classicPlayerControls) private var classic
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Classic (`PlayerControlsStyle`): with no circle around it, the symbol itself is the button, a size up.
            .font(.system(size: size * (classic && !grouped && size > 40 ? 0.52 : 0.4), weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            // In a button group (`chromeGroup`) the group's capsule is the glass.
            .playerSurface(grouped ? .identity : .regular.interactive(), in: Circle())
            .contentShape(Circle())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.38)
            // Gives under the finger, so a tap shows before the player answers.
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

#endif

#if os(iOS)

/// AirPlay, drawn like the buttons beside it: the 15 pt mark, not the system's bigger, heavier one (#1560). All of it is
/// UIKit: the system's button, all but invisible, takes the tap and opens its picker itself, with our mark on top. A
/// SwiftUI mark over the hidden picker drew nothing on iPhones, only the picker's own faint mark (#2466).
private struct AirPlayButton: UIViewRepresentable {
    var presenting: (Bool) -> Void = { _ in }
    func makeUIView(context: Context) -> AirPlayMarkView { AirPlayMarkView() }
    func updateUIView(_ view: AirPlayMarkView, context: Context) { view.presenting = presenting }
}

final class AirPlayMarkView: UIView, @preconcurrency AVRoutePickerViewDelegate {
    private let picker = AVRoutePickerView()
    // Its name before iOS 18; as "airplay.video" the button was blank on iOS 17.
    private let mark = UIImageView(image: PlayerIcon.uiImage("airplayvideo",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)))
    /// As `ChromeButtonStyle` in a button group: a faint circle while pressed.
    private let pressed = UIView()
    private weak var button: UIButton?
    /// The system picker is presenting (true) or done (false), so the controls can hold as they do for a sheet.
    var presenting: (Bool) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        picker.prioritizesVideoDevices = true
        picker.delegate = self
        // 0.02, not 0: a view under 0.01 takes no touches.
        picker.alpha = 0.02
        pressed.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        pressed.alpha = 0
        pressed.isUserInteractionEnabled = false
        mark.tintColor = .white
        mark.contentMode = .center
        mark.isUserInteractionEnabled = false
        for view in [pressed, picker, mark] as [UIView] {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        pressed.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        guard button == nil else { return }
        func find(in view: UIView) -> UIButton? { view as? UIButton ?? view.subviews.lazy.compactMap(find).first }
        guard let found = find(in: picker) else { return }
        button = found
        found.accessibilityIdentifier = "player.airPlay"
        found.addTarget(self, action: #selector(touchDown), for: [.touchDown, .touchDragEnter])
        found.addTarget(self, action: #selector(touchEnded), for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
    }

    /// As a player layout wants it; nil is as it always is.
    func restyle(side: CGFloat?, color: UIColor?) {
        mark.tintColor = color ?? .white
        let side = Self.side(side)
        guard side != self.side else { return }
        self.side = side
        mark.image = PlayerIcon.uiImage("airplayvideo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17 * side / 44, weight: .medium))
    }
    private var side: CGFloat = 44
    static func side(_ asked: CGFloat?) -> CGFloat { min(200, max(16, asked ?? 44)) }

    // Not press()/release(): -release is NSObject's own, and overriding it recursed at once.
    @objc private func touchDown() { highlight(true) }
    @objc private func touchEnded() { highlight(false) }
    private func highlight(_ on: Bool) {
        pressed.alpha = on ? 1 : 0
        mark.alpha = on ? 0.72 : 1
    }

    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) { presenting(true) }
    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) { presenting(false) }
}

#if DEBUG
/// `-qaPictureZoom` zooms the picture once for each size of the player (turning it puts the zoom back).
@MainActor private enum QAZoomApplied { static var area: CGSize? }
#endif

/// The picture's own gestures, in UIKit: taps, a touch and hold followed while the finger moves, slides and a pinch.
/// SwiftUI's long press ends where a drag would begin, and a tap beside it can fire as the held finger lifts.
struct PictureGestures: UIViewRepresentable {
    enum Hold { case began, moved(CGSize), ended }
    /// Sideways seeks; up or down sets the brightness on the left half and the volume on the right. On a zoomed
    /// picture, any slide moves it (#4378).
    /// Up or down may go to another episode instead (`PictureSlide`).
    /// Sideways on a live channel, which has nothing to seek, goes to the next or the previous one (`LiveChannelSwipe`).
    enum Slide { case seek, brightness, volume, episode, channel, move, back }
    /// Two fingers: where they began (in a view `in` big), the scale since then and where they are now, the end.
    enum Pinch { case began(at: CGPoint, in: CGSize), changed(scale: CGFloat, at: CGPoint), ended(scale: CGFloat) }
    /// `cancelled`: an episode or channel slide the system took away (a call, a second finger) goes nowhere.
    enum Swipe { case began(Slide), moved(CGSize, in: CGSize, velocity: CGSize), ended, cancelled }
    /// Where the tap landed across the picture, and the picture's width.
    let tap: (CGFloat, CGFloat) -> Void
    let hold: (Hold) -> Void
    let swipe: (Swipe) -> Void
    /// Whether slides up or down set the brightness and the volume.
    var levels = true
    /// Whether they go to another episode here instead, asked as a slide begins with whether it
    /// began on the picture's right half (#9109).
    var episodes: (Bool) -> Bool = { _ in false }
    /// Whether slides sideways change the live channel here, asked as a slide begins.
    var channels: () -> Bool = { false }
    /// The picture is zoomed: a slide moves it instead of seeking or setting a level.
    var moves = false
    /// A swipe in from the left edge (`PictureEdgeBack`), where it leaves the player: how far and how fast it went, where
    /// the finger is, and the safe area at that edge.
    enum EdgeBack { case moved(Double, velocity: Double, at: CGPoint, inset: Double), ended, cancelled }
    var edgeBack: ((EdgeBack) -> Void)? = nil
    /// Pinched out or in, as in YouTube: fill the screen or fit the picture, or zoom it past Fill (#4378).
    let pinch: (Pinch) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        Self.attach(context.coordinator, to: view)
        return view
    }

    static func attach(_ coordinator: Coordinator, to view: UIView) {
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.35
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        // A touch that lifts before the hold begins is a tap, at once; each tap of a double tap comes on its own.
        tap.require(toFail: press)
        // A finger that moves before the hold begins slides instead.
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        // A mouse wheel over the picture (#11956): without this the notch fell through to the page
        // under the player and rolling up closed the video. Discrete only, so a trackpad's scroll
        // still scrolls the page; what the wheel does is `PictureWheel`'s.
        pan.allowedScrollTypesMask = .discrete
        pan.delegate = coordinator
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))
        for recognizer in [press, tap, pan, pinch] { view.addGestureRecognizer(recognizer) }
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PictureGestures?
        private var start = CGPoint.zero
        private var down = CGPoint.zero
        private var slide = Slide.seek
        private var pinchedAt = CGPoint.zero

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view else { return }
            parent?.tap(tap.location(in: view).x, view.bounds.width)
        }

        @objc func pressed(_ press: UILongPressGestureRecognizer) {
            let location = press.location(in: press.view)
            switch press.state {
            case .began: start = location; parent?.hold(.began)
            case .changed: parent?.hold(.moved(CGSize(width: location.x - start.x, height: location.y - start.y)))
            case .ended, .cancelled, .failed: parent?.hold(.ended)
            default: break
            }
        }

        @objc func panned(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            if slide == .back {
                switch pan.state {
                case .began, .changed:
                    parent?.edgeBack?(.moved(pan.translation(in: view).x, velocity: pan.velocity(in: view).x, at: pan.location(in: view),
                                             inset: view.safeAreaInsets.left))
                case .ended: parent?.edgeBack?(.ended)
                default: parent?.edgeBack?(.cancelled)
                }
                return
            }
            switch pan.state {
            case .began: parent?.swipe(.began(slide))
            case .changed:
                let moved = pan.translation(in: view), speed = pan.velocity(in: view)
                // A wheel notch has no touches and reports the content's movement (`PictureWheel.moved`).
                let wheel = pan.numberOfTouches == 0
                let size = wheel ? PictureWheel.moved(width: Double(moved.x), height: Double(moved.y)) : (width: Double(moved.x), height: Double(moved.y))
                let pace = wheel ? PictureWheel.moved(width: Double(speed.x), height: Double(speed.y)) : (width: Double(speed.x), height: Double(speed.y))
                parent?.swipe(.moved(CGSize(width: size.width, height: size.height), in: view.bounds.size,
                                     velocity: CGSize(width: pace.width, height: pace.height)))
            case .cancelled, .failed: parent?.swipe(slide == .episode || slide == .channel ? .cancelled : .ended)
            case .ended: parent?.swipe(.ended)
            default: break
            }
        }

        @objc func pinched(_ pinch: UIPinchGestureRecognizer) {
            guard let view = pinch.view else { return }
            // With one finger lifted the centre jumps to the other: the last point between two stays.
            if pinch.numberOfTouches >= 2 { pinchedAt = pinch.location(in: view) }
            switch pinch.state {
            case .began: parent?.pinch(.began(at: pinchedAt, in: view.bounds.size))
            case .changed: parent?.pinch(.changed(scale: pinch.scale, at: pinchedAt))
            case .ended, .cancelled, .failed: parent?.pinch(.ended(scale: pinch.scale))
            default: break
            }
        }

        /// Where the finger came down. By the time a pan begins it has moved on, a quick one well out of the edge's zone:
        /// a swipe in from the edge then sought, or changed the live channel, instead of leaving the player (#11725).
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if recognizer is UIPanGestureRecognizer, recognizer.numberOfTouches == 0 { down = touch.location(in: recognizer.view) }
            return true
        }

        /// Sideways anywhere; up or down only away from the edges that Notification Center, Control Center and the
        /// Home indicator use.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            // A wheel notch has no touches: it sets the level or seeks, and never leaves the player,
            // changes the episode or the channel, wherever the pointer is (#11956).
            if pan.numberOfTouches == 0 {
                let velocity = pan.velocity(in: view), location = pan.location(in: view)
                guard let wheel = PictureWheel.slide(velocityX: Double(velocity.x), velocityY: Double(velocity.y),
                                                     x: Double(location.x), width: Double(view.bounds.width),
                                                     levels: parent?.levels == true, moves: parent?.moves == true)
                else { return false }
                slide = switch wheel { case .seek: .seek; case .brightness: .brightness; case .volume: .volume; case .move: .move }
                return true
            }
            if parent?.moves == true { slide = .move; return true }
            let velocity = pan.velocity(in: view)
            let location = pan.location(in: view)
            if abs(velocity.x) > abs(velocity.y) {
                if parent?.edgeBack != nil,
                   PictureEdgeBack.begins(fromX: down.x, velocityX: velocity.x) {
                    slide = .back
                    return true
                }
                slide = parent?.channels() == true ? .channel : .seek
                return true
            }
            guard PictureLevel.slides(fromY: location.y, height: view.bounds.height) else { return false }
            if parent?.episodes(location.x >= view.bounds.width / 2) == true { slide = .episode; return true }
            guard parent?.levels == true else { return false }
            slide = location.x < view.bounds.width / 2 ? .brightness : .volume
            return true
        }
    }
}

/// A swipe in from the left edge while it happens. A model of its own so that only the mark is drawn again as the finger
/// moves, not the player around it.
@MainActor @Observable final class EdgeBackSlide {
    /// How far the finger went, 1 where letting go leaves the player.
    private(set) var travel = 0.0
    private(set) var ready = false
    private(set) var y = 0.0
    private(set) var inset = 0.0
    @ObservationIgnored private var last = (x: 0.0, velocity: 0.0)

    func move(_ x: Double, velocity: Double, y: Double, inset: Double) {
        if travel == 0 { self.y = y; self.inset = inset }
        last = (x, velocity)
        travel = min(1, max(0.01, x / PictureEdgeBack.threshold))
        let now = x >= PictureEdgeBack.threshold
        guard now != ready else { return }
        if now { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        withAnimation(.snappy(duration: 0.2)) { ready = now }
    }

    /// The finger lifted: whether the swipe was long or quick enough.
    func end() -> Bool {
        let goes = PictureEdgeBack.triggers(translationX: last.x, velocityX: last.velocity)
        cancel()
        return goes
    }

    func cancel() {
        last = (0, 0)
        withAnimation(.snappy(duration: 0.25)) { travel = 0; ready = false }
    }
}

/// The arrow a swipe in from the left edge draws out beside the finger; it fills once letting go leaves the player.
private struct EdgeBackMark: View {
    let slide: EdgeBackSlide
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let size = 46.0
        PlayerIcon.image("chevron.backward")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(slide.ready ? Color.black : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(.white).opacity(slide.ready ? 1 : 0))
            .playerSurface(.regular, in: Circle(), backed: true)
            .environment(\.colorScheme, .dark)
            .scaleEffect(still ? 1 : slide.ready ? 1.1 : 0.75 + 0.25 * slide.travel)
            .opacity(min(1, slide.travel * 1.6))
            .offset(x: still ? slide.inset + 12 : slide.inset - size + (size + 12) * slide.travel, y: slide.y - size / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The view of an AVPlayerLayer.
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    /// The picture Picture in Picture shows with the app's subtitles and danmaku drawn in (`OverlayPictureInPictureFeed`).
    /// A window's source must be in the window: it lies over the player's picture, empty and clear until the window opens.
    var overlayLayer: CALayer? {
        didSet {
            guard overlayLayer !== oldValue else { return }
            oldValue?.removeFromSuperlayer()
            if let overlayLayer { layer.addSublayer(overlayLayer); setNeedsLayout() }
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let overlayLayer, overlayLayer.frame != bounds else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        overlayLayer.frame = bounds
        CATransaction.commit()
    }
}

/// The picture in an AVPlayerLayer, which Picture in Picture takes over while it runs. A player screen opened again
/// for a video still floating in Picture in Picture takes the layer it left: the window returns into it.
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    /// Drawn at Fit and scaled by a pinch (`shownZoom`).
    var zoomed = false
    let pip: PictureInPicture
    var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
    @MainActor final class Coordinator {
        var observation: NSKeyValueObservation?
        var onReadyForDisplay: @MainActor (Bool) -> Void = { _ in }
        weak var layer: AVPlayerLayer?
        var zoomed = false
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
    func makeUIView(context: Context) -> PlayerLayerUIView {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        if let kept = pip.layerView, kept.superview == nil, kept.playerLayer.player === player {
            context.coordinator.watch(kept.playerLayer)
            return kept
        }
        let view = PlayerLayerUIView()
        view.playerLayer.player = player
        pip.attach(view)
        context.coordinator.watch(view.playerLayer)
        return view
    }
    func updateUIView(_ view: PlayerLayerUIView, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        if view.playerLayer.videoGravity != gravity {
            // A pinch hands the picture over between Fit scaled up and Fill, which look the same: the layer eased its
            // side of it while the scale changed at once, so the picture shrank and grew again (#10713).
            CATransaction.begin()
            if context.coordinator.zoomed != zoomed { CATransaction.setDisableActions(true) }
            view.playerLayer.videoGravity = gravity
            CATransaction.commit()
        }
        context.coordinator.zoomed = zoomed
        context.coordinator.watch(view.playerLayer)
    }
    static func dismantleUIView(_ view: PlayerLayerUIView, coordinator: Coordinator) {
        coordinator.observation = nil
    }
}

extension VideoFill {
    var title: String {
        switch self {
        case .fit: L10n.text("Fit")
        case .fill: L10n.text("Fill")
        case .stretch: L10n.text("Stretch")
        }
    }
    var symbol: String {
        switch self {
        case .fit: "rectangle.center.inset.filled"
        case .fill: "arrow.up.left.and.arrow.down.right"
        case .stretch: "arrow.left.and.right"
        }
    }
}

#endif

// Shared with the Mac player, which shows them in full screen (#3327).
#if !os(tvOS)

/// The time and the battery at the start of the full-screen buttons (#996). The battery is watched only while it
/// shows; the simulator, which has none, shows the time alone. The battery is a gauge, and with Battery Percentage
/// on the number sits inside it, as the status bar shows it (#3359). iOS tells apps the level in steps of 5%, so a
/// number read 60% beside the system's 62% (#1366); that discrepancy already applied to the percentage option.
/// With Show Network Type on, the network's kind sits before the battery (#6793).
struct PlayerStatusBadge: View {
    static let key = "player.showsTimeAndBattery"
    /// Kept on the picture while the controls are hidden (`PlayerStatusCorner`, #3061, #2089); off unless chosen.
    static let alwaysKey = "player.timeAndBatteryAlways"
    /// The corner readout on the hour alone (#7925); the key lives with the rule in TVCore.
    static let hourlyKey = PlayerHourlyClock.key
    /// The corner readout without its tinted capsule (#5401); off unless chosen.
    static let transparentKey = "player.timeAndBatteryTransparent"
    /// The corner readout on one dimmed line with the network speed (#7551); off unless chosen.
    static let compactKey = "player.cornerCompact"
    /// Show the always-on corner readout on the top left instead of the top right (#6327); off unless chosen.
    static let topLeftKey = "player.timeAndBatteryTopLeft"
    /// The Mac player's own switch, off unless chosen: the Mac had no readout before (#3327), and the menu bar has
    /// the time and battery outside full screen.
    static let macKey = "player.mac.showsTimeAndBattery"
    /// In the buttons' glass capsule, or bare on the title's row.
    var grouped = true
    /// The battery beside the time rather than under it (#7551).
    var oneLine = false
    @State private var battery = PlayerBattery()
    @StoredSetting(BatteryPercentage.key) private var showsPercentage = false
    /// The network's kind beside the battery (#6793), watched only while it shows.
    @State private var connection = PlayerConnection()
    @StoredSetting(ConnectionStatus.key) private var showsConnection = false

    var body: some View {
        // The time over the battery, as the status bar stacks them (#5842): side by side the pair was wide enough to
        // crowd the buttons it shares the capsule with, and the percentage sat beside an outline whose fill, at a low
        // level, was read first. Two rows keep the pair inside the buttons' own height.
        let layout = oneLine ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 1))
        layout {
            TimelineView(.everyMinute) { context in
                // As the status bar shows it: no AM or PM.
                Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
            }
            // The network before the battery, as the status bar orders them; on the battery's row, so the pair keeps
            // its two rows. Without a battery (the simulator, a desktop Mac) it has the row to itself.
            let network = ConnectionStatus.shown(connection.kind, enabled: showsConnection)
            if battery.level != nil || network != nil {
                HStack(spacing: 4) {
                    if let network, let symbol = network.symbol {
                        PlayerIcon.image(symbol).font(.system(size: oneLine ? 13 : 10, weight: .semibold))
                            .accessibilityLabel(network.title)
                    }
                    if let level = battery.level {
                        BatteryGauge(level: level, charging: battery.charging, showsPercentage: showsPercentage,
                                     percentageSize: oneLine ? 13 : 9.5)
                    }
                }
            }
        }
        // On one line with the speed readout the whole corner reads at one size (#11228): the time at 14 beside
        // the speed at 11.5 and the battery number at 9.5 read as three readouts, not one.
        .font(.system(size: oneLine ? 13 : 14, weight: .semibold)).monospacedDigit()
        .lineLimit(1).fixedSize()
        .padding(.leading, grouped ? 14 : 0).padding(.trailing, grouped ? 6 : 0).frame(height: grouped ? 44 : nil)
        .onAppear { battery.start(); if showsConnection { connection.start() } }
        .onDisappear { battery.stop(); connection.stop() }
        // Turned on or off from the player's own panel while the readout shows.
        .onChange(of: showsConnection) { _, on in if on { connection.start() } else { connection.stop() } }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.status")
    }
}

/// The status bar's battery: an outline filled to the level, green while charging and red when low.
/// With the percentage on, the number sits inside the outline, as the status bar shows it (#3359). The outline keeps
/// the battery's shape either way: a 44-point one holding "62%" looked stretched (#3902). Charging also shows the
/// status bar's bolt beside it (#3982), so it doesn't rest on the fill's colour alone.
private struct BatteryGauge: View {
    let level: Double
    let charging: Bool
    var showsPercentage = false
    /// The number's size: beside the time on one line it matches it (#11228), under it it stays the gauge's own.
    var percentageSize: CGFloat = 9.5
    var body: some View {
        let fill: Color = charging ? .green : level <= 0.2 ? .red : .white
        // Without a number inside, the outline was wider than the status bar's battery next to it (#4089).
        // Keep the roomy outline only when it has to hold a percentage.
        let width: CGFloat = 21
        let height: CGFloat = 10
        let inset: CGFloat = 1.5
        HStack(spacing: 1.5) {
            if showsPercentage {
                Text(verbatim: "\(BatteryPercentage.percent(level))")
                    .font(.system(size: percentageSize, weight: percentageSize > 10 ? .semibold : .bold)).foregroundStyle(.white).lineLimit(1).fixedSize().shadow(radius: 1).padding(.trailing, 2)
            }
            RoundedRectangle(cornerRadius: height / 3, style: .continuous)
                .strokeBorder(.white.opacity(0.45), lineWidth: 1)
                .overlay {
                    GeometryReader { box in
                        let filled = max(1.5, (box.size.width - inset * 2) * min(max(level, 0), 1))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(fill)
                            .frame(width: filled)
                            .padding(inset)
                    }
                }
                .frame(width: width, height: height)
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.45)).frame(width: 1.5, height: height * 0.36)
            if charging {
                PlayerIcon.image("bolt.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .padding(.leading, 1.5)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(L10n.text(charging ? "Battery, charging" : "Battery"))
        .accessibilityValue(Text(level, format: .percent.precision(.fractionLength(0))))
    }

}

/// The time and battery kept over the picture while the controls are hidden, with Always Show on (#3061, #2089,
/// #3327): small, on a light tint of its own so it reads over a bright picture.
struct PlayerStatusCorner: View {
    @StoredSetting(PlayerStatusBadge.transparentKey) private var transparent = false
    /// The session whose speed joins the line, dimmed, with Compact Corner Readout on (#7551).
    var speed: PlaybackSession? = nil
    var body: some View {
        HStack(spacing: 8) {
            if let speed { PlaybackSpeedReadout(session: speed, joined: true) }
            PlayerStatusBadge(grouped: false, oneLine: speed != nil)
        }
            .opacity(speed == nil ? 1 : 0.65)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(.black.opacity(transparent ? 0 : 0.3), in: Capsule())
            .shadow(color: .black.opacity(0.35), radius: 3)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }
}

/// The network's kind for the status (#6793), from a path monitor of its own that runs only while its readout shows
/// with the switch on: started on appear, cancelled on disappear or when the switch goes off. The controls' readout
/// and the corner's (#3061) each have one, as each has its battery. Only the kind is read from a path: no network
/// name, address or carrier.
@MainActor @Observable final class PlayerConnection {
    /// nil until the monitor's first path, and again once stopped.
    private(set) var kind: ConnectionKind?
    @ObservationIgnored private var monitor: NWPathMonitor?
    /// The running monitor's; a path a cancelled monitor had already queued doesn't set the kind.
    @ObservationIgnored private var run = UUID()

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor(), run = UUID()
        self.run = run
        monitor.pathUpdateHandler = { [weak self] path in
            let kind = ConnectionKind.kind(satisfied: path.status == .satisfied, wifi: path.usesInterfaceType(.wifi),
                                           cellular: path.usesInterfaceType(.cellular), wired: path.usesInterfaceType(.wiredEthernet))
            // Delivered on the main queue, in the order the paths came, so an older one never lands after a newer.
            MainActor.assumeIsolated { self?.update(kind, run: run) }
        }
        monitor.start(queue: .main)
        self.monitor = monitor
    }

    private func update(_ kind: ConnectionKind, run: UUID) {
        guard run == self.run else { return }
        self.kind = kind
    }

    func stop() {
        monitor?.pathUpdateHandler = nil
        monitor?.cancel()
        monitor = nil
        run = UUID()
        kind = nil
    }
}

#if os(macOS)
/// The poke from IOKit when a power source changes (plugged in, a percent used), passed on to the batteries showing.
private let powerSourcesChanged = Notification.Name("PlayerBattery.powerSourcesChanged")
#endif

@MainActor @Observable final class PlayerBattery {
    /// 0 to 1; nil where the device has no battery to report.
    private(set) var level: Double?
    private(set) var charging = false
    #if os(iOS)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var watching = false
    /// The controls' readout and the corner's (#3061) can show at once: the first one on turns the device's battery
    /// monitoring on, and only the last one off turns it off again (if it was off before).
    private static var watchers = 0
    private static var enabledMonitoring = false

    func start() {
        guard observers.isEmpty else { return }
        let device = UIDevice.current
        if Self.watchers == 0, !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true; Self.enabledMonitoring = true }
        Self.watchers += 1; watching = true
        read()
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            })
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard watching else { return }
        watching = false
        Self.watchers = max(0, Self.watchers - 1)
        if Self.watchers == 0, Self.enabledMonitoring { UIDevice.current.isBatteryMonitoringEnabled = false; Self.enabledMonitoring = false }
    }

    private func read() {
        #if DEBUG
        // `-qaBattery 0.62`: that level, for screenshots on a simulator, which has no battery.
        if UserDefaults.standard.object(forKey: "qaBattery") != nil {
            // `-qaBatteryCharging 1`: charging, too.
            level = UserDefaults.standard.double(forKey: "qaBattery"); charging = UserDefaults.standard.bool(forKey: "qaBatteryCharging")
            return
        }
        #endif
        let device = UIDevice.current
        let value = device.batteryLevel
        level = value < 0 || device.batteryState == .unknown ? nil : Double(value)
        charging = device.batteryState == .charging || device.batteryState == .full
    }
    #else
    /// A Mac's internal battery from IOKit's power sources (#3327); a Mac without one shows the time alone.
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var observer: NSObjectProtocol?

    func start() {
        guard source == nil else { return }
        read()
        observer = NotificationCenter.default.addObserver(forName: powerSourcesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
        // Called on the main run loop it is added to.
        source = IOPSNotificationCreateRunLoopSource({ _ in
            NotificationCenter.default.post(name: powerSourcesChanged, object: nil)
        }, nil)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func read() {
        #if DEBUG
        // `-qaBattery 0.62` (`-qaBatteryCharging 1`), as on iPhone, for a Mac without a battery.
        if UserDefaults.standard.object(forKey: "qaBattery") != nil {
            level = UserDefaults.standard.double(forKey: "qaBattery"); charging = UserDefaults.standard.bool(forKey: "qaBatteryCharging")
            return
        }
        #endif
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = description[kIOPSMaxCapacityKey] as? Int, capacity > 0 else { continue }
            level = min(1, Double(current) / Double(capacity))
            // Plugged in counts as charging, as a full iPhone on its cable does: the bolt shows either way.
            charging = description[kIOPSIsChargingKey] as? Bool == true || description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return
        }
        level = nil; charging = false
    }
    #endif
}

#endif

#if os(iOS)

/// Picture in Picture for the player layer: the button, and carrying on in a floating window when the app is left.
@MainActor @Observable final class PictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    let supported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) var possible = false
    private(set) var state = MobilePiPState()
    var active: Bool { state.active }
    /// The window is up over the app (started from the player's button): the player screen can go while it floats.
    var floating: Bool { state.floating }
    /// Whether the manual button can open the window. AVKit reports a sample-buffer source as impossible until its
    /// first frame has been drawn, but that frame is drawn only once a start is asked for (#7338, #7368): let the tap
    /// ask for it instead of leaving an enabled-looking button dead while danmaku is on.
    var canStart: Bool {
        guard let controller else { return false }
        if controller.isPictureInPictureActive { return true }
        if possible { return true }
        // Any feed, not just the overlays': mpv's and AetherEngine's layers may also have no frame the window can
        // open on until a start is asked for, and a disabled button gives the viewer nothing to try (#7278, #7402).
        return feed != nil
    }
    /// The view of the layer the window shows, kept for a player screen opened again while it floats.
    private(set) var layerView: PlayerLayerUIView? {
        get { avKit.layerView }
        set { avKit.layerView = newValue }
    }
    private var controller: AVPictureInPictureController? {
        get { avKit.controller }
        set { avKit.controller = newValue }
    }
    private var observation: NSKeyValueObservation? {
        get { avKit.observation }
        set { avKit.observation = newValue }
    }
    /// What the window shows now instead of the player's layer (`PictureInPictureSource`): mpv's picture, or AVPlayer's
    /// with the app's subtitles and danmaku. Nil: the layer.
    private var feed: PictureInPictureFeed? {
        get { avKit.feed }
        set { avKit.feed = newValue }
    }
    /// The source asked for last (`show`). The window's source can't change while it is up, so it waits for it to close.
    private var wanted: PictureInPictureFeed? {
        get { avKit.wanted }
        set { avKit.wanted = newValue }
    }
    @ObservationIgnored private let avKit = AVKitParts()
    /// The last refusal to open the window, logged once (`failedToStartPictureInPictureWithError`).
    @ObservationIgnored private var lastFailure: (detail: String, at: Date)?
    /// The feed was started as the app was about to leave, for a window that may open on its own (`leaving`).
    @ObservationIgnored private var primed = false
    /// The AirPlay route picker is presenting: `willResignActiveNotification` from that system sheet is not the
    /// viewer leaving the app for Picture in Picture (#10526).
    @ObservationIgnored var presentingRoutePicker = false
    /// A manual start is waiting for the feed's first frame: another tap doesn't start a second wait over it.
    @ObservationIgnored private var starting = false
    /// Settings › Playback › Picture in Picture: off, leaving the app doesn't start it.
    @ObservationIgnored var startsWhenLeaving = PictureInPicturePreference.startsWhenLeaving() {
        didSet {
            controller?.canStartPictureInPictureAutomaticallyFromInline = startsWhenLeaving
            applyPreference()
        }
    }

    override init() {
        super.init()
        // A video can keep floating after its player screen closed. Settings changes while it is away
        // would otherwise leave this PiP holding the old flag and start on the next exit (#3368).
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: UserDefaults.didChangeNotification, object: nil)
        // The setting is read once more as the app is about to leave (#3554): however a stale flag got
        // here, a start decision must not float the window over another app with Picture in Picture off.
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leaving), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(back), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// A window that opens on its own as the app goes opens at once, and fails on a layer with no picture yet
    /// (PGPegasusErrorDomain -1003, #7127): the layer with the subtitles and danmaku drawn in starts its frames now.
    @objc nonisolated private func leaving() {
        MainActor.assumeIsolated {
            guard !presentingRoutePicker, let controller, !controller.isPictureInPictureActive,
                  controller.canStartPictureInPictureAutomaticallyFromInline,
                  let feed, !feed.hasPicture else { return }
            primed = true
            feed.leave(showing: layerView?.playerLayer)
            // The first try after a window closed still fails for some (#8864): what iOS made of the source by then.
            Diagnostics.shared.record(.info, "player", "Picture in Picture leaving possible=\(controller.isPictureInPicturePossible) picture=\(feed.hasPicture) onScreen=\(layerView?.window != nil)")
        }
    }

    /// Back without a window (Control Center, a notification, the app switcher): the frames started for it stop.
    @objc nonisolated private func back() {
        MainActor.assumeIsolated {
            // Returning active clears the picker guard even if the system picker skipped its end callback.
            presentingRoutePicker = false
            guard primed else { return }
            primed = false
            if controller?.isPictureInPictureActive != true { feed?.didStop() }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        // The last reference can go on another thread: a settings change posts its notification on the thread that
        // wrote it, and the center holds this object while it delivers. AVKit takes the window's views down with
        // its controller and observation, and doing that off the main thread aborts the app. Hand them to the
        // main thread to let go of there.
        let avKit = self.avKit
        guard !Thread.isMainThread, avKit.controller != nil || avKit.layerView != nil || avKit.wanted != nil else { return }
        DispatchQueue.main.async { withExtendedLifetime(avKit) {} }
    }

    @objc nonisolated private func preferencesChanged() {
        Task { @MainActor [weak self] in
            self?.startsWhenLeaving = PictureInPicturePreference.startsWhenLeaving()
            self?.applyPreference()
        }
    }

    /// With Picture in Picture off in Settings the player holds no controller at all (#3948), so nothing can float the
    /// window: the start flag was the only guard (#3368, #3554), and on build 78 leaving the app still started it for
    /// a viewer who had turned it off. Turned on again, the layer on screen gets one; a window already floating is
    /// left to finish.
    private func applyPreference() {
        if PictureInPicturePreference.isOn() {
            if controller == nil, let layerView { attach(layerView) }
        } else if let controller, !controller.isPictureInPictureActive {
            controller.delegate = nil
            observation = nil
            self.controller = nil
            possible = false
        }
    }

    func attach(_ view: PlayerLayerUIView) {
        guard supported else { return }
        let layer = view.playerLayer
        if controller?.isPictureInPictureActive != true { layerView = view }
        guard PictureInPicturePreference.isOn() || controller?.isPictureInPictureActive == true else { return applyPreference() }
        if let controller {
            // A new layer for the same player: Picture in Picture follows the one on screen.
            if !controller.isPictureInPictureActive { install() }
            return
        }
        view.overlayLayer = (wanted as? OverlayPictureInPictureFeed)?.displayLayer
        let controller = AVPictureInPictureController(contentSource: wanted?.contentSource ?? .init(playerLayer: layer))
        use(wanted)
        controller.delegate = self
        // Leaving the app while a video plays carries on in Picture in Picture, as AVKit's own player did, unless
        // Settings turned Picture in Picture off (#1731) or chose Background Sound (#2968). Read live, not from a flag an
        // earlier session left.
        controller.canStartPictureInPictureAutomaticallyFromInline = PictureInPicturePreference.startsWhenLeaving()
        observation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor [weak self] in self?.possible = possible }
        }
        self.controller = controller
    }

    /// What the window shows from its next start (`PictureInPictureSource`): the player's layer, mpv's picture, or
    /// AVPlayer's with the app's subtitles and danmaku drawn in. A window already up keeps its source until it closes.
    func show(_ source: PictureInPictureSource, session: PlaybackSession, showsDanmaku: Bool) {
        switch source {
        case .player:
            wanted = nil
        case .mpv:
            guard let mpv = session.mpv else { wanted = nil; break }
            // AetherEngine plays in the same slot, with a picture of its own (`AetherPictureInPictureFeed`).
            if mpv.engine == .aether {
                if (wanted as? AetherPictureInPictureFeed)?.playback !== mpv { wanted = AetherPictureInPictureFeed(session: session, playback: mpv) }
            } else if (wanted as? MPVPictureInPictureFeed)?.playback !== mpv {
                wanted = MPVPictureInPictureFeed(session: session, playback: mpv)
            }
        case .overlays:
            if let same = wanted as? OverlayPictureInPictureFeed, same.session === session {
                same.showsDanmaku = showsDanmaku
            } else {
                let made = OverlayPictureInPictureFeed(session: session)
                made.showsDanmaku = showsDanmaku
                wanted = made
            }
        }
        install()
    }

    /// Points the window at `wanted`, or at the player's layer, while it is down.
    private func install() {
        guard let controller, !controller.isPictureInPictureActive else { return }
        let current = controller.contentSource
        if let wanted {
            guard !wanted.shows(current) else { return use(wanted) }
            layerView?.overlayLayer = (wanted as? OverlayPictureInPictureFeed)?.displayLayer
            if let content = wanted.contentSource {
                controller.contentSource = content
            } else if let layer = layerView?.playerLayer, current?.playerLayer !== layer {
                // No picture yet (AetherEngine still loading): the player's layer until it has one (`onSourceChange`).
                controller.contentSource = .init(playerLayer: layer)
            }
        } else {
            layerView?.overlayLayer = nil
            guard let layer = layerView?.playerLayer, current?.playerLayer !== layer else { return use(nil) }
            controller.contentSource = .init(playerLayer: layer)
        }
        // A new content source: state the setting again, so the picture now shown starts only as it is allowed to (#3554).
        controller.canStartPictureInPictureAutomaticallyFromInline = PictureInPicturePreference.startsWhenLeaving()
        use(wanted)
    }

    private func use(_ next: PictureInPictureFeed?) {
        guard next !== feed else { return }
        feed?.onPlaybackChange = nil
        feed?.onSourceChange = nil
        feed = next
        next?.onPlaybackChange = { [weak self] in self?.controller?.invalidatePlaybackState() }
        next?.onSourceChange = { [weak self] in self?.install() }
        (next as? OverlayPictureInPictureFeed)?.warm { [weak self] in self?.layerView?.playerLayer }
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
            return
        }
        guard !starting else { return }
        state.beginManualStart()
        guard let feed else {
            // The player's layer already carries AVKit's picture: no frame to prime.
            controller.startPictureInPicture()
            return
        }
        starting = true
        // Frames with the subtitles and danmaku drawn in are on their way before the window asks for its first.
        feed.willStart()
        // A window can't open on a source with no picture yet: AVKit refuses at once (PGPegasusErrorDomain -1003,
        // #7127). The overlay feed draws its first frame after `willStart`, and the controller flips
        // `isPictureInPicturePossible` once that frame is in the layer. Wait for both, or the tap dies (#7338, #7368).
        Task { [weak self] in
            // Up to three seconds: a fresh title's first frame can take longer than the old 500 ms, and the tap
            // then died with nothing shown; tapping again a few times eventually worked (#7384).
            for _ in 0..<120 where !feed.hasPicture || !controller.isPictureInPicturePossible {
                try? await Task.sleep(for: .milliseconds(25))
            }
            guard let self else { return }
            self.starting = false
            guard self.feed === feed else {
                // The source changed while waiting: this feed is no longer used, give its priming back.
                feed.didStop()
                return
            }
            guard !controller.isPictureInPictureActive else { return }
            guard feed.hasPicture, controller.isPictureInPicturePossible else {
                // Nothing opened: undo the priming so a later start doesn't keep its background policy or queue.
                Diagnostics.shared.record(.warning, "player", "Picture in Picture not started: no picture after 3 s")
                feed.didStop()
                self.state.didFailToStart()
                return
            }
            controller.startPictureInPicture()
        }
    }

    /// Brings the video back from the window into its player.
    func stop() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    /// Switching back to Yingxia via the home bar or app switcher after automatic PiP returns the video straight
    /// into the open player instead of leaving it floating over the app (#2441, #2483).
    func returnIfAutomatic() {
        guard state.shouldStopOnAppActive() else { return }
        stop()
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.state.willStart()
            // The picture the window opens on starts coming now (mpv's clock, or frames with the subtitles drawn in).
            self?.feed?.willStart()
        }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            state.didStart()
            // In the log, so a report about switching to and from the window shows when it happened (#3081, #4519).
            Diagnostics.shared.record(.info, "player", "Picture in Picture started floating=\(state.floating)")
        }
    }
    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.state.willStop()
            self?.feed?.willStop()
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            state.didStop()
            feed?.didStop()
            // A source asked for while the window was up takes over now.
            install()
            Diagnostics.shared.record(.info, "player", "Picture in Picture stopped")
            FloatingPlayback.shared.stopped(self)
        }
    }
    /// The window's button that returns to the app: the player screen opens again if it was closed.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                               restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor [weak self] in
            guard let self else { return done(true) }
            FloatingPlayback.shared.restore(self) { done($0) }
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let detail = Diagnostics.describe(error)
        Task { @MainActor [weak self] in
            self?.state.didFailToStart()
            self?.feed?.didStop()
            self?.install()
            if let self { FloatingPlayback.shared.failed(self) }
            // Once per failure, not once per tap on the button: the same refusal again within a minute says nothing new.
            guard let self, self.lastFailure?.detail != detail || Date().timeIntervalSince(self.lastFailure?.at ?? .distantPast) > 60 else { return }
            self.lastFailure = (detail, Date())
            Diagnostics.shared.record(.warning, "player", "Picture in Picture failed: \(detail)")
        }
    }
}

/// What `PictureInPicture` holds of AVKit and UIKit. They are main-thread objects; kept in one box, `deinit` can hand
/// them to the main thread when the last reference to their owner goes elsewhere.
private final class AVKitParts: @unchecked Sendable {
    var layerView: PlayerLayerUIView?
    var feed: PictureInPictureFeed?
    var wanted: PictureInPictureFeed?
    var controller: AVPictureInPictureController?
    var observation: NSKeyValueObservation?
}

/// A video playing on in Picture in Picture after its player screen closed, as in the TV app (#1239, #1442): starting
/// Picture in Picture takes the player screen away, so the app is there to use under the window, and the window's
/// button that returns to the app opens the player again where the video is. A watch page stays instead: its detail
/// page is where the video comes back to (#2970). Closing the window ends the video, and so does another video starting.
/// Observable for `MusicRemoteControl`, which leaves Now Playing to the floating video.
@MainActor @Observable final class FloatingPlayback {
    static let shared = FloatingPlayback()
    struct Parked {
        let channel: Channel
        let session: PlaybackSession
        let pip: PictureInPicture
        /// The player was turned landscape before it floated (#2483): closing the screen drops the turn
        /// (`PlayerOrientation.release()` on disappear), so it is carried here and put back on return.
        let landscape: Bool
    }
    private(set) var parked: Parked?
    @ObservationIgnored private weak var store: Store?
    /// The window's return to the app, waiting for the player screen to open.
    @ObservationIgnored private var restoring: ((Bool) -> Void)?

    /// The player screen is closing while its window floats: the session plays on in it.
    func park(_ channel: Channel, session: PlaybackSession, pip: PictureInPicture, store: Store) {
        if let parked, parked.session !== session { end() }
        parked = Parked(channel: channel, session: session, pip: pip, landscape: PlayerOrientation.mask == .landscape)
        self.store = store
        watchForLock()
        follow(session, store: store)
    }

    /// The window plays on into the next episode as the player does (#1719, #2127), but nothing opens over the app:
    /// the queue moves on inside the window, and the window's return to the app opens the player on the episode it
    /// reached. An episode that can't be queued (one the player converts as it plays) starts when this one ends (#4704).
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
        self.parked = Parked(channel: next, session: parked.session, pip: parked.pip, landscape: parked.landscape)
        VideoNowPlaying.shared.update(title: next.name, session: parked.session)
    }

    func holds(_ session: PlaybackSession) -> Bool { parked?.session === session }

    /// Locking the device with Pause When Locked on pauses the floating video too (#8520): its player screen, which
    /// does it otherwise, is closed. It stays paused in the window until played there.
    @ObservationIgnored private var lockObserver: NSObjectProtocol?

    private func watchForLock() {
        guard lockObserver == nil else { return }
        lockObserver = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                                              object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FloatingPlayback.shared.deviceLocked() }
        }
    }

    private func deviceLocked() {
        guard let session = parked?.session else { return }
        let moment = LockPause.Moment(isOn: LockPause.isOn(), playing: !session.paused,
                                      away: UIApplication.shared.applicationState != .active,
                                      playingElsewhere: session.player.isExternalPlaybackActive)
        guard case .pauses = LockPause.outcome(moment, playerOpen: false) else { return }
        session.pausePlayback()
        Diagnostics.shared.record(.info, "player", "Paused floating video on lock")
    }

    /// The video floating, for a player screen opening on `channel`.
    func parked(for channel: Channel) -> Parked? { parked?.channel == channel ? parked : nil }

    /// A player screen opened with the floating session: it is the screen's again, and the caller learns whether it
    /// was turned landscape before it floated (#2483). Nil for any other session, or when the floating session failed
    /// while parked: it is ended here, in `.onAppear`, not in `init`, so the reopened player starts fresh (#1642).
    func take(_ session: PlaybackSession) -> Parked? {
        guard let parked, parked.session === session else { return nil }
        guard parked.session.error == nil else { end(); return nil }
        self.parked = nil
        // Opened from the app rather than the window's button: the video comes back from the window.
        if restoring == nil { parked.pip.stop() }
        finishRestoring()
        return parked
    }

    /// The window's return button: the player opens again on the video. With the player still open there's nothing to do.
    func restore(_ pip: PictureInPicture, done: @escaping (Bool) -> Void) {
        guard let parked, parked.pip === pip, let store else { return done(true) }
        restoring?(true)
        restoring = done
        store.playing = parked.channel
        // The window waits for the answer: it is given once the player is up, or after a moment whatever happened.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.finishRestoring()
        }
    }

    private func finishRestoring() {
        restoring?(true)
        restoring = nil
    }

    /// The window closed. Without a player to return to, the video ends there.
    func stopped(_ pip: PictureInPicture) {
        guard let parked, parked.pip === pip, restoring == nil else { return }
        end()
    }

    /// iOS refused the window after the player screen had closed for it: the player opens again where the video is. It
    /// played on unseen before, with only its sound left. A moment later, as the screen is still on its way out.
    func failed(_ pip: PictureInPicture) {
        guard let parked, parked.pip === pip else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            // A watch page has taken it back by now.
            guard let self, let parked = self.parked, parked.pip === pip, !pip.active, let store = self.store else { return }
            store.playing = parked.channel
        }
    }

    /// Ends the floating video, if any.
    func end() {
        guard let parked else { return }
        self.parked = nil
        finishRestoring()
        parked.pip.stop()
        VideoNowPlaying.shared.stop(owning: parked.session)
        parked.session.stop()
    }
}

/// Carries a live playback session across a watch-page to full-screen layout switch (unfolding iPhone Duo to its
/// inner display, #1967, #1528, #2103) without stopping or reloading the stream.
@MainActor final class PlaybackHandoff {
    static let shared = PlaybackHandoff()
    struct Entry {
        let channel: Channel
        let session: PlaybackSession
        let pip: PictureInPicture
    }
    private var entry: Entry?
    private var expiry: Task<Void, Never>?

    /// Holds `session` briefly for the replacement `PlaybackView`; stops it if nothing claims it.
    func park(_ channel: Channel, session: PlaybackSession, pip: PictureInPicture) {
        if let existing = entry, existing.session !== session { existing.session.stop() }
        entry = Entry(channel: channel, session: session, pip: pip)
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let pending = self.entry, pending.session === session else { return }
            self.entry = nil
            pending.session.stop()
        }
    }

    func holds(_ session: PlaybackSession) -> Bool { entry?.session === session }

    func peek(for channel: Channel) -> Entry? { entry?.channel == channel ? entry : nil }

    func take(_ session: PlaybackSession) -> Bool {
        guard entry?.session === session else { return false }
        entry = nil
        expiry?.cancel(); expiry = nil
        return true
    }

    func discard() {
        expiry?.cancel(); expiry = nil
        let pending = entry
        entry = nil
        pending?.session.stop()
    }
}

#endif

// Shared with the Mac player, which draws the same controls (DesktopPlaybackView).
#if !os(tvOS)

/// White segments on the seek bar, sized by its current layout so rotation never stretches a remembered width.
struct BufferedTrack: Shape {
    var ranges: [Range<Double>]
    var duration: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard duration.isFinite, duration > 0 else { return path }
        for range in ranges {
            let start = CGFloat(min(1, max(0, range.lowerBound / duration)))
            let end = CGFloat(min(1, max(0, range.upperBound / duration)))
            guard end > start else { continue }
            path.addRect(CGRect(x: rect.minX + rect.width * start, y: rect.minY,
                                width: rect.width * (end - start), height: rect.height))
        }
        return path
    }
}

/// The playing item's position and duration, four times a second while it plays.
@MainActor @Observable final class PlayerClock {
    private(set) var position: Double = 0
    /// Zero until the item has a finite duration.
    private(set) var duration: Double = 0
    /// A film that isn't there can stand somewhere too: a picture of the controls.
    init(position: Double = 0, duration: Double = 0) { self.position = position; self.duration = duration; start = position }
    @ObservationIgnored private let start: Double
    private(set) var item: AVPlayerItem?
    /// Where the seek bar is held, until the precise seek it ends with lands.
    private(set) var scrubbing: Double?
    /// Every loaded time range, including separate segments retained after a seek (#8088).
    private(set) var bufferedRanges: [Range<Double>] = []
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var token: Any?
    /// The item's loaded ranges, which grow while it is paused too.
    @ObservationIgnored private var loading: NSKeyValueObservation?
    @ObservationIgnored private var durationObservation: NSKeyValueObservation?
    /// When the last sync sample was logged (`sampleSync`).
    @ObservationIgnored private var syncSampled = Date.distantPast

    func attach(_ player: AVPlayer) {
        detach()
        self.player = player
        // The observer also fires on seeks and rate changes, so a new item shows up here while paused too.
        token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        tick(player.currentTime())
        // Paused, the player has no ticks, and the stream goes on reading ahead.
        aheadTicks = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if self.player?.timeControlStatus != .playing, self.address != nil { self.measureLoaded() }
            }
        }
    }
    @ObservationIgnored private var aheadTicks: Task<Void, Never>?

    /// Follows the mpv engine instead (`MPVPlayback`), four times a second as with AVPlayer.
    func attach(_ playback: MPVPlayback) {
        detach()
        mpv = playback
        mpvTicks = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let mpv = self.mpv else { return }
                if self.scrubbing == nil { self.position = mpv.position }
                self.duration = mpv.duration
                self.updateBuffered(mpv.bufferedRanges)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
    @ObservationIgnored private weak var mpv: MPVPlayback?
    @ObservationIgnored private var mpvTicks: Task<Void, Never>?

    func detach() {
        mpvTicks?.cancel(); mpvTicks = nil; mpv = nil
        aheadTicks?.cancel(); aheadTicks = nil
        if let token { player?.removeTimeObserver(token) }
        token = nil
        loading = nil
        durationObservation = nil
        item = nil
        player = nil
        bufferedRanges = []
        dropReader()
        dropPreviewAsset()
    }

    /// The player's position now, read without waiting for the next tick.
    var currentPosition: Double {
        if let mpv { return mpv.position }
        let seconds = player?.currentTime().seconds ?? start
        return seconds.isFinite ? seconds : position
    }

    /// The frame the seek bar shows above its handle while dragged; nil until one is made, or where none can be.
    private(set) var preview: CGImage?
    @ObservationIgnored private var generator: AVAssetImageGenerator?
    @ObservationIgnored private var generatorItem: ObjectIdentifier?
    /// The generator's asset when it is a drive file's preview asset (`dropPreviewAsset`).
    @ObservationIgnored private var previewAsset: AVAsset?
    /// An item AVFoundation made no frame from (an HLS stream, say): no more tries for it.
    @ObservationIgnored private var previewless: ObjectIdentifier?
    @ObservationIgnored private var generating = false
    @ObservationIgnored private var nextPreview: Double?
    /// A stream's frames come from a second reader of it (`StreamPreviewReader`, #1600): made at the first drag of an
    /// item the generator made nothing from, kept a moment after the drag for the next one, then let go.
    @ObservationIgnored private var reader: (item: ObjectIdentifier, reader: StreamPreviewReader)?
    @ObservationIgnored private var readerIdle: Task<Void, Never>?
    /// The item the generator made no frame from, whose frames the reader makes.
    @ObservationIgnored private var streamed: ObjectIdentifier?
    /// The time of the stream's frame showing or being fetched, so a finger that barely moves fetches nothing.
    @ObservationIgnored private var streamFrame: Double?
    /// A finger is on the bar or the picture: a frame that arrives after it lifts isn't shown.
    @ObservationIgnored private var held = false
    /// False while the video plays elsewhere (another device, Picture in Picture): no second reader then.
    @ObservationIgnored var streamPreviews = true { didSet { if !streamPreviews { dropReader() } } }

    /// Off with Settings › Playback › Scrub Preview Thumbnails (#4280): a drag makes no frame and opens no second reader.
    @ObservationIgnored var makesPreviews = true

    /// How much time one point of the drag moves (at its scrubbing speed): how close to the target the seek it ends
    /// with has to land (`SeekTolerance.release`).
    @ObservationIgnored private var scrubPrecision = 0.0

    /// While dragging, only the bar, the time and the preview follow the finger; the playing video is left alone
    /// until the finger lifts (Telegram).
    func scrub(to seconds: Double, secondsPerPoint: Double = 0) {
        scrubbing = seconds
        if secondsPerPoint > 0 { scrubPrecision = secondsPerPoint }
        held = true
        readerIdle?.cancel()
        nextPreview = makesPreviews ? seconds : nil
        // A place seen before shows at once, while the exact frame is fetched, or instead of it.
        if makesPreviews, let kept = keptFrame(near: seconds) {
            preview = kept.image
            if kept.exact { nextPreview = nil }
        }
        makePreview()
    }

    /// The frames of this video made so far, by their place on the stream's grid (`ScrubPreview.snapped`), so dragging back
    /// over the same minutes is instant and asks the server for nothing (#11439, #10952). Small ones, a few dozen: under 10 MB.
    @ObservationIgnored private var keptFrames: [Double: CGImage] = [:]
    @ObservationIgnored private var keptOrder: [Double] = []
    private static let keptLimit = 40

    private func keep(_ frame: CGImage, at seconds: Double) {
        let place = ScrubPreview.snapped(seconds, duration: duration)
        if keptFrames.updateValue(frame, forKey: place) == nil { keptOrder.append(place) }
        if keptOrder.count > Self.keptLimit { keptFrames[keptOrder.removeFirst()] = nil }
    }

    private func keptFrame(near seconds: Double) -> (image: CGImage, exact: Bool)? {
        let place = ScrubPreview.snapped(seconds, duration: duration)
        if let frame = keptFrames[place] { return (frame, true) }
        guard let nearest = keptFrames.keys.min(by: { abs($0 - place) < abs($1 - place) }),
              abs(nearest - place) <= ScrubPreview.step(duration: duration) * 1.5 else { return nil }
        return keptFrames[nearest].map { ($0, false) }
    }

    /// A frame arrived: kept, and shown unless the finger has moved to a place with a closer one.
    private func deliver(_ frame: CGImage, at seconds: Double) {
        keep(frame, at: seconds)
        guard held, let scrubbing else { return }
        preview = keptFrame(near: scrubbing)?.image ?? frame
    }

    /// The bar went away under the finger (the next episode began): nothing to seek.
    func cancelScrub() {
        nextPreview = nil; preview = nil; held = false; streamFrame = nil; scrubPrecision = 0; scrubbing = nil
        dropPreviewAsset()
        dropReader()
    }

    /// Let go: one seek to where the finger stopped, landing on a keyframe near it (#1213). An exact one first read and
    /// decoded the seconds before it, which a finger can't tell apart anyway: from a drive, seconds of waiting.
    func endScrub() {
        nextPreview = nil
        preview = nil
        held = false
        streamFrame = nil
        // The next drag often follows at once; a reader left open any longer would only hold its connection.
        readerIdle?.cancel()
        if reader != nil {
            readerIdle = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { self?.dropReader() }
            }
        }
        dropPreviewAsset()
        let tolerance = SeekTolerance.release(secondsPerPoint: scrubPrecision)
        scrubPrecision = 0
        if let target = scrubbing { seek(to: target, tolerance: tolerance) }
    }

    /// A seek landing up to `tolerance` seconds either side of `seconds` (exact at 0); the bar stays at the target
    /// until it lands, rather than jumping back to the old position, then shows where it landed.
    func seek(to seconds: Double, tolerance: Double = 0) {
        if let mpv {
            mpv.seek(to: seconds)
            position = seconds; scrubbing = nil
            return
        }
        guard let player else { scrubbing = nil; return }
        scrubbing = seconds
        let window = CMTime(seconds: max(0, tolerance), preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: window, toleranceAfter: window) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.scrubbing == seconds else { return }
                let landed = self.player?.currentTime().seconds ?? seconds
                self.position = landed.isFinite ? max(0, landed) : seconds
                self.scrubbing = nil
            }
        }
    }

    /// One frame at a time, then the latest place asked for (Telegram's MediaPlayerFramePreview does the same), from
    /// a generator of its own so the playing video isn't disturbed. Nearby keyframes are good enough, and quick.
    private func makePreview() {
        guard !generating, let seconds = nextPreview, let item = player?.currentItem else { return }
        let identity = ObjectIdentifier(item)
        guard previewless != identity else { nextPreview = nil; return }
        // An item the generator made nothing from: its reader, opened again if the last drag's was let go.
        if streamed == identity {
            guard reader?.item == identity || openReader(for: item), let reader else { nextPreview = nil; return }
            return readStream(seconds, from: reader.reader, of: identity)
        }
        if generatorItem != identity {
            dropPreviewAsset()
            // A drive file's frames come from an asset of their own, which reads only what they show (`CloudStreams.previewAsset`).
            let cloud = (item.asset as? AVURLAsset).flatMap { CloudStreams.previewAsset(for: $0.url) }
            previewAsset = cloud
            let generator = AVAssetImageGenerator(asset: cloud ?? item.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
            self.generator = generator
            generatorItem = identity
        }
        guard let generator else { return }
        nextPreview = nil
        generating = true
        let asked = ObjectIdentifier(generator)
        generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] image, _, _ in
            nonisolated(unsafe) let frame = image
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.generating = false
                // Let go at the end of the drag (`dropPreviewAsset`), which calls off what it was reading.
                guard self.generator.map(ObjectIdentifier.init) == asked else { return self.makePreview() }
                if let frame { if self.player?.currentItem === item { self.deliver(frame, at: seconds) } }
                else if self.preview == nil {
                    // No frame from the generator: a stream. Its second reader takes over where one may open.
                    self.streamed = identity
                    if self.held, self.player?.currentItem === item, self.openReader(for: item) {
                        self.nextPreview = self.nextPreview ?? seconds
                    }
                }
                self.makePreview()
            }
        }
    }

    /// A reader for a finite stream playing on this device, at an address a second one may open (`ScrubPreview.reads`);
    /// false, and no preview for the item from then on, where it may not.
    private func openReader(for item: AVPlayerItem) -> Bool {
        let identity = ObjectIdentifier(item)
        guard streamPreviews, player?.isExternalPlaybackActive == false else { return false }
        guard duration > 0, let url = (item.asset as? AVURLAsset)?.url, ScrubPreview.reads(url, repackaged: Remux.isRemuxed(url)) else {
            previewless = identity
            return false
        }
        dropReader()
        reader = (identity, StreamPreviewReader(asset: item.asset))
        Diagnostics.shared.record(.info, "player", "scrub preview: second reader host=\(url.host() ?? "-")")
        return true
    }

    /// One seek of the reader at a time, then the latest place asked for. A reader that fails once is let go, and
    /// the item has no preview from then on: the playing video keeps the server to itself.
    private func readStream(_ seconds: Double, from stream: StreamPreviewReader, of identity: ObjectIdentifier) {
        nextPreview = nil
        let target = ScrubPreview.snapped(seconds, duration: duration)
        guard target != streamFrame else { return }
        streamFrame = target
        generating = true
        Task { [weak self] in
            let frame = await stream.frame(at: target)
            // Let go meanwhile (`dropReader`), which also cleared `generating`.
            guard let self, self.reader?.reader === stream else { return }
            self.generating = false
            if let frame { self.deliver(frame, at: target) }
            else if stream.failed {
                Diagnostics.shared.record(.info, "player", "scrub preview: no frame from the second reader; off for this video")
                self.previewless = identity; self.dropReader()
            }
            else { self.streamFrame = nil }
            self.makePreview()
        }
    }

    /// A drive file's preview asset and its generator, let go when the finger lifts: its reads are called off, so none
    /// goes on downloading from a dragged place while the video waits for the place it landed. The next drag opens
    /// another (its index is still in the stream's cache).
    private func dropPreviewAsset() {
        guard let asset = previewAsset else { return }
        previewAsset = nil
        generator = nil
        generatorItem = nil
        CloudStreams.endPreview(asset)
    }

    private func dropReader() {
        readerIdle?.cancel(); readerIdle = nil
        guard let reader else { return }
        self.reader = nil
        streamFrame = nil
        generating = false
        reader.reader.stop()
    }

    private func tick(_ time: CMTime) {
        guard let player else { return }
        if item !== player.currentItem {
            item = player.currentItem
            syncSampled = .distantPast
            bufferedRanges = []; readsAhead = false
            keptFrames = [:]; keptOrder = []
            dropReader()
            dropPreviewAsset()
            loading = item?.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.measureLoaded() }
            }
            durationObservation = item?.observe(\.duration, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.measureDuration() }
            }
        }
        let seconds = time.seconds, now = seconds.isFinite ? max(0, seconds) : 0
        // A jump: what is buffered there is measured afresh.
        if now < position - 1 || now > position + 5 { readsAhead = false; bufferedRanges = [] }
        position = now
        measureDuration()
        measureLoaded()
        sampleSync()
    }

    /// A sync sample a minute while AVPlayer plays (#10387, #10619), beside the mpv/AetherEngine
    /// samples in `MPVPlayback`: AVPlayer reports no audio/video offset, so the line carries what it
    /// does report — dropped video frames from its access log, its rate against the speed asked for,
    /// and how much is loaded ahead — against the log's own timestamps. Logging only.
    private func sampleSync() {
        guard let player, let item, player.timeControlStatus == .playing,
              Date().timeIntervalSince(syncSampled) >= 60 else { return }
        syncSampled = Date()
        let ahead = (PlaybackBuffer.end(bufferedRanges, at: position) ?? position) - position
        let head = "sync sample engine=avplayer at=\(Int(position))s"
        let rest = "rate=\(player.rate) keepUp=\(item.isPlaybackLikelyToKeepUp) bufferAhead=\(String(format: "%.1f", max(0, ahead)))s"
        // The access log waits on the item's own queue: never on the main thread (`ItemLogReader`, #6517).
        nonisolated(unsafe) let sampled = item
        DispatchQueue.global(qos: .utility).async {
            let dropped = sampled.accessLog()?.events.last?.numberOfDroppedVideoFrames ?? -1
            Diagnostics.shared.record(.info, "player", "\(head) dropped=\(dropped) \(rest)")
        }
    }

    private func measureDuration() {
        let length = player?.currentItem?.duration.seconds ?? 0
        let finite = length.isFinite ? max(0, length) : 0
        // Observation reports every assignment, even of the same value; the duration rarely changes.
        if finite != duration { duration = finite }
    }

    /// Keep the starts as well as the ends: a seek must not turn an unloaded gap into a cached prefix.
    private func measureLoaded() {
        let ranges: [(start: Double, end: Double)] = player?.currentItem?.loadedTimeRanges.map { value in
            let range = value.timeRangeValue
            return (start: range.start.seconds, end: CMTimeRangeGetEnd(range).seconds)
        } ?? []
        let loaded = PlaybackBuffer.ranges(ranges, duration: duration)
        // A cloud drive's stream reads far ahead of the player, which counts only what it has read itself (#8747).
        let ahead = address.map { PlaybackBuffer.ahead(of: $0, after: PlaybackBuffer.end(loaded, at: position)) } ?? 0
        let measured = PlaybackBuffer.extended(loaded, at: position, by: ahead, duration: duration)
        if ahead > 0 { readsAhead = true }
        // While the video waits for bytes, the bar says what is really there.
        let steady = readsAhead && player?.timeControlStatus != .waitingToPlayAtSpecifiedRate
        updateBuffered(steady ? PlaybackBuffer.steady(measured, after: bufferedRanges, at: position, duration: duration) : measured)
    }

    /// The app's own stream has held more than the player loaded since the last jump.
    @ObservationIgnored private var readsAhead = false

    private var address: URL? { (item?.asset as? AVURLAsset)?.url }

    /// Growing buffers redraw at most once per second of media; removed segments and changed starts update at once.
    private func updateBuffered(_ ranges: [Range<Double>]) {
        if ranges.count != bufferedRanges.count || zip(bufferedRanges, ranges).contains(where: { pair in
            let old = pair.0, new = pair.1
            return old.lowerBound != new.lowerBound || abs(new.upperBound - old.upperBound) >= 1
        }) { bufferedRanges = ranges }
    }
}

#endif

#if os(iOS)

/// The video on the Lock Screen, in Control Center and on headphones, with play, pause, skip and scrub: AVKit's
/// own player published these by itself. Music holds Now Playing only while no video plays (MusicRemoteControl).
@MainActor final class VideoNowPlaying {
    /// Now Playing is one system-wide place, and a video floating in Picture in Picture outlives the screen
    /// that started it: one owner, handed over by session, not one per player screen.
    static let shared = VideoNowPlaying()
    private var targets: [(MPRemoteCommand, Any)] = []
    private weak var owner: PlaybackSession?
    /// Player screens showing the owner. Across an iPhone Duo layout switch (`PlaybackHandoff`) the new screen can
    /// appear before the old one disappears, with the same session: the old one's leaving must not stop it.
    private var screens = 0

    func start(_ session: PlaybackSession) {
        if owner === session, !targets.isEmpty { screens += 1; return }
        if !targets.isEmpty { stop() }
        owner = session; screens = 1
        let commands = MPRemoteCommandCenter.shared()
        // Music's own buttons don't belong to a video: left enabled with their targets gone, the Lock Screen
        // showed next, previous, repeat and shuffle that did nothing after a song.
        for command in [commands.nextTrackCommand, commands.previousTrackCommand, commands.changeRepeatModeCommand,
                        commands.changeShuffleModeCommand, commands.likeCommand] {
            command.isEnabled = false
        }
        commands.likeCommand.isActive = false
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackSession, MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self, weak session] event in
                MainActor.assumeIsolated {
                    guard let session else { return .noActionableNowPlayingItem }
                    action(session, event)
                    self?.update(title: nil, session: session)
                    return .success
                }
            }
            targets.append((command, target))
        }
        on(commands.playCommand) { session, _ in if session.paused { session.togglePlayback() } }
        on(commands.pauseCommand) { session, _ in session.pausePlayback() }
        on(commands.togglePlayPauseCommand) { session, _ in session.togglePlayback() }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        on(commands.skipForwardCommand) { session, _ in session.skip(SkipInterval.current()) }
        on(commands.skipBackwardCommand) { session, _ in session.skip(-SkipInterval.current()) }
        on(commands.changePlaybackPositionCommand) { session, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return }
            session.seekPlayback(to: event.positionTime)
        }
    }

    private var title = ""
    private var artworkSource: PlaybackArtwork?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    /// The video's poster beside its title, loaded once per poster; none until it has loaded.
    func show(_ source: PlaybackArtwork, session: PlaybackSession) {
        guard owner === session, source != artworkSource else { return }
        artworkSource = source; artwork = nil
        artworkTask?.cancel()
        guard let url = source.poster else { return }
        artworkTask = Task { [weak self, weak session] in
            guard let bitmap = await PosterPalette.image(url, headers: source.headers), !Task.isCancelled,
                  let self, let session, self.artworkSource == source else { return }
            self.artwork = Self.artwork(UIImage(cgImage: bitmap))
            self.update(title: nil, session: session)
        }
    }

    /// MediaPlayer asks for the image on its own queue: a closure made on the main actor would
    /// trap there, checking it runs on the main thread.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// `title` nil keeps the one shown.
    func update(title: String?, session: PlaybackSession) {
        guard !targets.isEmpty, owner === session else { return }
        if let title { self.title = title }
        let player = session.player, seekable = session.hasTimeline && !session.isBroadcast
        let commands = MPRemoteCommandCenter.shared()
        for command in [commands.skipForwardCommand, commands.skipBackwardCommand, commands.changePlaybackPositionCommand] {
            command.isEnabled = seekable
        }
        // The interval the Lock Screen and headphones show follows Settings, changed or not since start.
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: SkipInterval.current())]
        // Whichever engine plays: while mpv/AetherEngine has the file, AVPlayer's item is cleared, so its clock
        // read 0:00 with no length on the Lock Screen and its default rate never followed the chosen speed.
        let rate = session.mpv == nil ? player.defaultRate : session.chosenSpeed
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: self.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: session.isBroadcast,
            MPNowPlayingInfoPropertyPlaybackRate: session.paused ? 0.0 : Double(session.boost ?? rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        let elapsed = session.currentSeconds
        if elapsed.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        let duration = session.duration > 0 ? session.duration : player.currentItem?.duration.seconds
        if seekable, let duration, duration.isFinite {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = session.paused ? .paused : .playing
    }

    /// A player screen showing `session` went. Now Playing stops with the last one, unless the video plays on
    /// (`keepsPlaying`: floating in Picture in Picture, which stops it when the window closes).
    func release(_ session: PlaybackSession, keepsPlaying: Bool) {
        guard owner === session else { return }
        screens = max(0, screens - 1)
        if screens == 0, !keepsPlaying { stop() }
    }

    /// Stops only while `session` is still the owner: a new video may already have taken Now Playing over.
    func stop(owning session: PlaybackSession) {
        guard owner === session else { return }
        stop()
    }

    func stop() {
        owner = nil; screens = 0
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        artworkTask?.cancel(); artworkTask = nil; artworkSource = nil; artwork = nil
        // Music may already have taken Now Playing back as the player closed.
        let center = MPNowPlayingInfoCenter.default()
        if center.nowPlayingInfo?[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.video.rawValue {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        }
    }
}

/// The lock button: the round chrome button while the controls show, a capsule with its words once locked.
private struct LockButtonStyle: ViewModifier {
    let locked: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if locked {
            // The capsule drawn by the button's own style: drawn around a plain button from outside it, on iOS 17 it
            // showed but took no tap, and a locked player couldn't be unlocked (#6586).
            content.buttonStyle(Capsuled())
        } else {
            // The circle a thumb swipes at from across the player (#3823): the reach widens what
            // takes the tap, the drawn button stays its 44 points, as the way out's does.
            content.chromeButton(reach: 12)
        }
    }

    private struct Capsuled: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 14).frame(height: 44)
                .playerSurface(.regular.interactive(), in: Capsule(), backed: true)
                .contentShape(Capsule())
        }
    }
}

/// The brightness the viewer slid to in the player, put on again in the next video (#1174), until the app goes to the
/// background: the system puts its own back then, and a later sitting starts from that. Leaving the player still puts
/// the screen's own brightness back.
@MainActor enum PlayerBrightness {
    private(set) static var chosen: CGFloat?
    private static var observer: NSObjectProtocol?

    static func choose(_ value: Double) {
        chosen = CGFloat(value)
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { chosen = nil }
        }
    }
}
#endif
