import SwiftUI
import AVKit
import TVCore
#if os(macOS)
import IOKit.pwr_mgt
import CoreAudio
#endif

@MainActor @Observable final class PlaybackSession: SkipTimesEditing {
    /// A queue, so the next episode can wait behind this one and play straight on.
    let player: AVQueuePlayer
    /// The mpv engine while it plays the episode instead of `player` (`MPVPlayback`): a file the repackager would
    /// otherwise convert from HDR to SDR. Play, pause, seeks, speed and volume go to it; `player` stays empty.
    private(set) var mpv: MPVPlayback?
    #if os(tvOS)
    /// AVKit's player drives mpv through a stand-in item on Apple TV (`MPVStandInSync`).
    @ObservationIgnored private var mpvStandIn: MPVStandInSync?
    #endif
    @ObservationIgnored private var mpvSoundObservations: [NSKeyValueObservation] = []
    /// The engines that failed on this episode (`PlayerEngine.engine(after:)`): after AetherEngine it plays in mpv,
    /// after mpv converted, through AVPlayer, as before.
    @ObservationIgnored private var failedEngines: Set<PlayerEngine> = []
    /// The playback generation whose failed repackaging already got one automatic reopen (#10532).
    @ObservationIgnored private var remuxReopened: UUID?
    /// One-shot mpv fallback after AVPlayer's reopenings keep stalling on a relayed drive stream (#10532 follow-up).
    @ObservationIgnored private var silentStallMPVFallback = SilentStallMPVFallback()
    /// The engine preference for this episode: an Automatic fallback does not change the user's setting.
    private var engineChoice: PlayerEngine { silentStallMPVFallback.tried ? .mpv : PlayerEngine.effective }
    /// mpv plays this file only because Player Engine is set to mpv: AVPlayer would show it as it is.
    @ObservationIgnored private var mpvByChoice = false
    /// Automatic plays this file in AetherEngine for its Dolby Vision 7 FEL (`DolbyVisionFEL.playsInAether`).
    @ObservationIgnored private var aetherForFEL = false
    /// Automatic plays this file in AetherEngine for its TrueHD Atmos or DTS:X (`ObjectAudio.playsInAether`).
    @ObservationIgnored private var aetherForObjects = false
    /// This file plays in AetherEngine for its AV1 picture, which AVPlayer can't show here (`AV1Playback`, #8060).
    @ObservationIgnored private var aetherForAV1 = false
    /// The video player's volume, remembered across launches. Every change goes through the KVO observer below:
    /// AVKit's own slider, the Mac wheel and arrow keys, and the Sleep Timer's fade (which restores its starting level).
    private static func storedVolume() -> Float {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "playerVolume") != nil else { return 1 }
        return Float(min(1, max(0, defaults.double(forKey: "playerVolume"))))
    }

    /// Where the sound goes, for the diagnostics log: the kinds of output (`BluetoothA2DPOutput`, `Headphones`), never
    /// their names, which can name their owner.
    nonisolated static func audioRoute() -> String {
        #if os(macOS)
        "-"
        #else
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        #endif
    }
    /// The session's mode and the system volume, for the same reports (#5314, #5768): every video and every song logs
    /// them as it starts, so one report shows what each played with.
    nonisolated static func audioLevels() -> String {
        #if os(macOS)
        ""
        #else
        let session = AVAudioSession.sharedInstance()
        return " mode=\(session.mode.rawValue) output=\(String(format: "%.2f", session.outputVolume))"
        #endif
    }
    #if !os(macOS)
    /// The output changing while a video plays (a Bluetooth speaker joining or leaving, headphones), for reports of
    /// sound that stopped or came out too loud (#1991, #1426). Registered once, for every player.
    private static let routeLog: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
        let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
        let name: String
        switch reason {
        case .newDeviceAvailable: name = "new device"
        case .oldDeviceUnavailable: name = "device gone"
        case .categoryChange: name = "category"
        case .override: name = "override"
        case .wakeFromSleep: name = "wake"
        case .noSuitableRouteForCategory: name = "no route"
        case .routeConfigurationChange: name = "configuration"
        default: name = "other"
        }
        Diagnostics.shared.record(.info, "player", "audio route \(name) outputs=\(audioRoute())")
    }
    #endif

    /// Upscaling and 60 fps smoothing, drawn over AVKit's picture when switched on in Settings.
    let enhancer: VideoEnhancer
    let catalogDanmaku = CatalogDanmakuModel()
    /// What Yingxia's viewers sent, over whatever other comments the video has.
    let viewerDanmaku = ViewerDanmakuModel()
    #if os(macOS)
    /// Keeps the Mac from dimming, starting the screen saver and locking while a video plays (#565).
    private let displayAwake = DisplayAwake()
    /// Pauses when the headphones come out (#3053). iOS does this on its own; macOS needs the CoreAudio watch below.
    private let headphoneUnplugPause = HeadphoneUnplugPause()
    #endif
    private let sleepFade = PlaybackSleepFade()
    private var sleepFadeRevision: UUID?
    var history = PlaybackHistory.shared
    var skipDefaults = UserDefaults.standard
    @ObservationIgnored var recordCachedPlayback: ((Channel, Double, Double) -> Void)?
    private var historyContext: PlaybackHistoryContext?
    /// This player's last saved position, independent of history imported from another device. A paused player
    /// must not write its old episode back just because iCloud replaced the shared history entry meanwhile.
    @ObservationIgnored private var lastHistoryPosition: Double?
    private var pendingResume: Double?
    /// Where the item was asked to open (`seekAhead`), until it is ready.
    @ObservationIgnored private var soughtAhead: Double?
    /// True when `pendingResume` is an in-session handoff (`repackageSegments`): land on the exact second instead of
    /// jumping back up to 10 s to a keyframe and repeating audio just heard (#2032, #1680, #2454).
    @ObservationIgnored private var exactResume = false
    private var restoringPosition = false
    private(set) var restoredPosition: Double?
    private(set) var requestedResumePosition: Double?
    private(set) var skipSettings = EpisodeSkipSettings()
    /// The intro and outro times recognised from this title's sound (`FingerprintSkip`), kept apart from the
    /// viewer's own `skipSettings` so detection never overwrites or is saved as theirs.
    private(set) var detectedSkipTimes = FingerprintSkipTimes()
    private(set) var detectionDisabled = false
    @ObservationIgnored private var clearedFingerprints = false
    /// One search per kind and episode, the ending's only once play gets near it (`findRepeatedParts`).
    @ObservationIgnored private var fingerprintTasks: [PlaybackSkip.Kind: Task<Void, Never>] = [:]
    /// The times skipping actually uses: the viewer's, with a kind they have not set and the source has not
    /// marked filled from the recognised ones. The viewer's own settings while recognition is off.
    var effectiveSkipSettings: EpisodeSkipSettings {
        guard FingerprintSkip.enabled else { return skipSettings }
        return detectedSkipTimes.applying(to: skipSettings, sourceKinds: Set(sourceSkips.map(\.kind)))
    }
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private var skipScope: String?
    /// The title whose speed the player keeps: another title starts at the speed set in Settings › Playback.
    @ObservationIgnored private var speedScope: String?
    private var skipPass = EpisodeSkipPass()
    private var editingSkip = false
    private var resumeAfterEditing = false
    private var seekingSegment = false
    /// The source's opening and ending credits for this episode (the play result's `skips`), and the one playing now,
    /// which the player offers to skip.
    private(set) var sourceSkips: [PlaybackSkip] = []
    private(set) var skipOffer: PlaybackSkip?
    private var skippedSource = Set<PlaybackSkip>()
    /// Offers a source's Skip Intro / Outro button for a short window instead of the whole credits stretch (#8293).
    @ObservationIgnored private var offerExpiry: Task<Void, Never>?
    private var skipOfferWindow = PlaybackSkipOfferWindow()
    @ObservationIgnored var skipMatchKey: ((Channel) -> String?)?
    @ObservationIgnored private var skipLookup: Task<Void, Never>?
    @ObservationIgnored private var skipLookupRevision = UUID()
    @ObservationIgnored private var skipLookupStarted = false
    @ObservationIgnored private var skipChannel: Channel?
    /// Not before then: a title not identified yet is looked for again every 30 s, not on every sample.
    @ObservationIgnored private var skipLookupNotBefore = Date.distantPast
    /// Works whose details were fetched again for an IMDb ID this run: once each, whatever came back.
    @ObservationIgnored private static var skipDetailsRefreshed = Set<String>()
    private var remoteSkips: [PlaybackSkip] = []
    /// The viewer's switch for online intro and outro times, in Settings and in the player's menus (#2653): off drops
    /// what the services sent; on looks this episode up at its next time sample.
    var looksUpSkipsOnline = PlaybackSkipLookup.enabled {
        didSet {
            guard looksUpSkipsOnline != oldValue else { return }
            UserDefaults.standard.set(looksUpSkipsOnline, forKey: PlaybackSkipLookup.enabledKey)
            skipLookup?.cancel(); skipLookup = nil; skipLookupRevision = UUID()
            skipLookupStarted = false; remoteSkips = []; skipLookupNotBefore = .distantPast
            onlineSkipStatus = looksUpSkipsOnline ? .waiting : .off
            lookUpSkipsOnlineNow()
        }
    }
    /// Where the online lookup for this episode stands, for the Skip intro / outro sheet.
    enum OnlineSkipStatus: Equatable {
        /// Switched off, or nothing playing to look up.
        case off
        /// Switched on; starts once the episode's length is known.
        case waiting
        /// The video has no TMDB title (yet), so there is nothing to ask the services.
        case unmatched
        /// The title is known, but its season or episode cannot be mapped safely.
        case unmappedEpisode
        case looking
        /// What the services had: no skips when none had times for this episode.
        case found(PlaybackSkipLookup.Snapshot)
    }
    private(set) var onlineSkipStatus = OnlineSkipStatus.off
    /// The source title and cache key used by this episode, also for correcting a missing match in the skip sheet.
    var onlineSkipMatch: (key: String, title: String)? {
        guard let channel = skipChannel, let key = skipMatchKey?(channel) else { return nil }
        return (key, channel.historyContext?.videoName ?? channel.name)
    }

    /// Looks the playing episode up now, not at its next time sample: the sheet holds samples back while it is open.
    /// A missing identity is read again after the viewer corrects it, including a kept "not found" answer (#4416).
    func lookUpSkipsOnlineNow() {
        if onlineSkipStatus == .unmatched || onlineSkipStatus == .unmappedEpisode {
            skipLookup?.cancel(); skipLookup = nil; skipLookupRevision = UUID()
            skipLookupStarted = false; remoteSkips = []
        }
        skipLookupNotBefore = .distantPast
        loadRemoteSkipsIfNeeded(duration: duration)
    }
    /// What the player says about the viewer's intro and outro times (#1003): the intro it just skipped, which Undo
    /// plays after all, or the seconds left before it skips the outro, which Cancel keeps.
    enum SkipNotice: Equatable {
        case introSkipped(from: Double)
        /// A jump the comments pointed out (`DanmakuJumps`), just taken; Undo goes back.
        case jumped(from: Double, to: Double)
        case outroIn(seconds: Int)
    }
    private(set) var skipNotice: SkipNotice?
    private var introNoticeUntil: Date?
    /// The series whose intro skip has already been announced. Episodes of one title share a scope, so a
    /// run of episodes says "skipped" once instead of on every change (#2977). Cleared when the viewer
    /// undoes a skip, so the undo stays available for that episode too.
    private var introNoticeScope: String?
    /// How long the intro's notice stays.
    private static let introNoticeLength: TimeInterval = 6
    /// The episode's chapters (Bilibili's 分段章节), for the player's Chapters menu and Apple TV's chapter markers.
    private(set) var chapters: [PlaybackChapter] = []
    /// The Bilibili part playing, whose progress goes back to the signed-in account.
    private var bilibiliPart: BilibiliAPI.Part?
    /// Trakt (#2957): where the playing video is on TMDB (nil for a live stream or a video with no match key), and the
    /// scrobbles its plays, pauses and stop have sent. Only the main profile checks in (`scrobblesToTrakt`), as only its
    /// library syncs.
    @ObservationIgnored private var traktPlayback: TraktPlayback?
    @ObservationIgnored private var traktSession = TraktScrobbleSession()
    @ObservationIgnored var scrobblesToTrakt = false
    /// The same TMDB match for the title's audience (App/WatchAudience.swift), whether or not Trakt is signed in; main
    /// profile only, like Trakt.
    @ObservationIgnored private var audiencePlayback: TraktPlayback?
    /// The engine playing reached the video's end.
    @ObservationIgnored private var engineEnded = false
    /// The Emby, Jellyfin or Plex item playing (#3658), which hears how far playback got, and the reports sent so far.
    @ObservationIgnored private var serverItem: MediaServerItem?
    @ObservationIgnored private var serverSession = MediaServerReportSession()
    /// Where a TV cast reached (#10755), while this device sits paused where the cast began: the paused
    /// place must not overwrite the TV's in history. Cleared when playback here resumes or a new video begins.
    @ObservationIgnored private var castPlace: Double?

    /// Skips the source's credits playing now: to their end, or for ending credits that run out the video, to the end.
    func skipSourceSegment() {
        guard let skip = skipOffer, mpv?.started == true || item?.status == .readyToPlay else { return }
        skippedSource.insert(skip)
        skipOffer = nil
        let length = mpv?.duration ?? item?.duration.seconds ?? 0
        let target = skip.target(duration: length)
        Diagnostics.shared.record(.info, "player", "skip source \(skip.kind.rawValue) to=\(Int(target))")
        if skip.kind == .jump {
            skipNotice = .jumped(from: mpv?.position ?? player.currentTime().seconds, to: target)
            introNoticeUntil = Date().addingTimeInterval(Self.introNoticeLength)
        }
        jump(to: target)
    }

    /// Back to where the comments' jump was taken, which isn't offered again.
    func undoJump() {
        guard case .jumped(let from, _) = skipNotice else { return }
        skipNotice = nil; introNoticeUntil = nil
        Diagnostics.shared.record(.info, "player", "comment jump undone")
        jump(to: from)
    }

    /// The jumps the episode's comments point out, read again when they change.
    @ObservationIgnored private var commentJumps: [PlaybackSkip] = []
    @ObservationIgnored private var commentJumpsKey = ""

    private func readCommentJumps(duration: Double) {
        guard !isLive, duration.isFinite, duration > 0 else { commentJumps = []; commentJumpsKey = ""; return }
        let catalog = usesCatalogDanmaku
        // The source's comments are one list for the whole episode, so their number tells a new one.
        let key = (catalog ? catalogDanmaku.renderedRevision : catalogDanmaku.sourceRevision.uuidString) + "|\(sourceDanmaku.count)|\(Int(duration))"
        guard key != commentJumpsKey else { return }
        commentJumpsKey = key; commentJumps = []
        let offset = catalog ? catalogDanmaku.offset : 0, comments = ownDanmaku
        guard !comments.isEmpty else { return }
        Task { [weak self] in
            // `ownDanmaku` has the offset in its times already; the times named in the text don't.
            let found = await Task.detached(priority: .utility) {
                DanmakuJumps.find(in: comments, shifted: offset, duration: duration)
            }.value
            guard let self, self.commentJumpsKey == key else { return }
            self.commentJumps = found
            if !found.isEmpty { Diagnostics.shared.record(.info, "player", "comment jumps=\(found.count)") }
        }
    }

    /// Plays the intro after all, from where it was skipped.
    func undoIntroSkip() {
        guard case .introSkipped(let from) = skipNotice else { return }
        skipNotice = nil; introNoticeUntil = nil
        introNoticeScope = nil
        Diagnostics.shared.record(.info, "player", "skip intro undone")
        jump(to: from)
    }

    /// Plays this episode's outro rather than skipping it.
    func keepOutro() {
        skipPass.keepOutro()
        skipNotice = nil
        Diagnostics.shared.record(.info, "player", "skip outro kept")
    }

    private func showIntroSkipped(from time: Double) {
        // Say "skipped" once per title, not on every episode of a run (#2977). The next episode's
        // Undo stays reachable for the one episode that was announced; later ones skip quietly.
        if let scope = skipScope, scope == introNoticeScope { return }
        introNoticeScope = skipScope
        skipNotice = .introSkipped(from: time)
        introNoticeUntil = Date().addingTimeInterval(Self.introNoticeLength)
    }

    /// The intro's notice until it times out, else the outro's countdown; assigned only when it changes.
    private func updateSkipNotice(time: Double, duration: Double) {
        var notice = skipNotice
        // What was just skipped stays until its time is up; only then the outro's countdown.
        var tells = switch notice { case .introSkipped, .jumped: true; default: false }
        if tells, (introNoticeUntil ?? .distantPast) <= Date() { notice = nil; introNoticeUntil = nil; tells = false }
        if !tells {
            notice = skipPass.outroCountdown(time: time, duration: duration, settings: effectiveSkipSettings)
                .map { .outroIn(seconds: max(1, Int($0.rounded(.up)))) }
        }
        if notice != skipNotice { skipNotice = notice }
    }

    /// Plays from `seconds`, as a chapter in the Chapters menu does.
    func jump(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if let mpv { return mpv.seek(to: seconds) }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Online markers only offer Skip (#2653).
    private func updateSourceSkip(time: Double, duration: Double) {
        // A source's own markers take priority for each kind. Online markers only fill what it did not supply,
        // and recognised times outrank online ones. Recognised times skip by themselves through the pass below
        // while automatic skipping is on, so they are offered as a button only while it is off.
        let recognised = FingerprintSkip.enabled && !skipSettings.enabled
            ? detectedSkipTimes.markers(duration: duration).filter { marker in
                !sourceSkips.contains { $0.kind == marker.kind }
                    && (marker.kind == .intro ? skipSettings.introEnd == 0 : skipSettings.outroLength == 0)
              }
            : []
        let online = remoteSkips.filter { skip in
            !sourceSkips.contains { $0.kind == skip.kind } && !recognised.contains { $0.kind == skip.kind }
                && !(FingerprintSkip.enabled && skipSettings.enabled
                     && (skip.kind == .intro ? effectiveSkipSettings.introEnd > 0 && skipSettings.introEnd == 0
                                             : effectiveSkipSettings.outroLength > 0 && skipSettings.outroLength == 0))
        }
        readCommentJumps(duration: duration)
        // Last: an intro or an outro known for sure is offered as that.
        let markers = sourceSkips + recognised + online + commentJumps
        #if os(tvOS)
        // Only the TV button expires. Automatic skipping still uses the active marker (#8293).
        let offered = skipOfferWindow.offer(in: markers, at: time).flatMap { skippedSource.contains($0) ? nil : $0 }
        // Paused playback may have no more samples before the deadline.
        if offered != skipOffer {
            offerExpiry?.cancel()
            if let offered, let deadline = skipOfferWindow.deadline {
                offerExpiry = Task { [weak self] in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled, self?.skipOfferWindow.deadline == deadline, self?.skipOffer == offered else { return }
                    self?.skipOffer = nil
                }
            }
        }
        #else
        let offered = PlaybackSkip.current(markers, at: time).flatMap { skippedSource.contains($0) ? nil : $0 }
        #endif
        if offered != skipOffer { skipOffer = offered }
    }

    /// Once the playing item's duration is known, ask all three marker services without delaying playback.
    private func loadRemoteSkipsIfNeeded(duration: Double) {
        guard !skipLookupStarted, looksUpSkipsOnline, Date() >= skipLookupNotBefore, duration.isFinite, duration > 0,
              let channel = skipChannel else { return }
        // With TMDB matching off nothing names the title for the services.
        guard TMDBMatch.enabled else { onlineSkipStatus = .unmatched; return }
        skipLookupStarted = true
        guard let key = skipMatchKey?(channel) else { onlineSkipStatus = .unmatched; return }
        onlineSkipStatus = .looking
        let episodeName = channel.historyContext?.episodeName ?? channel.name
        let revision = skipLookupRevision
        skipLookup = Task { [weak self] in
            let choice = await TMDBMatchStore.shared.choice(for: key)
            let answer = await TMDBMatchStore.shared.kept(for: key)
            guard !Task.isCancelled else { return }
            guard var match = PlaybackSkipLookup.Media.match(answer: answer, choice: choice) else {
                // The video page may still be identifying a title when playback starts. Retry the local cache
                // on a later sample, without starting another identification request or repeating a known refusal.
                guard let self, self.skipLookupRevision == revision else { return }
                self.onlineSkipStatus = .unmatched
                if choice == nil, answer == nil {
                    self.skipLookupStarted = false
                    self.skipLookup = nil
                    self.skipLookupNotBefore = Date().addingTimeInterval(30)
                }
                return
            }
            var details = answer?.details.flatMap { $0.id == match.id && $0.mediaType == match.mediaType ? $0 : nil }
            // Refresh legacy cached details once to obtain IMDb, which IntroDB requires. The other services use TMDB.
            // Once per work and season a run: many titles (most Chinese dramas) have no IMDb ID at all, and each
            // refetch is a full details request to the Worker.
            let refresh = "\(match.mediaType)/\(match.id)/\(match.season.map(String.init) ?? "-")"
            if details?.imdbID == nil || (match.mediaType == .tv && match.numbering == .absolute && details?.season?.number != match.season),
               Self.skipDetailsRefreshed.insert(refresh).inserted {
                if let fresh = try? await TMDBMatch.details(match.mediaType, id: match.id, season: match.season), !Task.isCancelled {
                    details = fresh
                }
            }
            if let other = PlaybackSkipLookup.Media.otherSeason(of: match, details: details, episodeName: episodeName),
               let fresh = try? await TMDBMatch.details(.tv, id: other.id, season: other.season) {
                match = other
                details = fresh
            }
            guard !Task.isCancelled else { return }
            guard let media = PlaybackSkipLookup.Media(match: match, details: details, episodeName: episodeName, duration: duration) else {
                // A title without a season and episode the services can name.
                if let self, self.skipLookupRevision == revision { self.onlineSkipStatus = .unmappedEpisode }
                return
            }
            for await snapshot in PlaybackSkipLookup.lookup(media) {
                guard let self, self.skipLookupRevision == revision, !Task.isCancelled else { return }
                self.remoteSkips = snapshot.skips
                self.onlineSkipStatus = .found(snapshot)
            }
            // The stream ends when every service answered or the deadline passed.
            if let self, self.skipLookupRevision == revision, !Task.isCancelled, self.onlineSkipStatus == .looking {
                self.onlineSkipStatus = .found(PlaybackSkipLookup.Snapshot())
            }
        }
    }

    /// A Bilibili part's chapters and subtitle files, asked for once its picture is on its way so its start never waits.
    private func loadPartExtras(_ channel: Channel, generation activeGeneration: UUID) {
        guard let part = channel.bilibiliPart else { return }
        Task { [weak self] in
            guard let info = try? await BilibiliAPI.playerInfo(part), let self, self.generation == activeGeneration else { return }
            self.chapters = info.chapters
            #if os(tvOS)
            if let item = self.item { Self.mark(info.chapters, on: item) }
            #endif
            if !info.subtitles.isEmpty { self.externalSubtitles.offer(info.subtitles, automatic: info.uploaded) }
        }
    }

    #if os(tvOS)
    /// Chapters as AVKit's own chapter markers, which the Apple TV's scrubber shows and steps through.
    private static func mark(_ chapters: [PlaybackChapter], on item: AVPlayerItem) {
        guard !chapters.isEmpty else { return }
        let markers = chapters.map { chapter in
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle
            title.value = chapter.title as NSString
            title.extendedLanguageTag = "und"
            return AVTimedMetadataGroup(items: [title], timeRange: CMTimeRange(start: CMTime(seconds: chapter.start, preferredTimescale: 600),
                                                                                  end: CMTime(seconds: chapter.end, preferredTimescale: 600)))
        }
        item.navigationMarkerGroups = [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: markers)]
    }
    #endif

    func beginEditingSkip() {
        cancelSleepFade()
        editingSkip = true
        resumeAfterEditing = mpv?.isPlaying ?? (player.rate > 0)
        pausePlayback()
    }

    func endEditingSkip() {
        editingSkip = false
        if resumeAfterEditing {
            if let mpv { mpv.play() } else { player.play() }
        }
        resumeAfterEditing = false
    }

    func applySkipSettings(_ settings: EpisodeSkipSettings) {
        guard let skipScope else { return }
        settings.save(scope: skipScope, defaults: skipDefaults)
        skipSettings = settings
        skipPass = EpisodeSkipPass()
        if settings.introEnd > 0 { fingerprintTasks[.intro]?.cancel() }
        if settings.outroLength > 0 { fingerprintTasks[.outro]?.cancel() }
    }

    var fingerprintScope: String? {
        FingerprintSkip.enabled && Incognito.shared.remembers(playing: historyContext) ? skipScope : nil
    }

    func setDetectionDisabled(_ disabled: Bool, scope: String) {
        guard scope == fingerprintScope else { return }
        let key = FingerprintSkip.disabledKey(for: scope)
        detectionDisabled = disabled
        if disabled { skipDefaults.set(true, forKey: key); stopDetection() }
        else { skipDefaults.removeObject(forKey: key); clearedFingerprints = false }
    }

    func clearFingerprints(scope: String) {
        guard scope == fingerprintScope else { return }
        stopDetection()
        // Start learning again on the next episode, not on the first sample after the sheet closes.
        clearedFingerprints = true
        FingerprintSkipStore.shared.clear(scope: scope)
    }

    private func stopDetection() {
        fingerprintTasks.values.forEach { $0.cancel() }; fingerprintTasks = [:]
        detectedSkipTimes = FingerprintSkipTimes()
        updateSourceSkip(time: position, duration: duration)
        updateSkipNotice(time: position, duration: duration)
    }

    /// Looks for the title's repeated opening once the length is known, and for its ending once play is within a few
    /// minutes of it: an episode left halfway costs no more reading. Nothing is read while recognition is off, for a kind
    /// the viewer set or the source marked, or for what the app doesn't remember watching (Incognito), since a title's
    /// sound is kept.
    private func findRepeatedParts(time: Double, duration length: Double) {
        guard !detectionDisabled, !clearedFingerprints, let scope = fingerprintScope, let channel = skipChannel, let address = automatic,
              length.isFinite, length > FingerprintSkip.minimumDuration else { return }
        if fingerprintTasks[.intro] == nil, skipSettings.introEnd == 0, time < FingerprintSkip.window {
            findRepeatedPart(.intro, scope: scope, channel: channel, address: address, duration: length)
        }
        if fingerprintTasks[.outro] == nil, skipSettings.outroLength == 0, time > length - FingerprintSkip.window - 180 {
            findRepeatedPart(.outro, scope: scope, channel: channel, address: address, duration: length)
        }
    }

    private func findRepeatedPart(_ kind: PlaybackSkip.Kind, scope: String, channel: Channel, address: URL, duration length: Double) {
        guard !sourceSkips.contains(where: { $0.kind == kind }) else { return }
        let episode = historyContext.map { SkippedPart.file(of: $0) } ?? channel.url.absoluteString
        let sources = GeneratedSubtitles.sources(channel, address: address)
        fingerprintTasks[kind] = Task { [weak self] in
            let found = await FingerprintSkipCollector.find(kind, scope: scope, episode: episode, sources: sources, duration: length)
            guard let self, let found, !Task.isCancelled, self.skipScope == scope else { return }
            self.adoptRepeatedPart(found, duration: length)
        }
    }

    private func adoptRepeatedPart(_ part: PlaybackSkip, duration length: Double) {
        detectedSkipTimes.set(part, duration: length)
        // An opening already playing is skipped from here: the pass took the episode for one without any.
        if part.kind == .intro, position < part.end { skipPass = EpisodeSkipPass() }
    }

    /// Whether this video keeps skip times: one from a source, not a live channel or a lone address.
    var canSkip: Bool { skipScope != nil }
    var skipEpisode: String? { historyContext.map(SkippedPart.episode(of:)) }
    var skipFile: String? { historyContext.map { SkippedPart.file(of: $0) } }
    var skipPosition: Double { position }
    var skipDuration: Double { duration }

    /// The intro ends, or the outro starts, where the picture is now (#808): Apple TV has no keyboard for a time.
    /// A place the rules refuse (an intro past five minutes, say) changes nothing.
    func markSkip(intro: Bool) {
        guard let settings = skipSettings.marking(intro: intro, at: currentSeconds, duration: duration) else { return }
        applySkipSettings(settings)
    }

    private func restartSkipPass() {
        skipPass = EpisodeSkipPass()
        skipOfferWindow.reset()
        skippedSource.removeAll()
        skipOffer = nil
    }

    /// Both samplers drive the same pass. AetherEngine and mpv have their own clock and seek directly (#8275).
    private func updateSkipping(time: Double, duration length: Double, playing: Bool) {
        guard skipScope != nil, !editingSkip, !seekingSegment, pendingResume == nil, !restoringPosition else { return }
        loadRemoteSkipsIfNeeded(duration: length)
        findRepeatedParts(time: time, duration: length)
        updateSourceSkip(time: time, duration: length)
        updateSkipNotice(time: time, duration: length)
        var pass = skipPass
        var skipped = skippedSource
        guard let (target, saved) = pass.target(time: time, duration: length, playing: playing, settings: effectiveSkipSettings,
                                              episode: skipEpisode, source: sourceSkips, skippedSource: &skipped) else {
            skipPass = pass
            return
        }
        let destination = CMTime(seconds: target, preferredTimescale: 600)
        if saved != nil, mpv == nil,
           item?.seekableTimeRanges.contains(where: { CMTimeRangeContainsTime($0.timeRangeValue, time: destination) }) != true { return }
        skipPass = pass
        skippedSource = skipped
        if let skipOffer, skipped.contains(skipOffer) { self.skipOffer = nil }
        Diagnostics.shared.record(.info, "player", "skip segment from=\(Int(time)) to=\(Int(target))")
        guard let saved else { return jump(to: target) }
        // The intro skipped says so, with Undo, rather than jump without a word; the outro had its countdown.
        if time < effectiveSkipSettings.introEnd, saved == effectiveSkipSettings.introEnd { showIntroSkipped(from: time) } else { skipNotice = nil }
        if let mpv { return mpv.seek(to: target) }
        seekingSegment = true
        let activeGeneration = generation
        player.seek(to: destination, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                self.seekingSegment = false
            }
        }
    }

    var error: String? { didSet { if error != nil { countPlay(.failed); releaseSound() } } }
    /// Technical details behind the latest failure (host, HTTP status, domain/code chain) for Show details (#2560).
    private(set) var errorDetails: String?
    /// This play on its way to the first frame, counted for the play success rate (`PlayAttempt`).
    private var attempt: PlayAttempt?
    /// A retry rung is trying to save this play (a short constant such as "line"): if the picture then starts, the
    /// play counts as recovered by it.
    func retrying(via rung: String) { attempt?.retrying(rung) }
    private func countPlay(_ outcome: PlayAttempt.Outcome) {
        attempt?.resolve(outcome, playing: (player.currentItem?.asset as? AVURLAsset)?.url)
    }
    var loading = true
    var looping = false { didSet { if looping { discardUpcoming() } } }
    var buffering = false
    /// Whether the picture has started moving: the waiting screen stays until then, so no black frame shows between.
    private(set) var showsPicture = false
    @ObservationIgnored private var pictureReadiness = PictureReadiness()
    /// Whether `checkSegmentedPicture` is still watching a playlist that has shown no video frames yet.
    @ObservationIgnored private var checkingSegmentsActive = false
    /// Whether `repackageSegments` is currently opening `HLSRemux`.
    @ObservationIgnored private var repackagingSegments = false
    /// The item playing now was repackaged because its picture didn't show (`repackage`, `repackageSegments`), and
    /// `watchRepackagedPicture` follows whether it shows now.
    @ObservationIgnored private var repackagedForPicture = false
    /// Playlists found to carry HEVC in MPEG-TS ahead of the picture (`checkPictureAhead`) that couldn't be repackaged:
    /// they open as they are again, and `checkSegmentedPicture` watches their frames as before.
    @ObservationIgnored private var aheadNotRepackaged: Set<URL> = []
    @ObservationIgnored private var pictureWatch: Task<Void, Never>?
    @ObservationIgnored private var pictureWatchItem: ObjectIdentifier?
    /// Called by the player layer / controller when `isReadyForDisplay` changes, so the waiting backdrop drops on the
    /// exact frame the video appears (#2636, #1629, #1956) instead of lagging behind it.
    func setDisplayReady(_ ready: Bool) {
        pictureReadiness.displayChanged(ready)
        if ready { revealPictureIfReady() }
    }
    /// `drawing`: frames of this item are known to be drawn.
    private func revealPictureIfReady(drawing: Bool = false) {
        guard let item, player.currentItem === item else { return }
        func reveals(drawing: Bool) -> Bool {
            pictureReadiness.shouldReveal(itemReady: item.status == .readyToPlay,
                                          pendingResume: pendingResume != nil || restoringPosition,
                                          checkingPicture: checkingPicture,
                                          repackagingSegments: repackagingSegments,
                                          hasVideoFrameRate: drawing)
        }
        guard reveals(drawing: drawing) else {
            // Only the frames are missing: they are counted away from the main thread (`DrawnFrames`), then asked again.
            guard !drawing, countingFrames != ObjectIdentifier(item), reveals(drawing: true) else { return }
            countingFrames = ObjectIdentifier(item)
            Task { [weak self] in
                let rate = await DrawnFrames.rate(item)
                guard let self else { return }
                if countingFrames == ObjectIdentifier(item) { countingFrames = nil }
                if rate > 0, self.item === item { revealPictureIfReady(drawing: true) }
            }
            return
        }
        noteLivePlay(.picture)
        showPicture(delay: 0, frame: true)
    }
    /// `frame`: a frame of the picture is ready; false when the player shows while only its sound plays.
    private func showPicture(delay: TimeInterval, frame: Bool = false) {
        guard !showsPicture else { return }
        showsPicture = true
        if !frame { confirmRadioIfPlaying() }
        noticeDriveCopy()
        releaseSound()
        countPlay(.started)
        // How long the viewer waited, and from where it plays: a slow resume shows up in a report (#1455). Whether a frame
        // was there tells a picture from sound over a black screen (#2737).
        let seconds = player.currentTime().seconds
        let waited = max(0, Date().timeIntervalSince(openedAt) - delay)
        Diagnostics.shared.record(.info, "player", "picture after=\(String(format: "%.2f", waited))s at=\(seconds.isFinite ? Int(seconds) : -1)s frame=\(frame)")
    }
    /// The sound is held back while a playlist plays with no picture yet (#3582): one whose picture this device can't
    /// draw plays its sound alone for the seconds `checkSegmentedPicture` takes to tell, and it was heard over the
    /// waiting screen before the repackaged video came. The player is muted for that while, and `muted` keeps
    /// showing the viewer's own choice; the sound comes back with the picture, an error, or the viewer's unmute.
    @ObservationIgnored private var soundHeld = false
    /// The item whose stream lists a picture, or may list one (`HLSPicture.listed` couldn't tell):
    /// only its sound is held. Radio — a stream known to list none — never is.
    @ObservationIgnored private var listsPicture: ObjectIdentifier?
    /// Whether the item playing now lists a picture, in its tracks or in its stream.
    private var itemListsPicture: Bool {
        guard let item = player.currentItem else { return false }
        return listsPicture == ObjectIdentifier(item) || item.tracks.contains { $0.assetTrack?.mediaType == .video }
    }
    /// Missing track metadata alone is not evidence of a radio stream.
    @ObservationIgnored private var radioConfirmed = false
    private func confirmRadioIfPlaying() {
        guard radioConfirmed, let item, player.currentItem === item, !itemListsPicture,
              item.tracks.contains(where: { $0.isEnabled && $0.assetTrack?.mediaType == .audio }) else { return }
        noteLivePlay(.picture)
    }
    private func holdSound() {
        guard !soundHeld, !showsPicture, !player.isMuted else { return }
        soundHeld = true
        player.isMuted = true
        Diagnostics.shared.record(.info, "player", "sound held until the picture shows")
    }
    private func releaseSound() {
        guard soundHeld else { return }
        soundHeld = false
        // A hold starts only on a player that is not muted (`holdSound`), so un-muting returns it to how it was. A
        // video that starts muted (#6137) takes no hold; turning Start Muted into the release would mute a viewer who
        // had un-muted it, at the next wait.
        player.isMuted = false
        Diagnostics.shared.record(.info, "player", "sound back muted=\(player.isMuted)")
    }
    /// Reveals an audio-only stream once checks confirm there is no video picture waiting to be repackaged.
    private func revealAudioIfPlaying() {
        guard !showsPicture, player.timeControlStatus == .playing, let item, player.currentItem === item,
              pictureReadiness.shouldRevealWithoutFrame(itemReady: item.status == .readyToPlay,
                                                        playing: true,
                                                        pendingResume: pendingResume != nil || restoringPosition,
                                                        checkingPicture: checkingPicture,
                                                        checkingSegments: checkingSegmentsActive,
                                                        repackagingSegments: repackagingSegments) else { return }
        showPicture(delay: 0)
    }
    /// When this episode (or line) began to open: the waiting screen counts from here until the first frame.
    private(set) var openedAt = Date()
    /// The SF Symbol that names the latest failure for the error screen.
    private(set) var errorSymbol = "play.slash.fill"
    /// Bullet comments for the media, when its source has them.
    // Keep the settings panel in step with every source track update, including live chat's bounded buffer.
    private var sourceDanmaku: [Danmaku] = [] {
        didSet { catalogDanmaku.updateSourceCommentCount(sourceDanmaku.count) }
    }
    private var usesCatalogDanmaku: Bool { sourceDanmaku.isEmpty || catalogDanmaku.overridesSourceComments }
    @ObservationIgnored private var joinedDanmaku: (key: String, comments: [Danmaku]) = ("", [])
    var danmaku: [Danmaku] {
        let viewers = viewerDanmaku.rendered
        guard !viewers.isEmpty else { return ownDanmaku }
        let own = ownDanmaku, key = "\(danmakuRevision)|\(own.count)"
        if joinedDanmaku.key != key { joinedDanmaku = (key, ViewerDanmaku.merge(own, viewers)) }
        return joinedDanmaku.comments
    }
    private var ownDanmaku: [Danmaku] {
        if usesCatalogDanmaku { return catalogDanmaku.renderedComments }
        return catalogDanmaku.sourceCommentsCleared ? [] : sourceDanmaku
    }
    /// The Bilibili video whose comments are on screen, or would be: the part the Bilibili source plays, else the page
    /// they were found on.
    private var bilibiliDanmaku: BilibiliDanmakuTarget? {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "qaBilibiliSender") != nil { return .part(aid: 1, cid: 1) }
        #endif
        if let bilibiliPart, !catalogDanmaku.overridesSourceComments { return .part(aid: bilibiliPart.aid, cid: bilibiliPart.cid) }
        guard usesCatalogDanmaku, !catalogDanmaku.comments.isEmpty, let page = catalogDanmaku.page else { return nil }
        return BilibiliDanmakuTarget(page: page, offset: catalogDanmaku.offset)
    }
    var danmakuOpacity: Double { catalogDanmaku.opacity }
    var danmakuRevision: String {
        let own = usesCatalogDanmaku ? catalogDanmaku.renderedRevision : catalogDanmaku.sourceRevision.uuidString
        // First: Apple TV reads the track from what is before the colon.
        return viewerDanmaku.rendered.isEmpty ? own : own + ":\(viewerDanmaku.revision)"
    }
    var onPlaybackEnded: (() -> Void)?
    /// The next `stop()` leaves the finished video's last frame up, for an episode about to start in the same floating
    /// window (`EpisodeHandover`).
    @ObservationIgnored var keepsLastFrame = false
    /// Plays another line of the same episode when this file can't play here (an MKV original);
    /// returns that line's name, or nil when there is none.
    var onUnplayableFile: (() -> String?)?
    /// Automatically switches to another safe line of the same catalog episode when playback fails (#2560);
    /// returns that line's name, or nil when none remain.
    var onFallbackLine: (() -> String?)?
    /// The episode after this one, resolved for the queue; nil when there is none.
    var upcomingEpisode: (@MainActor () async -> Channel?)?
    /// Whether playback runs on into the next episode (auto-play can be switched off meanwhile).
    var playsOn: @MainActor () -> Bool = { false }
    /// The queued episode started playing by itself: it is now the episode on screen.
    var onAdvance: (@MainActor (Channel) -> Void)?
    /// The next episode, prepared near the end of this one and queued behind it, so playback runs
    /// straight on instead of stopping to load it.
    private struct Upcoming {
        let channel: Channel
        let item: AVPlayerItem
        let prepared: Prepared
        /// The stream the item plays: `prepared`'s, or the one of the remembered quality (`quality`).
        let url: URL
        let quality: Int?
    }
    private var upcoming: Upcoming?
    private var upcomingTask: Task<Void, Never>?
    private var upcomingObservation: NSKeyValueObservation?
    /// Whether this episode has already tried to queue the next one (once each, even when that failed).
    private var upcomingAttempted = false
    /// The queued episode was moved past its intro before it played: it says so once it does.
    private var upcomingSkippedIntro = false
    /// The queue moves past this episode because the next one was asked for, not because it ended.
    private var skipsToUpcoming = false
    /// The episode the queue moved on to, which `start` then finds already playing.
    private var advanced: Channel?
    /// The item of the episode on screen; during a move the queue's current item is already the next one.
    private var item: AVPlayerItem?
    private var queueObservation: NSKeyValueObservation?
    /// How long before an episode's end (or its skipped outro) the next one starts loading.
    static let upcomingLead: Double = 30
    /// Why the player is switching lines, shown while the other line loads.
    private var switchNotice: String?
    /// Qualities the stream can switch between (Bilibili), and the one chosen; nil is automatic.
    private(set) var qualities: [StreamQuality] = []
    /// The quality label the viewer last picked in the player (#3274), remembered across playbacks so a
    /// resume from Continue Watching — and any new playback — starts at the same label when the stream
    /// offers it. Matched by label, not id: ids are source-specific, labels are heights ("1080P", "4K").
    /// Picking Auto clears it. A label that matches nothing is simply not applied.
    private enum PreferredQuality {
        static let key = "preferredQualityLabel"
        static var label: String? {
            get { UserDefaults.standard.string(forKey: key) }
            set { UserDefaults.standard.set(newValue, forKey: key) }
        }
    }
    /// A live channel's lines (#679), the one playing, and those tried since the channel or the line was chosen. Empty
    /// for a channel of one address.
    private(set) var lines: [Channel] = []
    private(set) var line = 0
    private var triedLines: Set<Int> = []
    /// Lines given up on only for loading too slowly (`LineWait`): once every other line has failed, one gets another turn.
    private var slowLines: Set<Int> = []
    /// When the line playing became ready. Until then it is watched once a second (`LineWait`): one nothing comes from
    /// gives way to the next after 15 s, as one that fails does at once (a dead IPTV address can keep AVPlayer waiting a
    /// minute before it says so); one whose video comes in as fast as it plays keeps its turn, for up to a minute.
    private var lineReadyAt: ContinuousClock.Instant?
    private var lineWatch: Task<Void, Never>?
    /// The sound tracks of a file that groups none of them (`UngroupedAudio`), for the player's Audio choice, and the
    /// one playing. Empty when AVFoundation offers the choice itself, or there is none.
    private(set) var audioChoices: [UngroupedAudio.Choice] = []
    private(set) var audioChoice: CMPersistentTrackID?
    /// Those of the tracks that nothing here decodes (TrueHD in an MP4, `PlayableSound`): never the one kept playing.
    @ObservationIgnored private var ungroupedUnplayable: Set<CMPersistentTrackID> = []
    /// A live stream: played at the live edge, without scrubbing.
    private(set) var isLive = false
    /// The ready item has a positive, finite duration for the seek controls.
    private(set) var hasTimeline = false
    /// Live, with no end to seek to. A live playlist can also list plain files and finished recordings: AVPlayer gives
    /// those a length, which a broadcast never has, so they get the seek bar, skips and speeds of any video (#8898).
    /// mpv reports a length for some broadcasts, so its word isn't taken.
    var isBroadcast: Bool { isLive && (mpv != nil || !hasTimeline) }
    /// The programme's scheduled duration, shown as progress while its media duration is unavailable.
    private(set) var replayProgressDuration: Double?
    private(set) var canSeekReplay = false
    @ObservationIgnored private var replayCanReopen = false
    @ObservationIgnored private var replayOffset = 0.0
    @ObservationIgnored private var replaySeek: Task<Void, Never>?
    private var replaySeekTarget: Double?
    @ObservationIgnored private var replaySeekID: UUID?
    @ObservationIgnored private var replayReopenPaused = false
    @ObservationIgnored private var replayTimeOrigin: Double?
    @ObservationIgnored private var timelineObservation: NSKeyValueObservation?

    var replayElapsed: Double {
        if let replaySeekTarget { return replaySeekTarget }
        guard let origin = replayTimeOrigin, let seconds = item?.currentTime().seconds, seconds.isFinite else { return replayOffset }
        return replayOffset + max(0, seconds - origin)
    }

    func seekReplay(to seconds: Double) {
        guard canSeekReplay, let duration = replayProgressDuration, let channel = playing,
              let item, player.currentItem === item, seconds.isFinite else { return }
        let target = min(max(0, seconds), max(0, duration - 0.1))
        let active = generation
        replaySeek?.cancel()
        let requestID = UUID()
        replaySeekID = requestID
        replaySeekTarget = target
        replaySeek = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.replaySeekID == requestID { self.replaySeekTarget = nil; self.replaySeekID = nil }
            }
            // Reopenable catch-up URLs address the entire programme; a short sliding HLS seekable range does not.
            if !self.replayCanReopen, let origin = self.replayTimeOrigin {
                let seconds = origin + target - self.replayOffset
                let ranges = item.seekableTimeRanges.lazy.map(\.timeRangeValue)
                let position = ranges.compactMap { range -> Double? in
                    let start = range.start.seconds, end = range.end.seconds
                    guard start.isFinite, end.isFinite, end > start else { return nil }
                    if seconds >= start, seconds < end { return seconds }
                    guard !self.replayCanReopen else { return nil }
                    return min(max(start, seconds), max(start, end - 0.1))
                }.min { abs($0 - seconds) < abs($1 - seconds) }
                if let position, await self.player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                                                       toleranceBefore: .zero, toleranceAfter: .zero) { return }
            }
            guard self.generation == active, self.player.currentItem === item, self.timelineObservation != nil, !Task.isCancelled else { return }
            let offset = min(target.rounded(.down), max(0, duration.rounded(.up) - 1))
            // The same URL must also be reopened when returning to the beginning of the original interval.
            guard let reopened = ProgramCatchup.seek(channel, to: offset) else { return }
            let paused = self.player.timeControlStatus == .paused
            self.detachItem(); self.observation = nil; self.timeObservation = nil
            self.player.pause(); self.player.removeAllItems(); self.item = nil
            // Close the old upstream before opening the next interval. In particular, a 4K TS adapter
            // keeps reading even after its player item is detached, until its remux session is stopped.
            self.stopRescue(); self.rescueAttempt = PlaybackRescue.Attempt()
            if let previous = self.automatic { Remux.stop(previous); CloudStreams.stop(previous) }
            self.automatic = nil
            let previousProxy = self.proxy
            self.proxy = nil; self.proxyOrigin = nil; self.canRetryDirectHLS = false
            self.replayReopenPaused = paused
            self.recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            self.replayOffset = offset
            self.loading = true; self.showsPicture = false; self.pictureReadiness.reset(); self.openedAt = .now
            self.lineReadyAt = nil; self.repackagedForPicture = false
            if let previousProxy { await previousProxy.stop() }
            guard self.generation == active, self.replaySeekID == requestID, !Task.isCancelled else { return }
            let prepared: Prepared
            do {
                prepared = try await self.prepare(reopened)
            } catch {
                guard self.generation == active, self.replaySeekID == requestID, !Task.isCancelled else { return }
                Diagnostics.shared.failure("player", "replay seek preparation", error)
                self.loading = false
                self.error = error.localizedDescription
                return
            }
            guard self.generation == active, self.replaySeekID == requestID, !Task.isCancelled else {
                return Self.stopAdapter(prepared)
            }
            if prepared.matroska {
                Self.stopAdapter(prepared)
                self.loading = false
                self.error = L10n.text("Playback was interrupted.")
                return
            }
            self.rangeRetried = false; self.rung = nil; self.rungTried = false; self.rescues = 0; self.pictureLookedAt = false; self.detailRefresh.reset()
            self.loopbackRecovered = nil; self.dropRecovery = PlaybackDropRecovery(); self.reopenedAfterDrop = false
            self.adoptHLSAdapter(prepared, channel: reopened, generation: active)
            self.playing = reopened; self.automatic = prepared.url
            self.externalSubtitles.playing(prepared.url)
            self.configure(reopened, url: prepared.url, generation: active)
        }
    }
    /// Mirrors the player, for play, mute and volume controls drawn outside AVKit's controls.
    private(set) var paused = false
    private(set) var muted = false
    private(set) var volume: Float = 1
    @ObservationIgnored private var volumeSave: Task<Void, Never>?
    private(set) var quality: Int?
    private var playing: Channel?
    /// What plays now, its live room or plugin address already resolved: what a TV is sent (#749).
    var castChannel: Channel? { playing }
    /// Whether the video comes through a server a plugin runs in this app, directly or behind the app's own reader.
    func playsThroughPlugin() async -> Bool {
        for url in [playing?.url, proxyOrigin].compactMap(\.self) {
            if LoopbackPlaylist.isLoopback(url) { return true }
            if let source = await CloudStreams.source(for: url), LoopbackPlaylist.isLoopback(source.url) { return true }
        }
        return false
    }
    /// The episode plays from a download on this device, which no server or connection holds up.
    private var savedDownload = false
    private var automatic: URL?
    #if os(iOS)
    /// What `attach` opened last, to open again from `CastRelay` once AirPlay is chosen (`followAirPlay`).
    @ObservationIgnored private var attached: (channel: Channel, url: URL, generation: UUID)?
    /// The relay's address for that stream, which the next `attach` of it fetches from; and the stream it serves now.
    @ObservationIgnored private var relayAddress: (url: URL, address: URL)?
    @ObservationIgnored private var relayedForAirPlay: URL?
    @ObservationIgnored private var airPlayRelay: Task<Void, Never>?
    @ObservationIgnored private var airPlayRestore: Task<Void, Never>?
    @ObservationIgnored private var airPlayRestoreID: UUID?
    @ObservationIgnored private var wasOnAirPlay = false
    @ObservationIgnored private var restoreAfterAirPlay = false
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    @ObservationIgnored private var loggedRoute: String?
    #elseif os(tvOS)
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    /// The address last looked at once the sound went to an AirPlay speaker, and its repackaging under way
    /// (`followAirPlaySpeaker`).
    @ObservationIgnored private var airPlayLooked: URL?
    @ObservationIgnored private var airPlaySpeaker: Task<Void, Never>?
    #endif
    /// The drive plays its transcoded copy, which has none of the file's subtitles (#1343).
    var playsDriveCopy: Bool { driveCopy != nil }
    /// That copy, with why the drive didn't hand over the file. Through the HLS adapter (the Mac, or mpv and
    /// AetherEngine reading it, #7119) the episode plays the adapter's address, and the copy is the one it reads.
    var driveCopy: CloudStreams.DriveCopy? { automatic.flatMap(CloudStreams.driveCopy) ?? proxyOrigin.flatMap(CloudStreams.driveCopy) }
    /// A line said once at the top of the picture for a few seconds (`DriveCopyNotice`): what
    /// the drive gave instead of the file, or why a picked engine can't take this video.
    private(set) var playerNotice: String?
    @ObservationIgnored private var driveCopyNoticed: URL?
    private func showNotice(_ notice: String) {
        playerNotice = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.playerNotice == notice { self?.playerNotice = nil }
        }
    }
    private func noticeDriveCopy() {
        guard let url = automatic, url != driveCopyNoticed, let copy = driveCopy else { return }
        driveCopyNoticed = url
        Diagnostics.shared.record(.info, "player", "drive copy refused=\(copy.refused) reason=\(copy.reason != nil)")
        showNotice(copy.notice)
    }
    /// The live room playing (at the quality chosen), when it opens again with a fresh address (`LiveReopen`), and
    /// when its stream last became ready.
    private var liveRoom: Channel?
    private var liveReopen = LiveReopen()
    private var liveReadyAt: ContinuousClock.Instant?
    private var liveRetrying = false
    /// The episode was already asked for again after its server ignored AVPlayer's byte range.
    private var rangeRetried = false
    /// How often a link AVPlayer refused to open was looked at again (`retryUnopened`).
    private var rescues = 0
    /// The episode's link was read for a VP9 picture to convert (`retryConvertingPicture`).
    private var pictureLookedAt = false
    /// An episode resolved again by its source, for a fresh link when the one playing expires; set for catalog episodes.
    var renewLink: (@MainActor (Channel) async -> Channel?)?
    /// The episode resolved again from a detail list read afresh, for a plugin source whose cached link bound to a
    /// share token the plugin has since replaced (`PlaybackDetailRefresh`); set for plugin sources (types 3 and 4).
    var detailLinkRefresh: (@MainActor (Channel) async -> Channel?)?
    /// Starts the episode's plugin afresh, for one whose own local playback server stays dead (`recoverLoopback`).
    var restartPlugin: (@MainActor (Channel) async -> Bool)?
    /// When a plugin was last started afresh for its dead local server. Kept across lines: every line of such a source
    /// names the same server.
    private var pluginRestarted: ContinuousClock.Instant?
    /// Fresh links for the episodes playing and queued (`LinkRenewal`), by address.
    private var linkRenewals: [URL: LinkRenewal] = [:]
    /// Whether the episode's link was read by this device after AVPlayer gave up on it, and how (`rescueLink`).
    private var rescueAttempt = PlaybackRescue.Attempt()
    /// When the loopback server behind the episode last listened again (`recoverLoopback`).
    private var loopbackRecovered: ContinuousClock.Instant?
    /// How often the episode opened again after its connection dropped (`resumeAfterDrop`), and whether it did yet.
    private var dropRecovery = PlaybackDropRecovery()
    private var reopenedAfterDrop = false
    /// When the episode last asked its source for a fresh link after the server refused the one playing (`renewRefusedLink`).
    private var refusalRenewedAt: ContinuousClock.Instant?
    /// Whether this playback already read its title's detail list again after a plugin link it held couldn't be opened.
    private var detailRefresh = PlaybackDetailRefresh()
    /// How long a drive file has waited with no bytes coming (`reopenIfSilent`, #2109).
    @ObservationIgnored private var silentStall = SilentStall()
    /// How long the player has waited for a drive's original lately (`playCopyIfSlow`, #10035).
    @ObservationIgnored private var slowOriginal = SlowOriginal()
    /// How long the player has waited at one position while the video kept coming in (`leaveIfStuck`, #4716).
    @ObservationIgnored private var stuckPlayback = StuckPlayback()
    /// Remembers whether playback was already paused when a reconnect started, so it stays paused (#1641).
    private var recoveryPause = PlaybackRecoveryPause()
    /// Whether AVPlayer shows the picture of the file it just opened is being checked; the saved position waits.
    private var checkingPicture = false
    /// The item whose HLS stream is being watched for sound without a picture (`checkSegmentedPicture`).
    private var checkingSegments: ObjectIdentifier?
    /// A live stream is being moved to its live edge (`catchUpLive`).
    private var catchingUpLive = false
    /// A live room's chat, whose comments join `danmaku` as they are sent.
    private var chat: (any LiveChat)?
    /// Download state while connecting or buffering, sampled once a second from AVFoundation's logs.
    struct Transfer {
        var received: Int64 = 0
        /// Over the last few seconds; nil until two samples exist.
        var bytesPerSecond: Double?
        /// What the playing variant needs to play without stalling.
        var required: Double?
        /// The bytes come off this device's disk (a download, a local file), not the network (#10704).
        var local = false
        var host: String?
        /// The latest failure while loading media: an HTTP status, or a network error description.
        var failure: String?
        var httpStatus: Int?
        /// Before the first frame, seconds of video in ahead of the play position (`OpeningStart`): AVPlayer counts
        /// a segment's bytes only once all of it is in, so a slow first segment shows here first.
        var loaded: TimeInterval = 0
    }
    private(set) var transfer = Transfer()
    /// The recent bitrate samples behind `transfer.required` (`RequiredRate`, #10912).
    @ObservationIgnored private var requiredRate = RequiredRate()
    /// The playing item's access and error logs for the once-a-second sample, read off the main thread (#6517).
    @ObservationIgnored private let itemLogs = ItemLogReader()
    /// The item whose drawn frames `revealPictureIfReady` is asking for.
    @ObservationIgnored private var countingFrames: ObjectIdentifier?
    /// How fast the opening video comes in, and whether this item was asked for the short buffer it then starts on.
    @ObservationIgnored private var openingStart = OpeningStart()
    @ObservationIgnored private var openingBuffer = false
    /// What the player did for this episode so far, newest last: the wait's small print.
    private(set) var steps: [String] = []
    /// Adds a step to the wait's small print; once the picture shows there is no wait to tell about.
    /// The step while a file AVPlayer can't open (MKV and the like) is read: mpv may play it as it is, and only for
    /// AVPlayer is it repackaged (`attach`).
    private static var openingNote: String {
        L10n.text(MPVPlayback.enabled ? "Reading the video" : "Repackaging the video for this device")
    }

    private func note(_ step: String) {
        guard loading || !showsPicture, steps.last != step else { return }
        steps.append(step)
        if steps.count > 4 { steps.removeFirst() }
        noteKind = nil
    }
    /// A step that counts up: each count replaces the last one of the same `kind`.
    private func note(_ step: String, replacing kind: String) {
        guard loading || !showsPicture else { return }
        if noteKind == kind, !steps.isEmpty { steps[steps.count - 1] = step; return }
        note(step)
        noteKind = kind
    }
    private var noteKind: String?
    private var sampler: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var timeObservation: NSKeyValueObservation?
    private var muteObservation: NSKeyValueObservation?
    private var volumeObservation: NSKeyValueObservation?

    func togglePlayback() {
        cancelSleepFade()
        if let mpv {
            // Resuming an engine re-activates the audio session as AVPlayer's path does (#7396):
            // after a pause or a stall the session can be inactive, and AirPods then play silence.
            if mpv.paused { reactivateAudioSession() }
            mpv.toggle()
            paused = mpv.paused
            #if os(macOS)
            displayAwake.hold(!paused)
            #endif
            return
        }
        if player.timeControlStatus == .paused {
            if let item = player.currentItem, item.duration.seconds.isFinite,
               player.currentTime().seconds >= item.duration.seconds - 0.1 {
                // Stopped at the end by the Sleep Timer with the next episode queued: Play goes on to it.
                if upcoming != nil, player.items().count > 1 { player.advanceToNextItem() } else { player.seek(to: .zero) }
            }
            replayReopenPaused = false
            recoveryPause.clear()
            reactivateAudioSession()
            player.play()
        } else { player.pause() }
        // The button follows the tap at once; the player's status (observed below) confirms it a moment later.
        paused = player.rate == 0
    }

    /// The audio session as playback needs it, re-activated on every resume: a muted preview may have
    /// left it mixing (`MutedPreviewAudio`) while this player was paused, and an interruption or a
    /// stall can leave it inactive, which AirPods answer with silence (#7396).
    private func reactivateAudioSession() {
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        // Respect Silent Switch (#7707) picks the category; off, this is playback in movie mode as before.
        let choice = SilentSwitch.session(movie: true)
        if session.category != choice.avCategory || session.mode != choice.avMode {
            try? choice.apply()
        }
        do { try session.setActive(true) }
        catch {
            // After a long pause the system can refuse the activation — '!act', or '!pla' when another app
            // holds the session — and the player then goes on without sound (#11405), quitting and reopening
            // the video being the only way back. Deactivating, putting the category back and trying once more
            // recovers the session; the swallowed failure used to leave no trace, and the start line below
            // still reported a start that never happened.
            Diagnostics.shared.failure("player", "audio reactivation", error)
            do {
                try? session.setActive(false, options: [])
                try choice.apply()
                try session.setActive(true)
            } catch {
                Diagnostics.shared.failure("player", "audio reactivation retry", error)
            }
        }
        // Reports of video far louder than music on iPad + wired EarPods (#5314, #5768): record what
        // the system actually applied, for logs the viewer sends from Settings.
        Diagnostics.shared.record(.info, "player",
            "audio start category=\(session.category.rawValue) mode=\(session.mode.rawValue) output=\(session.outputVolume) player=\(player.volume) route=\(Self.audioRoute())")
        #endif
    }

    #if os(macOS)
    /// Feedback for the desktop window's relative seeks, including skips sent by system transport commands.
    /// Kept out of observable state: only the window's small HUD needs to redraw.
    @ObservationIgnored var onRelativeSeek: ((Double, Double, Double) -> Void)?
    #endif

    func skip(_ seconds: Double) {
        if let mpv {
            #if os(macOS)
            let start = mpv.position
            #endif
            mpv.skip(by: seconds)
            #if os(macOS)
            if hasTimeline && !isBroadcast && mpv.position != start {
                onRelativeSeek?(start, mpv.position, mpv.duration)
            }
            #endif
            return
        }
        if canSeekReplay {
            seekReplay(to: replayElapsed + seconds)
            return
        }
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let ranges = item.seekableTimeRanges.map(\.timeRangeValue)
        guard let range = ranges.first(where: { CMTimeRangeContainsTime($0, time: player.currentTime()) }) ?? ranges.last else { return }
        let target = min(max(current + seconds, range.start.seconds), range.end.seconds)
        guard target.isFinite else { return }
        #if os(macOS)
        if hasTimeline && !isBroadcast {
            onRelativeSeek?(current, target, item.duration.seconds)
        }
        #endif
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    /// Shows a live room's chat as danmaku: each comment enters as it arrives.
    private func listen(_ chat: any LiveChat, generation active: UUID) {
        guard generation == active, !Task.isCancelled else { return }
        self.chat = chat
        chat.start { text, color, position in
            Task { @MainActor [weak self] in
                guard let self, self.generation == active else { return }
                let now = self.player.currentTime().seconds
                let time = max(now.isFinite ? now + 0.2 : 0, self.sourceDanmaku.last?.time ?? 0)
                self.sourceDanmaku.append(Danmaku(time: time, position: position, color: color, text: text))
                // Keep the recent chat; dropping the oldest restarts the overlay's layout once.
                if self.sourceDanmaku.count > 4000 { self.sourceDanmaku.removeFirst(1000) }
            }
        }
    }

    /// Plays the sound track `id` of a file whose tracks AVFoundation offers no choice between (`audioChoices`).
    func chooseAudio(_ id: CMPersistentTrackID) {
        guard let item else { return }
        UngroupedAudio.play(id, in: item)
        audioChoice = UngroupedAudio.playing(item)
        if let id = audioChoice, let choice = audioChoices.first(where: { $0.id == id }) {
            AudioChoice.remember(choice, for: subtitleScope, source: trackSource)
        }
    }

    /// Plays the stream at `quality` (nil: automatic) from where it is now.
    func choose(quality: Int?) {
        guard let channel = playing, quality != self.quality,
              let url = quality.flatMap({ id in qualities.first { $0.id == id }?.url }) ?? automatic else { return }
        // Remember the pick (#3274): its label, or clear the preference when Auto is picked.
        if let quality, let label = qualities.first(where: { $0.id == quality })?.label {
            PreferredQuality.label = label
        } else if quality == nil {
            PreferredQuality.label = nil
        }
        if LiveCatalog.isRoom(url) {
            // A live quality is another stream address, fetched now; live has no position to keep.
            let active = generation
            Task {
                guard let resolved = try? await LiveCatalog.resolve(Channel(name: channel.name, group: channel.group, url: url, logo: channel.logo)),
                      self.generation == active else { return }
                self.detachItem()
                self.quality = resolved.current ?? quality
                self.liveRoom = Channel(name: channel.name, group: channel.group, url: url, logo: channel.logo)
                self.configure(resolved.channel, url: resolved.channel.url, generation: active)
            }
            return
        }
        let time = player.currentTime(), paused = player.rate == 0
        detachItem()
        self.quality = quality
        // The same channel, with what it plays: as a bare address it had no episode to ask the source about, so a link that
        // ran out (Bilibili's after two hours) stopped the video instead of being renewed (#11848).
        configure(channel, url: url, generation: generation)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        if paused { player.pause() }
    }

    /// Start at the quality the viewer last picked (#3274), when this stream offers that label.
    /// Safe to call right after `qualities` is populated: `choose` detaches and reconfigures but
    /// leaves `pendingResume` alone, so the resume seek still lands when the new item is ready.
    private func applyRememberedQuality() {
        guard quality == nil, let label = PreferredQuality.label,
              let match = qualities.first(where: { $0.label == label }) else { return }
        choose(quality: match.id)
    }

    /// Stops listening to the current item, before another replaces it in the same playback.
    private func detachItem() {
        releaseSound()
        cancelSleepFade()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil; failureObserver = nil
        tracksObservation = nil; observedAudioTracks = []
        clearTimeline()
        checkingSegmentsActive = false; repackagingSegments = false
        sampler?.cancel(); sampler = nil
    }

    /// A live room that stopped asks its platform for a fresh address and plays on, instead of waiting for the viewer
    /// to try again: one that played a while each time (Huya refuses an address about two minutes in, #488), one
    /// that hasn't once for a playlist that contradicted itself (`LiveReopen`).
    private func retryLive(after failure: Error?) -> Bool {
        if liveRetrying { return true } // The failed item's other report of the same failure.
        let played = liveReadyAt.map { ContinuousClock.now - $0 }
        guard let room = liveRoom, liveReopen.shouldReopen(after: failure, playedFor: played) else { return false }
        liveRetrying = true; loading = true; retrying(via: "live")
        if failure.map({ ($0 as NSError).domain == "CoreMediaErrorDomain" && ($0 as NSError).code == -12312 }) == true {
            LiveRepair.noteContradiction((player.currentItem?.asset as? AVURLAsset)?.url)
        }
        detachItem(); observation = nil
        let active = generation
        Diagnostics.shared.record(.warning, "player", "live retry room=\(room.url.absoluteString) played=\(played.map { "\(Int($0.components.seconds))s" } ?? "-")")
        note(L10n.text("The connection dropped. Reconnecting"))
        Task {
            do {
                let resolved = try await LiveCatalog.resolve(room)
                guard self.generation == active else { return }
                self.liveRetrying = false
                self.configure(resolved.channel, url: resolved.channel.url, generation: active)
            } catch {
                guard self.generation == active else { return }
                self.liveRetrying = false
                self.error = error.localizedDescription; self.loading = false
            }
        }
        return true
    }

    /// The viewer asked for a fresh live address themselves (#3268): the same path a dropped room takes
    /// (`retryLive`), but on demand and without waiting for a failure to report itself. False when nothing
    /// live is playing to refresh, or one is already being fetched.
    @discardableResult
    func refreshLive() -> Bool {
        guard !liveRetrying, let room = liveRoom else { return false }
        liveRetrying = true; loading = true; retrying(via: "live")
        detachItem(); observation = nil
        let active = generation
        Diagnostics.shared.record(.warning, "player", "live refresh room=\(room.url.absoluteString)")
        note(L10n.text("Asking the platform for a fresh live address"))
        Task {
            do {
                let resolved = try await LiveCatalog.resolve(room)
                guard self.generation == active else { return }
                self.liveRetrying = false
                self.configure(resolved.channel, url: resolved.channel.url, generation: active)
            } catch {
                guard self.generation == active else { return }
                self.liveRetrying = false
                self.error = error.localizedDescription; self.loading = false
            }
        }
        return true
    }

    /// A server that answers the first request for a file with the whole file, ignoring the two bytes
    /// AVPlayer asked for (CoreMedia -12939), can answer properly the next time: 立播's v.vimsec.app does
    /// this for every episode nobody has opened lately. One more try, at once, does what Retry would.
    /// Not a live channel that names no playlist: a continuous stream never answers a range, so `rescueLink` reads it now.
    private func retryRange(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard !rangeRetried, !(isLive && LiveStreamKinds.reads(url)), Self.ignoredRange(failure) else { return false }
        rangeRetried = true; retrying(via: "range")
        detachItem(); observation = nil
        Diagnostics.shared.record(.warning, "player", "range retry host=\(url.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
        configure(channel, url: url, generation: active)
        return true
    }

    /// A stream AVPlayer gave up on opens once more another way, once per playback:
    /// - a direct HLS stream it can't get past (`HLSProxy.recovers`: a first playlist that took 20 s, one it can't read)
    ///   through the local proxy, which asks again, waits at most 30 s in all and repairs the playlist and segments;
    /// - a plugin's loopback server that answered 502, 503 or 504 (the plugin's own fetch failed) is asked again.
    /// Not a live room: its platform gives a fresh address sooner (`retryLive`). When the proxy can't get the playlist
    /// either, `giveUp` reports the stream's own failure (with the proxy's reason) and moves on to the next line.
    /// `gatewayOnly`: only the plugin-again rung, asked first in the failure chain (cheapest; nothing else matches 502-504).
    private func retryThroughProxy(after failure: Error?, channel: Channel, url: URL, generation active: UUID, gatewayOnly: Bool = false,
                                   otherwise giveUp: @escaping @MainActor (String?) -> Void) -> Bool {
        // The Mac's proxy already served the master, but a rendition chosen by AVPlayer can outlast its timeout.
        let slowRendition = !gatewayOnly && lineReadyAt == nil && HLSProxy.playlistTimedOut(failure)
            && proxy?.serves(url) == true ? proxyOrigin : nil
        guard !rungTried, slowRendition != nil || (proxy == nil && liveRoom == nil), ["http", "https"].contains(url.scheme), !Remux.isRemuxed(url),
              !LocalMediaServer.shared.serves(url) else { return false }
        let loopback = ["127.0.0.1", "localhost"].contains(url.host() ?? "")
        let status = transfer.httpStatus ?? item?.errorLog()?.events.last?.errorStatusCode
        #if os(tvOS)
        let onDemandPlaylist = !isLive && !loopback && url.pathExtension.lowercased() == "m3u8"
        #else
        let onDemandPlaylist = false
        #endif
        let chosen: String
        if !gatewayOnly, slowRendition != nil || HLSProxy.recovers(failure, onDemandPlaylist: onDemandPlaylist) { chosen = "hls-proxy" }
        else if loopback, HLSProxy.gatewayFailure(failure) || [502, 503, 504].contains(status ?? 0) { chosen = "plugin-again" }
        else { return false }
        rungTried = true; rung = chosen; retrying(via: chosen)
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "retry rung=\(chosen) host=\(url.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
        let oldAdapter = slowRendition == nil ? nil : proxy
        preparation = Task { [weak self] in
            guard chosen == "hls-proxy" else {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.generation == active, !Task.isCancelled else { return }
                self.configure(channel, url: url, generation: active)
                return
            }
            await oldAdapter?.stop()
            guard !Task.isCancelled else { return }
            let upstream = slowRendition ?? url
            let adapter = HLSProxy(headers: channel.headers.merging(CloudStreams.playlistHeaders(for: upstream) ?? [:]) { $1 })
            let address: URL
            do { address = try await adapter.start(url: upstream, patience: slowRendition == nil ? .retry : .retryRenditions) }
            catch {
                guard let self, self.generation == active, !Task.isCancelled else { return }
                Diagnostics.shared.record(.warning, "player", "retry rung=hls-proxy gave up host=\(url.host() ?? "-") \(error.localizedDescription)")
                giveUp(error.localizedDescription)
                return
            }
            guard let self, self.generation == active, !Task.isCancelled else { await adapter.stop(); return }
            self.proxy = adapter; self.proxyOrigin = upstream
            self.renewLive(adapter, channel: channel, generation: active)
            if self.automatic == url { self.automatic = address }
            self.configure(channel, url: address, generation: active)
        }
        return true
    }
    /// The end of a playback that failed for good: the failure line for the reports (the stream's own failure; when the
    /// proxy rung couldn't get past it either, its reason as the upstream one), then a live room's fresh address or
    /// the next line, else the error on screen.
    private func giveUp(_ failure: Error?, item: AVPlayerItem, channel: Channel, url: URL, refused: Bool, network: Bool, proxyReason: String?) {
        if renewRefusedLink(after: failure, refused: refused, channel: channel, generation: generation, otherwise: { [weak self] in
            self?.giveUp(failure, item: item, channel: channel, url: url, refused: refused, network: network, proxyReason: proxyReason)
        }) { return }
        let staleDetailStatus = transfer.httpStatus ?? item.errorLog()?.events.last?.errorStatusCode
        if refreshStaleDetail(after: failure, httpStatus: staleDetailStatus, refused: refused, channel: channel, generation: generation, otherwise: { [weak self] in
            self?.giveUp(failure, item: item, channel: channel, url: url, refused: refused, network: network, proxyReason: proxyReason)
        }) { return }
        // AVPlayer can reject even the repackaged file before reading a segment (#8023). Automatic
        // can still give the original bytes to mpv, without declaring HDR unusable for every file.
        if !showsPicture, !isLive, channel.replay == nil, PlayerEngine.effective == .automatic,
           ContainerRescue.refusedContainer(failure), Remux.isRemuxed(url), !Remux.isSegmented(url),
           startMPVIfConverting(channel, url: url, generation: generation, refusedFile: true) { return }
        rung = nil
        let detail = failure.map(Self.describe) ?? "-"
        // The proxy's own last failure when the once-a-second sample missed it (a lookup that failed at once).
        let upstream = transfer.failure ?? proxy?.stats.snapshot.failure ?? proxyReason
        let host = transfer.host ?? proxy?.stats.snapshot.host ?? channel.url.host()
        Diagnostics.shared.record(.error, "player", "failed host=\(host ?? "-") \(upstream.map { "upstream=\($0) " } ?? "")\(detail) \(failureContext(channel, url: url, item: item))")
        if retryLive(after: failure) { return }
        // CoreMedia -16170 on a repackaged drive MP4: AVPlayer lists the video track but gives up on the file's
        // QuickTime metadata (a dangling chapter track left its AAC track out of the asset), while FFmpeg reads both
        // tracks. One reopen through the repackager in mpv gets past it without changing the engine setting.
        if Remux.isRemuxed(url), SilentStallMPVFallback.incompleteOperation(failure),
           silentStallMPVFallback.claimCoreMediaFailure(
               automatic: PlayerEngine.effective == .automatic,
               mpvEnabled: MPVPlayback.enabled,
               isLive: isLive,
               savedDownload: savedDownload,
               hasReplay: channel.replay != nil
           ) {
            reopenOnceInMPV(channel: channel, url: url, reason: "CoreMedia -16170")
            return
        }
        if tryNextLine(after: failure) { return }
        // A refused link is usually an expired one: say so in plain words rather than the system's.
        let expired = refused || [401, 403, 404, 410].contains(transfer.httpStatus ?? 0)
        let loopback = ["127.0.0.1", "localhost"].contains(url.host() ?? "")
        let status = transfer.httpStatus ?? item.errorLog()?.events.last?.errorStatusCode
        let summary = PlaybackFailure.describe(failure, httpStatus: status, host: host, upstream: upstream,
                                               isLoopback: loopback, refused: expired)
        // Dolby Vision 5 refused, and its conversion to SDR failed too (or there was none to try).
        let isDolbyVisionRefusal = Remux.isDolbyVision(url) && Self.refusedContent(failure)
            || Remux.dolbyVisionConversionFailed(url, refused: Self.refusedContent(failure))
        if !isDolbyVisionRefusal, tryCatalogFallback(after: failure, channel: channel, details: summary.details) { return }
        #if os(tvOS)
        HDRDisplay.reset()
        #endif
        loading = false
        errorSymbol = isDolbyVisionRefusal ? "play.slash.fill" : summary.symbol
        errorDetails = summary.details
        error = expired ? L10n.text("This episode's link may have expired. Open it again, or try another line.")
            : isDolbyVisionRefusal ? Self.dolbyVisionRefused
            : summary.message
    }

    /// The rung that got the stream playing, in the log: which one, and what the proxy repaired.
    private func noteRungRecovered(_ url: URL) {
        guard let rung else { return }
        self.rung = nil
        let proxy = proxy
        Task {
            let repairs = await proxy?.repairs ?? []
            Diagnostics.shared.record(.warning, "player", "recovered rung=\(rung) host=\(proxy?.stats.snapshot.host ?? url.host() ?? "-") repairs=\(repairs.isEmpty ? "-" : repairs.joined(separator: ","))")
        }
    }

    /// Plays `renewed`, a fresh link to the episode `channel` from its source, from `position`. True once it is handled
    /// (playing, an MKV the device can't play, or a playback that moved on meanwhile); false when it can't be prepared,
    /// logged under `context`, for the caller's fallback.
    private func reopen(_ channel: Channel, renewed: Channel, at position: Double, generation active: UUID, context: String) async -> Bool {
        let reopened = Channel(name: channel.name, group: channel.group, url: renewed.url, logo: channel.logo,
                               headers: renewed.headers, skipScope: channel.skipScope, historyContext: channel.historyContext,
                               resumePosition: position > 0 ? position : channel.resumePosition,
                               subtitles: renewed.subtitles.isEmpty ? channel.subtitles : renewed.subtitles,
                               skips: renewed.skips.isEmpty ? channel.skips : renewed.skips,
                               bilibiliPart: channel.bilibiliPart)
        do {
            let prepared = try await prepare(reopened)
            guard generation == active, !Task.isCancelled else { Self.stopAdapter(prepared); return true }
            if prepared.matroska {
                Self.stopAdapter(prepared)
                handleUnplayableMatroska()
                return true
            }
            if position > 0 { pendingResume = position }
            // A renewed source can add or replace native markers for this same episode.
            sourceSkips = reopened.skips; skipOffer = nil; skipOfferWindow.reset()
            adoptHLSAdapter(prepared, channel: reopened, generation: active)
            playing = reopened; automatic = prepared.url
            // The fresh link's own qualities, in the one that was playing: the old list's addresses ran out with the old link.
            let offered = DashStreams.qualities(for: prepared.url)
            let label = qualities.first { $0.id == quality }?.label
            let same = label.flatMap { label in offered.first { $0.label == label } }
            qualities = offered; quality = same?.id
            configure(reopened, url: same?.url ?? prepared.url, generation: active)
            return true
        } catch {
            guard generation == active, !Task.isCancelled else { return true }
            Diagnostics.shared.failure("player", context, error)
            return false
        }
    }

    /// A plugin source's cached detail list can name a link bound to a share token the plugin has since replaced
    /// (Quark's `fids_token` in 哈吉米's 夸克无限 line, for one: `PlaybackDetailRefresh`). The link then can't be opened
    /// (AVFoundation -11828/-11829) or is refused, and renewing from the cached list sends the same stale address.
    /// Once per playback, read the title's detail list again and play this episode from the link that comes with it.
    /// When the source gives no link or the same one, `otherwise` goes on as the failure would have.
    private func refreshStaleDetail(after failure: Error?, httpStatus: Int?, refused: Bool, channel: Channel, generation active: UUID,
                                    otherwise: @escaping @MainActor () -> Void) -> Bool {
        guard !isLive, detailLinkRefresh != nil, channel.historyContext != nil, !LiveCatalog.isRoom(channel.url),
              detailRefresh.claim(after: failure, httpStatus: httpStatus, refused: refused) else { return false }
        retrying(via: "detail")
        let current = player.currentTime().seconds
        let position = current.isFinite && current > 1 ? current : (pendingResume ?? 0)
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "link failed at=\(Int(position))s \(failure.map(Self.describe) ?? "-"); reading the title's detail list again")
        preparation = Task { [weak self] in
            guard let self else { return }
            let renewed = await self.detailLinkRefresh?(channel)
            guard self.generation == active, !Task.isCancelled else { return }
            if let renewed, renewed.url != channel.url,
               await self.reopen(channel, renewed: renewed, at: position, generation: active, context: "detail refresh prepare") { return }
            guard self.generation == active, !Task.isCancelled else { return }
            Diagnostics.shared.record(.warning, "player", "detail list read again: the source gave \(renewed == nil ? "no link" : "the same link")")
            otherwise()
        }
        return true
    }

    /// A link its server refused (HTTP 401, 403, 404 or 410), before it played or while it played. For a catalog episode
    /// that is usually a signed link that expired: an "interrupted" 403 is one that played first. The source is asked for
    /// a fresh link, which plays from where this one was, at most once a minute, so a source whose links are refused at
    /// once still ends in its error. The same link again is opened once more when it is a playlist that played: its pieces
    /// are signed each time it is read, and Retry by hand played on from it (#10518). When the source gives no link, any
    /// other link again, or one that can't be prepared, `otherwise` goes on as the failure would have.
    private func renewRefusedLink(after failure: Error?, refused: Bool, channel: Channel, generation active: UUID,
                                  otherwise: @escaping @MainActor () -> Void) -> Bool {
        guard refused || [401, 403, 404, 410].contains(transfer.httpStatus ?? 0),
              !isLive, renewLink != nil, channel.historyContext != nil, !LiveCatalog.isRoom(channel.url),
              refusalRenewedAt.map({ $0.duration(to: .now) > .seconds(60) }) ?? true else { return false }
        refusalRenewedAt = .now
        retrying(via: "renew")
        let current = player.currentTime().seconds
        let position = current.isFinite && current > 1 ? current : (pendingResume ?? 0)
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "link refused at=\(Int(position))s \(failure.map(Self.describe) ?? "-"); asking the source for a fresh one")
        preparation = Task { [weak self] in
            guard let self else { return }
            let renewed = await self.renewLink?(channel)
            guard self.generation == active, !Task.isCancelled else { return }
            if let renewed, renewed.url != channel.url || (position > 1 && channel.url.pathExtension.lowercased() == "m3u8") {
                if renewed.url == channel.url { Diagnostics.shared.record(.info, "player", "the source gave the same playlist: read again") }
                if await self.reopen(channel, renewed: renewed, at: position, generation: active, context: "refused renew prepare") { return }
            } else {
                Diagnostics.shared.record(.warning, "player", "refused link not renewed: the source gave \(renewed == nil ? "no link" : "the same link")")
            }
            guard self.generation == active, !Task.isCancelled else { return }
            otherwise()
        }
        return true
    }

    /// A playlist the optional ad filter cannot play can still use AVPlayer's original address once.
    private func retryDirectHLS(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard canRetryDirectHLS, let adapter = proxy, adapter.serves(url), let upstream = proxyOrigin else { return false }
        let position = player.currentTime().seconds
        let paused = player.timeControlStatus == .paused
        if pendingResume == nil, !isLive, position.isFinite, position > 1 { pendingResume = position; exactResume = true }
        recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: true, at: ProcessInfo.processInfo.systemUptime)
        canRetryDirectHLS = false
        rungTried = true; rung = "hls-direct"; retrying(via: "hls-direct")
        proxy = nil; proxyOrigin = nil
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "hls proxy startup refused host=\(upstream.host() ?? "-"); opening directly")
        preparation = Task { [weak self] in
            await adapter.stop()
            guard let self, self.generation == active, !Task.isCancelled else { return }
            if self.automatic == url { self.automatic = upstream }
            self.externalSubtitles.playing(upstream)
            self.configure(channel, url: upstream, generation: active)
        }
        return true
    }

    /// A link AVPlayer gave up on at once that this device can still read (`PlaybackRescue`): a server that still
    /// ignores the byte range AVPlayer asks for first after `retryRange`'s one more try (-12939), or a certificate
    /// AVPlayer refuses. A live channel whose address names no playlist and whose format AVPlayer refuses
    /// ('fmt?', #10749) is read the same way: what it sends decides — a continuous MPEG-TS or FLV stream is cut
    /// into live HLS, a playlist relayed, whose sound `retryConvertingAudio` then converts if that is what was refused. Once per episode, before anything of it played, for a failure
    /// no other rung reopened yet. A link that can't be rescued — a web page among them, which the sniff
    /// refuses — opens as it was, so it fails and is reported exactly as before.
    private func rescueLink(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        let proxied = proxy?.serves(url) == true
        let formatRefused = isLive && LiveStreamKinds.reads(url) && Self.unsupportedFormat(failure)
        // The sniff reads the first bytes either way; `.ignoredRange` is its read-it-here trouble, and noting
        // the kind for the server's next channel (`LiveStreamKinds.note` below) is wanted here too.
        let found = PlaybackRescue.trouble(failure) ?? (formatRefused ? .ignoredRange : nil)
            ?? (proxied && HLSProxy.certificate(proxy?.stats.snapshot.code) ? .insecure : nil)
        guard !rescueAttempt.tried, !rescueAttempt.ready, !reopenedAfterDrop, loopbackRecovered == nil,
              let trouble = found, trouble == .insecure || rangeRetried || isLive && LiveStreamKinds.reads(url), ["http", "https"].contains(url.scheme),
              !Remux.isRemuxed(url), !LocalMediaServer.shared.serves(url) else { return false }
        // Through the HLS proxy (always on the Mac) a refused certificate reaches AVPlayer as 495: read the proxy's upstream.
        let source = proxied && trouble == .insecure ? proxyOrigin ?? url : url
        rescueAttempt.tried = true
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "rescue trouble=\(formatRefused ? "format" : trouble.rawValue) host=\(url.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
        let began = ContinuousClock.now, live = isLive
        preparation = Task { [weak self] in
            var rescued: PlaybackRescue.Rescued?
            do { rescued = try await PlaybackRescue.open(source, headers: channel.headers, trouble: trouble, live: live) }
            catch { if !Task.isCancelled { Diagnostics.shared.record(.warning, "player", "rescue declined host=\(source.host() ?? "-") \(Self.describe(error))") } }
            guard let self, self.generation == active, !Task.isCancelled else {
                if let rescued { PlaybackRescue.stop(rescued.url) }
                return
            }
            guard let rescued else { self.retrying(via: "rescue-origin"); return self.configure(channel, url: url, generation: active) }
            self.rescueAttempt.address = rescued.url; self.rescueAttempt.rung = rescued.rung; self.rescueAttempt.origin = url
            self.rescueAttempt.trouble = trouble; self.rescueAttempt.began = began; self.retrying(via: rescued.rung)
            if self.isLive, trouble == .ignoredRange { LiveStreamKinds.note(source, rung: rescued.rung) }
            if self.automatic == url { self.automatic = rescued.url }
            self.configure(channel, url: rescued.url, generation: active)
        }
        return true
    }

    /// A live channel of a server whose other channels had to be rescued as FLV or MPEG-TS (`LiveStreamKinds`) is rescued
    /// at once, without AVPlayer failing on it first (#6918, #8693); what AVPlayer opens then, or nil when nothing is
    /// expected of the server or the link sent something else, which opens the usual way.
    private func openExpected(_ channel: Channel, generation active: UUID) async -> URL? {
        guard let kind = LiveStreamKinds.expected(channel.url) else { return nil }
        let began = ContinuousClock.now
        do {
            let rescued = try await PlaybackRescue.open(channel.url, headers: channel.headers, trouble: .ignoredRange, expecting: kind, live: true)
            guard generation == active, !Task.isCancelled else { PlaybackRescue.stop(rescued.url); return nil }
            rescueAttempt.tried = true; rescueAttempt.address = rescued.url; rescueAttempt.rung = rescued.rung
            rescueAttempt.origin = channel.url; rescueAttempt.trouble = .ignoredRange; rescueAttempt.began = began
            return rescued.url
        } catch {
            if !Task.isCancelled { Diagnostics.shared.record(.warning, "player", "live not \(kind.rawValue) host=\(channel.url.host() ?? "-") \(Self.describe(error))") }
            // A channel that is off says nothing about its server; other bytes do.
            if error is FLVLive.NotFLV || error is TSLive.NotTS { LiveStreamKinds.forget(channel.url) }
            return nil
        }
    }

    /// A rescued address that failed before it played: the link opens as it was, so it fails and is reported exactly
    /// as before. One that played, whose loopback iOS took back (-1004, -1005), or whose file AVPlayer refuses goes on
    /// to the rungs after it instead (`recoverLoopback`, `resumeAfterDrop`, the audio converter), from where it was.
    private func rescueFailed(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard let rung = rescueAttempt.rung, let origin = rescueAttempt.origin, url == rescueAttempt.address, !rescueAttempt.ready else { return false }
        if let code = Self.urlErrorCode(failure), [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(code) { return false }
        if Self.refusedVariant(failure), let alternate = PlaybackRescue.retryWithoutHLGAttribute(url) {
            detachItem(); observation = nil
            rescueAttempt.address = alternate
            rescueAttempt.rung = "rescue-ts-implicit-hlg"
            if automatic == url { automatic = alternate }
            retrying(via: "rescue-ts-implicit-hlg")
            Diagnostics.shared.record(.warning, "player", "rescue retrying HLG using HEVC metadata host=\(origin.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
            configure(channel, url: alternate, generation: active)
            return true
        }
        if Self.unsupportedFormat(failure) || Self.refusedFile(failure) { return false }
        Diagnostics.shared.record(.warning, "player", "rescue failed rung=\(rung) host=\(origin.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
        detachItem(); observation = nil
        stopRescue(); retrying(via: "rescue-origin")
        if automatic == url { automatic = origin }
        configure(channel, url: origin, generation: active)
        return true
    }

    /// AVPlayer can't read the file it was given (AVFoundation -11828, -11829).
    nonisolated static func refusedFile(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == AVFoundationErrorDomain, [-11828, -11829].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Closes what the episode's rescue opened.
    private func stopRescue() {
        if let address = rescueAttempt.address { PlaybackRescue.stop(address) }
        rescueAttempt.address = nil; rescueAttempt.rung = nil
    }

    /// iOS and tvOS take back a suspended app's listening sockets: after a pause in the background, AVPlayer finds
    /// the loopback server behind a repackaged file, a plugin's proxy, the HLS proxy, a saved download, or a
    /// plugin's own local playback server (e.g. 127.0.0.1:19979, #1642) refusing (-1004) and gives up 30 s later.
    /// Yingxia's own servers listen again on a new port; a plugin's own loopback server is asked for a fresh link
    /// via `renewLink` so the plugin can rebind or return a live address. At most once a minute, so a server that
    /// stays down falls back to another line or shows its error.
    private func recoverLoopback(_ code: Int?, channel: Channel, url: URL, generation active: UUID, fromFailure: Bool = true) -> Bool {
        guard let code, [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(code) else { return false }
        let ownLoopback = servesItself(url) || EmbeddedJarHost.isPluginProxy(url)
        let pluginLoopback = !ownLoopback && PlaybackFailure.isLoopbackRefusal(url, errorCode: code) && renewLink != nil
        guard ownLoopback || pluginLoopback,
              loopbackRecovered.map({ $0.duration(to: .now) > .seconds(60) }) ?? true else { return false }
        recoveryPause.noteReconnect(currentlyPaused: player.timeControlStatus == .paused, fromFailure: fromFailure, at: ProcessInfo.processInfo.systemUptime)
        loopbackRecovered = .now; retrying(via: "loopback")
        // The next episode queued behind this one was opened on listeners the system took back with this one's: the queue
        // moved on to it as this one failed, and it never loaded (#10452). It is queued again, freshly opened, near the end.
        discardUpcoming(); upcomingAttempted = false
        let current = player.currentTime().seconds
        let position = current.isFinite && current > 0 ? current : (pendingResume ?? 0)
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "loopback refused code=\(code) own=\(ownLoopback) at=\(position.isFinite ? Int(position) : -1)s; recovering")
        let adapter = proxy.flatMap { $0.serves(url) ? $0 : nil }
        preparation = Task { [weak self] in
            if pluginLoopback {
                guard let self else { return }
                // Give a waking plugin server a brief beat, then ask the source for a fresh playback link.
                try? await Task.sleep(for: .milliseconds(500))
                guard self.generation == active, !Task.isCancelled else { return }
                var renewed = await self.renewLink?(channel)
                guard self.generation == active, !Task.isCancelled else { return }
                // The source answered with a loopback port nothing listens on: its plugin still names the server the
                // system took. Started afresh, the plugin opens its server again; then it is asked once more.
                if let link = renewed, self.pluginRestarted.map({ $0.duration(to: .now) > .seconds(60) }) ?? true,
                   await PlaybackFailure.loopbackPortRefuses(link.url) {
                    guard self.generation == active, !Task.isCancelled else { return }
                    self.pluginRestarted = .now
                    let restarted = await self.restartPlugin?(channel) ?? false
                    Diagnostics.shared.record(.warning, "player", "renewed link names a dead loopback port=\(link.url.port ?? 0); plugin restarted=\(restarted)")
                    guard self.generation == active, !Task.isCancelled else { return }
                    if restarted { renewed = await self.renewLink?(channel) }
                    guard self.generation == active, !Task.isCancelled else { return }
                }
                if let renewed, await self.reopen(channel, renewed: renewed, at: position, generation: active, context: "loopback renew prepare") { return }
                let fallbackError = NSError(domain: NSURLErrorDomain, code: code)
                if self.tryNextLine(after: fallbackError) { return }
                let summary = PlaybackFailure.describe(fallbackError, host: url.host(), isLoopback: true)
                if self.tryCatalogFallback(after: fallbackError, channel: channel, details: summary.details) { return }
                self.errorSymbol = summary.symbol; self.errorDetails = summary.details
                self.error = summary.message; self.loading = false; return
            }
            var fresh: URL?, failure: Error?
            do {
                if let adapter { fresh = try await adapter.relisten(url) }
                else {
                    fresh = PlaybackRescue.owns(url) ? try await PlaybackRescue.relisten(url)
                        : Remux.isRemuxed(url) ? try await Remux.relisten(url)
                        : LocalMediaServer.shared.serves(url) ? try await LocalMediaServer.shared.relisten(url)
                        : try await EmbeddedJarHost.shared.recoverProxy(url)
                }
            }
            catch { failure = error }
            guard let self, self.generation == active, !Task.isCancelled else { return }
            guard let fresh else {
                if let failure { Diagnostics.shared.failure("player", "loopback relisten", failure) }
                let fallbackError = failure ?? NSError(domain: NSURLErrorDomain, code: code)
                if self.tryNextLine(after: fallbackError) { return }
                let summary = PlaybackFailure.describe(fallbackError, host: url.host(), isLoopback: true)
                if self.tryCatalogFallback(after: fallbackError, channel: channel, details: summary.details) { return }
                self.errorSymbol = summary.symbol; self.errorDetails = summary.details
                self.error = summary.message; self.loading = false; return
            }
            if position.isFinite, position > 0 { self.pendingResume = position }
            if self.automatic == url { self.automatic = fresh }
            if self.rescueAttempt.address == url { self.rescueAttempt.address = fresh }
            self.configure(channel, url: fresh, generation: active)
        }
        return true
    }

    /// An on-demand episode whose connection dropped or stalled (NSURL -1005, or Core Media -15628 after "No response
    /// for media file") stops there: AVPlayer doesn't ask again by itself. It opens again where it was, a few times and
    /// a little later each time (`PlaybackDropRecovery`), and so does a reopening that can't connect yet. Live streams
    /// and saved downloads don't, and the error shows once the attempts are used up.
    private func resumeAfterDrop(_ failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard !isLive, !savedDownload, !url.isFileURL, hasTimeline || reopenedAfterDrop else { return false }
        let current = player.currentTime().seconds
        let position = pendingResume ?? (current.isFinite ? current : 0)
        guard let delay = dropRecovery.delay(after: failure, position: position) else { return false }
        recoveryPause.noteReconnect(currentlyPaused: player.timeControlStatus == .paused, fromFailure: true, at: ProcessInfo.processInfo.systemUptime)
        reopenedAfterDrop = true; retrying(via: "drop")
        detachItem(); observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "dropped host=\(transfer.host ?? url.host() ?? "-") at=\(Int(position))s attempt=\(dropRecovery.attempts) \(failure.map(Self.describe) ?? "-"); reopening")
        note(L10n.text("The connection dropped. Reconnecting"))
        preparation = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            if position > 1 { self.pendingResume = position }
            self.configure(channel, url: url, generation: active)
        }
        return true
    }

    /// A drive file AVPlayer waits on while its stream brings in nothing and nothing fails (`SilentStall`, #2109): the
    /// stream lets go of the downloads it waited on and the episode opens again where it was, as after a dropped
    /// connection (`resumeAfterDrop`) and counted with those. Closing the player and opening the episode again was the
    /// only way on before. A catalog episode with more than one line is watched the same way: a line that stalls
    /// with no error never reaches the error path that switches lines, so once the reopenings are used up the next
    /// line is tried instead (#2803). A single-line file streamed straight from its server is reopened too (#6493); see
    /// `SilentStall.watches`.
    private func reopenIfSilent(_ item: AVPlayerItem, received: Int64, channel: Channel, url: URL, generation active: UUID) -> Bool {
        let relay = LoopbackPlaylist.isLoopback(url) && !servesItself(url)
        guard SilentStall.watches(url, lines: lines.count, relay: relay), !isLive, !savedDownload else { return false }
        let waiting = item.status == .readyToPlay && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            && player.reasonForWaitingToPlay == .toMinimizeStalls && pendingResume == nil && !restoringPosition && !seekingSegment
        let asking = CloudStreams.isAsked(url)
        guard silentStall.update(waiting: waiting, received: received, asking: asking, now: ProcessInfo.processInfo.systemUptime) else { return false }
        let current = player.currentTime().seconds
        let host = transfer.host ?? "-"
        guard current.isFinite, let delay = dropRecovery.delayAfterStall(position: current) else {
            Diagnostics.shared.record(.warning, "player", "stalled host=\(host) next to no bytes, asking=\(asking); reopened \(dropRecovery.attempts) times already")
            // The reopenings are used up: if another line exists, try it rather than sitting on the slow one.
            // Only after the reopenings are exhausted, never on the first stall. With a single line left, a relayed
            // drive stream that AVPlayer reads one small Range at a time gets one reopen through the full-file
            // repackager in mpv, which does not write the user's Player Engine setting (#10532 follow-up).
            if tryNextLine(after: nil) { return true }
            if tryMPVAfterSilentStalls(channel: channel, url: url, relay: relay) { return true }
            return false
        }
        reopenedAfterDrop = true; retrying(via: "stall")
        detachItem(); observation = nil; loading = true
        note(L10n.text("The connection dropped. Reconnecting"))
        let attempt = dropRecovery.attempts
        preparation = Task { [weak self] in
            let report = await CloudStreams.restart(url) ?? "-"
            Diagnostics.shared.record(.warning, "player", "stalled host=\(host) at=\(Int(current))s next to no bytes for \(Int(asking ? SilentStall.limit : SilentStall.unaskedLimit))s asking=\(asking) attempt=\(attempt) \(report); reopening")
            try? await Task.sleep(for: delay)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            // The same address went quiet again: the drive's link behind a source's relay may have run out, so the source
            // is asked for a fresh one.
            if relay, attempt > 1 {
                let renewed = await self.renewLink?(channel)
                guard self.generation == active, !Task.isCancelled else { return }
                if let renewed, await self.reopen(channel, renewed: renewed, at: current, generation: active, context: "stall renew prepare") { return }
                guard self.generation == active, !Task.isCancelled else { return }
            }
            if current > 1 { self.pendingResume = current }
            self.configure(channel, url: url, generation: active)
        }
        return true
    }

    /// Whether one of the app's own servers on this device answers `url`: the remuxer, a saved download's, the HLS proxy or
    /// the rescue's. A plugin's server isn't one: it relays another.
    private func servesItself(_ url: URL) -> Bool {
        Remux.isRemuxed(url) || LocalMediaServer.shared.serves(url) || proxy?.serves(url) == true || PlaybackRescue.owns(url)
    }

    /// After every AVPlayer reopening stalled and no other line is available, reopen a relayed drive stream once in mpv.
    /// `prepare` then reads the whole file through the repackager instead of waiting on AVPlayer's small Range reads;
    /// mpv seeks locally from then on. Automatic only: an explicit engine choice is left alone.
    private func tryMPVAfterSilentStalls(channel: Channel, url: URL, relay: Bool) -> Bool {
        guard silentStallMPVFallback.claim(
            automatic: PlayerEngine.effective == .automatic,
            mpvEnabled: MPVPlayback.enabled,
            isLive: isLive,
            savedDownload: savedDownload,
            hasReplay: channel.replay != nil,
            isRelay: relay
        ) else { return false }
        reopenOnceInMPV(channel: channel, url: url, reason: "silent stall")
        return true
    }

    /// `prepare` then repackages the MP4 and hands it to mpv, which reads its tracks even when AVFoundation can't.
    /// The episode's engine setting is left untouched; the temporary override ends with the next generation.
    private func reopenOnceInMPV(channel: Channel, url: URL, reason: String) {
        Diagnostics.shared.record(.warning, "player", "\(reason); reopening once in mpv host=\(transfer.host ?? url.host() ?? "-")")
        note(L10n.text("The connection dropped. Reconnecting"))
        reopenInPlace(channel)
    }

    /// AVPlayer can go on waiting in the middle of an episode with ten seconds and more loaded, on a link that only just
    /// keeps up: pausing and playing again was the way on (#10328). Asked to play after a few seconds of that, as after a jump.
    private func resumeIfReady(_ item: AVPlayerItem) {
        let reason = player.reasonForWaitingToPlay
        guard !isLive, showsPicture, item.status == .readyToPlay, player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              reason == .toMinimizeStalls || reason == .evaluatingBufferingRate,
              case let now = player.currentTime(),
              let loaded = item.loadedTimeRanges.lazy.map(\.timeRangeValue).first(where: { CMTimeRangeContainsTime($0, time: now) }),
              CMTimeRangeGetEnd(loaded).seconds - now.seconds >= 10 else { readyWaits = 0; return }
        readyWaits += 1
        guard readyWaits >= 4 else { return }
        readyWaits = 0
        resumeAfterJump()
    }

    /// An episode that waits at one position for a minute while more than a minute of its video came in (`StuckPlayback`,
    /// #4716) won't play by waiting longer: the next line, the catalog's next line, else a message saying so, as for a
    /// picture that never draws. Before, the spinner ran until the viewer gave up.
    private func leaveIfStuck(_ item: AVPlayerItem, received: Int64, required: Double?, channel: Channel) -> Bool {
        guard !isLive, !savedDownload, item.status == .readyToPlay else { return false }
        let reason = player.reasonForWaitingToPlay
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && reason != .waitingForCoordinatedPlayback
            && pendingResume == nil && !restoringPosition && !seekingSegment
        let position = player.currentTime().seconds
        guard stuckPlayback.update(waiting: waiting, position: position, received: received, required: required,
                                   now: ProcessInfo.processInfo.systemUptime) else { return false }
        let size = item.presentationSize
        Diagnostics.shared.record(.warning, "player", "stuck host=\(transfer.host ?? "-") at=\(Int(position))s for \(Int(StuckPlayback.limit))s "
            + "while the video came in; reason=\(reason?.rawValue ?? "-") ahead=\(bufferedAhead().map { String(format: "%.0fs", $0) } ?? "-") "
            + "size=\(Int(size.width))x\(Int(size.height))")
        player.pause()
        let failure = TVError.unsupported("the video keeps loading but doesn't play on this device")
        // However long it played before, it is stuck now: not a line that dropped after playing a while, which lets every
        // line be tried again (two stuck lines would take turns for good).
        lineReadyAt = nil
        if tryNextLine(after: failure) { return true }
        if tryCatalogFallback(after: failure, channel: channel) { return true }
        loading = false
        errorSymbol = "play.slash.fill"
        error = L10n.text("The video kept loading but didn't play on this device. Try another line.")
        return false
    }

    /// The URL error code behind a failure, through its underlying errors.
    nonisolated static func urlErrorCode(_ error: Error?) -> Int? {
        var current = error as NSError?
        while let error = current {
            if error.domain == NSURLErrorDomain { return error.code }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    #if os(tvOS)
    /// Whether Match Dynamic Range was on when AVPlayer refused HDR (`Remux.refusesHDR`).
    private static var refusedMatching = false
    #endif

    /// An Apple TV can report HDR playback and still refuse a repackaged HDR10 file (-11868 with Core Media
    /// -17223, "cannot be played on this device"). The file opens again with its picture converted to SDR,
    /// and so do the files opened after it. A mirrored or recorded screen refuses HDR the same way, but only
    /// while it lasts: then this file alone converts. Dolby Vision 5 converts too (`tvm_compose`); a refusal of it
    /// leaves HDR10 files as they are, since a TV can show HDR10 without Dolby Vision.
    /// A live room's stream is the repackaged one just stopped, so the room is asked for its stream again (#941).
    private func retryHDR(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        // A repackaged HLS stream's HDR variant is refused before any segment loads: -1002 or -12927 (#345).
        let refused = Self.refusedContent(failure) || Remux.isSegmented(url) && Self.refusedVariant(failure)
        guard Remux.isHDR(url), refused else { return false }
        let captured = Self.screenCaptured, vision = Remux.isDolbyVision(url)
        guard captured ? !Remux.screenCaptured : vision ? !Remux.refusesDolbyVision : !Remux.refusesHDR else { return false }
        if captured { Remux.screenCaptured = true } else if vision { Remux.refusesDolbyVision = true } else { Remux.refusesHDR = true }
        retrying(via: "hdr-sdr")
        #if os(tvOS)
        Self.refusedMatching = HDRDisplay.matching
        // Back to the mode chosen in Settings: the SDR picture needs no switch.
        HDRDisplay.reset()
        #endif
        detachItem(); observation = nil
        Diagnostics.shared.record(.warning, "player", "hdr refused captured=\(captured) dv=\(vision); converting to sdr \(failure.map(Self.describe) ?? "-")")
        Remux.stop(url)
        let room = liveRoom
        preparation = Task { [weak self] in
            guard let self else { return }
            var channel = channel
            let prepared: Prepared
            do {
                if let room { channel = try await LiveCatalog.resolve(room).channel }
                prepared = try await self.prepare(channel, liveChannel: self.isLive || self.startsFromLivePlaylist)
            }
            catch {
                guard self.generation == active, !Task.isCancelled else { return }
                self.error = error.localizedDescription; self.loading = false; return
            }
            guard self.generation == active, !Task.isCancelled, !prepared.matroska else { return Self.stopAdapter(prepared) }
            self.adoptHLSAdapter(prepared, channel: channel, generation: active)
            self.configure(channel, url: prepared.url, generation: active)
            self.automatic = prepared.url
        }
        return true
    }

    /// HLS whose every variant is VP9, as YouTube's 1440p and 4K: AVPlayer decodes no VP9 in HLS and refuses the stream,
    /// with an error that differs by device. Once per episode, for a link that may be a playlist and failed with no
    /// network error, its master playlist is read; one of VP9 alone opens again with its picture converted (`HLSRemux`),
    /// its sound played from the source. Any other link goes on through the rest of the chain (`otherwise`).
    private func retryConvertingPicture(after failure: Error?, channel: Channel, url: URL, generation active: UUID,
                                        otherwise rest: @escaping @MainActor () -> Void) -> Bool {
        let media = ["mp4", "m4v", "mov", "mkv", "webm", "flv", "avi", "ts", "mp3", "m4a", "aac", "flac"]
        guard !pictureLookedAt, !isLive, failure != nil, Self.urlErrorCode(failure) == nil, ["http", "https"].contains(url.scheme),
              !media.contains(url.pathExtension.lowercased()), !Remux.isRemuxed(url) else { return false }
        pictureLookedAt = true
        let source = proxy?.serves(url) == true ? proxyOrigin ?? url : url
        preparation = Task { [weak self] in
            let converts = await HLSRemux.convertsPicture(source, headers: channel.headers)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            guard converts else { return rest() }
            self.retrying(via: "vp9")
            self.detachItem(); self.observation = nil
            Diagnostics.shared.record(.warning, "player", "hls of vp9 alone; converting host=\(source.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
            self.note(L10n.text("Repackaging the video for this device"))
            self.loading = true
            var remuxed: URL?
            do { remuxed = try await HLSRemux.open(source, headers: channel.headers) }
            catch { if !Task.isCancelled { Diagnostics.shared.record(.warning, "player", "vp9 not converted \(Self.describe(error))") } }
            guard self.generation == active, !Task.isCancelled else {
                if let remuxed { Remux.stop(remuxed) }
                return
            }
            guard let remuxed else {
                if self.tryNextLine(after: failure) { return }
                let summary = PlaybackFailure.describe(failure, host: self.transfer.host ?? channel.url.host())
                if self.tryCatalogFallback(after: failure, channel: channel, details: summary.details) { return }
                self.loading = false
                self.errorSymbol = summary.symbol
                self.errorDetails = summary.details
                self.error = summary.message
                return
            }
            self.repackagedForPicture = true
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
        return true
    }

    /// MPEG-TS HLS whose sound AVPlayer can't decode, the MPEG-1 Layer II of many IPTV channels, fails at once with
    /// 'fmt?'. It opens again repackaged (`HLSRemux`): the picture copied, the sound converted to AAC. When that doesn't
    /// work either, the channel's next line, or the error.
    private func retryConvertingAudio(after failure: Error?, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard Self.unsupportedFormat(failure), !Remux.isRemuxed(url), ["http", "https"].contains(url.scheme) else { return false }
        retrying(via: "audio")
        detachItem(); observation = nil
        Diagnostics.shared.record(.warning, "player", "format refused; repackaging host=\(url.host() ?? "-") \(Self.describe(failure!))")
        note(L10n.text("Repackaging the video for this device"))
        loading = true
        preparation = Task { [weak self] in
            var remuxed: URL?
            do { remuxed = try await HLSRemux.open(url, headers: channel.headers) }
            catch { if !Task.isCancelled { Diagnostics.shared.record(.info, "player", "hls not repackaged \(Self.describe(error))") } }
            guard let self, self.generation == active, !Task.isCancelled else {
                if let remuxed { Remux.stop(remuxed) }
                return
            }
            guard let remuxed else {
                if self.tryNextLine(after: failure) { return }
                let summary = PlaybackFailure.describe(failure, host: self.transfer.host ?? channel.url.host())
                if self.tryCatalogFallback(after: failure, channel: channel, details: summary.details) { return }
                self.loading = false
                self.errorSymbol = summary.symbol
                self.errorDetails = summary.details
                self.error = summary.message
                return
            }
            self.repackagedForPicture = true
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
        return true
    }

    /// A link AVPlayer can't open (-11828 "Cannot Open") or calls damaged (-11829): an MP4 served as
    /// application/octet-stream without an extension (drives' object storage, plugins' proxies), an MKV, FLV, AVI or
    /// MPEG-PS behind a name or type that says nothing or MP4, a DASH manifest. Its first bytes say what it is
    /// (`ContainerRescue`): AVPlayer is told the container, a manifest plays as HLS, FFmpeg repackages the rest. Twice at
    /// most: told the container, then repackaged. A web page says it is one instead of failing as a player error; when
    /// the bytes show nothing to try (a refused status, an image), the failure goes on through the rest of the chain
    /// (`otherwise`: the loopback, drop, live and line recoveries).
    private func retryUnopened(after failure: Error?, channel: Channel, url: URL, generation active: UUID,
                               otherwise rest: @escaping @MainActor () -> Void) -> Bool {
        guard rescues < 2, ContainerRescue.refusedContainer(failure), ContainerRescue.handles(url) else { return false }
        rescues += 1
        let hinted = MediaTypeHint.mimeType(for: url) != nil, renewal = renewal(for: channel, length: nil, name: url.lastPathComponent)
        observation = nil; loading = true
        Diagnostics.shared.record(.warning, "player", "unopened; reading its first bytes host=\(url.host() ?? "-") \(failure.map(Self.describe) ?? "-")")
        preparation = Task { [weak self] in
            let plan = await ContainerRescue.plan(for: url, headers: channel.headers, hinted: hinted, renewal: renewal)
            guard let self, self.generation == active, !Task.isCancelled else {
                if case .repackage(let source) = plan { await source.close() }
                return
            }
            var next: URL?
            switch plan {
            case .mimeType(let type): MediaTypeHint.set(type, for: url); next = url
            case .dash(let master): next = master
            case .live(let stream): next = stream
            case .repackage(let source):
                self.note(L10n.text("Repackaging the video for this device"))
                next = try? await Self.remux(source, channel: channel)
                guard self.generation == active, !Task.isCancelled else { if let next { Remux.stop(next) }; return }
            case .webPage:
                Diagnostics.shared.record(.warning, "player.webpage", "a web page, not a video host=\(url.host() ?? "-") source=\(channel.historyContext?.sourceKey ?? "-")")
                if self.tryNextLine(after: failure) { return }
                let details = PlaybackFailure.describe(failure, host: url.host()).details
                if self.tryCatalogFallback(after: failure, channel: channel, details: details) { return }
                self.loading = false; self.errorSymbol = "safari"
                self.errorDetails = details
                self.error = L10n.text("This link opens a web page, not a video: the source didn't turn it into a playable address. Try another line.")
                return
            case .nothing(let reason): Diagnostics.shared.record(.info, "player", "unopened link not rescued: \(reason)")
            }
            guard let next else { return rest() }
            self.retrying(via: "container")
            self.detachItem()
            self.configure(channel, url: next, generation: active)
            if next != url { self.externalSubtitles.playing(next); self.automatic = next }
        }
        return true
    }

    /// Fresh links to the file of `channel`, a catalog episode playing or queued, once its link expires (`LinkRenewal`).
    private func renewal(for channel: Channel, length: Int?, name: String) -> (@Sendable () async -> CloudStreams.Source?)? {
        guard renewLink != nil, channel.historyContext != nil, !LiveCatalog.isRoom(channel.url) else { return nil }
        let renewal = linkRenewals[channel.url] ?? LinkRenewal { [weak self] in
            guard let fresh = await self?.renewLink?(channel) else { return nil }
            return (fresh.url, fresh.headers)
        }
        if linkRenewals.count > 4 { linkRenewals.removeAll() }
        linkRenewals[channel.url] = renewal
        return renewal.renewal(length: length, name: name)
    }

    /// A fresh address for `channel`, a catalog episode playing a live FLV stream, once its connection ends
    /// (`FLVLive.Renew`): the episode resolved again by its source, as `renewal(for:)` does for a file. A Live TV room
    /// asks its platform again in `retryLive` instead.
    private func liveRenewal(for channel: Channel) -> FLVLive.Renew? {
        guard renewLink != nil, channel.historyContext != nil, !LiveCatalog.isRoom(channel.url) else { return nil }
        return { [weak self] in
            guard let fresh = await self?.renewLink?(channel) else { return nil }
            let address = (try? await EmbeddedJarHost.shared.recoverProxy(fresh.url)) ?? fresh.url
            return (address, fresh.headers)
        }
    }

    /// Lets the HLS proxy the stream plays through renew a live playlist in place when its server refuses a reload (an
    /// expired signature; `HLSProxy.renewsLive(with:)`), from where the address came: the Live TV room's platform, or the
    /// catalog episode's source (`renewLink`). The item plays on. When the fresh address isn't the same stream, or none
    /// comes, AVPlayer gets the refusal and the failure chain runs as before (`retryLive` opens a room again).
    /// Not a retry rung: nothing is replaced, and it happens once the item reads a live window, so `PlayAttempt` doesn't
    /// count it. A stream AVPlayer reads directly (a room on iPhone, iPad and Apple TV) has no proxy and isn't renewed.
    private func renewLive(_ adapter: HLSProxy, channel: Channel, generation active: UUID) {
        let room = liveRoom
        var renewable = room != nil || (renewLink != nil && channel.historyContext != nil)
        #if DEBUG
        renewable = renewable || UserDefaults.standard.string(forKey: "qaLiveRenewal") != nil
        #endif
        guard renewable else { return }
        Task { await adapter.renewsLive { [weak self] in await self?.renewedLiveAddress(for: channel, room: room, generation: active) } }
    }

    private func renewedLiveAddress(for channel: Channel, room: Channel?, generation active: UUID) async -> (url: URL, headers: [String: String])? {
        guard generation == active else { return nil }
        var fresh: Channel?
        #if DEBUG
        // `-qaLiveRenewal <address>`: the fresh address is that address's answer, as a room's platform would give it.
        if let address = UserDefaults.standard.string(forKey: "qaLiveRenewal").flatMap(URL.init(string:)) {
            var request = URLRequest(url: address); request.cachePolicy = .reloadIgnoringLocalCacheData
            if let (data, _) = try? await URLSession.shared.data(for: request),
               let url = URL(string: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil {
                fresh = Channel(name: channel.name, group: channel.group, url: url, headers: channel.headers)
            }
            return generation == active ? fresh.map { (url: $0.url, headers: $0.headers.merging(CloudStreams.playlistHeaders(for: $0.url) ?? [:]) { $1 }) } : nil
        }
        #endif
        if let room { fresh = try? await LiveCatalog.resolve(room).channel }
        else if channel.historyContext != nil { fresh = await renewLink?(channel) }
        guard generation == active, let fresh else { return nil }
        return (url: fresh.url, headers: fresh.headers.merging(CloudStreams.playlistHeaders(for: fresh.url) ?? [:]) { $1 })
    }

    /// Clears the failure state immediately while asking the source for a fresh link on Retry (#1642).
    func beginRetry() {
        error = nil; errorDetails = nil; errorSymbol = "play.slash.fill"; switchNotice = nil
        loading = true; showsPicture = false; openedAt = .now
    }

    /// Shows the waiting state while switching to another line of the same episode (#2560).
    /// Keeps any earlier `errorDetails` (or records `preservingDetails`) so if the switch itself fails to resolve,
    /// the viewer still sees the technical details from the original playback failure.
    func beginLineSwitch(to line: String, failedFlag: String? = nil, preservingDetails details: String? = nil) {
        let target = line.isEmpty ? L10n.text("another line") : line
        if let details { errorDetails = details }
        error = nil; errorSymbol = "play.slash.fill"; loading = true
        if let failed = failedFlag, !failed.isEmpty {
            switchNotice = L10n.text("%@ didn't play. Trying %@.", failed, target)
        } else {
            switchNotice = L10n.text("Trying %@…", target)
        }
    }

    /// The viewer picked another of the source's qualities in the player (`Store.switchQuality`): this stream stops,
    /// so its sound doesn't play on under the waiting screen, and the wait names the quality coming.
    func beginQualitySwitch(to name: String) {
        player.pause()
        detachItem(); observation = nil
        beginLineSwitch(to: name)
        // The waiting screen, as Try Again shows it, rather than the stopped picture.
        showsPicture = false; openedAt = .now
        Diagnostics.shared.record(.info, "player", "catalog quality switch to \(name)")
    }

    /// Tries the next safe line of the same catalog episode (bounded by `PlaybackLineFallback`), returning true if
    /// a switch started (#2560). Offline failures affect every line and never trigger an automatic switch.
    private func tryCatalogFallback(after failure: Error?, channel: Channel, details: String? = nil) -> Bool {
        guard PlaybackFailure.describe(failure).allowsAutomaticLineSwitch else { return false }
        guard let next = onFallbackLine?() else { return false }
        retrying(via: "catalog-line")
        detachItem(); observation = nil
        beginLineSwitch(to: next, failedFlag: channel.historyContext?.episodeFlag, preservingDetails: details)
        Diagnostics.shared.record(.warning, "player", "catalog line failed \(failure.map(Self.describe) ?? "-"); switching to \(next)")
        return true
    }

    /// The other line could not be resolved either: show why instead of loading forever, keeping earlier technical details.
    func lineSwitchFailed(_ message: String) {
        guard switchNotice != nil else { return }
        switchNotice = nil; error = message; loading = false
    }

    /// Drives keep originals as uploaded. One that couldn't be repackaged for AVPlayer: switch to the drive's
    /// transcoded line, or stop loading and show an error instead of leaving the spinner running.
    private func handleUnplayableMatroska() {
        if let line = onUnplayableFile?() {
            Diagnostics.shared.record(.warning, "player", "mkv original; switching to line=\(line)")
            switchNotice = L10n.text("The original file is MKV, which Apple devices can't play, so the %@ line is playing instead.", line)
            return
        }
        Diagnostics.shared.record(.warning, "player", "mkv original; no transcoded line")
        error = L10n.text("This video is an MKV file, which Apple devices can't play."); loading = false
    }

    /// The speed picked in a player's menu (or by the assistant): this title's speed from now on (#3813).
    func setSpeed(_ speed: Float) {
        // A Watch Together room keeps everyone at one speed (`WatchTogether.tick`): a pick here used to be put back
        // half a second later without a word (#11034).
        if roomSpeed != nil {
            if speed != 1 { WatchTogether.shared.speedKept() }
            return
        }
        clearBoost()
        setDefaultSpeed(speed)
        mpv?.setSpeed(speed)
        if player.rate != 0 {
            // As a hold's speed does (`applyBoost`, #1457): with video buffered ahead, straight
            // on at the new speed. A plain `rate` lets AVPlayer first wait to judge whether the
            // download keeps up at it, which held the picture on every speed-up (#11768).
            if player.timeControlStatus == .playing, (bufferedAhead() ?? 0) >= 1 {
                player.playImmediately(atRate: player.defaultRate)
            } else {
                player.rate = player.defaultRate
            }
        }
        if let skipScope, !isLive { TitleSpeed.remember(speed, for: skipScope, defaults: skipDefaults) }
    }

    /// The speed a Watch Together room keeps this player at, whatever was chosen for the title: everyone at one speed, a
    /// little faster or slower while it catches up. Nil outside a room. Quiet: no label, and nothing is remembered.
    private(set) var roomSpeed: Float?
    func followRoom(at speed: Float?) {
        if roomSpeed != speed { roomSpeed = speed }
        let rate = speed ?? chosenSpeed
        if let mpv { if mpv.speed != rate { mpv.setSpeed(rate) } }
        else if player.rate != 0, player.rate != rate { player.rate = rate }
    }

    /// The fastest the item plays (`PlaybackSpeed.withoutFastForward` for one that can't fast-forward), or nil.
    private(set) var speedLimit: Float?
    /// The speed chosen in the menu while the item plays slower (`speedLimit`); nil while it plays as chosen.
    private(set) var speedWanted: Float?
    /// The speed chosen in the menu. AVPlayer's default rate, which `play()` starts at, follows it as far as the
    /// item allows, and goes back up to it with the next item that can play faster. Observed, so the menus show a
    /// title's own speed once its episode begins (#3813).
    private(set) var chosenSpeed: Float = 1
    @ObservationIgnored private var speedLimitObservations: [NSKeyValueObservation] = []
    private func setDefaultSpeed(_ speed: Float) {
        let playable = PlaybackSpeed.playable(speed, limit: speedLimit)
        speedWanted = playable < speed ? speed : nil
        player.defaultRate = playable
        if chosenSpeed != speed { chosenSpeed = speed }
    }
    /// Whether the item can play faster than 2× is known once it is ready: a slideshow at 3× from an HLS stream without
    /// I-frame playlists (#2550, #2679) becomes 2×, and a file gets the chosen speed back.
    private func followSpeedLimit() {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let limit = PlaybackSpeed.limit(fastForward: item.canPlayFastForward)
        guard limit != speedLimit else { return }
        let chosen = chosenSpeed
        speedLimit = limit
        setDefaultSpeed(chosen)
        if let limit { Diagnostics.shared.record(.info, "player", "speed up to \(limit)x: no fast forward") }
        if let boostAsked { throttle = SpeedBoost.Throttle(wanted: Double(PlaybackSpeed.playable(boostAsked, limit: limit))) }
        if throttle != nil { applyBoost() } else if player.rate != 0, player.rate != player.defaultRate { player.rate = player.defaultRate }
    }

    /// Another rate while the picture is held (`SpeedBoost`); nil plays at the chosen speed again. It never becomes
    /// the chosen speed, so the speed menu and a later play keep the one picked there. Pausing ends it.
    /// Up to 4×, or 2× for an item that can't fast-forward (`speedLimit`). A connection too slow for it holds it lower
    /// (`SpeedBoost.Throttle`, issue #364); `boostWanted` is then the rate the hold asked for, and `boostAtLimit`
    /// tells which of the two holds it back.
    private(set) var boost: Float?
    private(set) var boostWanted: Float?
    private(set) var boostAtLimit = false
    @ObservationIgnored private var boostAsked: Float?
    @ObservationIgnored private var throttle: SpeedBoost.Throttle?
    func setBoost(_ rate: Float?) {
        guard rate == nil || !paused else { return }
        boostAsked = rate
        throttle = rate.map { SpeedBoost.Throttle(wanted: Double(PlaybackSpeed.playable($0, limit: speedLimit)), after: throttle) }
        applyBoost()
    }
    private func applyBoost() {
        boost = throttle.map { Float($0.rate) }
        boostWanted = boost.flatMap { rate in boostAsked.flatMap { $0 > rate ? $0 : nil } }
        boostAtLimit = boostWanted != nil && throttle?.limited == false
        // mpv and AetherEngine play in AVPlayer's place, whose rate stays 0, so a hold never sped them up (#7887): the
        // hold's speed is theirs, and the chosen speed again once it ends.
        if let mpv {
            let rate = boost ?? chosenSpeed
            if mpv.speed != rate { mpv.setSpeed(rate) }
            return
        }
        guard player.rate != 0 else { return }
        let rate = boost ?? player.defaultRate
        // With video buffered ahead, straight on at the new speed (#1457): a plain `rate` lets AVPlayer first wait
        // to judge whether the download keeps up at it, which would hold the picture and sound as a hold begins
        // or ends. A buffer that runs out still stops to buffer, and the throttle then steps the speed down.
        if player.timeControlStatus == .playing, (bufferedAhead() ?? 0) >= 1 { player.playImmediately(atRate: rate) }
        else { player.rate = rate }
    }
    /// Seconds of video loaded past the playhead, including any read-ahead a cloud stream already holds in memory.
    /// Nil when AVPlayer reports no loaded range around the playhead and no cloud cache is ahead (#2175).
    private func bufferedAhead() -> Double? {
        guard let item = player.currentItem else { return nil }
        let now = player.currentTime().seconds
        let ranges = item.loadedTimeRanges.map { range -> (start: Double, end: Double) in
            let value = range.timeRangeValue
            return (value.start.seconds, CMTimeRangeGetEnd(value).seconds)
        }
        let itemAhead = SpeedBoost.bufferedAhead(ranges: ranges, at: now)
        let cloudAhead = automatic.map(CloudStreams.bufferedAhead(for:)) ?? 0
        if let itemAhead { return itemAhead + cloudAhead }
        return cloudAhead > 0 ? cloudAhead : nil
    }
    /// Seconds of video in ahead of the play position, fed to `openingStart` once a second. Before the first frame,
    /// once the video comes in clearly faster than it plays, AVPlayer is asked for a short buffer and starts on it
    /// instead of waiting for the whole first segment and more (#3796). Not for a live stream, which has no margin to
    /// spare, nor for a stream that sets its own buffer or reads through the app (`CloudStreams`, `Remux`).
    private func startEarlyIfKeepingUp(_ item: AVPlayerItem, streamed: Bool) -> TimeInterval {
        let ahead = bufferedAhead() ?? 0
        let keepingUp = openingStart.update(loaded: ahead, now: ProcessInfo.processInfo.systemUptime)
        guard keepingUp, !showsPicture, !openingBuffer, !isLive, !streamed, item.preferredForwardBufferDuration == 0 else { return openingStart.loaded }
        openingBuffer = true
        item.preferredForwardBufferDuration = OpeningStart.buffer
        Diagnostics.shared.record(.info, "player", String(format: "opening buffer=%.0fs loaded=%.1fs pace=%.2fx", OpeningStart.buffer, ahead, openingStart.pace ?? 0.0))
        return openingStart.loaded
    }
    /// Back to AVPlayer's own buffer choice once the early start plays: the short one would keep it from reading ahead.
    private func endOpeningBuffer() {
        guard openingBuffer else { return }
        openingBuffer = false
        item?.preferredForwardBufferDuration = 0
    }
    private func clearBoost() {
        throttle = nil; boostAsked = nil; boost = nil; boostWanted = nil; boostAtLimit = false
        // mpv and AetherEngine keep the hold's speed until told otherwise (`applyBoost`).
        if let mpv, mpv.speed != chosenSpeed { mpv.setSpeed(chosenSpeed) }
    }
    /// Once a second while a hold plays faster than normal: slower before the buffered video runs out, and faster
    /// again while the download keeps up.
    private func throttleBoost(_ item: AVPlayerItem) {
        guard var throttle, throttle.wanted > 1, player.rate != 0, item.status == .readyToPlay else { return }
        let ahead = bufferedAhead()
        let now = player.currentTime().seconds
        let remaining = item.duration.isNumeric && now.isFinite ? max(0, item.duration.seconds - now) : .infinity
        // Only a buffer that ran out counts: AVPlayer also waits a moment to judge a new speed (#796).
        let stalled = player.timeControlStatus == .waitingToPlayAtSpecifiedRate && player.reasonForWaitingToPlay == .toMinimizeStalls
        throttle.update(ahead: ahead, waiting: stalled, remaining: remaining)
        let changed = throttle.rate != self.throttle?.rate
        self.throttle = throttle
        guard changed else { return }
        Diagnostics.shared.record(.info, "player", "hold speed \(throttle.rate)x of \(throttle.wanted)x ahead=\(ahead.map { "\(Int($0))s" } ?? "-")")
        applyBoost()
    }
    #if DEBUG
    /// `-qaRateLog 1`: once a second, the speed AVPlayer plays at and how the picture keeps up with it.
    private func logRate(_ item: AVPlayerItem) {
        let video = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .video }
        let event = item.accessLog()?.events.last
        let status = player.timeControlStatus == .playing ? "playing" : player.timeControlStatus == .paused ? "paused" : "waiting(\(player.reasonForWaitingToPlay?.rawValue ?? "-"))"
        Diagnostics.shared.record(.info, "player.rate", String(format: "at=%.2f rate=%.2f default=%.2f %@ fps=%.1f dropped=%ld ahead=%@ ff=%@ pitch=%@",
            player.currentTime().seconds, player.rate, player.defaultRate, status, video?.currentVideoFrameRate ?? -1, event?.numberOfDroppedVideoFrames ?? -1,
            bufferedAhead().map { String(format: "%.1f", $0) } ?? "-", item.canPlayFastForward ? "yes" : "no", item.audioTimePitchAlgorithm.rawValue))
    }
    #endif
    /// A new generation is a new play: any sound held for the last one's picture comes back (#3582).
    private var generation = UUID() {
        didSet {
            releaseSound()
            silentStallMPVFallback.reset()
        }
    }
    init() {
        let player = SwapSafePlayer()
        #if !os(macOS)
        _ = Self.routeLog
        #endif
        player.volume = PlaybackSession.storedVolume()
        volume = player.volume
        // Start Muted (#6137): before the first frame plays, so nothing is heard even for a moment.
        if PlayerStartMuted.isOn { player.isMuted = true; muted = true }
        // An episode ends paused on its last frame; only a queued next episode makes the queue move on.
        player.actionAtItemEnd = .pause
        #if DEBUG
        // `-qaMute 1`: QA runs on a shared Mac play silently.
        if UserDefaults.standard.bool(forKey: "qaMute") { player.isMuted = true }
        #if os(iOS) || os(tvOS)
        // `-qaPauseInBackground 1`: pause when the app leaves the screen and play when it is back, as a viewer
        // who pauses and locks the phone does; a paused app is suspended and loses its listening sockets.
        if UserDefaults.standard.bool(forKey: "qaPauseInBackground") {
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                Diagnostics.shared.record(.info, "player", "qa background pause at=\(Int(player.currentTime().seconds))s")
                player.pause()
            }
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Diagnostics.shared.record(.info, "player", "qa active play at=\(Int(player.currentTime().seconds))s")
                player.play()
            }
        }
        #endif
        // `-qaSubtitleStyle <JSON>` saves that subtitle style, as Settings › Subtitle Style does.
        if let json = UserDefaults.standard.string(forKey: "qaSubtitleStyle"),
           let style = try? JSONDecoder().decode(SubtitleStyle.self, from: Data(json.utf8)) { style.save() }
        #endif
        self.player = player
        enhancer = VideoEnhancer(player: player)
        #if os(macOS)
        headphoneUnplugPause.onUnplug = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem != nil, self.player.rate > 0 else { return }
                self.player.pause()
            }
        }
        #endif
        queueObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A new item starts its own clock: its start is no jump.
                self.clockMark = nil
                self.subtitles.follow(self.player.currentItem)
                self.queueMoved()
            }
        }
        // An item's speed limit (`followSpeedLimit`) is known once it is ready, for every episode the queue plays.
        speedLimitObservations = [
            player.observe(\.currentItem?.status, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.followSpeedLimit() }
            },
            player.observe(\.currentItem?.canPlayFastForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.followSpeedLimit() }
            },
        ]
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaRateLog") {
            speedLimitObservations.append(player.observe(\.timeControlStatus, options: [.new]) { player, _ in
                Diagnostics.shared.record(.info, "player.rate", "status=\(player.timeControlStatus.rawValue) reason=\(player.reasonForWaitingToPlay?.rawValue ?? "-") rate=\(player.rate)")
            })
        }
        #endif
        // A style chosen while a video plays (the Mac shows Settings beside the player) also reaches AVPlayer's own
        // subtitles, drawn in Picture in Picture.
        styleObserver = NotificationCenter.default.addObserver(forName: SubtitleStyle.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let rules = Self.subtitleRules()
                for item in self.player.items() { item.textStyleRules = rules }
            }
        }
        // Settings' Primary Subtitle Delay: the starting point of a show the Sync panel hasn't adjusted.
        delayObserver = NotificationCenter.default.addObserver(forName: SubtitleDelay.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync.defaultChanged() }
        }
        // The Sleep Timer (#1198): the sound fades and the video pauses; End of Episode holds the next episode back.
        sleepObservers = [
            NotificationCenter.default.addObserver(forName: SleepTimer.fired, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleepTimerFired() }
            },
            NotificationCenter.default.addObserver(forName: SleepTimer.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.followSleepTimer() }
            },
        ]
        // Any jump, from our controls or from AVKit's own scrubber on the Mac and Apple TV (`resumeAfterJump`).
        jumpObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main) { [weak self] note in
            let jumped = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, self.mpv == nil, let jumped, let item = self.player.currentItem, ObjectIdentifier(item) == jumped else { return }
                let seconds = self.player.currentTime().seconds
                if self.clockMark?.jumped(to: seconds, at: ProcessInfo.processInfo.systemUptime) == true { self.resumeAfterJump() }
                self.markClock()
            }
        }
        #if !os(macOS)
        // Leaving the app pauses the video, and soon after the system suspends the app, which closes its connections and
        // the loopback servers some videos play through: coming back, the video loaded all over again (#1388). The app
        // stays awake for the half minute the system allows, so a quick look at another app comes back to it as it was.
        backgroundObservers = [
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem != nil else { return }
                    self.backgroundGrace.hold()
                }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.backgroundGrace.release() }
            },
        ]
        #endif
        #if os(iOS)
        // AirPlay chosen while a video plays (`followAirPlay`), and in the log where the picture went: a report of AirPlay
        // with sound alone said nothing of it (#1941).
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem != nil else { return }
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
                if outputs != self.loggedRoute {
                    self.loggedRoute = outputs
                    let reach = self.attached.map { "\(CastRelay.airPlayReach($0.url))" } ?? "-"
                    Diagnostics.shared.record(.info, "player", "route outputs=\(outputs) external=\(self.player.isExternalPlaybackActive) "
                        + "allowed=\(self.player.allowsExternalPlayback) reach=\(reach)")
                }
                self.airPlayRouteChanged()
            }
        }
        // A call pauses the player and deactivates the session; nothing resumed it afterwards, in
        // picture-in-picture above all (#7424). Music and read-aloud already listen; video did not.
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            // The notification isn't Sendable: its values are read here, before the main-actor closure.
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem != nil,
                      let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.player.timeControlStatus != .paused
                case .ended:
                    if self.wasPlayingBeforeInterruption, options.contains(.shouldResume),
                       self.player.timeControlStatus == .paused {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        self.player.play()
                    }
                    self.wasPlayingBeforeInterruption = false
                @unknown default: break
                }
            }
        }
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
            let active = player.isExternalPlaybackActive
            Task { @MainActor [weak self] in
                Diagnostics.shared.record(.info, "player", "external playback active=\(active)")
                self?.restoreLocalHLSAfterAirPlay()
            }
        }
        #if DEBUG
        let qaRoute = UserDefaults.standard.double(forKey: "qaAirPlayRoute")
        if qaRoute > 1 {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(qaRoute))
                Self.qaAirPlayChosen = true
                NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
            }
        }
        #endif
        #elseif os(tvOS)
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followAirPlaySpeaker() }
        }
        #if DEBUG
        // `-qaAirPlayRoute <seconds>` (more than 1): as if the sound went to an AirPlay speaker that long after the player
        // was set up, which the simulator can't do.
        let qaRoute = UserDefaults.standard.double(forKey: "qaAirPlayRoute")
        if qaRoute > 1 {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(qaRoute))
                Self.qaAirPlayChosen = true
                NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
            }
        }
        #endif
        #endif
        // How warm the device gets while something plays, in the log, so a report of heat says what was on (#1428).
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordThermalState() }
        }
        externalSubtitles.cues = subtitles
        externalSubtitles.secondaryCues = secondarySubtitles
        // The assistant translating subtitles is told the video's name: names and terms come out right.
        let title: () -> String? = { [weak self] in self?.playing.map { $0.historyContext?.videoName ?? $0.name } }
        subtitles.videoTitle = title
        secondarySubtitles.videoTitle = title
        subtitles.secondary = secondarySubtitles
        externalSubtitles.player = player
        externalSubtitles.engineNativeShowing = { [weak self] in self?.mpv.map { $0.selectedSubtitle != nil } }
        externalSubtitles.changed = { [weak self] in self?.followSubtitleDelay() }
        // Generate Subtitles listens ahead of wherever playback is, in whichever engine plays (#6337).
        externalSubtitles.generated.position = { [weak self] in self?.currentSeconds }
        externalSubtitles.generated.isLive = { [weak self] in self?.isLive ?? true }
        subtitles.mediaSelectionChanged = { [weak self] in self?.mediaTracks.selectionChanged() }
        subtitles.nativeChosen = { [weak self] in self?.externalSubtitles.nativeChosen() }
        subtitles.clockChanged = { [weak self] in self?.followSubtitleDelay() }
        secondarySubtitles.clockChanged = { [weak self] in self?.followSubtitleDelay() }
        sync.external = externalSubtitles
        sync.changed = { [weak self] commit in
            self?.followSubtitleDelay()
            if let self { self.mpv?.setSoundDelay(self.sync.sound, commit: commit) }
        }
        followSubtitleDelay()
    }
    private var styleObserver: NSObjectProtocol?
    private var sleepObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var backgroundObservers: [NSObjectProtocol] = []
    @ObservationIgnored private let backgroundGrace = BackgroundGrace(name: "Video")
    @ObservationIgnored private var thermalObserver: NSObjectProtocol?
    private func recordThermalState() {
        guard player.currentItem != nil else { return }
        let state = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        let seconds = player.currentTime().seconds
        Diagnostics.shared.record(.info, "player", "thermal=\(state) at=\(seconds.isFinite ? Int(seconds) : -1)s playing=\(player.timeControlStatus == .playing) "
            + "smoothing=\(enhancer.status.smoothing) upscaling=\(enhancer.status.upscaling) danmaku=\(!danmaku.isEmpty)")
    }
    @ObservationIgnored private var jumpObserver: NSObjectProtocol?
    @ObservationIgnored private var jumpResume: Task<Void, Never>?
    /// Where the clock was at the last jump notice or once-a-second sample: none before the first sample, so the
    /// seek that restores a saved place (which has its own start, `restorePositionIfNeeded`) isn't taken for one.
    /// Seconds spent waiting with enough loaded (`resumeIfReady`).
    @ObservationIgnored private var readyWaits = 0
    @ObservationIgnored private var clockMark: SeekResume.Clock?
    private func markClock() {
        let seconds = player.currentTime().seconds
        clockMark = seconds.isFinite
            ? SeekResume.Clock(seconds: seconds, at: ProcessInfo.processInfo.systemUptime,
                               rate: player.timeControlStatus == .playing ? Double(player.rate) : 0)
            : nil
    }
    /// For a while after a jump (a seek: `SeekResume.Clock` tells a rate change apart), plays as soon as a few seconds
    /// are in, rather than waiting for AVPlayer to predict the download will keep up (`SeekResume`, #1213). It looks
    /// five times a second, only until the player is paused or the time is up; live streams keep to their edge.
    private func resumeAfterJump() {
        jumpResume?.cancel()
        let active = generation
        jumpResume = Task { @MainActor [weak self] in
            let end = Date().addingTimeInterval(SeekResume.window)
            var nudge = SeekResume.Nudge()
            while Date() < end {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, self.generation == active, let item = self.player.currentItem,
                      self.player.timeControlStatus != .paused else { return }
                let reason = self.player.reasonForWaitingToPlay
                guard self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate, item.status == .readyToPlay,
                      !item.duration.isIndefinite, reason == .toMinimizeStalls || reason == .evaluatingBufferingRate else { continue }
                let now = self.player.currentTime()
                let loaded = item.loadedTimeRanges.lazy.map(\.timeRangeValue).first { CMTimeRangeContainsTime($0, time: now) }
                let ahead = loaded.map { CMTimeRangeGetEnd($0).seconds - now.seconds } ?? 0
                guard SeekResume.shouldPlay(ahead: ahead, remaining: item.duration.seconds - now.seconds),
                      nudge.shouldPlay(position: now.seconds, ahead: ahead, now: ProcessInfo.processInfo.systemUptime) else { continue }
                Diagnostics.shared.record(.info, "player", "jump resume ahead=\(String(format: "%.1f", ahead))s")
                self.player.playImmediately(atRate: self.player.rate)
            }
        }
    }
    @ObservationIgnored private var delayObserver: NSObjectProtocol?
    /// Shows delayed subtitle lines at the player's clock (`SubtitleCues.advance`), only while a delay is set.
    @ObservationIgnored private var subtitleTimeObserver: Any?
    /// Subtitles moved earlier or later (#599, #6030) reach the screen on a tenth-of-a-second clock rather than on the
    /// once-a-second sample: the Sync panel moves them a tenth at a time. A subtitle file the app shows itself (#576)
    /// has a twentieth-of-a-second one, so its lines are on time to a frame or so. Otherwise the lines go up as AVPlayer
    /// hands them over, so no clock runs: it would only wake the main thread.
    private func followSubtitleDelay() {
        let delay = sync.subtitles
        if let mpv {
            // mpv draws the file's own subtitles with their delay; lines the app draws (a file beside the video)
            // follow its clock, and the file's own are off while one of those shows.
            mpv.setSubtitleDelay(delay)
            mpv.subtitleClock = subtitles.needsClock || secondarySubtitles.needsClock
                ? { [weak self] time in self?.subtitles.advance(to: time) } : nil
            if externalSubtitles.selected != nil, mpv.selectedSubtitle != nil { mpv.selectSubtitle(nil) }
        }
        // AVPlayer's own lines: early ones are handed over ahead of their time, and while the Sync panel is open the
        // lines to come are too, for its list.
        subtitles.setDelay(mpv == nil ? delay : 0, lookAhead: mpv == nil && sync.panelOpen ? 10 : 0)
        let interval: Double? = subtitles.needsClock ? 0.05 : subtitles.delay != 0 || subtitles.ahead > 0 ? 0.1 : nil
        guard interval != subtitleClockInterval else { return }
        if let observer = subtitleTimeObserver { player.removeTimeObserver(observer); subtitleTimeObserver = nil }
        subtitleClockInterval = interval
        guard let interval else { return }
        subtitleTimeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: interval, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.subtitles.advance(to: time.seconds) }
        }
    }
    @ObservationIgnored private var subtitleClockInterval: Double?
    let mediaTracks = MediaTracks()
    @ObservationIgnored private var subtitleScope: String?
    /// The source the video plays from, as subtitle and audio picks are remembered for it (#6818).
    @ObservationIgnored private(set) var trackSource: String?

    private static func subtitleScope(for channel: Channel) -> String? {
        if let scope = channel.historyContext?.id ?? channel.skipScope { return scope }
        if channel.url.scheme == DownloadLibrary.scheme, let id = channel.url.host(),
           let download = DownloadLibrary.shared.item(id: id) {
            return "download:" + DownloadShow.key(for: download)
        }
        return nil
    }

    /// Selects a detailed audio option from the Audio menu, remembered for the next episode (#2388, #2184).
    func chooseAudioTrack(_ option: AVMediaSelectionOption, in group: AVMediaSelectionGroup) {
        guard let item, player.currentItem === item, let tracks = mediaTracks.audio, tracks.group == group,
              tracks.options.contains(option) else { return }
        guard item.currentMediaSelection.selectedMediaOption(in: group) != option else { return }
        let description = tracks.options.firstIndex(of: option).map { tracks.descriptions[$0] }
        mediaTracks.select(option, in: tracks)
        AudioChoice.remember(description, for: subtitleScope, source: trackSource)
    }

    /// A menu action, including one from AVKit's tvOS delegate. Automatic selections never write a preference.
    func chooseSubtitle(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        if let audio = mediaTracks.audio, audio.group == group {
            // AVKit has already switched; only remember the viewer's pick (#2184).
            if let option, let index = audio.options.firstIndex(of: option) {
                AudioChoice.remember(audio.descriptions[index], for: subtitleScope, source: trackSource)
            }
            mediaTracks.selectionChanged()
            return
        }
        guard let item, player.currentItem === item, let tracks = mediaTracks.legible, tracks.group == group else { return }
        let description: TrackLabel.Option?
        if let option {
            guard let index = tracks.options.firstIndex(of: option) else { return }
            description = tracks.descriptions[index]
        } else {
            guard group.allowsEmptySelection else { return }
            description = nil
        }
        if item.currentMediaSelection.selectedMediaOption(in: group) != option { mediaTracks.select(option, in: tracks) }
        externalSubtitles.viewerChoseNative()
        SubtitleChoice.remember(description, for: subtitleScope, source: trackSource)
    }

    /// A missing track may fall back for this episode, and a video with no remembered pick takes the viewer's
    /// subtitle priority when one is saved (#8289). Only the viewer can change the remembered choice.
    private func restoreSubtitleChoice(_ item: AVPlayerItem, tracks: MediaTracks.Group?, scope: String?, source: String?) -> Bool {
        guard let preference = SubtitleChoice.preference(for: scope, source: source) else {
            return applySubtitlePriority(item, tracks: tracks)
        }
        let option: AVMediaSelectionOption?
        switch preference {
        case .off:
            guard let tracks else { return true }
            guard tracks.group.allowsEmptySelection else { return false }
            option = nil
        case .track(let choice):
            guard let tracks, let index = choice.match(tracks.descriptions, in: scope) else {
                return applySubtitlePriority(item, tracks: tracks)
            }
            option = tracks.options[index]
        }
        if let group = tracks?.group, item.currentMediaSelection.selectedMediaOption(in: group) != option {
            item.select(option, in: group)
        }
        return true
    }

    /// With an order saved in Settings › Subtitle Priority (#8289), the embedded track of the first kind in that
    /// order is selected when the viewer has no pick of their own for this title. Never writes a pick.
    private func applySubtitlePriority(_ item: AVPlayerItem, tracks: MediaTracks.Group?) -> Bool {
        guard let tracks, !tracks.options.isEmpty, let list = SubtitlePriorityList.automatic(),
              let index = list.best(Array(tracks.options.indices), descriptor: { SubtitlePriority.Descriptor(tracks.descriptions[$0]) })
        else { return false }
        if item === self.item, !externalSubtitles.acceptsEmbedded(.init(tracks.descriptions[index]), list: list) {
            if tracks.group.allowsEmptySelection { item.select(nil, in: tracks.group) }
            return false
        }
        let option = tracks.options[index]
        if item.currentMediaSelection.selectedMediaOption(in: tracks.group) != option {
            item.select(option, in: tracks.group)
        }
        let kind = SubtitlePriority.classify(SubtitlePriority.Descriptor(tracks.descriptions[index]))
        Diagnostics.shared.record(.info, "subtitles", "priority pick kind=\(kind.rawValue) index=\(index)")
        return false // Only remembered picks suppress automatic files.
    }

    /// A missing track may fall back for this episode. Only the viewer can change the remembered choice.
    private func restoreAudioChoice(_ item: AVPlayerItem, tracks: MediaTracks.Group?, scope: String?, source: String?) -> Bool {
        guard let choice = AudioChoice.preference(for: scope, source: source) else { return false }
        guard let tracks, let index = choice.match(tracks.descriptions, in: scope) else { return false }
        let option = tracks.options[index]
        // Not a dub nothing here decodes (TrueHD in an MP4): that one would play silence (`PlayableSound`).
        guard option.isPlayable else { return false }
        if item.currentMediaSelection.selectedMediaOption(in: tracks.group) != option {
            item.select(option, in: tracks.group)
        }
        return true
    }

    /// The remembered dub of a file whose tracks AVFoundation offers no choice between. Only the viewer can change
    /// the remembered choice; `audioChoice` follows only the item playing, not one queued for later.
    private func restoreUngroupedAudioChoice(_ item: AVPlayerItem, choices: [UngroupedAudio.Choice], scope: String?, source: String?) -> Bool {
        guard let choice = AudioChoice.preference(for: scope, source: source), let id = choice.match(choices, in: scope) else { return false }
        guard UngroupedAudio.playing(item) != id else { return true }
        UngroupedAudio.play(id, in: item)
        if item === self.item { audioChoice = id }
        return true
    }

    /// Subtitle files beside the video, or added while it plays, that the app shows itself (#576).
    let externalSubtitles = ExternalSubtitles()
    /// The episode's subtitle and sound sync, kept per show (`PlaybackSync`, #6030, #6819, #6620).
    let sync = PlaybackSync()
    /// The subtitle lines the player's overlay draws (`SubtitleOverlay`).
    let subtitles = SubtitleCues()
    /// Shares the player's clock while keeping the second subtitle's source and timing independent.
    let secondarySubtitles = SubtitleCues(slot: .secondary)
    var secondarySubtitleTrack: String? { secondarySubtitles.secondaryTrackID }

    var secondarySubtitleTracks: [SubtitleCues.SecondaryTrack] {
        guard let item = player.currentItem, let url = (item.asset as? AVURLAsset)?.url else { return [] }
        let group = mediaTracks.legible
        return SubtitleCues.secondaryTracks(url).map { track in
            var track = track
            if let group, let option = group.group.options.first(where: {
                AVMetadataItem.metadataItems(from: $0.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).first?.stringValue == track.name
            }) ?? (group.group.options.indices.contains(track.position) ? group.group.options[track.position] : nil) {
                track.title = group.name(option)
            }
            return track
        }
    }

    func chooseSecondarySubtitleTrack(_ id: String?) {
        guard let id else {
            externalSubtitles.select(nil, in: .secondary)
            // Off is a choice too, remembered for this title as the main subtitle's is (#4168).
            SubtitleChoice.remember(nil, for: subtitleScope, source: trackSource, key: SubtitleChoice.secondaryKey)
            return
        }
        guard let track = secondarySubtitleTracks.first(where: { $0.id == id }) else { return }
        externalSubtitles.select(nil, in: .secondary)
        secondarySubtitles.showSecondaryTrack(track, timing: externalSubtitles.secondaryTiming, at: player.currentTime().seconds)
        SubtitleChoice.remember(secondaryDescription(track), for: subtitleScope, source: trackSource, key: SubtitleChoice.secondaryKey)
    }

    /// A secondary track as the remembered-choice record sees it: its own name, and the language the legible
    /// group gives the same track when it lists one.
    private func secondaryDescription(_ track: SubtitleCues.SecondaryTrack) -> TrackLabel.Option {
        let listed = mediaTracks.legible?.descriptions.first {
            ($0.title ?? $0.displayName) == track.title || $0.title == track.name
        }
        return TrackLabel.Option(displayName: track.title, language: listed?.language, title: track.name)
    }

    /// The remembered secondary subtitle, restored as the main one is: the same track by name in this title,
    /// else the first in its language. Only an embedded track — a subtitle file picked for the slot stays the
    /// viewer's to pick again. Nothing is restored over a choice already made for this episode.
    private func restoreSecondarySubtitleChoice(scope: String?) {
        guard secondarySubtitleTrack == nil, externalSubtitles.secondarySelected == nil,
              case .track(let choice) = SubtitleChoice.preference(for: scope, source: trackSource, key: SubtitleChoice.secondaryKey)
        else { return }
        let tracks = secondarySubtitleTracks
        let picked = tracks.first { $0.name == choice.name || $0.title == choice.name }
            ?? choice.language.flatMap { language in
                tracks.first { secondaryDescription($0).language == language }
            }
        guard let picked else { return }
        secondarySubtitles.showSecondaryTrack(picked, timing: externalSubtitles.secondaryTiming,
                                              at: player.currentTime().seconds)
    }

    /// The saved subtitle style as the rule AVPlayer lays over every subtitle cue it draws itself.
    private static func subtitleRules() -> [AVTextStyleRule] {
        AVTextStyleRule(textMarkupAttributes: SubtitleStyle.load().attributes).map { [$0] } ?? []
    }
    private var observation: NSKeyValueObservation?
    private var tracksObservation: NSKeyValueObservation?
    @ObservationIgnored private var observedAudioTracks: [CMPersistentTrackID] = []
    /// The legible options the late subtitle restore last ran for, per generation (#7713).
    @ObservationIgnored private var lateSubtitleRestore: (generation: UUID, options: [String])?
    private var failureObserver: NSObjectProtocol?
    private var preparation: Task<Void, Never>?
    /// The local HLS proxy the stream plays through, including ad filtering and recovery.
    private var proxy: HLSProxy?
    /// The retry rung this playback took (`retryThroughProxy`), until it plays or fails.
    private var rung: String?
    /// What `proxy` fetches: the stream's own address, for `rescueLink` when the proxy answered 495 for its certificate.
    private var proxyOrigin: URL?
    private var canRetryDirectHLS = false
    private var rungTried = false
    /// The session on screen, which casts from the Bilibili app control.
    static weak var current: PlaybackSession?
    private var startsFromLivePlaylist = false
    /// The live channel whose lines `lines` are, for remembering the line the viewer chooses (`LiveLineMemory`).
    private var lineScope: String?
    /// The lines in the playlists' order, and where each of `lines` is in it: the same order, unless the viewer sorts them
    /// by response time (#5516). What is remembered for the channel is kept by the playlists' order, so a position saved
    /// while they were sorted still means the same line once they aren't.
    @ObservationIgnored private var playlistLines: [Channel] = []
    private var lineOrder: [Int] = []
    /// Where the line playing is in the playlists' order: a programme's replay is asked for by the channel's own lines,
    /// each with an address of its own for it (`ProgramCatchup`).
    var playlistLine: Int { lineOrder.indices.contains(line) ? lineOrder[line] : line }
    /// `lines` are a replay's (catch-up): they open in the playlist's order, never by measured speed (#8326 review).
    @ObservationIgnored private var linesOfReplay = false
    /// The line playing was picked by the viewer (`choose(line:)`), not opened by itself or reached by a fallback: a
    /// lock keeps that owner, so an automatic line is automatic again once unlocked (#8326 review).
    @ObservationIgnored private var lineChosenByHand = false
    /// Whether the line that opened has really started playing, before it is remembered automatically (#8326 review).
    private var lineMemoryRevision = 0
    @ObservationIgnored private var livePlayCheck = LiveLineMemory.PlayCheck()
    func start(_ channel: Channel, livePlaylist: Bool = false) {
        Self.current = self
        // The queue has already moved on to this episode by itself; never swallow an explicit restart after an error.
        if let advanced, advanced == channel, error == nil { self.advanced = nil; return }
        startsFromLivePlaylist = livePlaylist && channel.replay == nil
        // A playlist's channel: its own lines, then (Merge Channels Across Playlists) the other playlists' lines of the
        // same name, less the ones Check Lines hid (`LiveLineIndex`). A live room's are its own.
        let all = startsFromLivePlaylist && !LiveCatalog.isRoom(channel.url)
            ? LiveLineIndex.shared.lines(for: channel, merging: LiveLineIndex.isOn, hidden: HiddenChannelLines().hidden(for: channel))
            : channel.lines
        // Quickest first when the viewer asked for it (#5516), from what was measured already; a replay's stay as they are.
        let sorts = channel.replay == nil && all.count > 1 && UserDefaults.standard.bool(forKey: LiveLineRanking.sortsKey)
        playlistLines = all.count > 1 ? all : []
        lineOrder = sorts ? LiveLineRanking.sortedIndices(all) { ChannelProbe.shared.cachedResult($0) } : Array(playlistLines.indices)
        lines = lineOrder.map { playlistLines[$0] }
        // Start on the line the viewer last chose for this channel, when it is still one of its lines (#7325): a first
        // FLV line can buffer without a picture while a later HLS line plays. Kept by the channel, not by a line, as
        // merged lines from other playlists carry their own source; a replay starts on its first line.
        lineScope = channel.replay == nil ? LiveLineMemory.scope(sourceID: channel.sourceID, group: channel.group, name: channel.name) : nil
        // The line chosen by hand or remembered from the last play (#7325, #8326); else the fastest line already
        // measured (Check Lines, the response times), without asking anything new. A replay takes no part in that
        // choice: the speeds were measured on the live addresses, so it starts on its first line.
        linesOfReplay = channel.replay != nil; lineChosenByHand = false
        let remembered = lineScope.flatMap { LiveLineMemory.startIndex(for: $0, lines: playlistLines, defaults: skipDefaults) }
            .flatMap { lineOrder.firstIndex(of: $0) }
        let start = LiveLineRanking.startIndex(remembered: remembered, lines: lines, replay: linesOfReplay,
                                               speed: { ChannelProbe.shared.cachedSpeed($0) })
        line = start; triedLines = [start]; slowLines = []
        // The remembered line, else the channel itself, unless Check Lines hid its first line.
        open(lines.indices.contains(start) ? lines[start] : all.first ?? channel)
        if sorts { measureUnmeasuredLines() }
    }

    /// Sorting by response time (#9991) only had what Check Lines or Response Times measured in the last five
    /// minutes: with nothing measured, every line tied and the list kept the playlists' order, so the switch
    /// looked as if it did nothing. Measure the lines with no answer left as the channel opens (the probe closes
    /// on the response head, three at a time), then list them quickest first around the line playing.
    private func measureUnmeasuredLines() {
        let unmeasured = playlistLines.filter { ChannelProbe.shared.cachedResult($0.url) == nil }
        guard !unmeasured.isEmpty else { return }
        let opened = playlistLines.map(\.url)
        Task { @MainActor [weak self] in
            _ = await ChannelLineCheck.check(unmeasured)
            guard let self, playlistLines.map(\.url) == opened,
                  UserDefaults.standard.bool(forKey: LiveLineRanking.sortsKey) else { return }
            let order = LiveLineRanking.sortedIndices(playlistLines) { ChannelProbe.shared.cachedResult($0) }
            guard order != lineOrder else { return }
            line = LiveLineRanking.remapped([line], from: lineOrder, to: order).first ?? line
            triedLines = Set(LiveLineRanking.remapped(Array(triedLines), from: lineOrder, to: order))
            slowLines = Set(LiveLineRanking.remapped(Array(slowLines), from: lineOrder, to: order))
            lineOrder = order
            lines = order.map { playlistLines[$0] }
        }
    }

    /// Plays line `index` of the live channel, as the viewer chose: the others are there to fall back on again.
    func choose(line index: Int) {
        guard lines.indices.contains(index), index != line else { return }
        Diagnostics.shared.record(.info, "player", "line \(index + 1)/\(lines.count) chosen")
        line = index; triedLines = [index]; slowLines = []; lineChosenByHand = true
        // Remember an explicit choice for next time (#7325); automatic fallbacks stay as they were.
        if let lineScope { LiveLineMemory.remember(lineOrder[index], of: playlistLines, scope: lineScope, defaults: skipDefaults); lineMemoryRevision += 1 }
        open(lines[index])
    }

    /// The channel's next line not tried since it was chosen, when this one failed or hasn't started (#679); false when
    /// there is none left. A line that played a while before it dropped leaves every line to try again. Once every
    /// other line was tried, one given up on only for loading slowly gets another turn.
    private func tryNextLine(after failure: Error?, reason: String? = nil) -> Bool {
        guard lines.count > 1 else { return false }
        if let readyAt = lineReadyAt, readyAt.duration(to: .now) > .seconds(60) { triedLines = [line]; slowLines = [] }
        let others = (1..<lines.count).map { (line + $0) % lines.count }
        let untried = others.filter { !triedLines.contains($0) }
        let candidates = untried.isEmpty ? others.filter { slowLines.contains($0) } : untried
        // Among the lines left, try the fastest one already measured, keeping the playlist's order for lines with
        // the same or no measurement (#8326); a replay keeps the playlist's order.
        guard let next = LiveLineRanking.fallbackOrder(candidates, lines: lines, replay: linesOfReplay,
                                                       speed: { ChannelProbe.shared.cachedSpeed($0) }).first else { return false }
        Diagnostics.shared.record(.warning, "player", "line \(line + 1)/\(lines.count) \(failure.map(Self.describe) ?? reason ?? "not ready"); trying line \(next + 1)")
        let failed = line
        line = next; triedLines.insert(next); slowLines.remove(next); lineChosenByHand = false
        // The same play goes on, on another line: one attempt, not one per line.
        let carried = attempt?.outcome == nil ? attempt : nil; attempt = nil
        open(lines[next])
        if let carried { attempt = carried }
        retrying(via: "line")
        note(L10n.text("Line %@ didn't play. Trying line %@.", "\(failed + 1)", "\(next + 1)"))
        return true
    }

    /// Remembers the line that actually started playing for this live channel (#8326): next time it starts on the
    /// line that worked instead of trying from the first. Only once the play is confirmed (`noteLivePlay`): an item
    /// that is ready but never shows a frame is not a line that worked. A manual choice or a locked line is never
    /// replaced (`LiveLineMemory.remember`); a replay has no live scope and is left alone, and in Incognito nothing is saved.
    private func rememberLiveLine() {
        guard let lineScope, lines.count > 1, lines.indices.contains(line) else { return }
        LiveLineMemory.remember(lineOrder[line], of: playlistLines, scope: lineScope, source: .automatic, defaults: skipDefaults)
        lineMemoryRevision += 1
    }

    /// What the player reports for the line playing (`LiveLineMemory.PlayCheck`): the line is remembered the first time
    /// AVPlayer plays with its picture shown, or mpv or AetherEngine draws its first frame, never on readiness alone.
    private func noteLivePlay(_ event: LiveLineMemory.PlayCheck.Event) {
        guard lineScope != nil, lines.count > 1 else { return }
        if livePlayCheck.note(event, line: line, attempt: generation) { rememberLiveLine() }
    }

    /// What is remembered for the live channel playing (#8326): read from the open profile's defaults, where the line
    /// itself is kept, and nil for a replay or a channel with one line.
    func rememberedLine() -> LiveLineMemory.Remembered? {
        _ = lineMemoryRevision
        guard let lineScope, lines.count > 1 else { return nil }
        return LiveLineMemory.remembered(for: lineScope, defaults: skipDefaults)
    }

    /// Locks the line playing now, or unlocks the remembered one, in the open profile's defaults (#8326).
    func setLineLocked(_ locked: Bool) {
        guard let lineScope, lines.count > 1 else { return }
        // The lock keeps who chose the line: one the viewer picked is manual, one that opened by itself or a fallback
        // reached stays automatic, so unlocking it lets the next line that plays be remembered again.
        if locked {
            LiveLineMemory.lock(lineOrder[line], of: playlistLines, scope: lineScope, source: lineChosenByHand ? .manual : .automatic,
                                defaults: skipDefaults)
        } else {
            LiveLineMemory.setLocked(false, for: lineScope, defaults: skipDefaults)
        }
        lineMemoryRevision += 1
    }

    /// Forgets the line remembered for the live channel playing, in the open profile's defaults (#8326).
    func forgetRememberedLine() {
        guard let lineScope else { return }
        LiveLineMemory.clear(lineScope, defaults: skipDefaults)
        lineMemoryRevision += 1
    }

    /// One look at a line that isn't ready yet (`LineWait`), with what the sampler last read: false once the watch is
    /// over, because the line is ready, failed, or gave way, or no other line is left to give way to.
    private func checkLine(_ wait: inout LineWait, told: inout Bool, generation activeGeneration: UUID) -> Bool {
        guard generation == activeGeneration, lineReadyAt == nil, error == nil else { return false }
        let verdict = wait.update(loaded: transfer.loaded, received: transfer.received, now: ProcessInfo.processInfo.systemUptime)
        let reading = String(format: "%.1fs in, pace %@", transfer.loaded, wait.pace.map { String(format: "%.2fx", $0) } ?? "-")
        guard case .next(let reason) = verdict else {
            if !told, wait.elapsed >= LineWait.deadline {
                told = true
                Diagnostics.shared.record(.info, "player", "line \(line + 1)/\(lines.count) still loading (\(reading)); waiting for it")
            }
            return true
        }
        if reason == .tooSlow { slowLines.insert(line) }
        if tryNextLine(after: nil, reason: "\(reason.rawValue) (\(reading))") { return false }
        Diagnostics.shared.record(.info, "player", "line \(line + 1)/\(lines.count) \(reason.rawValue); no other line left, staying")
        return false
    }

    private func open(_ channel: Channel) {
        replayReopenPaused = false
        savedDownload = channel.url.scheme == DownloadLibrary.scheme
        stop(); error = nil; errorDetails = nil; errorSymbol = "play.slash.fill"; loading = true; showsPicture = false; pictureReadiness.reset(); openedAt = .now; qualities = []; quality = nil; switchNotice = nil
        let live = channel.replay == nil && (startsFromLivePlaylist || LiveCatalog.isRoom(channel.url) || channel.group == L10n.text("Bilibili Live"))
        begin(channel, live: live)
        isLive = live
        // Live: a live room, or a channel of a live playlist (only on-demand episodes have a history context).
        attempt = PlayAttempt(live: live || channel.historyContext == nil, address: channel.url)
        liveRoom = LiveCatalog.isRoom(channel.url) ? channel : nil; liveReopen = LiveReopen(); liveRetrying = false; rangeRetried = false; rung = nil; rungTried = false; rescues = 0; pictureLookedAt = false; refusalRenewedAt = nil; detailRefresh.reset()
        stopRescue(); rescueAttempt = PlaybackRescue.Attempt()
        loopbackRecovered = nil; dropRecovery = PlaybackDropRecovery(); reopenedAfterDrop = false; recoveryPause.clear(); silentStall.reset(); stuckPlayback.reset()
        ErrorReports.shared.playing(live: isLive, format: channel.url.pathExtension, source: channel.historyContext?.sourceKey,
                                    danmaku: UserDefaults.standard.object(forKey: DanmakuPreference.key) == nil || UserDefaults.standard.bool(forKey: DanmakuPreference.key),
                                    sharper: UserDefaults.standard.bool(forKey: VideoEnhancement.upscaleKey))
        let activeGeneration = generation
        let liveChannel = live
        let preparingAt = ContinuousClock.now
        lineReadyAt = nil
        if lines.count > 1 {
            lineWatch = Task { [weak self] in
                var wait = LineWait(), told = false
                while !Task.isCancelled {
                    guard self?.checkLine(&wait, told: &told, generation: activeGeneration) == true else { return }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        Diagnostics.shared.record(.info, "player", "start name=\(channel.name) group=\(channel.group) url=\(channel.url.absoluteString) headers=\(channel.headers.keys.sorted().joined(separator: ","))")
        let serverPosition = serverPosition(channel)
        preparation = Task { [weak self] in
            guard let self else { return }
            // A live room becomes its current stream address now; the address expires.
            var channel = channel
            var liveQualities: [StreamQuality] = [], liveQuality: Int?
            if let (platform, id) = LiveCatalog.room(channel.url), let chat = LiveChats.make(platform, room: id, address: channel.url) { self.listen(chat, generation: activeGeneration) }
            // A playlist's channel that relays a platform's room has that room's chat (#10194).
            else if channel.historyContext == nil, channel.replay == nil, let chat = LiveChats.make(relayed: channel.url) { self.listen(chat, generation: activeGeneration) }
            #if DEBUG
            // `-qaFakeChat <per second>`: made-up chat on any video, as a busy live room's comes in (#4501, #5041, #5010).
            if QAFakeChat.rate > 0 { self.listen(QAFakeChat(), generation: activeGeneration) }
            #endif
            if LiveCatalog.isRoom(channel.url) {
                self.note(L10n.text("Finding the live stream"))
                do { (channel, liveQualities, liveQuality) = try await LiveCatalog.resolve(channel) }
                catch {
                    guard self.generation == activeGeneration, !Task.isCancelled else { return }
                    Diagnostics.shared.failure("player", "live room=\(channel.url.absoluteString)", error)
                    self.error = error.localizedDescription; self.loading = false; return
                }
            } else {
                // A Huya stream a playlist reaches through an FLV relay plays as HLS.
                channel = await LiveCatalog.playable(channel)
            }
            let expected = liveChannel ? await self.openExpected(channel, generation: activeGeneration) : nil
            guard self.generation == activeGeneration, !Task.isCancelled else { return }
            let prepared: Prepared
            do { prepared = if let expected { Prepared(url: expected) } else { try await self.prepare(channel, liveChannel: liveChannel) } }
            catch {
                guard self.generation == activeGeneration, !Task.isCancelled else { return }
                if self.tryNextLine(after: error) { return }
                let loopback = ["127.0.0.1", "localhost"].contains(channel.url.host() ?? "")
                let summary = PlaybackFailure.describe(error, host: channel.url.host(), isLoopback: loopback)
                if self.tryCatalogFallback(after: error, channel: channel, details: summary.details) { return }
                self.errorSymbol = summary.symbol; self.errorDetails = summary.details
                self.error = summary.message; self.loading = false; return
            }
            if let serverPosition, self.generation == activeGeneration { await self.applyServerPosition(serverPosition, channel: channel) }
            guard self.generation == activeGeneration, !Task.isCancelled else { return Self.stopAdapter(prepared) }
            // Drives keep originals as uploaded. One that couldn't be repackaged for AVPlayer: say so now, or
            // switch to the drive's transcoded line, instead of letting AVPlayer fail with a vague error.
            if prepared.matroska { self.handleUnplayableMatroska(); return }
            self.adoptHLSAdapter(prepared, channel: channel, generation: activeGeneration)
            let address = prepared.url
            let elapsed = preparingAt.duration(to: .now).components
            Diagnostics.shared.record(.info, "player", "prepared ms=\(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)")
            self.configure(channel, url: address, generation: activeGeneration)
            self.playing = channel; self.automatic = address
            self.externalSubtitles.begin(channel, playing: address)
            self.loadPartExtras(channel, generation: activeGeneration)
            self.qualities = liveQualities.isEmpty ? DashStreams.qualities(for: address) : liveQualities
            self.quality = liveQuality
            applyRememberedQuality()
            if DanmakuSource.has(channel.url) {
                let comments = await DanmakuSource.comments(for: channel.url) ?? []
                if self.generation == activeGeneration, !Task.isCancelled {
                    self.sourceDanmaku = comments
                    // None in the source's feed: automatic matching takes over (#7760).
                    if comments.isEmpty { self.catalogDanmaku.sourceCommentsMissing() }
                }
            } else {
                // No feed was registered for this address, yet the episode may still count as using the
                // source's comments (the Bilibili site key alone sets that in `begin`): a play result whose
                // `danmaku` is missing or unusable registers nothing, so automatic matching stayed
                // suppressed with nothing to fetch and Retry did nothing (#7760). Release it; this is a
                // no-op when the episode never used source comments.
                self.catalogDanmaku.sourceCommentsMissing()
            }
            #if DEBUG
            if self.generation == activeGeneration, !Task.isCancelled, QADanmaku.rate > 0 {
                self.sourceDanmaku = QADanmaku.comments(rate: QADanmaku.rate)
            }
            #endif
        }
    }
    private func configure(_ channel: Channel, url: URL, generation activeGeneration: UUID) {
        clockMark = nil
        error = nil; errorDetails = nil
        #if !os(macOS)
        if !recoveryPause.stayPaused {
            do {
                try SilentSwitch.session(movie: true).apply()
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {
                // Not a reason to stop: the item plays on, its sound once the session can start (AVAudioSession '!pla'
                // when another app holds it). As an error it hid a playing video behind the error screen.
                Diagnostics.shared.failure("player", "audio session", error)
            }
        }
        #endif
        if !url.isFileURL {
            note(L10n.text("Connecting to %@", Self.server(CloudStreams.transfer(for: url)?.host ?? Remux.transfer(for: url)?.host ?? url.host())), replacing: "server")
        }
        #if os(tvOS)
        // In SDR mode AVPlayer refuses a repackaged HDR stream before it loads, so before AVKit could ask for HDR.
        if let picture = Remux.hdrPicture(url), HDRDisplay.needsSwitch(to: picture) {
            Task { [weak self] in
                await HDRDisplay.switchTo(picture)
                guard let self, self.generation == activeGeneration, !Task.isCancelled else { return }
                self.attach(channel, url: url, generation: activeGeneration)
            }
            return
        }
        // With "Match Dynamic Range for HDR Only", an SDR video after an HDR one in the same player: the TV goes back to
        // the mode chosen in Settings (#3835).
        if DisplayCriteria.hdrOnly, Remux.hdrPicture(url) == nil { HDRDisplay.reset() }
        #endif
        attach(channel, url: url, generation: activeGeneration)
    }

    private func attach(_ channel: Channel, url: URL, generation activeGeneration: UUID) {
        cancelSleepFade()
        if startMPVIfConverting(channel, url: url, generation: activeGeneration) { return }
        // Read with `openingNote`, and now AVPlayer's: repackaged as it plays.
        if MPVPlayback.enabled, Remux.isRemuxed(url) { note(L10n.text("Repackaging the video for this device")) }
        #if os(iOS)
        let relayed = relayAddress.flatMap { $0.url == url ? $0.address : nil }
        relayAddress = nil
        attached = (channel, url, activeGeneration); relayedForAirPlay = relayed == nil ? nil : url
        if Self.airPlayRoute { wasOnAirPlay = true }
        #else
        let relayed: URL? = nil
        #endif
        let item = makeItem(channel, url: url, fetchingFrom: relayed)
        watch(item, channel: channel, url: url, generation: activeGeneration)
        checkPictureAhead(item, channel: channel, url: url, generation: activeGeneration)
        player.allowsExternalPlayback = Self.allowsExternalPlayback(url, relayed: relayed != nil)
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.replaceCurrentItem(with: item)
        #if DEBUG
        // `-qaSpeed <rate>` plays at that speed, as picking it in the speed menu does.
        let qaSpeed = UserDefaults.standard.float(forKey: "qaSpeed")
        if qaSpeed > 0 { setDefaultSpeed(qaSpeed) }
        #endif
        if pendingResume == nil {
            if !replayReopenPaused, !recoveryPause.consumeStayPaused() { player.play() }
        } else { seekAhead() }
        #if DEBUG
        // `-qaSeek <seconds>` starts playback there, for screenshots.
        let qaSeek = UserDefaults.standard.double(forKey: "qaSeek")
        if qaSeek > 0 { player.seek(to: CMTime(seconds: qaSeek, preferredTimescale: 600)) }
        // `-qaBoost <rate>`: eight seconds in, plays at that speed for ten seconds, as a touch and hold does.
        let qaBoost = UserDefaults.standard.float(forKey: "qaBoost")
        if qaBoost > 0 {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                self?.setBoost(qaBoost)
                try? await Task.sleep(for: .seconds(10))
                self?.setBoost(nil)
            }
        }
        #endif
        #if os(iOS)
        followAirPlay()
        #endif
    }

    /// Whether AVPlayer may hand the stream to an AirPlay receiver, which then fetches its address itself. Not one on
    /// this device's loopback, which the receiver can't reach, unless it comes through `CastRelay`; not one of the
    /// app's own schemes either. AirPlay then takes the sound alone, and a mirrored screen still shows the picture.
    static func allowsExternalPlayback(_ url: URL, relayed: Bool) -> Bool {
        relayed || CastRelay.airPlayReach(url) == .direct
    }

    #if os(iOS)
    /// Restore optional HLS filtering once AirPlay has actually handed playback back to this device.
    private func airPlayRouteChanged() {
        let onAirPlay = Self.airPlayRoute
        if onAirPlay {
            wasOnAirPlay = true; restoreAfterAirPlay = false
            airPlayRestore?.cancel(); airPlayRestore = nil; airPlayRestoreID = nil
            followAirPlay()
        } else {
            if wasOnAirPlay { restoreAfterAirPlay = true }
            wasOnAirPlay = false
            restoreLocalHLSAfterAirPlay()
        }
    }

    private func restoreLocalHLSAfterAirPlay() {
        guard restoreAfterAirPlay, !Self.airPlayRoute, !player.isExternalPlaybackActive, airPlayRestore == nil,
              let attached, attached.generation == generation, let currentItem = item, player.currentItem === currentItem else { return }
        let (channel, url, active) = attached
        // Only the optional filter for a directly reachable on-demand HLS URL; other adapters have their own lifecycle.
        guard AdSkip.enabled, !isLive, proxy == nil, ["http", "https"].contains(url.scheme),
              url.pathExtension.lowercased() == "m3u8", channel.url.scheme != DownloadLibrary.scheme,
              CastRelay.airPlayReach(url) == .direct else { restoreAfterAirPlay = false; return }
        restoreAfterAirPlay = false
        let id = UUID()
        airPlayRestoreID = id
        airPlayRestore = Task { [weak self] in
            let adapter = HLSProxy(headers: channel.headers.merging(CloudStreams.playlistHeaders(for: url) ?? [:]) { $1 })
            let address: URL
            do { address = try await adapter.start(url: url, patience: .adFiltering) }
            catch {
                await adapter.stop()
                guard let self, self.airPlayRestoreID == id else { return }
                self.airPlayRestore = nil; self.airPlayRestoreID = nil
                return
            }
            guard let self, !Task.isCancelled, self.airPlayRestoreID == id, self.generation == active,
                  self.item === currentItem, self.player.currentItem === currentItem, self.attached?.url == url,
                  !Self.airPlayRoute, !self.player.isExternalPlaybackActive, AdSkip.enabled, self.proxy == nil else {
                if let self, self.airPlayRestoreID == id { self.airPlayRestore = nil; self.airPlayRestoreID = nil }
                await adapter.stop(); return
            }
            self.airPlayRestore = nil; self.airPlayRestoreID = nil
            let position = self.player.currentTime().seconds
            let paused = currentItem.status == .readyToPlay && self.pendingResume == nil && self.player.timeControlStatus == .paused
            if self.pendingResume == nil, position.isFinite, position > 1 {
                self.pendingResume = position; self.exactResume = true
            }
            self.recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            self.detachItem(); self.observation = nil
            self.proxy = adapter; self.proxyOrigin = url; self.canRetryDirectHLS = true
            self.renewLive(adapter, channel: channel, generation: active)
            if self.automatic == url { self.automatic = address }
            self.externalSubtitles.playing(address)
            self.configure(channel, url: address, generation: active)
        }
    }

    /// AirPlay chosen while a stream served on this device's loopback plays (a repackaged file, a download, a plugin's
    /// proxy), or such a stream opened while AirPlay is on. The receiver can't reach that address, so it had only the
    /// sound (#1941, #2034). The stream opens again where it was from `CastRelay`, which serves it to the local network,
    /// and the receiver takes the picture too. Not while the screen is mirrored: the mirror shows the picture here.
    private func followAirPlay() {
        guard airPlayRelay == nil, let attached, attached.generation == generation, player.currentItem === item,
              relayedForAirPlay != attached.url, CastRelay.airPlayReach(attached.url) == .relay,
              Self.airPlayRoute, !Self.screenCaptured else { return }
        let (channel, url, active) = attached
        // Capture before the first await: once the system hands the route over, currentTime can read 0 (#10608).
        let resumeAt = castPosition
        if canRetryDirectHLS, let adapter = proxy, adapter.serves(url), let upstream = proxyOrigin {
            let paused = item?.status == .readyToPlay && pendingResume == nil && player.timeControlStatus == .paused
            if pendingResume == nil, let resumeAt {
                pendingResume = resumeAt; exactResume = true
            }
            recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            canRetryDirectHLS = false; proxy = nil; proxyOrigin = nil
            if automatic == url { automatic = upstream }
            detachItem(); observation = nil
            Task { await adapter.stop() }
            configure(channel, url: upstream, generation: active)
            return
        }
        let playlist = url.pathExtension.lowercased() == "m3u8" || Remux.isSegmented(url)
        airPlayRelay = Task { [weak self] in
            let address = try? await CastRelay.shared.address(for: url, headers: channel.headers, playlist: playlist, towards: nil)
            guard let self, !Task.isCancelled else { return }
            self.airPlayRelay = nil
            guard let address, self.generation == active, self.attached?.url == url, self.relayedForAirPlay != url,
                  Self.airPlayRoute else { return }
            Diagnostics.shared.record(.info, "player", "airplay through relay host=\(url.host() ?? "-") at=\(resumeAt.map { Int($0) } ?? -1)s")
            // Where it was, and paused if the viewer had paused it (not an item still opening): as a reconnect does.
            let paused = self.item?.status == .readyToPlay && self.pendingResume == nil && self.player.timeControlStatus == .paused
            if self.pendingResume == nil, let resumeAt {
                self.pendingResume = resumeAt; self.exactResume = true
            }
            self.recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            self.relayAddress = (url, address)
            self.detachItem(); self.observation = nil
            self.configure(channel, url: url, generation: active)
        }
    }

    #endif

    #if !os(macOS)
    #if DEBUG
    private static var qaAirPlayChosen = false
    #endif
    /// The sound goes to an AirPlay receiver: an Apple TV, a TV or projector that takes AirPlay, or a speaker.
    private static var airPlayRoute: Bool {
        #if DEBUG
        // `-qaAirPlayRoute 1`: plays as if AirPlay were chosen, which the simulator can't do; `-qaAirPlayRoute <seconds>`
        // (more than 1): as if it were chosen that long after the player was set up.
        if UserDefaults.standard.double(forKey: "qaAirPlayRoute") == 1 || qaAirPlayChosen { return true }
        #endif
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
    #endif

    /// Request headers for an asset. iPhone, iPad and Apple TV ignore a `User-Agent` among the header
    /// fields and send their own, which hosts that expect a browser refuse (HTTP 403); the user-agent key
    /// is honoured everywhere.
    static func assetOptions(headers: [String: String]) -> [String: Any] {
        var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        if let agent = headers.first(where: { $0.key.lowercased() == "user-agent" })?.value, !agent.isEmpty { options[AVURLAssetHTTPUserAgentKey] = agent }
        return options
    }

    /// The item for a prepared stream, with the request headers and buffer its source needs. `relayed`: the address
    /// `CastRelay` serves the same stream from, for an AirPlay receiver (`followAirPlay`).
    private func makeItem(_ channel: Channel, url: URL, fetchingFrom relayed: URL? = nil) -> AVPlayerItem {
        // Some providers require request headers. AVURLAsset's HTTP-header option is
        // best-effort and is not a guarantee for every redirected HLS segment.
        // A subscription `hosts` redirect names where the stream really comes from; the relay's
        // loopback address is already final and is never redirected.
        let asset = CloudStreams.asset(for: url) ?? CENCStreams.asset(for: url) ?? DashStreams.asset(for: url) ?? LiveRepair.asset(for: url)
            ?? AVURLAsset(url: relayed ?? HostRedirects.shared.rewrite(url), options: Self.assetOptions(headers: channel.headers)
                .merging(MediaTypeHint.mimeType(for: url).map { [AVURLAssetOverrideMIMETypeKey: $0] } ?? [:]) { $1 })
        let item = AVPlayerItem(asset: asset)
        if url.scheme == CloudStreams.scheme {
            // The duration sets how far ahead the file is read, on this device and for this bitrate (#702).
            Task { if let seconds = try? await asset.load(.duration).seconds { CloudStreams.setDuration(seconds, for: url) } }
        }
        if url.scheme == CENCStreams.scheme { item.preferredForwardBufferDuration = CENCStreams.forwardBufferDuration }
        else if !isLive, Remux.readsOnDevice(url) { item.preferredForwardBufferDuration = Remux.forwardBufferDuration() }
        item.textStyleRules = Self.subtitleRules()
        subtitles.attach(item)
        #if DEBUG
        // `-qaSubtitle <n>` turns on the item's nth subtitle track, for screenshots of how subtitles look.
        if let index = UserDefaults.standard.string(forKey: "qaSubtitle").flatMap(Int.init) {
            // Or the system's own choice (subtitles off) replaces it once the item loads.
            player.appliesMediaSelectionCriteriaAutomatically = false
            Task { @MainActor in
                if let group = try? await asset.loadMediaSelectionGroup(for: .legible), group.options.indices.contains(index) {
                    item.select(group.options[index], in: group)
                }
            }
        }
        #endif
        return item
    }

    /// The video's codec and size, for reports of sound without a picture (a codec the decoder
    /// refuses, such as HEVC tagged `hev1` in MP4, plays its audio only). Returns the codecs of a picture
    /// AVPlayer can't decode; none when it decodes one, or there is none. And the picture's size as shown, turned
    /// by its track's transform (`PictureShape`); nil for HLS, whose asset has no tracks.
    private static func recordVideoFormat(_ item: AVPlayerItem) async -> (refused: [String], shown: CGSize?, dolbyVision7: Bool) {
        guard let tracks = try? await item.asset.loadTracks(withMediaType: .video) else { return ([], nil, false) }
        if tracks.isEmpty { Diagnostics.shared.record(.info, "player", "video none"); return ([], nil, false) }
        var refused: [String] = [], decodes = false, shown: CGSize?, dolbyVision7 = false
        for track in tracks {
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            let size = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let playable = (try? await track.load(.isPlayable)) ?? false
            let codecs = formats.map { format -> String in
                let code = CMFormatDescriptionGetMediaSubType(format)
                return String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, as: UTF8.self)
            }
            // Dolby Vision 7 in an MP4: the base layer's track or the enhancement layer's says so in its configuration box.
            for format in formats {
                let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                    as? [String: Any] ?? [:]
                if ["dvcC", "dvvC"].contains(where: { (atoms[$0] as? Data).flatMap(DolbyVisionSource.profile(record:)) == 7 }) { dolbyVision7 = true }
            }
            let turned = PictureShape.shown(natural: size, transform: transform)
            let turn = turned.width == size.width ? "" : " shown=\(Int(turned.width))x\(Int(turned.height))"
            Diagnostics.shared.record(.info, "player", "video codec=\(codecs.joined(separator: ",")) size=\(Int(size.width))x\(Int(size.height))\(turn) playable=\(playable)")
            if playable { decodes = true } else { refused += codecs }
            if shown == nil, turned.width > 0, turned.height > 0 { shown = turned }
        }
        return (decodes ? [] : refused, shown, dolbyVision7)
    }

    /// Whether the picture is wider than tall as it shows, for which way an iPhone's full screen turns (#3805,
    /// #3806): the playing file's track, known as soon as the item is ready (before the first frame, when Start in
    /// Full Screen may already ask), else the player's own size. Nil while neither is.
    var pictureLandscape: Bool? {
        // The session's AVPlayer is empty while another engine plays. Aether's native HLS layer knows
        // the displayed size even when its stream has no track dimensions (#8360).
        if let mpv {
            let native = (mpv.pictureInPictureLayer as? AVPlayerLayer)?.player?.currentItem?.presentationSize
            return native.flatMap(PictureShape.landscape) ?? PictureShape.landscape(CGSize(width: mpv.media.width, height: mpv.media.height))
        }
        let item = player.currentItem
        let track = trackPicture.flatMap { item.map(ObjectIdentifier.init) == $0.item ? $0.size : nil }
        return PictureShape.landscape(track: track, presented: item?.presentationSize ?? .zero)
    }
    /// The shown size of the item's video track (`recordVideoFormat`), with the item it belongs to.
    @ObservationIgnored private var trackPicture: (item: ObjectIdentifier, size: CGSize)?

    /// A file AVPlayer reads by itself and `Remux` can read too: not HLS, and not already repackaged.
    private static func repackagable(_ url: URL) -> Bool {
        !Remux.isRemuxed(url) && url.pathExtension.lowercased() != "m3u8"
            && ["http", "https", "file", CloudStreams.scheme, CENCStreams.scheme].contains(url.scheme)
    }

    /// A file whose picture AVPlayer can't decode plays its sound alone: HEVC that an MP4 tags `hev1`, VP9 (#215), or
    /// Hongguo's ByteVC2 (#957, read clear through its decrypting stream). It opens again repackaged as HLS (`Remux.showsPicture`) and resumes where it was asked to. When it
    /// can't be repackaged, Automatic reopens the source once (#10532); after that the sound plays on as before.
    private func repackage(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        player.pause(); loading = true; retrying(via: "repackage")
        note(L10n.text("Repackaging the video for this device"))
        Diagnostics.shared.record(.warning, "player", "no picture; repackaging host=\(url.host() ?? "-")")
        preparation = Task { [weak self] in
            let source: RemuxSource?
            if url.scheme == CloudStreams.scheme { source = await CloudStreams.remuxSource(for: url) }
            else if url.scheme == CENCStreams.scheme { source = await CENCStreams.remuxSource(for: url) }
            else if url.isFileURL { source = try? Remux.fileSource(url) }
            else {
                do { source = try await Remux.httpSource(url, headers: channel.headers) }
                catch {
                    if !Task.isCancelled { Diagnostics.shared.failure("player", "remux link host=\(url.host() ?? "-")", error) }
                    source = nil
                }
            }
            var remuxed: URL?
            if let source { remuxed = try? await Self.remux(source, channel: channel) }
            guard let self, self.generation == active, !Task.isCancelled, self.item === item else {
                if let remuxed { Remux.stop(remuxed) }
                return
            }
            guard let remuxed else {
                self.checkingPicture = false
                // A drive proxy can answer one Range request with 200 and no length, so repackaging fails even
                // though a fresh connection reads the whole file (#10532). Reopening the source re-registers the
                // cloud stream and tries again; once it succeeds Automatic converts the HDR picture in mpv.
                let isAutomatic = PlayerEngine.effective == .automatic
                if isAutomatic, !self.isLive, channel.replay == nil, self.remuxReopened != active {
                    self.remuxReopened = active
                    Diagnostics.shared.record(.warning, "player", "remux failed; reopening once host=\(url.host() ?? "-")")
                    self.reopenInPlace(channel)
                    return
                }
                if isAutomatic, !self.isLive, channel.replay == nil {
                    self.showNotice(L10n.text("The video could not be converted for this device. Switch the player engine or try another line."))
                }
                self.restorePositionIfNeeded(item)
                self.loading = self.pendingResume != nil || self.restoringPosition
                if self.pendingResume == nil, !self.recoveryPause.consumeStayPaused() { self.player.play() }
                self.revealPictureIfReady(); self.revealAudioIfPlaying()
                return
            }
            // Where it was, as the other repackagings do: an intro already skipped (a queued next episode skips it the
            // moment it starts, before its picture is found missing) otherwise played again from 0 (#2921).
            let position = item.currentTime().seconds
            if self.pendingResume == nil, item.duration.isNumeric, position.isFinite, position > 1 {
                self.pendingResume = position
                self.exactResume = true
            }
            self.detachItem(); self.observation = nil
            self.repackagedForPicture = true
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
    }

    /// What AVPlayer can hear in a file it plays by itself (`PlayableSound`), for the diagnostics log: a dub that decodes
    /// in place of one that doesn't, and a file with no sound that decodes repackaged with its sound converted.
    private func followSound(_ sound: PlayableSound.Check, item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) async {
        let level = player.isMuted ? " muted" : player.volume < 1 ? " volume=\(player.volume)" : ""
        Diagnostics.shared.record(sound.verdict == .plays ? .info : .warning, "player",
                                  "audio codec=\(sound.summary) \(sound.verdict) route=\(Self.audioRoute())\(level)\(Self.audioLevels())")
        ungroupedUnplayable = sound.ungroupedUnplayable
        if sound.verdict == .switched, !audioChoices.isEmpty { audioChoice = UngroupedAudio.playing(item) }
        // An audio-only file is never silent for want of sound it lacks.
        guard sound.needsConverting, (try? await item.asset.loadTracks(withMediaType: .video))?.isEmpty == false,
              generation == active, self.item === item else { return }
        repackageSound(item, channel: channel, url: url, generation: active)
    }

    /// A picture without sound AVPlayer decodes: DTS or MPEG audio in an MP4, which AVFoundation doesn't even list, or
    /// TrueHD (#1774, #2119). It played silently for good. The repackager converts such sound to AAC
    /// (`RemuxPlan.audioTrack`), so once it has found sound in the file, the file opens again through it where it was.
    /// The picture plays on meanwhile, and a file with no sound at all plays on as it is.
    private func repackageSound(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        Diagnostics.shared.record(.warning, "player", "no sound decodes; repackaging host=\(url.host() ?? "-")")
        preparation = Task { [weak self] in
            // A drive's stream (or a decrypting one) is the one AVPlayer still reads: a look that finds no sound leaves it open.
            var shared: SharedRemuxSource?
            let source: RemuxSource?
            if url.scheme == CloudStreams.scheme { shared = await CloudStreams.remuxSource(for: url).map(SharedRemuxSource.init); source = shared }
            else if url.scheme == CENCStreams.scheme { shared = await CENCStreams.remuxSource(for: url).map(SharedRemuxSource.init); source = shared }
            else if url.isFileURL { source = try? Remux.fileSource(url) }
            else { source = try? await Remux.httpSource(url, headers: channel.headers) }
            var remuxed: URL?
            if let source { remuxed = try? await Self.remux(source, channel: channel) }
            guard let self, self.generation == active, !Task.isCancelled, self.item === item, let remuxed, Remux.hasSound(remuxed) else {
                if let remuxed {
                    if !Remux.hasSound(remuxed) { Diagnostics.shared.record(.info, "player", "no sound in the file; plays on as it is") }
                    Remux.stop(remuxed)
                }
                return
            }
            shared?.adopt()
            // Stop the silent picture and wait for the repackaged file, where it was.
            let position = self.player.currentTime().seconds
            self.player.pause(); self.loading = true; self.showsPicture = false; self.pictureReadiness.reset()
            if self.pendingResume == nil, item.duration.isNumeric, position.isFinite, position > 1 {
                self.pendingResume = position
                self.exactResume = true
            }
            self.detachItem(); self.observation = nil
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
    }

    /// HLS whose MPEG-TS segments carry HEVC plays its sound alone: AVPlayer drops that picture without an error (#292).
    /// An item that plays sound without a picture opens again repackaged (`HLSRemux`) where it was; a stream that can't
    /// be repackaged plays on as it is. A presentation size doesn't count as a picture (1280x720 for a 4K channel whose
    /// master names its resolution, #394), and neither does a video track that decodes no frames: an iOS that lists the
    /// HEVC track but doesn't show it, and a 4K stream that takes longer than eight seconds to start, both play sound
    /// alone otherwise (#585). Only frames count, watched for a minute so a slow 4K stream isn't given up on.
    private func checkSegmentedPicture(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        let upstream = LiveRepair.upstream(url) ?? url
        // First-frame diagnostics (#10267, #10444): live rooms play sound with no picture, at random, and the log
        // held nothing between opening and the picture line to say which exit this check took — every return below
        // was silent, and whether the playlist listed a picture was never recorded. At most three lines an item:
        // one at the start, one for that listing, and one naming the decision every exit reaches. Host only, never
        // the room, the address or its credentials; logging only, no behaviour changes.
        let host = upstream.host() ?? "-"
        func decision(_ text: String) {
            Diagnostics.shared.record(.info, "player", "first-frame decision=\(text) host=\(host)")
        }
        // Not an ad-skipped stream: HLSRemux would read the source's own playlist and play the ads it skips again.
        guard checkingSegments != ObjectIdentifier(item), !Remux.isRemuxed(url), !LiveRepair.skipsAds(url),
              ["http", "https"].contains(upstream.scheme) else {
            let reason = checkingSegments == ObjectIdentifier(item) ? "already-checking"
                : Remux.isRemuxed(url) ? "remuxed"
                : LiveRepair.skipsAds(url) ? "skips-ads" : "scheme-\(upstream.scheme ?? "none")"
            decision("skipped reason=\(reason)")
            return
        }
        checkingSegments = ObjectIdentifier(item)
        let isAdOrRepair = LiveRepair.upstream(url) != nil
        // Counted a playlist as the check below counts one, from the start: an address naming "m3u8" without the
        // extension (`/m3u8/112834`) went by as a file for the half second before the first check, and the waiting
        // screen made way for a black picture with its sound (#6681).
        checkingSegmentsActive = isAdOrRepair || upstream.pathExtension.lowercased() == "m3u8"
            || upstream.absoluteString.lowercased().contains("m3u8")
            // The last background reading, not `accessLog()` here: that call waits on the item's queue, and
            // on the main thread it held the app until the watchdog ended it (#6517). It may say nothing
            // until the first reading lands; the loop below asks again.
            || ["VOD", "LIVE"].contains(itemLogs.latest(item)?.last?.playbackType ?? "")
        // status: 0 unknown, 1 ready, 2 failed; control: 0 paused, 1 waiting, 2 playing.
        let size = item.presentationSize
        Diagnostics.shared.record(.info, "player", "first-frame start host=\(host) live=\(isLive) active=\(checkingSegmentsActive) "
            + "status=\(item.status.rawValue) control=\(player.timeControlStatus.rawValue) "
            + "video=\(item.tracks.filter { $0.assetTrack?.mediaType == .video }.count) "
            + "audio=\(item.tracks.filter { $0.assetTrack?.mediaType == .audio }.count) "
            + "size=\(Int(size.width))x\(Int(size.height)) external=\(player.isExternalPlaybackActive)")
        // Whether the playlist lists a picture AVPlayer may not show: read alongside, so its sound can wait for it
        // (#3582). A plain file isn't read here: it would be downloaded whole. "Can't tell" (encrypted or
        // fragmented segments, an unreachable playlist, no program map in the first segment's head) waits too:
        // treated as radio, such a stream's sound played over the waiting screen (#5172). Only a stream
        // known to list no picture is exempt.
        if checkingSegmentsActive { Task { [weak self] in
            let listed = await HLSPicture.listed(upstream, headers: channel.headers)
            guard let self, self.generation == active, self.item === item else {
                Diagnostics.shared.record(.info, "player", "first-frame listed=abandoned host=\(host)")
                return
            }
            // true: the playlist lists a picture; false: it lists none (radio); unknown: it couldn't be told
            // (encrypted or fragmented segments, an unreachable playlist, no program map in the first segment).
            let listedText = listed == nil ? "unknown" : listed == true ? "true" : "false"
            if listed == false {
                self.radioConfirmed = true
                Diagnostics.shared.record(.info, "player", "first-frame listed=false host=\(host) "
                    + "video=\(item.tracks.filter { $0.assetTrack?.mediaType == .video }.count) shows=\(self.showsPicture)")
                self.confirmRadioIfPlaying()
                return
            }
            self.listsPicture = ObjectIdentifier(item)
            if self.checkingSegmentsActive, !self.showsPicture, self.player.timeControlStatus == .playing { self.holdSound() }
            Diagnostics.shared.record(.info, "player", "first-frame listed=\(listedText) host=\(host) "
                + "video=\(item.tracks.filter { $0.assetTrack?.mediaType == .video }.count) "
                + "shows=\(self.showsPicture) held=\(self.soundHeld)")
        } }
        Task { [weak self] in
            var pictureless = 0
            for tick in 0..<120 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.generation == active, self.item === item, item.status == .readyToPlay else {
                    // current=false: another item took over (benign). current=true with ready=false: the check
                    // gave up on an item that never became ready, and nothing watched its picture after that.
                    decision("abandoned stage=loop tick=\(tick) "
                        + "current=\((self?.generation == active) && (self?.item === item)) status=\(item.status.rawValue)")
                    return
                }
                // Away from the main thread (`ItemLogReader`, #6517), as the sample reads it.
                let playback = itemLogs.latest(item)?.last?.playbackType ?? ""
                let playlist = isAdOrRepair || ["VOD", "LIVE"].contains(playback) || upstream.absoluteString.lowercased().contains("m3u8")
                if playlist { self.checkingSegmentsActive = true }
                let video = item.tracks.filter { $0.assetTrack?.mediaType == .video }
                // Only frames drawn end the check (#585): a layer can report itself ready for an HEVC-in-TS picture
                // that never draws, and stopping here would leave that stream black with sound (#2032).
                let rate = await DrawnFrames.rate(video)
                guard self.generation == active, self.item === item else {
                    decision("abandoned stage=frames tick=\(tick)")
                    return
                }
                if rate > 0 {
                    // Frames are drawn: a black screen from here is the reveal or display layer, not the stream.
                    // shows=false with checking=true names the gate still holding the waiting screen up.
                    decision("frames tick=\(tick) rate=\(String(format: "%.1f", rate)) "
                        + "shows=\(self.showsPicture) checking=\(self.checkingPicture) "
                        + "external=\(self.player.isExternalPlaybackActive) front=\(Self.inFront)")
                    self.checkingSegmentsActive = false
                    self.revealPictureIfReady(drawing: true)
                    return
                }
                // The rate counts frames drawn, so it reads 0 too for a picture nothing draws (a hidden or minimized
                // window). Only HEVC is listed without being shown; any other listed picture plays, as before #585.
                if !video.isEmpty, await !Self.mayBeHEVC(video) {
                    guard self.generation == active, self.item === item else {
                        decision("abandoned stage=codec tick=\(tick)")
                        return
                    }
                    // A listed picture that is not HEVC, drawing nothing: revealed on its sound alone, so this
                    // line beside listed=true/unknown is a picture given up on, not a radio stream.
                    decision("non-hevc tick=\(tick) video=\(video.count) radio=\(self.radioConfirmed) "
                        + "lists=\(self.listsPicture == ObjectIdentifier(item)) shows=\(self.showsPicture)")
                    self.checkingSegmentsActive = false
                    self.releaseSound()
                    self.revealAudioIfPlaying()
                    return
                }
                guard self.generation == active, self.item === item else {
                    decision("abandoned stage=count tick=\(tick)")
                    return
                }
                // The first frames land a beat after sound starts; four checks without any is no picture.
                guard self.player.timeControlStatus == .playing else { pictureless = 0; continue }
                // A listed picture that may be HEVC and draws nothing yet (a non-HEVC one returned above).
                if playlist, self.itemListsPicture { self.holdSound() }
                pictureless += 1
                guard pictureless >= 4 else { continue }
                // Only a playlist can be repackaged; a plain file mustn't be read whole to find that out.
                guard playlist else {
                    decision("not-playlist tick=\(tick) pictureless=\(pictureless) playback=\(playback.isEmpty ? "-" : playback) "
                        + "video=\(video.count) radio=\(self.radioConfirmed) "
                        + "lists=\(self.listsPicture == ObjectIdentifier(item))")
                    self.checkingSegmentsActive = false
                    self.releaseSound()
                    self.revealAudioIfPlaying()
                    return
                }
                // Sound playing, no frame drawn, a playlist that can be repackaged: what follows separates a
                // repackaging that never draws ("repackaged picture never drew") from one that was refused
                // ("hls not repackaged"), which plays on as radio however the listing read.
                decision("repackage tick=\(tick) pictureless=\(pictureless) video=\(video.count) "
                    + "radio=\(self.radioConfirmed) lists=\(self.listsPicture == ObjectIdentifier(item)) "
                    + "size=\(Int(item.presentationSize.width))x\(Int(item.presentationSize.height))")
                self.repackageSegments(item, channel: channel, url: upstream, generation: active)
                return
            }
            if let self, self.generation == active, self.item === item {
                // A minute watched without four playing checks in a row (pictureless says how far it got):
                // the stream kept waiting or pausing, so no verdict on its picture was ever reached.
                decision("timeout pictureless=\(pictureless) status=\(item.status.rawValue) "
                    + "control=\(self.player.timeControlStatus.rawValue) shows=\(self.showsPicture)")
                self.checkingSegmentsActive = false
                self.releaseSound()
                self.revealAudioIfPlaying()
            } else {
                decision("abandoned stage=timeout")
            }
        }
    }

    /// Whether a listed picture is HEVC, or its codec is not known yet.
    private static func mayBeHEVC(_ tracks: [AVPlayerItemTrack]) async -> Bool {
        for track in tracks {
            guard let asset = track.assetTrack, let formats = try? await asset.load(.formatDescriptions), !formats.isEmpty else { return true }
            let codecs = formats.map { format -> String in
                let code = CMFormatDescriptionGetMediaSubType(format)
                return String(decoding: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, as: UTF8.self)
            }
            if codecs.contains(where: { ["hvc1", "hev1", "dvh1", "dvhe"].contains($0) }) { return true }
        }
        return false
    }

    /// A video AVFoundation took for a sound file: an MP4 behind a `.mp3` name or an audio/mpeg type lists its sound
    /// track alone, and its sound played over a black screen with nothing failing (#2210). Once such an item is ready
    /// with sound and no picture, its first bytes are read (`ContainerRescue.hiddenVideoType`); a video opens again,
    /// AVPlayer told what it is, where it was. A real sound file plays on.
    private func checkHiddenVideo(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        guard !isLive, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), MediaTypeHint.mimeType(for: url) == nil else { return }
        Task { [weak self] in
            guard let tracks = try? await item.asset.load(.tracks), tracks.contains(where: { $0.mediaType == .audio }),
                  !tracks.contains(where: { $0.mediaType == .video }) else { return }
            guard let self, self.generation == active, self.item === item else { return }
            guard let hidden = await ContainerRescue.hiddenVideo(for: url, headers: channel.headers),
                  self.generation == active, self.item === item else { return }
            // An MKV behind a sound file's name (#7578): AVPlayer can't show it however it is told; FFmpeg repackages it.
            guard case .mimeType(let type) = hidden else {
                Diagnostics.shared.record(.warning, "player", "video opened as sound; repackaging host=\(url.host() ?? "-")")
                return self.repackage(item, channel: channel, url: url, generation: active)
            }
            Diagnostics.shared.record(.warning, "player", "video opened as sound; opening again as \(type) host=\(url.host() ?? "-")")
            MediaTypeHint.set(type, for: url)
            self.retrying(via: "container")
            let position = self.player.currentTime().seconds
            self.player.pause(); self.loading = true; self.showsPicture = false; self.pictureReadiness.reset()
            if self.pendingResume == nil, item.duration.isNumeric, position.isFinite, position > 1 {
                self.pendingResume = position
                self.exactResume = true
            }
            self.detachItem(); self.observation = nil
            self.configure(channel, url: url, generation: active)
        }
    }

    /// HLS whose MPEG-TS segments carry HEVC never draws in AVPlayer (#292). `checkSegmentedPicture` tells from frames,
    /// once the item is ready and has played two seconds without one; a slow 4K server took 5 to 20 s to get there over
    /// a black screen, and the repackaged stream then fetched the same first segment again alongside AVPlayer (#6681).
    /// The playlist and its first segment's program map are read alongside AVPlayer instead: listing HEVC alone in
    /// MPEG-TS, the stream opens repackaged at once and AVPlayer's item is let go. One that can't be repackaged opens
    /// as it was, and its frames are watched as before.
    private func checkPictureAhead(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        let upstream = LiveRepair.upstream(url) ?? url
        guard !Remux.isRemuxed(url), !LiveRepair.skipsAds(url), ["http", "https"].contains(upstream.scheme),
              upstream.absoluteString.lowercased().contains("m3u8"), !aheadNotRepackaged.contains(upstream) else { return }
        Task { [weak self] in
            // A server whose last stream needed it isn't looked at first: the look can't tell for some (encrypted
            // segments, #8096), and a server that limits requests refused the repackaging after it (HTTP 429).
            let known = RepackagedServers.contains(channel.url)
            var missing = HLSPicture.Missing.picture
            if !known { guard let found = await HLSPicture.missing(upstream, headers: channel.headers) else { return }; missing = found }
            // A silent stream's picture may be up already; its sound is still missing (#11171).
            guard let self, self.generation == active, self.item === item, self.player.currentItem === item,
                  !self.showsPicture || missing == .sound, !self.repackagingSegments, !self.player.isExternalPlaybackActive else { return }
            self.repackageAhead(item, missing: missing, channel: channel, url: url, upstream: upstream, generation: active)
        }
    }

    private func repackageAhead(_ item: AVPlayerItem, missing: HLSPicture.Missing, channel: Channel, url: URL, upstream: URL, generation active: UUID) {
        Diagnostics.shared.record(.warning, "player", "hls lists \(missing == .sound ? "only private AC-3 sound" : "HEVC in MPEG-TS"); repackaging ahead host=\(upstream.host() ?? "-") ready=\(item.status == .readyToPlay)")
        let position = player.currentTime().seconds
        if pendingResume == nil, item.status == .readyToPlay, item.duration.isNumeric, position.isFinite, position > 1 {
            pendingResume = position
            exactResume = true
        }
        // AVPlayer's item is let go: it would go on fetching the segments the repackaging reads too.
        player.pause(); loading = true; showsPicture = false; pictureReadiness.reset()
        detachItem(); observation = nil
        player.replaceCurrentItem(with: nil)
        repackagingSegments = true
        retrying(via: "segments")
        note(L10n.text("Repackaging the video for this device"))
        Remux.screenCaptured = Self.screenCaptured
        preparation = Task { [weak self] in
            var remuxed: URL?
            do { remuxed = try await HLSRemux.open(upstream, headers: channel.headers, privateSound: missing == .sound) }
            catch { if !Task.isCancelled { Diagnostics.shared.record(.info, "player", "hls not repackaged ahead \(Self.describe(error))") } }
            guard let self, self.generation == active, !Task.isCancelled else {
                if let remuxed { Remux.stop(remuxed) }
                return
            }
            self.repackagingSegments = false
            // Not for its sound: the server's other channels may play as they are.
            if remuxed != nil, missing == .picture { RepackagedServers.note(channel.url) }
            guard let remuxed else {
                // Opened again as it was; the frame check decides, as before.
                RepackagedServers.forget(channel.url)
                self.aheadNotRepackaged.insert(upstream)
                self.configure(channel, url: url, generation: active)
                return
            }
            self.repackagedForPicture = true
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
    }

    private func repackageSegments(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        Diagnostics.shared.record(.warning, "player", "hls plays no picture; repackaging host=\(url.host() ?? "-")")
        repackagingSegments = true; checkingSegmentsActive = false
        retrying(via: "segments")
        note(L10n.text("Repackaging the video for this device"))
        Remux.screenCaptured = Self.screenCaptured
        preparation = Task { [weak self] in
            var remuxed: URL?
            do { remuxed = try await HLSRemux.open(url, headers: channel.headers) }
            catch { if !Task.isCancelled { Diagnostics.shared.record(.info, "player", "hls not repackaged \(Self.describe(error))") } }
            guard let self, self.generation == active, !Task.isCancelled, self.item === item else {
                if let remuxed { Remux.stop(remuxed) }
                return
            }
            guard let remuxed else {
                // Not repackaged (an audio-only stream, radio): it never paused, so its sound plays on.
                self.repackagingSegments = false
                self.releaseSound()
                self.revealAudioIfPlaying()
                return
            }
            RepackagedServers.note(channel.url)
            // Repackaged: stop the sound here and keep the waiting screen up until the picture comes (#2032, #1680, #2454).
            let position = self.player.currentTime().seconds
            self.player.pause(); self.loading = true; self.showsPicture = false; self.pictureReadiness.reset()
            // A live stream (no duration) has no place to return to: it opens again at its live edge.
            // Use exact tolerance so playback continues where audio paused instead of repeating the last 2 s (#2032, #1680).
            if self.pendingResume == nil, item.duration.isNumeric, position.isFinite, position > 1 {
                self.pendingResume = position
                self.exactResume = true
            }
            self.detachItem(); self.observation = nil
            self.repackagedForPicture = true
            self.configure(channel, url: remuxed, generation: active)
            self.externalSubtitles.playing(remuxed)
            self.automatic = remuxed
        }
    }

    /// Seconds a repackaged picture may play in front of the viewer without a frame before it counts as one this device
    /// can't show.
    static let repackagedPicturePatience = 10.0

    /// A stream repackaged because its picture didn't show, whose picture still doesn't. Repackaged, a 4K HEVC stream
    /// played its sound over a black screen on an iPad (A13) until the viewer gave up, twice (#2737): nothing checked a
    /// repackaged stream's picture any more, and the waiting screen made way on the sound alone. Once it has played
    /// `repackagedPicturePatience` seconds in front of the viewer without a frame drawn, it is a line this device can't
    /// show: the next line, the catalog's next line, else a message saying so. Frames are only drawn for a picture on
    /// screen, so time in the background or without a player view (a headless session) doesn't count.
    private func watchRepackagedPicture(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) {
        guard pictureWatchItem != ObjectIdentifier(item) else { return }
        pictureWatchItem = ObjectIdentifier(item)
        pictureWatch?.cancel()
        #if DEBUG
        // `-qaPictureNeverDraws 1`: the repackaged picture counts as never drawn, to see what follows on a Simulator.
        let ignoresFrames = UserDefaults.standard.bool(forKey: "qaPictureNeverDraws")
        #else
        let ignoresFrames = false
        #endif
        pictureWatch = Task { [weak self] in
            var dark = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.generation == active, self.item === item, self.player.currentItem === item else { return }
                // Only frames drawn count, as in `checkSegmentedPicture`: a layer can call itself ready for a picture it
                // never draws (#2032).
                let drawn = ignoresFrames ? 0 : await DrawnFrames.rate(item)
                guard !Task.isCancelled, self.generation == active, self.item === item, self.player.currentItem === item else { return }
                if drawn > 0 {
                    Diagnostics.shared.record(.info, "player", "repackaged picture draws after=\(String(format: "%.1f", dark))s")
                    return
                }
                // Over AirPlay the picture is drawn on the other screen, not here.
                guard self.player.timeControlStatus == .playing, !self.player.isExternalPlaybackActive,
                      self.pictureReadiness.hasObserver, Self.inFront else { continue }
                dark += 0.5
                guard dark >= Self.repackagedPicturePatience else { continue }
                // A ready HLG stream can play sound without drawing a picture or reporting an error. Retry the
                // same segments without the optional master attribute, once, before reporting no picture.
                if self.rescueAttempt.address == url, self.rescueAttempt.rung == "rescue-ts",
                   let alternate = PlaybackRescue.retryWithoutHLGAttribute(url) {
                    self.detachItem(); self.observation = nil
                    self.rescueAttempt.address = alternate; self.rescueAttempt.rung = "rescue-ts-implicit-hlg"
                    self.rescueAttempt.ready = false
                    if self.automatic == url { self.automatic = alternate }
                    self.loading = true; self.showsPicture = false; self.pictureReadiness.reset()
                    self.retrying(via: "rescue-ts-implicit-hlg")
                    Diagnostics.shared.record(.warning, "player", "rescue HLG picture did not draw; retrying without master attribute")
                    self.configure(channel, url: alternate, generation: active)
                    return
                }
                if self.retryRemuxHLG(item, channel: channel, url: url, generation: active) { return }
                self.repackagedPictureFailed(item, channel: channel, url: url)
                return
            }
        }
    }

    /// Retry a repackaged HLS stream with the same segments and HDR metadata, without the optional HLG master flag.
    private func retryRemuxHLG(_ item: AVPlayerItem, channel: Channel, url: URL, generation active: UUID) -> Bool {
        guard repackagedForPicture, player.currentItem === item, let alternate = Remux.masterWithoutHLG(for: url) else { return false }
        let position = player.currentTime().seconds
        if !isLive, pendingResume == nil, item.duration.isNumeric, position.isFinite, position > 1 {
            pendingResume = position; exactResume = true
        }
        recoveryPause.noteReconnect(currentlyPaused: player.timeControlStatus == .paused, fromFailure: true, at: ProcessInfo.processInfo.systemUptime)
        player.pause(); detachItem(); observation = nil
        loading = true; showsPicture = false; pictureReadiness.reset()
        if automatic == url { automatic = alternate }
        externalSubtitles.playing(alternate)
        retrying(via: "hls-implicit-hlg")
        Diagnostics.shared.record(.warning, "player", "repackaged HLG picture refused; retrying without master attribute")
        configure(channel, url: alternate, generation: active)
        return true
    }

    private func repackagedPictureFailed(_ item: AVPlayerItem, channel: Channel, url: URL) {
        let size = item.presentationSize
        Diagnostics.shared.record(.warning, "player", "repackaged picture never drew host=\(Remux.transfer(for: url)?.host ?? url.host() ?? "-") "
            + "size=\(Int(size.width))x\(Int(size.height)) after=\(Int(Self.repackagedPicturePatience))s")
        player.pause()
        let failure = TVError.unsupported("the picture doesn't show on this device")
        if tryNextLine(after: failure) { return }
        if tryCatalogFallback(after: failure, channel: channel) { return }
        loading = false
        errorSymbol = "play.slash.fill"
        error = L10n.text("This device couldn't show this video's picture, only its sound. Try another line.")
    }

    /// Whether the app is in front, where a picture on screen draws frames.
    private static var inFront: Bool {
        #if os(macOS)
        NSApplication.shared.occlusionState.contains(.visible)
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    /// Keeps at most one ungrouped audio track playing and refreshes the track picker whenever `item.tracks` populates
    /// or changes (streamed assets and HLS often populate tracks after `.readyToPlay`, #1694).
    private func syncAudioTracks(_ item: AVPlayerItem, generation activeGeneration: UUID, force: Bool = false) {
        // Only where the file's own selection group doesn't cover its tracks: elsewhere AVFoundation picks the track,
        // and a moment of two enabled tracks in a rendition switch mustn't silence the viewer's choice.
        if force || !audioChoices.isEmpty, UngroupedAudio.playOne(item, keeping: audioChoice, avoiding: ungroupedUnplayable) {
            Diagnostics.shared.record(.info, "player", "ungrouped audio tracks; playing one")
        }
        // Subtitle tracks can arrive after the audio ones (#7713): restore the remembered pick whenever the
        // legible options change, not only when the audio ids do — the gate below returns first otherwise.
        if !force, item.status == .readyToPlay {
            Task { [weak self] in
                guard let self, self.item === item else { return }
                await self.mediaTracks.load(item)
                guard self.generation == activeGeneration, self.item === item, !self.externalSubtitles.manuallyChoseFile else { return }
                let options = self.mediaTracks.legible?.options.map(\.displayName) ?? []
                guard self.lateSubtitleRestore?.generation != activeGeneration
                        || self.lateSubtitleRestore?.options != options else { return }
                self.lateSubtitleRestore = (activeGeneration, options)
                if self.restoreSubtitleChoice(item, tracks: self.mediaTracks.legible, scope: self.subtitleScope, source: self.trackSource) {
                    self.externalSubtitles.nativeChosen()
                }
                self.restoreSecondarySubtitleChoice(scope: self.subtitleScope)
            }
        }
        let ids = UngroupedAudio.trackIDs(item)
        guard force || ids != observedAudioTracks else { return }
        observedAudioTracks = ids
        Task { [weak self] in
            let choices = await UngroupedAudio.choices(item)
            // The newest list only: tracks can change again while an older one loads.
            guard let self, self.generation == activeGeneration, self.item === item, self.observedAudioTracks == ids else { return }
            if !choices.isEmpty, UngroupedAudio.playOne(item, keeping: self.audioChoice, avoiding: self.ungroupedUnplayable) {
                Diagnostics.shared.record(.info, "player", "ungrouped audio tracks arrived late; playing one")
            }
            self.audioChoices = choices
            if !choices.isEmpty { _ = self.restoreUngroupedAudioChoice(item, choices: choices, scope: self.subtitleScope, source: self.trackSource) }
            // Tracks that came after the sound was checked: one that decodes, not a remembered dub that doesn't.
            if UngroupedAudio.playDecodable(item, avoiding: self.ungroupedUnplayable) {
                Diagnostics.shared.record(.info, "player", "audio track that decodes chosen")
            }
            self.audioChoice = choices.isEmpty ? nil : UngroupedAudio.playing(item)
        }
    }

    private func clearTimeline() {
        timelineObservation = nil
        hasTimeline = false
        replayProgressDuration = nil
        replayTimeOrigin = nil
        canSeekReplay = false
        replayCanReopen = false
    }

    /// The share of a programme's scheduled length its media holds when a replay counts as the whole programme:
    /// servers cut at their own segments, a few seconds either side of the guide's times.
    private static let completeReplayShare = 0.95

    private func updateTimeline(_ item: AVPlayerItem, replay: ProgrammeReplay?) {
        let ready = item.status == .readyToPlay
        let duration = item.duration.seconds
        let ranges = item.seekableTimeRanges.lazy.map(\.timeRangeValue)
        let hasRange = ranges.contains { $0.duration.seconds > 0 }
        let scheduled = replay.map { $0.end.timeIntervalSince($0.start) }
        // A playlist that holds the programme from start to end is scrubbed as any video is, with its skip buttons and
        // speeds and no new request. One that holds less of it (a sliding window, a first part) is reopened at the
        // position asked for, when its address can be.
        let complete = scheduled.map { duration.isFinite && duration >= $0 * Self.completeReplayShare } ?? false
        let timeline = ready && duration.isFinite && duration > 0
            && (replay == nil || (replayOffset == 0 && hasRange && (!replayCanReopen || complete)))
        if hasTimeline != timeline { hasTimeline = timeline }
        let fallback = ready && !timeline ? scheduled.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } : nil
        if replayProgressDuration != fallback { replayProgressDuration = fallback }
        let seekable = fallback != nil && (replayCanReopen || hasRange)
        if canSeekReplay != seekable { canSeekReplay = seekable }
        if fallback != nil, replayTimeOrigin == nil {
            // Keep the first media timestamp even if the stream's window moves. A stream
            // with no seekable range can still report its timestamp once playback starts.
            replayTimeOrigin = ranges.map { $0.start.seconds }.first { $0.isFinite }
            if replayTimeOrigin == nil, player.currentItem === item, player.timeControlStatus == .playing {
                let seconds = item.currentTime().seconds
                if seconds.isFinite, seconds != 0 { replayTimeOrigin = seconds }
            }
        }
    }

    /// Follows the episode's item (ready, failed, ended), the player's state, and the transfer, for this playback.
    private func watch(_ item: AVPlayerItem, channel: Channel, url: URL, generation activeGeneration: UUID) {
        clearTimeline()
        livePlayCheck = .init()
        pictureReadiness.reset()
        radioConfirmed = false
        self.item = item
        audioChoices = []; audioChoice = nil; observedAudioTracks = []; ungroupedUnplayable = []; liveReadyAt = nil; stuckPlayback.reset()
        mediaTracks.follow(item)
        // Here, not only once the player says its item changed: that can come after the item is ready, and the remembered
        // secondary subtitle was then passed over for the last episode's, which was let go of a moment later.
        subtitles.follow(item)
        let replay = channel.replay
        replayCanReopen = ProgramCatchup.seek(channel, to: 0) != nil
        updateTimeline(item, replay: replay)
        timelineObservation = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration, self.item === item, self.timelineObservation != nil else { return }
                self.updateTimeline(item, replay: replay)
            }
        }
        tracksObservation = item.observe(\.tracks, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration, self.item === item else { return }
                self.syncAudioTracks(item, generation: activeGeneration)
                self.revealPictureIfReady()
            }
        }
        observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let failure = item.error
            let refused = Self.refusedLink(failure, log: item.errorLog())
            let network = Self.networkFailure(failure)
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration, self.item === item else { return }
                if self.timelineObservation != nil { self.updateTimeline(item, replay: replay) }
                if status == .readyToPlay {
                    if self.replayReopenPaused {
                        self.replayReopenPaused = false
                        _ = self.recoveryPause.consumeStayPaused()
                    }
                    if self.isLive { self.liveReadyAt = .now }
                    self.lineReadyAt = .now; self.lineWatch?.cancel(); self.lineWatch = nil
                    self.noteLivePlay(.itemReady)
                    self.noteRungRecovered(url)
                    self.syncAudioTracks(item, generation: activeGeneration, force: true)
                    Task { [weak self] in
                        guard let self, self.item === item else { return }
                        await self.mediaTracks.load(item)
                        guard self.generation == activeGeneration, self.item === item else { return }
                        if !self.externalSubtitles.manuallyChoseFile,
                           self.restoreSubtitleChoice(item, tracks: self.mediaTracks.legible, scope: self.subtitleScope, source: self.trackSource) {
                            self.externalSubtitles.nativeChosen()
                        }
                        self.restoreSecondarySubtitleChoice(scope: self.subtitleScope)
                        // Which one plays from the start, for "no subtitles until I picked one" (#11598).
                        if let group = self.mediaTracks.legible, !group.options.isEmpty {
                            let on = item.currentMediaSelection.selectedMediaOption(in: group.group)
                            let sound = self.mediaTracks.audio.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0.group) }
                            Diagnostics.shared.record(.info, "subtitles", "at start on=\(on?.extendedLanguageTag ?? (on == nil ? "none" : "unnamed")) of=\(group.options.map { $0.extendedLanguageTag ?? "-" }.joined(separator: ",")) audio=\(sound?.extendedLanguageTag ?? "-") saved=\(SubtitleChoice.preference(for: self.subtitleScope, source: self.trackSource) != nil)")
                        }
                        if self.audioChoices.isEmpty, UngroupedAudio.trackIDs(item).count <= (self.mediaTracks.audio?.options.count ?? 0) {
                            _ = self.restoreAudioChoice(item, tracks: self.mediaTracks.audio, scope: self.subtitleScope, source: self.trackSource)
                        }
                    }
                    self.checkingPicture = Self.repackagable(url)
                    self.restorePositionIfNeeded(item)
                    self.loading = self.pendingResume != nil || self.restoringPosition
                    self.revealPictureIfReady()
                    Diagnostics.shared.record(.info, "player", "ready host=\(self.transfer.host ?? channel.url.host() ?? "-")")
                    if !self.rescueAttempt.ready, url == self.rescueAttempt.address, let rung = self.rescueAttempt.rung, let began = self.rescueAttempt.began {
                        Diagnostics.shared.record(.warning, "player", "rescued rung=\(rung) trouble=\(self.rescueAttempt.trouble?.rawValue ?? "-") host=\(self.rescueAttempt.origin?.host() ?? "-") after=\(began.duration(to: .now).components.seconds)s")
                    }
                    self.rescueAttempt.ready = true
                    Task { [weak self] in
                        let format = await Self.recordVideoFormat(item)
                        guard let self, self.generation == activeGeneration, self.item === item else { return }
                        self.trackPicture = format.shown.map { (ObjectIdentifier(item), $0) }
                        // Dolby Vision 7 that AVPlayer reads by itself plays its base layer alone: repackaged, its RPUs
                        // say whether the enhancement layer is full, and a full one plays in AetherEngine with both layers.
                        if format.dolbyVision7, self.checkingPicture,
                           DolbyVisionFEL.readsLayer(engine: PlayerEngine.effective, isOn: DolbyVisionFEL.composes(),
                                                     aetherRuns: AetherEngineLoader.isAvailable, failed: self.failedEngines) {
                            Diagnostics.shared.record(.info, "player", "dolby vision 7 read by AVPlayer; repackaging for its enhancement layer")
                            self.repackage(item, channel: channel, url: url, generation: activeGeneration)
                            return
                        }
                        guard self.checkingPicture else { return }
                        let refused = format.refused
                        // AV1 that AVPlayer can't decode plays its sound alone: repackaged, AetherEngine takes the file
                        // over and decodes it with dav1d (`AV1Playback`, #8060).
                        if AV1Playback.refused(refused),
                           AV1Playback.playsInAether(unplayable: true, engine: PlayerEngine.effective,
                                                     aetherRuns: AetherEngineLoader.isAvailable, failed: self.failedEngines) {
                            Diagnostics.shared.record(.info, "player", "av1 refused by AVPlayer; repackaging for AetherEngine")
                            self.repackage(item, channel: channel, url: url, generation: activeGeneration)
                            return
                        }
                        // While it is repackaged, `checkingPicture` stays on: the once-a-second resume would otherwise
                        // jump to the saved position and play this item's sound with no picture until then (#515).
                        if Remux.showsPicture(refused) { self.repackage(item, channel: channel, url: url, generation: activeGeneration); return }
                        self.checkingPicture = false; self.restorePositionIfNeeded(item); self.revealPictureIfReady(); self.revealAudioIfPlaying()
                        // The repackaged file converts its sound as well; this one is checked once its picture plays as it is.
                        let sound = await PlayableSound.check(item)
                        guard self.generation == activeGeneration, self.item === item else { return }
                        await self.followSound(sound, item: item, channel: channel, url: url, generation: activeGeneration)
                    }
                    self.checkSegmentedPicture(item, channel: channel, url: url, generation: activeGeneration)
                    self.checkHiddenVideo(item, channel: channel, url: url, generation: activeGeneration)
                    if self.repackagedForPicture || (self.rescueAttempt.address == url && ["rescue-ts", "rescue-ts-implicit-hlg"].contains(self.rescueAttempt.rung ?? "")) {
                        self.watchRepackagedPicture(item, channel: channel, url: url, generation: activeGeneration)
                    }
                }
                if status == .failed {
                    // Everything below, after a stream of VP9 alone (`retryConvertingPicture`) is ruled out.
                    let chain: @MainActor () -> Void = { [weak self] in
                        guard let self, self.generation == activeGeneration, self.item === item else { return }
                        if self.retryDirectHLS(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        if self.rescueFailed(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        if Self.refusedVariant(failure), self.retryRemuxHLG(item, channel: channel, url: url, generation: activeGeneration) { return }
                        if self.retryThroughProxy(after: failure, channel: channel, url: url, generation: activeGeneration, gatewayOnly: true, otherwise: { _ in }) { return }
                        if self.retryRange(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        if self.rescueLink(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        if self.retryHDR(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        if self.retryConvertingAudio(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                        let giveUp = { @MainActor [weak self] (reason: String?) -> Void in
                            guard let self, self.generation == activeGeneration else { return }
                            if self.retryDirectHLS(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                            self.giveUp(failure, item: item, channel: channel, url: url, refused: refused, network: network, proxyReason: reason)
                        }
                        // The rest of the chain; a link the container rescue finds nothing for comes back here. One tail: `giveUp`.
                        let rest: @MainActor () -> Void = { [weak self] in
                            guard let self, self.generation == activeGeneration else { return }
                            if self.recoverLoopback(Self.urlErrorCode(failure), channel: channel, url: url, generation: activeGeneration) { return }
                            if self.reopenedAfterDrop, self.resumeAfterDrop(failure, channel: channel, url: url, generation: activeGeneration) { return }
                            if self.retryThroughProxy(after: failure, channel: channel, url: url, generation: activeGeneration, otherwise: giveUp) { return }
                            giveUp(nil)
                        }
                        if self.retryUnopened(after: failure, channel: channel, url: url, generation: activeGeneration, otherwise: rest) { return }
                        rest()
                    }
                    if self.retryConvertingPicture(after: failure, channel: channel, url: url, generation: activeGeneration, otherwise: chain) { return }
                    chain()
                }
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] notification in
            let failure = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let refused = Self.refusedLink(failure, log: item?.errorLog())
            let logStatus = item?.errorLog()?.events.last?.errorStatusCode
            Task { @MainActor [weak self] in
                guard let self, let item, self.generation == activeGeneration, self.item === item else { return }
                if self.retryDirectHLS(after: failure, channel: channel, url: url, generation: activeGeneration) { return }
                if self.recoverLoopback(Self.urlErrorCode(failure), channel: channel, url: url, generation: activeGeneration) { return }
                if self.resumeAfterDrop(failure, channel: channel, url: url, generation: activeGeneration) { return }
                let host = self.transfer.host ?? channel.url.host()
                let at = Int(self.player.currentTime().seconds.isFinite ? self.player.currentTime().seconds : -1)
                let interrupted: @MainActor () -> Void = { [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    Diagnostics.shared.record(.error, "player", "interrupted host=\(host ?? "-") at=\(at)s \(failure.map(Self.describe) ?? "-") \(self.failureContext(channel, url: url, item: item))")
                    if self.retryLive(after: failure) { return }
                    if self.tryNextLine(after: failure) { return }
                    let loopback = ["127.0.0.1", "localhost"].contains(url.host() ?? "")
                    let summary = PlaybackFailure.describe(failure, httpStatus: self.transfer.httpStatus ?? logStatus,
                                                           host: host, upstream: self.transfer.failure,
                                                           isLoopback: loopback, refused: refused)
                    if self.tryCatalogFallback(after: failure, channel: channel, details: summary.details) { return }
                    self.errorSymbol = summary.symbol
                    self.errorDetails = summary.details
                    self.error = failure == nil ? L10n.text("Playback was interrupted.") : summary.message
                    self.loading = false
                }
                // A link that played and then was refused has usually expired: a fresh one plays on from here.
                if self.renewRefusedLink(after: failure, refused: refused, channel: channel, generation: activeGeneration, otherwise: interrupted) { return }
                // A live playlist that names a segment differently on each reload plays on through the proxy, which
                // keeps the names (#9069). A room asks its platform instead (`retryLive`).
                if self.isLive, LiveReopen.contradicted(failure),
                   self.retryThroughProxy(after: failure, channel: channel, url: url, generation: activeGeneration, otherwise: { _ in interrupted() }) { return }
                interrupted()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The queue may already have moved on to the next episode (its generation replaced
                // this one) before this lands. The episode still played to its end, so an item-count
                // timer counts it down; but never fires here, or it would stop the episode that
                // followed. A manual skip never posts this, so it never counts.
                guard self.generation == activeGeneration else {
                    if !SleepTimer.shared.endsWithItem { _ = SleepTimer.shared.itemEnded() }
                    return
                }
                // Sleep Timer, End of Episode: stop here; a queued next episode waits for Play.
                if SleepTimer.shared.endsWithItem {
                    self.saveHistory(completed: true); self.scrobble(.ended)
                    _ = SleepTimer.shared.itemEnded()
                    return
                }
                if self.sleepFadeRevision != nil { self.saveHistory(completed: true); self.scrobble(.ended); return }
                // Played to its end with items still to go: count it down, then move on as usual.
                _ = SleepTimer.shared.itemEnded()
                // The queue plays the next episode by itself; `queueMoved` takes over from here.
                if self.upcoming != nil { return }
                self.saveHistory(completed: true); self.scrobble(.ended)
                if self.looping {
                    self.restartSkipPass()
                    self.player.seek(to: .zero); self.player.play()
                } else { self.onPlaybackEnded?() }
            }
        }
        timeObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration, self.item === item, self.player.currentItem === item else { return }
                // The status now, not when it was announced: two changes close together may get here out of order, and a
                // "waiting" handled last stayed up over the next episode while it played (#8732).
                let status = self.player.timeControlStatus
                let waiting = status == .waitingToPlayAtSpecifiedRate, paused = status == .paused, playing = status == .playing
                self.noteLivePlay(playing ? .playing : .notPlaying)
                if playing { self.confirmRadioIfPlaying() }
                if playing || waiting { self.replayReopenPaused = false }
                if playing, !self.sleepFade.isActive, self.sleepFadeRevision != nil { self.cancelSleepFade() }
                self.buffering = waiting
                self.paused = paused
                self.recoveryPause.update(paused: paused, at: ProcessInfo.processInfo.systemUptime)
                // No plugin conversion ahead of time while a video plays or loads: it ran a core flat out (#1428).
                PluginConversionAhead.playbackChanged(!paused)
                #if os(macOS)
                self.displayAwake.hold(!paused)
                #endif
                if paused { self.clearBoost(); self.saveHistory(); self.scrobble(.paused) }
                if playing { self.scrobble(.playing); self.endOpeningBuffer() }
                // A queued episode the queue moved to plays under the picture already on screen.
                if playing, self.showsPicture { self.countPlay(.started) }
                if playing, !self.showsPicture {
                    self.revealPictureIfReady()
                    // Only an item that lists a picture: a radio stream's sound is all there is (never held).
                    // So is the repackaged item that follows, until its own picture shows.
                    if !self.showsPicture, (self.checkingSegmentsActive && self.itemListsPicture) || self.repackagedForPicture {
                        self.holdSound()
                    }
                    if !self.showsPicture {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(350))
                            guard let self, self.generation == activeGeneration, self.player.timeControlStatus == .playing,
                                  !self.showsPicture, let item = self.item, self.player.currentItem === item else { return }
                            self.revealPictureIfReady()
                            guard !self.showsPicture,
                                  self.pictureReadiness.shouldRevealWithoutFrame(itemReady: item.status == .readyToPlay,
                                                                                 playing: true,
                                                                                 pendingResume: self.pendingResume != nil || self.restoringPosition,
                                                                                 checkingPicture: self.checkingPicture,
                                                                                 checkingSegments: self.checkingSegmentsActive,
                                                                                 repackagingSegments: self.repackagingSegments) else { return }
                            self.showPicture(delay: 0.35)
                        }
                    }
                }
            }
        }
        muteObservation = player.observe(\.isMuted, options: [.initial, .new]) { [weak self] player, _ in
            let muted = player.isMuted
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The hold's own mute isn't the viewer's; an unmute meanwhile is, and ends the hold.
                if self.soundHeld { if !muted { self.soundHeld = false } else { return } }
                self.muted = muted
            }
        }
        // Every way of changing the player's sound goes through this property: AVKit's own slider, the Mac wheel
        // and arrow keys, and the Sleep Timer's fade. Keep the last level for the next launch.
        volumeObservation = player.observe(\.volume, options: [.new]) { [weak self] _, change in
            guard let level = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.volume = level
                // Saved once the level settles: a slider drag or the Sleep Timer's fade changes it many times a
                // second, and each write wakes every defaults observer in the app.
                self.volumeSave?.cancel()
                self.volumeSave = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    UserDefaults.standard.set(Double(level), forKey: "playerVolume")
                }
            }
        }
        openingStart = OpeningStart(); openingBuffer = false
        sampler = Task { [weak self] in
            var history: [(date: Date, bytes: Int64)] = []
            var tick = 0
            while !Task.isCancelled {
                guard self?.sample(&history, tick: tick, channel: channel, url: url, generation: activeGeneration) == true else { return }
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
    private func sample(_ history: inout [(date: Date, bytes: Int64)], tick: Int, channel: Channel, url: URL, generation activeGeneration: UUID) -> Bool {
        guard generation == activeGeneration else { return false }
        let origin = channel.url.host()
        // Once the queue has moved on, `queueMoved` is about to take over the next episode.
        guard let item, player.currentItem === item else { return true }
        // A change missed while the queue moved to the next episode: its words must not stay over a playing picture.
        if buffering, player.timeControlStatus == .playing { buffering = false }
        restorePositionIfNeeded(item)
        if pendingResume == nil, !restoringPosition { markClock() }
        let time = player.currentTime().seconds
        position = time.isFinite ? max(0, time) : 0
        let length = item.duration.seconds
        duration = length.isFinite ? max(0, length) : 0
        if item.status == .readyToPlay { updateSkipping(time: time, duration: length, playing: player.rate > 0) }
        throttleBoost(item)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaRateLog") { logRate(item) }
        #endif
        if let replay = channel.replay {
            updateTimeline(item, replay: replay)
        } else {
            catchUpLive(item)
        }
        queueUpcomingIfDue(item)
        if let url = playing?.url { CENCStreams.updatePosition(for: url, seconds: pendingResume ?? player.currentTime().seconds) }
        if tick % 5 == 0 { saveHistory() }
        if player.timeControlStatus == .playing { reportToServer(.tick) }
        // Read away from the main thread (`ItemLogReader`, #6517): the last reading, a second old at most.
        let logs = itemLogs.latest(item)
        let now = Date()
        var next = Transfer(received: logs?.received ?? 0)
        next.local = savedDownload || url.isFileURL
        // A resource-loader stream's bytes never reach the access log.
        let cloud = automatic.flatMap { CloudStreams.transfer(for: $0) ?? Remux.transfer(for: $0) }
        let liveTransfer = Remux.liveTransfer(for: url)
        if let liveTransfer { next.received = liveTransfer.received }
        else if let cloud { next.received = max(next.received, cloud.received) }
        // HLS through the local proxy: it sees upstream bytes as they arrive.
        let upstream = liveTransfer == nil ? proxy?.stats.snapshot : nil
        if let upstream { next.received = max(next.received, upstream.received) }
        history.append((now, next.received))
        history.removeAll { now.timeIntervalSince($0.date) > 5 }
        if let first = history.first, now.timeIntervalSince(first.date) >= 1 {
            next.bytesPerSecond = Double(next.received - first.bytes) / now.timeIntervalSince(first.date)
        }
        // Prefer the decoded media's own bitrate; single-variant playlists declare none. `RequiredRate` keeps the
        // lowest of the recent samples, not of the whole play (#10912).
        if let last = logs?.last {
            // The access log can report an infinite bitrate (crash d7b70a868820); skip it rather than show it.
            let media = max(0, last.averageVideoBitrate) + max(0, last.averageAudioBitrate)
            let indicated = last.indicatedBitrate
            // A local live adapter advertises headroom for peaks, not the stream's actual network bitrate.
            let current = media > 0 && media.isFinite ? media / 8 : (!Remux.isRemuxed(url) && indicated > 0 && indicated.isFinite ? indicated / 8 : nil)
            next.required = requiredRate.update(current)
        }
        // The Mac plays HLS through a local proxy; name the real server instead.
        let segmentHost = logs?.last?.uri.flatMap { URL(string: $0)?.host() }
        next.host = segmentHost.flatMap { ["127.0.0.1", "localhost"].contains($0) ? nil : $0 } ?? cloud?.host ?? origin
        if let upstream {
            next.host = upstream.host ?? next.host
            next.httpStatus = upstream.status.flatMap { (400..<600).contains($0) ? $0 : nil }
            next.failure = upstream.failure ?? upstream.status.map { "HTTP \($0)" }
        }
        if next.failure == nil, let error = logs?.error, let date = error.date, now.timeIntervalSince(date) < 30 {
            // The loopback server behind the episode stopped listening: AVPlayer would keep trying it for 30 s.
            if error.errorDomain == NSURLErrorDomain,
               recoverLoopback(error.errorStatusCode, channel: channel, url: url, generation: activeGeneration, fromFailure: false) { return false }
            if (400..<600).contains(error.errorStatusCode) { next.httpStatus = error.errorStatusCode }
            next.failure = error.errorComment ?? "\(error.errorDomain) \(error.errorStatusCode)"
        }
        playCopyIfSlow(channel, waiting: item.status == .unknown || item.status == .readyToPlay && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                           && player.reasonForWaitingToPlay != .waitingForCoordinatedPlayback, generation: activeGeneration)
        if reopenIfSilent(item, received: next.received, channel: channel, url: url, generation: activeGeneration) { return false }
        resumeIfReady(item)
        if leaveIfStuck(item, received: next.received, required: next.required, channel: channel) { return false }
        if !showsPicture || next.received == 0 { next.loaded = startEarlyIfKeepingUp(item, streamed: cloud != nil && liveTransfer == nil) }
        // The first bytes answer the connecting step, so it gives way instead of standing over this one (#10912).
        if transfer.received == 0, transfer.loaded == 0, next.received > 0 || next.loaded > 0 { note(L10n.text("Receiving video from %@", Self.server(next.host)), replacing: "server") }
        if let failure = next.failure, failure != transfer.failure { note(L10n.text("Trouble with %@ (%@), trying again", Self.server(next.host), failure)) }
        transfer = next
        #if DEBUG
        if QALaunch.page?.hasPrefix("play-source:") == true || QALaunch.page == "resume-last" || UserDefaults.standard.string(forKey: "qaPlay") != nil
            || UserDefaults.standard.string(forKey: "qaPlayURL") != nil || UserDefaults.standard.string(forKey: "qaPlayCaching") != nil
            || UserDefaults.standard.string(forKey: "qaPlayCached") != nil {
            let report: [String: Any] = ["seconds": position, "duration": duration, "ready": item.status == .readyToPlay,
                "rate": player.rate, "error": error ?? "", "danmakuCount": danmaku.count,
                "errorDetail": item.error.map(Self.describe) ?? "", "videoWidth": item.presentationSize.width, "videoHeight": item.presentationSize.height,
                "enhance": enhancer.summary, "upscaling": enhancer.status.upscaling, "smoothing": enhancer.status.smoothing,
                "screenHz": Self.screenRate,
                "danmakuState": catalogDanmaku.automaticState, "cached": catalogDanmaku.fromCache,
                "introEnd": skipSettings.introEnd, "outroLength": skipSettings.outroLength,
                "introStart": skipSettings.introStart, "outroTail": skipSettings.outroTail,
                "requestedResumePosition": requestedResumePosition ?? 0, "restoredPosition": restoredPosition ?? 0,
                "audioTracks": mediaTracks.audio.map { group in group.options.map(group.name) } ?? [],
                "audioSelected": mediaTracks.audio.flatMap { group in mediaTracks.selected(in: group).map(group.name) } ?? "",
                "subtitleSelected": mediaTracks.legible.flatMap { group in mediaTracks.selected(in: group).map(group.name) } ?? "",
                "ungroupedAudio": audioChoices.count]
            // `-qaAudioTrack <n>`: the nth option of the Audio menu, chosen once it is there, as the menu would but
            // without remembering it (that writes a preference the user's own copy of the app reads).
            let pick = UserDefaults.standard.integer(forKey: "qaAudioTrack")
            if pick > 0, let group = mediaTracks.audio, group.options.indices.contains(pick - 1),
               mediaTracks.selected(in: group) != group.options[pick - 1] {
                mediaTracks.select(group.options[pick - 1], in: group)
            }
            try? JSONSerialization.data(withJSONObject: report).write(to: URL.cachesDirectory.appending(path: "qa-playback.json"), options: .atomic)
        }
        #endif
        if (loading || buffering) && tick % 5 == 0 {
            Diagnostics.shared.record(.debug, "player", "waiting host=\(next.host ?? "-") received=\(next.received) speed=\(Int(next.bytesPerSecond ?? -1)) required=\(Int(next.required ?? -1)) failure=\(next.failure ?? "-")")
        }
        return true
    }
    /// A live stream playing before everything its playlist still lists shows a frozen picture (`LiveEdge`); it
    /// jumps to the live edge, as a web player does, instead of waiting for someone to open it again.
    private func catchUpLive(_ item: AVPlayerItem) {
        guard !catchingUpLive, item.status == .readyToPlay, item.duration.isIndefinite, player.timeControlStatus == .playing,
              let edge = LiveEdge.target(position: player.currentTime(), seekable: item.seekableTimeRanges.map(\.timeRangeValue)) else { return }
        catchingUpLive = true
        Diagnostics.shared.record(.info, "player", "live catch-up from=\(Int(player.currentTime().seconds))s to=\(Int(edge.seconds))s")
        player.seek(to: edge) { [weak self] _ in
            Task { @MainActor [weak self] in self?.catchingUpLive = false }
        }
    }
    /// Domain and code of the error and its underlying cause: AVFoundation's messages alone
    /// ("The operation could not be completed") don't tell an HTTP 403 from a decoder failure.
    nonisolated static func describe(_ error: Error) -> String { Diagnostics.describe(error) }
    #if DEBUG
    /// The screen's refresh rate now, which on Apple TV follows the display mode.
    private static var screenRate: Int {
        #if os(macOS)
        return NSScreen.main?.maximumFramesPerSecond ?? 0
        #else
        return UIApplication.shared.appWindowScene?.screen.maximumFramesPerSecond ?? 0
        #endif
    }
    #endif
    /// What a failure report needs besides the error: the source, the way the stream reaches AVPlayer,
    /// its format, and AVPlayer's own last network error (often the HTTP status of one segment).
    private func failureContext(_ channel: Channel, url: URL, item: AVPlayerItem?) -> String {
        let scheme = url.scheme ?? "-"
        let via = ["http", "https"].contains(scheme) ? (["127.0.0.1", "localhost"].contains(url.host() ?? "") ? "local-proxy" : "direct") : scheme
        let format = channel.url.pathExtension.isEmpty ? "-" : String(channel.url.pathExtension.lowercased().prefix(5))
        var text = "source=\(channel.historyContext?.sourceKey ?? "-") live=\(isLive) via=\(via) format=\(format)"
        // A repackaged file: what its playlist told AVPlayer, which may refuse it on that alone (#769).
        if let variant = Remux.variant(url) { text += " variant=\(variant)" }
        if let event = item?.errorLog()?.events.last {
            text += " log=\(event.errorStatusCode) \(event.errorDomain) \(event.errorComment ?? "-")"
        }
        return text
    }
    func stop() {
        // An engine takes its position with it: where it was is saved and told first (#9433).
        let engineWasPlaying = mpv != nil
        // Not after its end, already saved as watched: the engine's last position can be a little before it.
        if engineWasPlaying, !engineEnded { saveHistory(); scrobble(.closed) }
        stopMPV(); failedEngines = []
        replaySeek?.cancel(); replaySeek = nil
        replaySeekTarget = nil; replaySeekID = nil
        replayOffset = 0
        countPlay(.abandoned); attempt = nil
        releaseSound()
        cancelSleepFade()
        #if os(macOS)
        displayAwake.hold(false)
        #endif
        if let part = bilibiliPart, let item, item.status == .readyToPlay, Incognito.remembers(playing: historyContext) {
            let seconds = item.currentTime().seconds
            Task { await BilibiliHeartbeat.shared.report(part, seconds: seconds, final: true) }
        }
        if !engineWasPlaying { saveHistory(); scrobble(.closed) }
        traktPlayback = nil; traktSession = TraktScrobbleSession(); audiencePlayback = nil
        serverItem = nil; serverSession = MediaServerReportSession()
        discardUpcoming()
        upcomingAttempted = false; skipsToUpcoming = false; advanced = nil
        upcomingEpisode = nil; onAdvance = nil; playsOn = { false }; clearBoost()
        if let url = playing?.url { CENCStreams.stop(url) }
        if let automatic { CloudStreams.stop(automatic); Remux.stop(automatic) }
        stopRescue()
        #if os(tvOS)
        HDRDisplay.reset()
        airPlaySpeaker?.cancel(); airPlaySpeaker = nil; airPlayLooked = nil
        #endif
        if playing != nil { ErrorReports.shared.stoppedPlaying() }
        PluginConversionAhead.playbackChanged(false)
        playing = nil
        catalogDanmaku.clear(); viewerDanmaku.stop(); sourceDanmaku = []
        externalSubtitles.stop()
        subtitles.follow(nil)
        mediaTracks.follow(nil)
        subtitleScope = nil; trackSource = nil
        historyContext = nil; pendingResume = nil; restoringPosition = false; exactResume = false
        checkingSegmentsActive = false; repackagingSegments = false
        sync.end()
        requestedResumePosition = nil; restoredPosition = nil
        skipScope = nil; skipSettings = EpisodeSkipSettings(); skipPass = EpisodeSkipPass()
        fingerprintTasks.values.forEach { $0.cancel() }; fingerprintTasks = [:]; detectedSkipTimes = FingerprintSkipTimes()
        skipNotice = nil; introNoticeUntil = nil; introNoticeScope = nil
        position = 0; duration = 0; editingSkip = false; resumeAfterEditing = false; seekingSegment = false
        skipLookup?.cancel(); skipLookup = nil; skipLookupRevision = UUID()
        skipLookupStarted = false; skipChannel = nil; remoteSkips = []; skipLookupNotBefore = .distantPast; onlineSkipStatus = .off
        sourceSkips = []; skipOffer = nil; skipOfferWindow.reset(); skippedSource = []; chapters = []; bilibiliPart = nil
        onPlaybackEnded = nil; onUnplayableFile = nil; onFallbackLine = nil
        if player.currentItem != nil {
            let seconds = player.currentTime().seconds
            Diagnostics.shared.record(.info, "player", "stop at=\(seconds.isFinite ? Int(seconds) : -1)s")
        }
        generation = UUID()
        recoveryPause.clear()
        #if os(iOS)
        airPlayRelay?.cancel(); airPlayRelay = nil
        airPlayRestore?.cancel(); airPlayRestore = nil; airPlayRestoreID = nil
        wasOnAirPlay = false; restoreAfterAirPlay = false
        attached = nil; relayAddress = nil; relayedForAirPlay = nil
        #endif
        chat?.stop(); chat = nil
        preparation?.cancel(); preparation = nil
        lineWatch?.cancel(); lineWatch = nil
        pictureWatch?.cancel(); pictureWatch = nil; pictureWatchItem = nil; repackagedForPicture = false
        sampler?.cancel(); sampler = nil
        transfer = Transfer(); steps = []; requiredRate.reset()
        error = nil; errorDetails = nil; errorSymbol = "play.slash.fill"; switchNotice = nil
        if let proxy { Task { await proxy.stop() } }
        proxy = nil; proxyOrigin = nil; canRetryDirectHLS = false
        observation = nil
        clearTimeline()
        tracksObservation = nil; observedAudioTracks = []
        timeObservation = nil
        muteObservation = nil
        volumeObservation = nil
        buffering = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        failureObserver = nil
        // A floating window closes the moment its player is empty: the last frame stays until the next episode replaces it.
        player.pause(); if !keepsLastFrame { player.removeAllItems() }
        keepsLastFrame = false
        item = nil
    }
    /// Records where the episode is; `item` is the episode's own, which the queue may already have moved past.
    func saveHistory(completed: Bool = false, item: AVPlayerItem? = nil) {
        let length: Double, time: Double
        if item == nil, let mpv {
            guard mpv.started else { return }
            length = mpv.duration > 0 ? mpv.duration : .nan
            time = completed && length.isFinite ? length : mpv.position
        } else {
            guard let item = item ?? self.item, item.status == .readyToPlay,
                  pendingResume == nil, !restoringPosition, !seekingSegment else { return }
            length = item.duration.seconds
            time = completed && length.isFinite ? length : item.currentTime().seconds
        }
        guard time.isFinite, time >= 1 else { return }
        // While a TV plays this, here is paused where the cast began; that is not where the viewer is (#10755).
        if let castPlace, !completed, time < castPlace - 0.25 { return }
        if let playing { recordCachedPlayback?(playing, time, length.isFinite ? length : 0) }
        guard let context = historyContext else { return }
        if lastHistoryPosition.map({ abs($0 - time) >= 0.25 }) ?? true {
            lastHistoryPosition = time
            history.record(context, position: time, duration: length.isFinite ? length : 0)
        }
        if let part = bilibiliPart, Incognito.remembers(playing: context) { Task { await BilibiliHeartbeat.shared.report(part, seconds: time, final: completed) } }
    }

    /// Tells Trakt the video started, paused or stopped: at these player events only, never on a timer (#2957). The
    /// scrobbler sends it off the main thread and asks Incognito first. `item` is the episode's own, which the queue may
    /// already have moved past.
    private func scrobble(_ event: TraktScrobbleSession.Event, item: AVPlayerItem? = nil) {
        // Playing here again ends the cast's claim on history: where this device is counts from now (#10755).
        if event == .playing { castPlace = nil }
        // A source set to Don't Save tells nobody either (`SourceHistoryMode`).
        guard Incognito.remembers(playing: historyContext) else { return }
        // A media server hears the same events, and where playback is every few seconds between them (`sample`).
        switch event {
        case .playing: reportToServer(.playing, item: item)
        case .paused: reportToServer(.paused, item: item)
        case .ended: reportToServer(.ended, item: item)
        case .closed: reportToServer(.closed, item: item)
        }
        reportToAudience(event, item: item)
        guard scrobblesToTrakt, Trakt.isAvailable, let playback = traktPlayback,
              let place = reportedPlace(ended: event == .ended, item: item),
              let progress = TraktScrobble.progress(position: place.time, duration: place.length),
              let action = traktSession.next(event, progress: progress) else { return }
        TraktScrobbler.shared.report(action, playback, progress: progress)
    }

    /// Where playback is, for the reports above: the engine's own place while mpv or AetherEngine plays (they have no
    /// AVPlayer item, and nothing they played was reported, #9433), else the item's.
    private func reportedPlace(ended: Bool, item: AVPlayerItem?) -> (time: Double, length: Double)? {
        if item == nil, let mpv {
            // The engine says 0 until its first clock sample, also when it resumes in the middle.
            guard mpv.started, mpv.duration > 0, ended || mpv.position > 0 else { return nil }
            return (ended ? mpv.duration : mpv.position, mpv.duration)
        }
        guard let item = item ?? self.item, item.status == .readyToPlay else { return nil }
        let length = item.duration.seconds
        // Before the resume seek lands, where it is going is where the viewer is.
        return (ended ? length : (pendingResume ?? item.currentTime().seconds), length)
    }

    /// Shares that the viewer watches this title, in its audience (App/WatchAudience.swift): at a pause, the end or
    /// closing (at most every two minutes while it plays on), once a little of it was watched.
    private func reportToAudience(_ event: TraktScrobbleSession.Event, item: AVPlayerItem? = nil) {
        guard event != .playing, let playback = audiencePlayback, let place = reportedPlace(ended: event == .ended, item: item),
              let progress = TraktScrobble.progress(position: place.time, duration: place.length) else { return }
        WatchAudienceReporter.shared.report(playback, progress: progress, final: event != .paused)
        BangumiSync.shared.watched(playback, progress: progress)
    }

    /// The video's TMDB match key, as the online intro and outro lookup uses it. Debug builds: `-qaTraktItem movie:603`
    /// (or `episode:<show>:<season>:<episode>`) stands in for a match, for QA against a local Trakt (`-qaTrakt`).
    private static func traktPlayback(_ channel: Channel, key: String?) -> TraktPlayback? {
        let episode = channel.historyContext?.episodeName ?? channel.name
        #if DEBUG
        if let spec = UserDefaults.standard.string(forKey: "qaTraktItem"), let item = TraktScrobble.Item(spec: spec) {
            return TraktPlayback(matchKey: key ?? "qa", episodeName: episode, item: item)
        }
        #endif
        guard let key else { return nil }
        return TraktPlayback(matchKey: key, episodeName: episode)
    }

    /// Tells the Emby, Jellyfin or Plex server playing where playback is (#3658): on starting, pausing, playing again
    /// and stopping, and every 10 seconds while it plays (`MediaServerReportSession`). Off the main thread, and not in
    /// Incognito (`MediaServerReporter`).
    private func reportToServer(_ event: MediaServerReportSession.Event, item: AVPlayerItem? = nil) {
        guard let serverItem, Incognito.remembers(playing: historyContext), let place = reportedPlace(ended: event == .ended, item: item),
              let report = serverSession.next(event, position: place.time, duration: place.length, now: Date()) else { return }
        MediaServerReporter.shared.report(report, for: serverItem)
    }

    /// Where a TV cast reached (#10755), recorded as local playback records it: history, and the Emby,
    /// Jellyfin or Plex server's reports, from the TV's place instead of this device's paused one. The cast
    /// calls this at most every ten seconds, on each pause and resume, and once when it ends (`final`:
    /// stopped, or the player closed while the TV plays on), so nothing here writes on the poll's rhythm.
    func castProgress(position time: Double, duration length: Double, paused: Bool, final: Bool) {
        // Playback here again (another episode, say) means the TV's place is no longer this video's.
        guard time.isFinite, time >= 1, !isBroadcast, self.paused || final else { return }
        castPlace = time
        if let playing { recordCachedPlayback?(playing, time, length.isFinite ? length : 0) }
        if let context = historyContext, lastHistoryPosition.map({ abs($0 - time) >= 0.25 }) ?? true {
            lastHistoryPosition = time
            history.record(context, position: time, duration: length.isFinite ? length : 0)
        }
        // This device paused as the cast began, which the server heard; the TV playing is a resume to it,
        // then its clock and pauses, and a stop when the cast ends. `MediaServerReportSession` throttles
        // the clock to its interval and marks watched at its share, as for local playback.
        let event: MediaServerReportSession.Event = final ? .closed : paused ? .paused
            : serverSession.paused ? .playing : .tick
        guard let serverItem, Incognito.remembers(playing: historyContext),
              let report = serverSession.next(event, position: time, duration: length, now: Date()) else { return }
        MediaServerReporter.shared.report(report, for: serverItem)
    }

    /// Where the server playing says to start, asked while the file is being prepared.
    private func serverPosition(_ channel: Channel) -> Task<MediaServerState?, Never>? {
        guard let item = serverItem, channel.historyContext != nil else { return nil }
        return Task { await MediaServerPlayback.state(item) }
    }

    /// Starts at the server's position instead of this device's when the server's is newer: the item was played on
    /// another device since (`MediaServerResume`).
    private func applyServerPosition(_ lookup: Task<MediaServerState?, Never>, channel: Channel) async {
        let state = await lookup.value
        guard let state, let context = channel.historyContext else { return }
        let entry = history.entries.first {
            $0.id == context.id && $0.context.episodeID == context.episodeID && $0.context.episodeFlag == context.episodeFlag
        }
        // What this device would do: the position it was asked to start at, else a start, when it played the item.
        let local = channel.resumePosition ?? (entry == nil ? nil : 0)
        let start = MediaServerResume.position(local: local, localDate: entry?.updatedAt, server: state)
        Diagnostics.shared.record(.info, "player", "server position=\(Int(state.position))s watched=\(state.watched) local=\(local.map { "\(Int($0))s" } ?? "-") start=\(Int(start ?? 0))s")
        guard start != pendingResume else { return }
        pendingResume = start; requestedResumePosition = start
    }

    /// Per-episode state: where its history goes, where it resumes, the intro and outro to skip, its danmaku.
    /// `live` is a live room: it always plays at 1×.
    private func begin(_ channel: Channel, live: Bool) {
        historyContext = channel.historyContext
        lastHistoryPosition = nil
        requestedResumePosition = channel.resumePosition
        pendingResume = channel.resumePosition.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        restoringPosition = false; restoredPosition = nil; checkingPicture = false; soughtAhead = nil
        exactResume = SeekTolerance.exactResume(scheme: channel.url.scheme)
        subtitleScope = Self.subtitleScope(for: channel)
        trackSource = channel.historyContext?.trackChoiceSource
        skipScope = channel.skipScope
        sync.begin(scope: subtitleScope, showName: channel.historyContext?.videoName)
        skipSettings = skipScope.map { EpisodeSkipSettings.load(scope: $0, defaults: skipDefaults) } ?? EpisodeSkipSettings()
        detectionDisabled = skipScope.map { skipDefaults.bool(forKey: FingerprintSkip.disabledKey(for: $0)) } ?? false
        clearedFingerprints = false
        fingerprintTasks.values.forEach { $0.cancel() }; fingerprintTasks = [:]; detectedSkipTimes = FingerprintSkipTimes()
        #if DEBUG
        // `-qaSkipTimes <intro end>,<outro length>`: skipping on with those times for this video, not saved (#4420).
        if let times = UserDefaults.standard.string(forKey: "qaSkipTimes")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            skipScope = skipScope ?? "qa"
            skipSettings = EpisodeSkipSettings(enabled: true, introEnd: times[0], outroLength: times[1])
        }
        #endif
        // A new title starts at the speed last picked for it, else at the one set in Settings › Playback (#3813).
        // Its next episodes and other lines keep the speed picked in the player (#1015, #1076). Channels without a
        // title (live playlists, a pasted address) keep the speed as before; live rooms play at 1×.
        if live {
            setDefaultSpeed(1)
        } else if let scope = channel.skipScope, scope != speedScope {
            setDefaultSpeed(TitleSpeed.start(for: scope, defaults: skipDefaults))
        }
        if channel.skipScope != nil { speedScope = channel.skipScope }
        if player.rate != 0, boost == nil, player.rate != player.defaultRate { player.rate = player.defaultRate }
        skipPass = EpisodeSkipPass(); seekingSegment = false
        skipNotice = nil; introNoticeUntil = nil
        // Before the old lookup is cancelled: a change here can't start one for the episode that is ending.
        skipChannel = nil
        looksUpSkipsOnline = PlaybackSkipLookup.enabled
        skipLookup?.cancel(); skipLookup = nil; skipLookupRevision = UUID()
        skipLookupStarted = false; skipChannel = live ? nil : channel; remoteSkips = []; skipLookupNotBefore = .distantPast
        onlineSkipStatus = looksUpSkipsOnline && !live ? .waiting : .off
        sourceSkips = channel.skips; skipOffer = nil; skipOfferWindow.reset(); skippedSource = []; chapters = []
        bilibiliPart = channel.bilibiliPart
        traktSession = TraktScrobbleSession()
        traktPlayback = live || !scrobblesToTrakt || !Trakt.isAvailable ? nil : Self.traktPlayback(channel, key: skipMatchKey?(channel))
        audiencePlayback = live || !scrobblesToTrakt ? nil : Self.traktPlayback(channel, key: skipMatchKey?(channel))
        serverSession = MediaServerReportSession()
        castPlace = nil
        serverItem = live ? nil : MediaServerPlayback.item(for: channel.url)
        position = 0; duration = 0
        upcomingAttempted = false
        // Keep the context even when native comments win, so an explicit platform chosen in Settings can rematch the
        // playing episode. A drive's files are matched by their names too (`DanmakuQuery`), and the video page's TMDB
        // match names the work when it has one.
        let source = channel.historyContext?.sourceKey
        let matchKey = skipMatchKey?(channel)
        catalogDanmaku.startAutomatic(channel.historyContext,
            usesSourceComments: DanmakuSource.has(channel.url) || source == Bilibili.siteKey,
            hint: { await DanmakuQuery.Hint.lookUp(matchKey) })
        if live { viewerDanmaku.start(nil, matchKey: nil) } else {
            viewerDanmaku.start(channel.historyContext, matchKey: matchKey) { [weak self] in self?.bilibiliDanmaku }
        }
    }

    private func restorePositionIfNeeded(_ item: AVPlayerItem) {
        guard let requested = pendingResume, !restoringPosition, !checkingPicture, item.status == .readyToPlay else { return }
        // A live stream (a sports line a source lists as an episode) has no duration, so there is no place to
        // return to. Waiting for one left "loading" on and the player paused for good (#683, #717): play it from its live edge.
        if item.duration.isIndefinite {
            pendingResume = nil; soughtAhead = nil; exactResume = false; loading = false
            revealPictureIfReady()
            if !editingSkip, !recoveryPause.consumeStayPaused() { player.play() }
            return
        }
        guard let target = PlaybackHistoryEntry.resumeTarget(requested, duration: item.duration.seconds) else { return }
        let activeGeneration = generation
        let before = SeekTolerance.resumeBefore(exact: exactResume)
        // The item opened at the saved place (`seekAhead`) and is there: it plays from where it already loaded.
        let ahead = soughtAhead; soughtAhead = nil
        let landed = player.currentTime().seconds
        if let ahead, abs(ahead - target) < 0.5, landed.isFinite, landed >= target - (before + 0.5), landed <= target + 0.5 {
            pendingResume = nil; exactResume = false; loading = false
            restoredPosition = landed
            revealPictureIfReady()
            Diagnostics.shared.record(.info, "player", "history resume requested=\(requested) restored=\(landed) opened there")
            Task { await self.playRestored(item, generation: activeGeneration) }
            return
        }
        restoringPosition = true
        let pattern: Duration.TimeFormatStyle.Pattern = target >= 3600 ? .hourMinuteSecond : .minuteSecond
        note(L10n.text("Jumping to %@", Duration.seconds(Int(target)).formatted(.time(pattern: pattern))))
        // Up to 10 s early, at the keyframe before the saved place: the player shows it without first reading and
        // decoding the frames up to the exact second (half a second and more from a cloud drive). Exact when handing
        // off from repackaging so audio just heard isn't repeated.
        let toleranceBefore = before > 0 ? CMTime(seconds: before, preferredTimescale: 600) : .zero
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: toleranceBefore,
                    toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                self.restoringPosition = false; self.pendingResume = nil; self.exactResume = false; self.loading = false
                guard finished else {
                    self.error = L10n.text("The player could not restore the saved position. Try again.")
                    return
                }
                self.restoredPosition = self.player.currentTime().seconds
                self.revealPictureIfReady()
                Diagnostics.shared.record(.info, "player", "history resume requested=\(requested) restored=\(self.restoredPosition ?? -1)")
                await self.playRestored(item, generation: activeGeneration)
            }
        }
    }

    /// A saved place is asked for as the item opens (#1455), so AVPlayer's first requests are for the video there.
    /// Seeking only once the item was ready had it load the start first, then throw that away and load the saved place:
    /// two waits where a fresh open has one. `restorePositionIfNeeded` checks it landed, and seeks again if not.
    private func seekAhead() {
        guard let target = pendingResume, target.isFinite, target > 0, !Self.oldResume else { return }
        soughtAhead = target
        let before = SeekTolerance.resumeBefore(exact: exactResume)
        let toleranceBefore = before > 0 ? CMTime(seconds: before, preferredTimescale: 600) : .zero
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: toleranceBefore,
                    toleranceAfter: .zero)
    }

    /// Plays from the restored place. A drive bringing in several times what the video needs plays now, without
    /// AVPlayer's wait for a cushion first (1–1.5 s); anything else plays once a few seconds are in, as after a jump
    /// (`SeekResume`, #1213), rather than when AVPlayer predicts the whole download will keep up. Both still wait if
    /// the bytes fall behind later.
    private func playRestored(_ item: AVPlayerItem, generation activeGeneration: UUID) async {
        let drive = (item.asset as? AVURLAsset)?.url
        let quick = if let drive { await CloudStreams.keepsUp(drive) } else { false }
        guard generation == activeGeneration else { return }
        if !editingSkip, !recoveryPause.consumeStayPaused() {
            if quick { player.playImmediately(atRate: player.defaultRate) } else { player.play(); if !Self.oldResume { resumeAfterJump() } }
        }
        saveHistory()
    }

    /// `-qaOldResume 1`: resumes as before #1455 (open at the start, seek once ready, AVPlayer's own wait), to measure.
    private static var oldResume: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaOldResume")
        #else
        false
        #endif
    }
}

extension PlaybackSession {
    /// A catalog stream made ready for AVPlayer. Its HLS adapter, if any, stops with the episode.
    fileprivate struct Prepared {
        var url: URL
        /// A cloud drive's original in a container AVPlayer can't open (MKV, AVI, ...) that couldn't be repackaged.
        var matroska = false
        /// Every byte passes through the plugin runtime.
        var pluginProxy = false
        var adapter: HLSProxy?
        /// The address `adapter` fetches.
        var adapterOrigin: URL?
        var canRetryDirectHLS = false
        /// A replay endpoint named as HLS whose actual response is a continuous transport stream.
        var replayTransportStream = false
        /// A queued episode repackaged before it plays, as AVPlayer would show no picture (`repackagedUpcoming`).
        var repackagedPicture = false
    }

    private func adoptHLSAdapter(_ prepared: Prepared, channel: Channel, generation active: UUID) {
        if let proxy, proxy !== prepared.adapter { Task { await proxy.stop() } }
        proxy = prepared.adapter; proxyOrigin = prepared.adapterOrigin
        canRetryDirectHLS = prepared.canRetryDirectHLS
        if prepared.replayTransportStream || prepared.repackagedPicture { repackagedForPicture = true }
        if let proxy { renewLive(proxy, channel: channel, generation: active) }
    }

    fileprivate func prepare(_ channel: Channel, liveChannel: Bool = false) async throws -> Prepared {
        #if os(tvOS)
        // An HDR refusal while the TV stayed in SDR says nothing once Match Dynamic Range is switched (and back).
        if Remux.refusesHDR || Remux.refusesDolbyVision, Self.refusedMatching != HDRDisplay.matching {
            Remux.refusesHDR = false
            Remux.refusesDolbyVision = false
        }
        #endif
        var address = channel.url
        do { address = try await EmbeddedJarHost.shared.recoverProxy(address) }
        catch {
            if !Task.isCancelled { Diagnostics.shared.failure("player", "plugin proxy source=\(channel.historyContext?.sourceKey ?? "-")", error) }
            throw error
        }
        // An episode opened again after the app was suspended still has the port its bundle listened on before (#485).
        address = await CatPawOpen.recoverProxy(address)
        var prepared = Prepared(url: address)
        // A file from Cloud Files streams from its drive.
        if CloudFiles.isFile(address) {
            note(L10n.text("Getting the file from the drive"))
            do { address = try await CloudFiles.prepare(address) }
            catch {
                if !Task.isCancelled { Diagnostics.shared.failure("player", "cloud file \(channel.historyContext?.episodeFlag ?? "-")", error) }
                throw error
            }
            prepared.url = address
        }
        // A source that wraps its CDN link in its own Go proxy says it is read on several connections (`thread`), and
        // through one the drive sent 0.1 MB/s (#10081). That link streams like any other drive file; every other link
        // keeps `Remux.httpSource`'s one connection.
        if let thread = await EmbeddedJarHost.shared.revealedDirect(address) {
            try Task.checkCancellation()
            let revealed = address
            if let direct = await EmbeddedJarHost.probeDirect(revealed, headers: channel.headers) {
                try Task.checkCancellation()
                address = CloudStreams.register(direct, parallel: thread < CloudStreams.usualConnections ? thread : nil, renewal: renewal(for: channel, length: direct.length, name: direct.name)) {
                    await EmbeddedJarHost.probeDirect(revealed, headers: channel.headers)
                }
                prepared.url = address
                Diagnostics.shared.record(.info, "player", "cloud revealed direct host=\(direct.url.host() ?? "-") length=\(direct.length) thread=\(thread)")
            }
        } else if let media = await EmbeddedJarHost.shared.directMedia(address) {
            try Task.checkCancellation()
            let proxied = address
            address = CloudStreams.register(media, renewal: renewal(for: channel, length: media.length, name: media.name)) {
                await EmbeddedJarHost.shared.directMedia(proxied)
            }
            prepared.url = address
            Diagnostics.shared.record(.info, "player", "cloud direct host=\(media.url.host() ?? "-") length=\(media.length)")
        } else if let media = await CatPawOpen.proxiedMedia(address, headers: channel.headers) {
            try Task.checkCancellation()
            if let direct = await CatPawOpen.directMedia(media) {
                try Task.checkCancellation()
                // A drive file whose link the bundle's proxy reveals streams straight from the drive, like the plugins'
                // (above): through the bundle, a 4K file filled the heap of the phone's Node until it stopped (#530).
                address = CloudStreams.register(direct, renewal: renewal(for: channel, length: direct.length, name: direct.name)) {
                    await CatPawOpen.renewedDirectMedia(media)
                }
                Diagnostics.shared.record(.info, "player", "catpaw direct host=\(direct.url.host() ?? "-") length=\(direct.length)")
                prepared.url = address
            } else {
                // Otherwise the bundle's proxy plays as the source returned it: it downloads with the threads and pieces its
                // config set for the drive. Read again in the app's own chunks on top, it fell to 2.6 MB/s (#7455).
                Diagnostics.shared.record(.info, "player", "catpaw stream as returned length=\(media.length)")
            }
        } else if EmbeddedJarHost.isPluginProxy(address) {
            Diagnostics.shared.record(.warning, "player", "plugin proxy stream \(EmbeddedJarHost.proxyRoute(address))")
            prepared.pluginProxy = true
        }
        // MKV, AVI, FLV, WMV and RMVB from a drive play repackaged as HLS; AVPlayer opens none of them.
        if address.scheme == CloudStreams.scheme, await CloudStreams.needsRemux(address) {
            try Task.checkCancellation()
            note(Self.openingNote)
            if let source = await CloudStreams.remuxSource(for: address), let url = try await Self.remux(source, channel: channel) {
                prepared.url = url
                return prepared
            }
            try Task.checkCancellation()
            // An MPEG-TS file that couldn't be repackaged isn't an MKV to say so of: AVPlayer reports what is wrong with it.
            if await !CloudStreams.isTransportStream(address) {
                prepared.matroska = true
                return prepared
            }
        }
        // A downloaded episode plays from disk: its file, or its HLS through a loopback server.
        if address.scheme == DownloadLibrary.scheme {
            note(L10n.text("Opening the cached video"))
            do {
                address = try await DownloadLibrary.shared.playbackAddress(for: address) { fraction in
                    Task { @MainActor [weak self] in
                        self?.note(L10n.text("Preparing the cached video for this device · %lld%%", Int(fraction * 100)), replacing: "rewrap")
                    }
                }
            }
            catch {
                if !Task.isCancelled { Diagnostics.shared.failure("player", "saved download", error) }
                throw error
            }
            prepared.url = address
        }
        // A plugin's own loopback server names no file (`/chunk?…`), so its first bytes say whether it is an MKV
        // or the like to repackage (#776); anything else goes to AVPlayer as before.
        if !prepared.pluginProxy, channel.url.scheme == "http", Remux.hidesName(address),
           let source = await Remux.sniffedSource(address, headers: channel.headers, renewal: renewal(for: channel, length: nil, name: address.lastPathComponent)) {
            if Task.isCancelled { await source.close(); throw CancellationError() }
            note(Self.openingNote)
            Diagnostics.shared.record(.info, "player", "plugin server sends a file to repackage")
            if let url = try await Self.remux(source, channel: channel) {
                prepared.url = url
                return prepared
            }
            try Task.checkCancellation()
        }
        // A link or saved file whose name says MKV, a disc image and the like is repackaged too; when that fails
        // AVPlayer tries it as it is. So is an MPEG-TS file on this device (.ts, .m2ts from a camera, #3847): AVPlayer
        // reads that container only inside HLS, and refused the file opened with the app.
        let localStream = address.isFileURL && ["ts", "m2ts", "mts"].contains(address.pathExtension.lowercased())
        if Remux.handles(name: address.lastPathComponent) || DiscImage.handles(name: address.lastPathComponent) || localStream,
           ["http", "https", "file"].contains(address.scheme) {
            note(Self.openingNote)
            let source: RemuxSource?
            if address.isFileURL { source = try? Remux.fileSource(address) }
            else {
                do { source = try await Remux.httpSource(address, headers: channel.headers, renewal: renewal(for: channel, length: nil, name: address.lastPathComponent)) }
                catch {
                    // A stream that answers no byte ranges is live: an FLV one, whatever its name, plays as live HLS.
                    if error is Remux.NoByteRanges {
                        // CatPawOpen returns Huya and Douyu as HTTP-FLV streams whose servers ignore Range.
                        // Keep seekable FLV files on the file path and repackage live streams as local HLS.
                        do {
                            prepared.url = try await FLVLive.open(address, headers: channel.headers, renew: liveRenewal(for: channel))
                            return prepared
                        } catch is FLVLive.NotFLV {
                            // Let the normal file path report the original conversion failure below.
                        } catch {
                            if !Task.isCancelled { Diagnostics.shared.failure("player", "flv live host=\(address.host() ?? "-")", error) }
                            throw error
                        }
                    }
                    if !Task.isCancelled { Diagnostics.shared.failure("player", "remux link host=\(address.host() ?? "-")", error) }
                    source = nil
                }
            }
            try Task.checkCancellation()
            if let source, let url = try await Self.remux(source, channel: channel) {
                prepared.url = url
                return prepared
            }
        }
        #if os(tvOS)
        // On tvOS 27 the sound going to a HomePod (AirPlay) stops partway into an MP4 that AVPlayer reads itself, while
        // the player still plays (#2072, #1781); the same streams as local HLS keep it (Plozz #97). So on an AirPlay
        // route an MP4 is repackaged too, its picture copied. Experimental: when that can't be, it plays as before.
        if prepared.url == address, !prepared.pluginProxy, Self.airPlayRoute, let source = await mp4Source(address, channel: channel) {
            if Task.isCancelled { await source.close(); throw CancellationError() }
            note(L10n.text("Repackaging the video for this device"))
            Diagnostics.shared.record(.info, "player", "airplay mp4 repackaged host=\(address.host() ?? "-")")
            if let url = try await Self.remux(source, channel: channel, copyingPicture: true) {
                (source as? SharedRemuxSource)?.adopt()
                prepared.url = url
                return prepared
            }
            try Task.checkCancellation()
            if address.scheme == CloudStreams.scheme { await CloudStreams.playsAsItIs(address) }
        }
        #endif
        // mpv or AetherEngine picked (#7119): an MP4 AVPlayer would read itself is repackaged like an MKV, and the engine
        // takes the file over from the repackager (`startMPVIfConverting`). Once the engines failed on it, it plays here.
        let forEngine = !liveChannel && engineReadsDirectly(channel)
        if forEngine, prepared.url == address {
            let source = address.scheme == CENCStreams.scheme ? await CENCStreams.remuxSource(for: address) : await mp4Source(address, channel: channel)
            if let source {
                if Task.isCancelled { await source.close(); throw CancellationError() }
                Diagnostics.shared.record(.info, "player", "mp4 repackaged for engine=\(engineChoice.rawValue) host=\(address.host() ?? "-")")
                if let url = try await Self.remux(source, channel: channel) {
                    (source as? SharedRemuxSource)?.adopt()
                    prepared.url = url
                    return prepared
                }
                try Task.checkCancellation()
                if address.scheme == CloudStreams.scheme { await CloudStreams.playsAsItIs(address) }
            }
        }
        if address.pathExtension.lowercased() == "mpd", ["http", "https"].contains(address.scheme),
           let master = await ContainerRescue.dashManifest(address, headers: channel.headers) {
            try Task.checkCancellation()
            prepared.url = master
            return prepared
        }
        #if os(iOS) || os(tvOS)
        // Script-owned live relays can regenerate segment paths on each reload. Keep their adapter even when
        // ad filtering is off or this is a live channel; its stable media sequence names are needed by AVPlayer.
        if prepared.url == address, HLSProxy.isLoopbackPlaylist(address), channel.url.scheme != DownloadLibrary.scheme {
            let adapter = HLSProxy(headers: channel.headers.merging(CloudStreams.playlistHeaders(for: address) ?? [:]) { $1 })
            do {
                prepared.url = try await adapter.start(url: address)
                prepared.adapter = adapter; prepared.adapterOrigin = address
                return prepared
            } catch {
                try Task.checkCancellation()
                Diagnostics.shared.record(.info, "player", "live relay adapter skipped host=\(address.host() ?? "-") \(Self.describe(error))")
            }
        }
        #endif
        #if os(macOS)
        var patience: HLSProxy.Patience? = .opening
        #else
        var patience: HLSProxy.Patience? = !liveChannel ? (AdSkip.enabled && !Self.airPlayRoute && CastRelay.airPlayReach(address) == .direct ? .adFiltering : channel.replay != nil ? .probe : nil) : nil
        #endif
        let namesPlaylist = address.pathExtension.lowercased() == "m3u8"
        // mpv and AetherEngine read an HLS stream on the loopback, so for them it goes through the adapter, as on the Mac.
        // So does an address that names no playlist, once its first answer is one (`adFiltering` turns the rest down).
        if forEngine { patience = namesPlaylist ? .opening : .adFiltering }
        if let patience, prepared.url == address, namesPlaylist || forEngine,
           ["http", "https"].contains(address.scheme), channel.url.scheme != DownloadLibrary.scheme {
            let adapter = HLSProxy(headers: channel.headers.merging(CloudStreams.playlistHeaders(for: address) ?? [:]) { $1 })
            do {
                let proxied = try await adapter.start(url: address, patience: patience)
                #if !os(macOS)
                if patience == .probe {
                    // The probe was needed to identify continuous TS, but ad filtering is disabled.
                    await adapter.stop()
                } else {
                    prepared.url = proxied; prepared.adapter = adapter; prepared.adapterOrigin = address
                    prepared.canRetryDirectHLS = patience == .adFiltering
                }
                #else
                prepared.url = proxied; prepared.adapter = adapter; prepared.adapterOrigin = address
                prepared.canRetryDirectHLS = patience == .adFiltering
                #endif
            }
            catch let failure as HLSProxy.Failure {
                if channel.replay != nil, failure == .notPlaylist("mpeg-ts") {
                    // Some replay providers name a continuous transport stream .m3u8. AVPlayer may sit on its
                    // sound for 30 seconds without reporting the range error, so adapt the detected bytes now.
                    do {
                        let stream = try await TSLive.open(address, headers: channel.headers, renew: liveRenewal(for: channel))
                        if Task.isCancelled { Remux.stop(stream); throw CancellationError() }
                        // Some devices reject the explicit HLG variant before requesting any media. Replay
                        // streams are opened afresh on every seek, so start with the compatible master while
                        // retaining the original HEVC HDR metadata in the media itself.
                        prepared.url = Remux.masterWithoutHLG(for: stream) ?? stream
                        prepared.replayTransportStream = true
                        Diagnostics.shared.record(.info, "player", "replay MPEG-TS adapted host=\(channel.url.host() ?? "-")")
                    } catch {
                        try Task.checkCancellation()
                        Diagnostics.shared.failure("player", "replay MPEG-TS adaptation", error)
                    }
                } else {
                    Diagnostics.shared.record(.info, "player", "hls proxy skipped host=\(channel.url.host() ?? "-") \(failure.localizedDescription)")
                }
            }
            catch {
                try Task.checkCancellation()
                guard patience == .adFiltering || patience == .probe else { throw error }
                Diagnostics.shared.record(.info, "player", "hls proxy opening failed host=\(channel.url.host() ?? "-") \(Self.describe(error)); opening directly")
            }
        }
        return prepared
    }

    /// Why a Dolby Vision 5 file didn't play: it was refused, and so was its conversion to SDR. While the screen is
    /// mirrored or recorded iOS plays no HDR stream; with Match Dynamic Range an Apple TV plays it in HDR instead.
    private static var dolbyVisionRefused: String {
        #if os(tvOS)
        if !HDRDisplay.matching {
            return L10n.text("This Dolby Vision video couldn't be converted to SDR. Try another line, or turn on Settings › Video and Audio › Match Content › Match Dynamic Range to play it in HDR.")
        }
        #endif
        return screenCaptured ? L10n.text("Dolby Vision video can't play while the screen is mirrored or recorded. Stop mirroring or recording, then try again.")
            : L10n.text("This Dolby Vision video couldn't be converted to SDR on this device. Try another line.")
    }

    /// Whether the screen is mirrored or recorded right now (`Remux.screenCaptured`).
    static var screenCaptured: Bool {
        #if canImport(UIKit)
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.traitCollection.sceneCaptureState == .active }
        #else
        false
        #endif
    }

    /// The repackaged file's address, nil when FFmpeg can't read it. A disc image that can't play says why:
    /// AVPlayer can't open it either.
    fileprivate static func remux(_ source: RemuxSource, channel: Channel, copyingPicture: Bool = false) async throws -> URL? {
        Remux.screenCaptured = screenCaptured
        // Only the files for this episode: a drive's folder holds every episode's.
        let video = SubtitleMatch.episode(channel.name) != nil ? channel.name : channel.url.lastPathComponent.removingPercentEncoding ?? channel.name
        let files = Array(SubtitleMatch.candidates(channel.subtitles, video: video).prefix(8))
        do { return try await Remux.open(source, subtitles: files, headers: channel.headers, copyingPicture: copyingPicture) }
        catch let error as DiscImage.Failure {
            Diagnostics.shared.record(.warning, "player", "disc image \(error)")
            throw error
        } catch {
            // Repackaged by choice (AirPlay), not need: the file plays as it is, which is no failure to report.
            if copyingPicture {
                if !Task.isCancelled { Diagnostics.shared.record(.info, "player", "airplay mp4 plays as it is: \(describe(error))") }
                return nil
            }
            if !Task.isCancelled { Diagnostics.shared.failure("player", "remux source=\(channel.historyContext?.sourceKey ?? "-")", error) }
            return nil
        }
    }

    /// The MP4 file behind `address` (by its first bytes) for the repackager: on an AirPlay route (tvOS), and for mpv or
    /// AetherEngine picked (#7119). The episode still plays as it is when repackaging declines it: a link is read apart
    /// from what AVPlayer would open, and a drive's stream stays open until the repackaged file takes it over (`adopt`).
    private func mp4Source(_ address: URL, channel: Channel) async -> RemuxSource? {
        switch address.scheme ?? "" {
        case "file":
            return ["mp4", "m4v", "mov"].contains(address.pathExtension.lowercased()) ? try? Remux.fileSource(address) : nil
        case CloudStreams.scheme:
            return await CloudStreams.mp4Source(for: address)
        case "http", "https":
            guard !Self.namesNoMP4.contains(address.pathExtension.lowercased()) else { return nil }
            return await Remux.sniffedSource(address, headers: channel.headers, accepting: Remux.isMP4,
                                             renewal: renewal(for: channel, length: nil, name: address.lastPathComponent))
        default:
            return nil
        }
    }

    /// Extensions that name no MP4, whose first bytes aren't worth a request.
    private static let namesNoMP4: Set<String> = ["m3u8", "m3u", "mpd", "ts", "m2ts", "mts", "flv", "mp3", "m4a", "aac", "flac", "wav"]

    #if os(tvOS)
    /// The sound went to an AirPlay speaker (a HomePod) after the episode was prepared. The route is known only once the
    /// player's audio session is active, so the first episode after the app opened was checked too early: its MP4
    /// played as it is, which loses the sound partway on tvOS 27 (#6434, #2072), while later episodes were repackaged.
    /// The episode opens again repackaged, where it was, as `prepare` would have opened it; so does one playing when
    /// the speaker is chosen. Once per address: a stream that isn't a plain MP4 file plays on as it is.
    private func followAirPlaySpeaker() {
        guard Self.airPlayRoute, airPlaySpeaker == nil, mpv == nil, !isLive, let channel = playing, let address = automatic,
              airPlayLooked != address, !Remux.isRemuxed(address), !EmbeddedJarHost.isPluginProxy(address),
              let current = item, player.currentItem === current else { return }
        airPlayLooked = address
        let active = generation
        airPlaySpeaker = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == active { self.airPlaySpeaker = nil } }
            guard let source = await self.mp4Source(address, channel: channel) else { return }
            guard !Task.isCancelled, self.generation == active, self.automatic == address else { await source.close(); return }
            guard let url = try? await Self.remux(source, channel: channel, copyingPicture: true) else { return }
            guard !Task.isCancelled, self.generation == active, self.automatic == address, self.player.currentItem === current else {
                Remux.stop(url); return
            }
            // The drive's stream AVPlayer read until now goes on for the repackaged file.
            (source as? SharedRemuxSource)?.adopt()
            let position = self.player.currentTime().seconds
            Diagnostics.shared.record(.info, "player", "airplay mp4 repackaged after the route changed host=\(address.host() ?? "-") at=\(position.isFinite ? Int(position) : -1)s")
            // Where it was, and paused if the viewer had paused it, as a reconnect does (`followAirPlay` on the iPhone).
            let paused = current.status == .readyToPlay && self.pendingResume == nil && self.player.timeControlStatus == .paused
            if self.pendingResume == nil, position.isFinite, position > 1 {
                self.pendingResume = position; self.exactResume = true
            }
            self.recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            self.detachItem(); self.observation = nil
            self.automatic = url
            self.externalSubtitles.playing(url)
            self.configure(channel, url: url, generation: active)
        }
    }
    #endif

    /// The local HLS adapter, or repackager, of a stream that won't play after all.
    fileprivate static func stopAdapter(_ prepared: Prepared) {
        Remux.stop(prepared.url)
        if let adapter = prepared.adapter { Task { await adapter.stop() } }
    }
}

extension PlaybackSession {
    /// Near the end of an episode, resolves the next one and queues it behind this one, where it loads
    /// while this one finishes; the queue then plays it straight on. When it can't be queued (no next
    /// episode, a plugin-proxied stream or an original that won't play, a failure), the episode ends and
    /// switches as before.
    fileprivate func queueUpcomingIfDue(_ item: AVPlayerItem) {
        if upcoming != nil, looping || !playsOn() { return discardUpcoming() }
        guard !upcomingAttempted, !looping, !isLive, playsOn(), let upcomingEpisode, item.status == .readyToPlay,
              pendingResume == nil, !restoringPosition else { return }
        let length = item.duration.seconds, time = item.currentTime().seconds
        guard length.isFinite, length > 0, time.isFinite else { return }
        let end = skipSettings.enabled && skipSettings.outroLength > 0 && skipSettings.outroTail == 0 ? length - skipSettings.outroLength : length
        guard end - time <= Self.upcomingLead else { return }
        upcomingAttempted = true
        let activeGeneration = generation
        upcomingTask = Task { [weak self] in
            guard let next = await upcomingEpisode(), let self, self.generation == activeGeneration, !Task.isCancelled else { return }
            var prepared: Prepared
            do { prepared = try await self.prepare(next) }
            catch {
                Diagnostics.shared.record(.warning, "player", "upcoming not prepared \(Self.describe(error))")
                return
            }
            if self.generation == activeGeneration, !Task.isCancelled, let remuxed = await self.repackagedUpcoming(next, url: prepared.url) {
                prepared.url = remuxed; prepared.repackagedPicture = true
            }
            guard self.generation == activeGeneration, !Task.isCancelled, !self.looping, self.playsOn(),
                  !prepared.matroska, !prepared.pluginProxy, self.player.currentItem === item else {
                return Self.release(next, prepared)
            }
            // In the quality the viewer last picked, as `applyRememberedQuality` would choose it.
            let picked = PreferredQuality.label.flatMap { label in DashStreams.qualities(for: prepared.url).first { $0.label == label } }
            let address = picked?.url ?? prepared.url
            let queued = self.makeItem(next, url: address)
            guard self.player.canInsert(queued, after: item) else { return Self.release(next, prepared) }
            self.player.insert(queued, after: item)
            self.player.actionAtItemEnd = SleepTimer.shared.endsWithItem || self.sleepFadeRevision != nil ? .pause : .advance
            self.upcoming = Upcoming(channel: next, item: queued, prepared: prepared, url: address, quality: picked?.id)
            Diagnostics.shared.record(.info, "player", "upcoming queued name=\(next.name) left=\(Int(length - item.currentTime().seconds))s")
            // The next episode starts past its intro when that is skipped, rather than jumping there once it plays.
            let intro = next.skipScope.map { EpisodeSkipSettings.load(scope: $0, defaults: self.skipDefaults) }
            self.upcomingObservation = queued.observe(\.status, options: [.initial, .new]) { [weak self] queued, _ in
                let status = queued.status, failure = queued.error
                Task { @MainActor [weak self] in
                    guard let self, self.upcoming?.item === queued else { return }
                    if status == .failed {
                        Diagnostics.shared.record(.warning, "player", "upcoming failed \(failure.map(Self.describe) ?? "-")")
                        self.discardUpcoming()
                    } else if status == .readyToPlay {
                        // Before it plays, so a file with ungrouped dubs starts with one of them.
                        UngroupedAudio.playOne(queued)
                        Task { [weak self] in
                            let tracks = await MediaTracks.subtitleGroup(queued)
                            guard let self, self.upcoming?.item === queued else { return }
                            _ = self.restoreSubtitleChoice(queued, tracks: tracks, scope: Self.subtitleScope(for: next), source: next.historyContext?.trackChoiceSource)
                            // Our own picker's tracks when the file has them, else its selection group's.
                            let choices = await UngroupedAudio.choices(queued)
                            if !choices.isEmpty {
                                if self.upcoming?.item === queued {
                                    _ = self.restoreUngroupedAudioChoice(queued, choices: choices, scope: Self.subtitleScope(for: next), source: next.historyContext?.trackChoiceSource)
                                }
                            } else if let audio = await MediaTracks.audioGroup(queued), self.upcoming?.item === queued {
                                _ = self.restoreAudioChoice(queued, tracks: audio, scope: Self.subtitleScope(for: next), source: next.historyContext?.trackChoiceSource)
                            }
                            // A dub that decodes, before it plays; one with no such sound is repackaged once it plays.
                            if self.upcoming?.item === queued { _ = await PlayableSound.check(queued) }
                        }
                        if let intro, intro.enabled, intro.introEnd > 0, intro.introStart == 0,
                           intro.validationError(duration: queued.duration.seconds) == nil, queued.currentTime().seconds < intro.introEnd {
                            queued.seek(to: CMTime(seconds: intro.introEnd, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
                            self.upcomingSkippedIntro = true
                        }
                    }
                }
            }
        }
    }

    /// Takes the queued episode out again: auto-play went off, looping came on, or its stream failed.
    /// The episode then ends paused and switches the ordinary way.
    fileprivate func discardUpcoming() {
        upcomingTask?.cancel(); upcomingTask = nil
        upcomingObservation = nil; upcomingSkippedIntro = false
        player.actionAtItemEnd = .pause
        guard let upcoming else { return }
        self.upcoming = nil
        player.remove(upcoming.item)
        Self.release(upcoming.channel, upcoming.prepared)
    }

    /// Stops the streams a prepared episode opened.
    fileprivate static func release(_ channel: Channel, _ prepared: Prepared) {
        CENCStreams.stop(channel.url)
        CloudStreams.stop(prepared.url)
        stopAdapter(prepared)
    }

    /// The Sleep Timer ran out: the sound fades away and the video pauses.
    private func sleepTimerFired() {
        guard sleepFadeRevision != SleepTimer.shared.revision else { return }
        sleepFadeRevision = SleepTimer.shared.revision
        player.actionAtItemEnd = .pause
        guard let mpv else {
            sleepFade.start(player) { [weak self] in self?.player.pause() }
            return
        }
        // mpv/AetherEngine plays instead of `player`, which stays empty: the AVPlayer fade above would
        // pause at once and pause only the empty player, so the video played on. Fade the player's
        // volume instead — the sound observer forwards it to the engine — and pause the engine itself.
        sleepFade.start(volume: { [weak self] in self?.player.volume ?? 0 },
                        isCurrent: { [weak self, weak mpv] in self?.mpv === mpv },
                        shouldContinue: { [weak mpv] in mpv?.paused == false },
                        setVolume: { [weak self] in self?.player.volume = $0 },
                        pause: { [weak self] in self?.pausePlayback() })
    }

    private func cancelSleepFade() {
        sleepFade.cancel(); sleepFadeRevision = nil
        followSleepTimer()
    }

    /// With End of Episode set, the player pauses at the end instead of moving on to the queued episode.
    private func followSleepTimer() {
        if let revision = sleepFadeRevision, revision != SleepTimer.shared.revision {
            sleepFade.cancel(); sleepFadeRevision = nil
        }
        guard upcoming != nil else { return }
        player.actionAtItemEnd = SleepTimer.shared.endsWithItem || sleepFadeRevision != nil ? .pause : .advance
    }

    /// The next episode repackaged before it is queued, when AVPlayer would play only its sound (HEVC in MPEG-TS) or only its picture (`HLSPicture.missing`): queued as
    /// it was, each episode began with seconds of sound over a black screen until its frames were missed (#11415). Nil for
    /// any other stream, and for one that can't be repackaged, which is queued as it is.
    private func repackagedUpcoming(_ next: Channel, url: URL) async -> URL? {
        let upstream = LiveRepair.upstream(url) ?? url
        // The TV an episode is sent to fetches it itself, and can't reach what is repackaged on this device.
        guard !player.isExternalPlaybackActive,
              !Remux.isRemuxed(url), !LiveRepair.skipsAds(url), ["http", "https"].contains(upstream.scheme),
              upstream.absoluteString.lowercased().contains("m3u8") else { return nil }
        if !repackagedForPicture, !RepackagedServers.contains(next.url) {
            guard await HLSPicture.missing(upstream, headers: next.headers) != nil else { return nil }
        }
        Remux.screenCaptured = Self.screenCaptured
        do {
            let remuxed = try await HLSRemux.open(upstream, headers: next.headers, privateSound: true)
            Diagnostics.shared.record(.info, "player", "upcoming repackaged host=\(upstream.host() ?? "-")")
            return remuxed
        } catch {
            if !Task.isCancelled { Diagnostics.shared.record(.info, "player", "upcoming not repackaged \(Self.describe(error))") }
            return nil
        }
    }

    /// Plays the queued next episode now (the Next Episode button); false when none is queued yet.
    func playUpcoming() -> Bool {
        guard let upcoming, upcoming.item.status != .failed, player.currentItem === item else { return false }
        cancelSleepFade()
        skipsToUpcoming = true
        player.advanceToNextItem()
        player.play()
        return true
    }

    /// The queue moved on to the episode it held: that episode takes over the session, its item already
    /// playing, without the wait a new start would show.
    fileprivate func queueMoved() {
        guard let upcoming, player.currentItem === upcoming.item else { return }
        saveHistory(completed: !skipsToUpcoming, item: item)
        scrobble(skipsToUpcoming ? .closed : .ended, item: item)
        skipsToUpcoming = false
        let channel = upcoming.channel
        Diagnostics.shared.record(.info, "player", "advance name=\(channel.name) ready=\(upcoming.item.status == .readyToPlay) route=\(Self.audioRoute())")
        // Let go of the finished episode's stream; the queued one's becomes the session's.
        if let url = playing?.url { CENCStreams.stop(url) }
        if let automatic { CloudStreams.stop(automatic); Remux.stop(automatic) }
        stopRescue(); rescueAttempt = PlaybackRescue.Attempt()
        rescueAttempt.ready = upcoming.item.status == .readyToPlay
        detachItem(); observation = nil
        upcomingObservation = nil; upcomingTask = nil; self.upcoming = nil
        player.actionAtItemEnd = .pause
        generation = UUID()
        recoveryPause.clear()
        let activeGeneration = generation
        lineReadyAt = nil; rung = nil; rungTried = false
        adoptHLSAdapter(upcoming.prepared, channel: channel, generation: activeGeneration)
        transfer = Transfer(); steps = []; requiredRate.reset()
        catalogDanmaku.clear(); viewerDanmaku.stop(); sourceDanmaku = []
        error = nil; errorDetails = nil; errorSymbol = "play.slash.fill"; switchNotice = nil; quality = nil
        // A queued next episode is a point video, never live. It is a play of its own, counted here: it never opens.
        begin(channel, live: false)
        attempt = PlayAttempt(live: false, address: channel.url)
        if upcoming.item.status == .readyToPlay, player.timeControlStatus == .playing { countPlay(.started) }
        loading = upcoming.item.status != .readyToPlay
        playing = channel; automatic = upcoming.prepared.url
        externalSubtitles.begin(channel, playing: upcoming.prepared.url)
        loadPartExtras(channel, generation: activeGeneration)
        player.allowsExternalPlayback = Self.allowsExternalPlayback(upcoming.url, relayed: false)
        // The queued item is in the remembered quality already. Chosen here, that quality replaced the item in the player
        // while the session went on to watch the queued one: the wait's words stayed over the playing picture, and the
        // episode's place was never saved (#10975).
        qualities = DashStreams.qualities(for: upcoming.prepared.url)
        quality = upcoming.quality
        watch(upcoming.item, channel: channel, url: upcoming.url, generation: activeGeneration)
        #if os(iOS)
        airPlayRelay?.cancel(); airPlayRelay = nil
        airPlayRestore?.cancel(); airPlayRestore = nil; airPlayRestoreID = nil
        wasOnAirPlay = Self.airPlayRoute; restoreAfterAirPlay = false
        attached = (channel, upcoming.url, activeGeneration); relayedForAirPlay = nil
        followAirPlay()
        #endif
        if DanmakuSource.has(channel.url) {
            Task { [weak self] in
                let comments = await DanmakuSource.comments(for: channel.url) ?? []
                guard let self, self.generation == activeGeneration, !Task.isCancelled else { return }
                self.sourceDanmaku = comments
                if comments.isEmpty { self.catalogDanmaku.sourceCommentsMissing() }
            }
        } else {
            // As in `open`: no registered feed must not leave automatic matching suppressed (#7760).
            catalogDanmaku.sourceCommentsMissing()
        }
        if upcomingSkippedIntro { showIntroSkipped(from: 0) }
        upcomingSkippedIntro = false
        advanced = channel
        onAdvance?(channel)
    }
}

extension PlaybackSession {
    /// The player's wait, with download speed against what the video needs.
    var loadingProgress: LoadingProgress {
        let transfer = transfer
        // AVPlayer counts the first segment only once it finishes, so zero bytes means "not yet", not "stalled".
        let speed = transfer.received > 0 ? transfer.bytesPerSecond.map(Self.rate) : nil
        var progress = LoadingProgress(title: L10n.text(loading ? "Connecting…" : "Buffering…"))
        if loading || !showsPicture { progress.steps = steps }
        if let switchNotice {
            progress.reason = switchNotice
            return progress
        }
        if let speed {
            progress.detail = transfer.required.map { L10n.text("%@ · needs %@", speed, Self.rate($0)) }
                ?? L10n.text("Downloading at %@", speed)
        } else if transfer.host != nil {
            progress.detail = L10n.text("Waiting for %@", Self.server(transfer.host))
        }
        let server = PlaybackServer.isDisplayable(transfer.host) ? transfer.host! : L10n.text("The video server")
        if let status = transfer.httpStatus {
            progress.reason = L10n.text("%@ returned an error (%@). The link may have expired: go back and play the episode again, or choose another line.", server, "HTTP \(status)")
        } else if let failure = transfer.failure {
            progress.reason = L10n.text("Couldn't load video from %@ (%@). Check the connection, or choose another line.", server, failure)
        } else if transfer.received == 0 {
            progress.reason = L10n.text("%@ hasn't delivered the first part of the video yet. The server may be slow or down; try another line.", server)
        } else if let bytes = transfer.bytesPerSecond, let required = transfer.required, bytes < required {
            progress.reason = L10n.text("%@ sends %@, but this video needs about %@. Try another line, or wait without skipping.", server, Self.rate(bytes), Self.rate(required))
        } else {
            progress.reason = L10n.text("The player is filling its buffer before playback continues.")
        }
        return progress
    }
    /// A server's name for the wait's small print; this device's own proxies stand for the source's server.
    static func server(_ host: String?) -> String {
        guard PlaybackServer.isDisplayable(host), let host else { return L10n.text("the video server") }
        return host
    }
    private static func rate(_ bytesPerSecond: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false // "0 KB", not "Zero KB"
        // Int64(_:) traps on infinity, NaN and anything past Int64.max.
        let bytes = bytesPerSecond.isFinite ? Int64(min(max(0, bytesPerSecond), 1e15)) : 0
        return L10n.text("%@/s", formatter.string(fromByteCount: bytes))
    }
}

extension PlaybackSession {
    /// Whether the server refused the link (HTTP 401, 403, 404 or 410), which for a catalog episode usually means it expired.
    /// AVFoundation reports these as URL or Core Media errors more often than as a status in the error log.
    nonisolated static func refusedLink(_ error: Error?, log: AVPlayerItemErrorLog?) -> Bool {
        if [401, 403, 404, 410].contains(log?.events.last?.errorStatusCode ?? 0) { return true }
        var current = error as NSError?
        while let error = current {
            if error.domain == NSURLErrorDomain,
               [NSURLErrorNoPermissionsToReadFile, NSURLErrorFileDoesNotExist, NSURLErrorUserAuthenticationRequired].contains(error.code) { return true }
            // Core Media's codes for HTTP 403 and 404.
            if error.domain == "CoreMediaErrorDomain", [-12660, -12938].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// The server sent a different length than the byte range AVPlayer asked for (CoreMedia -12939,
    /// "byte range length mismatch"; an OSStatus on older systems).
    nonisolated static func ignoredRange(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if ["CoreMediaErrorDomain", NSOSStatusErrorDomain].contains(error.domain), error.code == -12939 { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// AVPlayer won't play the stream's content on this device (AVFoundation -11868, Core Media -17223).
    /// Core Media refusing every variant of a stream: -1002 when the variant names its HDR range, else -12927.
    nonisolated static func refusedVariant(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == "CoreMediaErrorDomain", [-1002, -12927].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// AVPlayer can't decode what the stream carries: CoreMedia's 'fmt?' (1718449215), as for MP2 sound in MPEG-TS.
    nonisolated static func unsupportedFormat(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == "CoreMediaErrorDomain", error.code == 1718449215 { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    nonisolated static func refusedContent(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == AVFoundationErrorDomain, error.code == -11868 { return true }
            if error.domain == "CoreMediaErrorDomain", error.code == -17223 { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// A failure to reach the server at all: offline, timed out, or the host could not be found.
    nonisolated static func networkFailure(_ error: Error?) -> Bool {
        var current = error as NSError?
        while let error = current {
            if error.domain == NSURLErrorDomain, [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorCannotFindHost,
                                                   NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(error.code) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

extension PlaybackSession {
    /// The waiting screen's words: the facts `loadingProgress` reports, said calmly. Past
    /// `PlaybackWait.detailsAfter` the small print joins them: how the download goes, and what the player did to get here.
    func wait(elapsed: TimeInterval, resume: Double?, linesHint: Bool) -> PlaybackWait {
        // An episode opened again after a break goes on from where it broke off, not from where it was first opened (#8707).
        let current = player.currentTime().seconds
        let place = pendingResume ?? (!isLive && current.isFinite && current > 1 ? current : resume)
        var wait = message(elapsed: elapsed, resume: place, linesHint: linesHint)
        if elapsed >= PlaybackWait.detailsAfter {
            wait.detail = downloadLine
            if loading || !showsPicture { wait.steps = steps }
        }
        return wait
    }

    /// How the download goes: its speed (against what the video needs, once known) and how much has arrived;
    /// before the first bytes are counted, the seconds of video parsed so far, or else the server it waits on.
    private var downloadLine: String? {
        guard transfer.received > 0 else {
            // The first segment still coming in: how much video it brought so far is all there is to tell.
            if transfer.loaded >= 1 {
                let seconds = Duration.seconds(Int(transfer.loaded)).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
                return L10n.text("%@ of video loaded", seconds)
            }
            return transfer.host.map { L10n.text("Waiting for %@", Self.server($0)) }
        }
        let received = L10n.text("%@ received", ByteCountFormatter.string(fromByteCount: transfer.received, countStyle: .file))
        guard let bytes = transfer.bytesPerSecond else { return received }
        let speed = transfer.required.map { L10n.text("%@ · needs %@", Self.rate(bytes), Self.rate($0)) } ?? Self.rate(bytes)
        return speed + " · " + received
    }

    /// The one calm line, and a second one suggesting another line only once the wait has run long.
    private func message(elapsed: TimeInterval, resume: Double?, linesHint: Bool) -> PlaybackWait {
        if let switchNotice { return PlaybackWait(message: Self.preparing(resume), caption: switchNotice) }
        // A saved download waits only on this device (making its MP4, say): no server, line or connection to blame.
        if savedDownload { return PlaybackWait(message: loading ? Self.preparing(resume) : L10n.text("Buffering…")) }
        // mpv or AetherEngine reading a file on this device: no server to blame either.
        if let mpv, mpv.transfer == nil { return PlaybackWait(message: loading ? Self.preparing(resume) : L10n.text("Buffering…")) }
        // AVFoundation retries a failed request by itself; give it a moment before saying so.
        if elapsed >= 4, transfer.httpStatus != nil || transfer.failure != nil {
            return PlaybackWait(message: L10n.text("This line isn't answering right now."), suggestsLines: linesHint)
        }
        if elapsed >= LoadingCard.patience {
            // No bytes counted yet, but video parsed from a first segment still arriving: the server answers, slowly.
            if transfer.received == 0, transfer.loaded > 0 {
                return PlaybackWait(message: L10n.text("The connection is a little slow. Still loading…"), suggestsLines: linesHint)
            }
            if transfer.received == 0 {
                return PlaybackWait(message: L10n.text("The server hasn't answered yet. Still trying…"), suggestsLines: linesHint)
            }
            if let bytes = transfer.bytesPerSecond, let required = transfer.required, bytes < required {
                return PlaybackWait(message: L10n.text("The connection is a little slow. Still loading…"), suggestsLines: linesHint)
            }
        }
        return PlaybackWait(message: loading ? Self.preparing(resume) : L10n.text("Buffering…"))
    }

    /// "Getting it ready", with the place playback picks up from when there is one.
    static func preparing(_ resume: Double?) -> String {
        guard let resume, resume.isFinite, resume >= 5 else { return L10n.text("Getting it ready") }
        let pattern: Duration.TimeFormatStyle.Pattern = resume >= 3600 ? .hourMinuteSecond : .minuteSecond
        return L10n.text("Getting it ready · from %@", Duration.seconds(Int(resume)).formatted(.time(pattern: pattern)))
    }
}

#if os(macOS)
/// Our own hold on the Mac's display while a video plays. AVPlayer's `preventsDisplaySleepDuringVideoPlayback`
/// leaves it to Core Media, which holds the display only while it counts the picture as on screen, so a Mac
/// could still dim, start the screen saver and lock mid-film (#565). IINA and VLC hold one of their own too.
final class DisplayAwake {
    private var assertion: IOPMAssertionID?

    func hold(_ on: Bool) {
        if on, assertion == nil {
            var id = IOPMAssertionID(0)
            let made = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), "Yingxia is playing a video" as CFString, &id)
            if made == kIOReturnSuccess { assertion = id }
        } else if !on, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }

    deinit { if let assertion { IOPMAssertionRelease(assertion) } }
}

/// Pauses playback when the headphones come out, as iOS does on its own (#3053). macOS has no AVAudioSession, so this
/// watches CoreAudio: wired headphones are a data source of the built-in output, not a device of their own, so a
/// device change alone would miss them. It listens for the default output device changing and for that device's data
/// source changing, and fires when the source leaves the headphones ('hdpn') for anything else. Bluetooth headphones
/// are a device of their own (Bluetooth transport), so the default output moving from them to any other device counts
/// too. 'hdpn' is the data source CoreAudio reports for headphones in the Mac's own jack.
final class HeadphoneUnplugPause: @unchecked Sendable {
    /// The built-in output's headphones data source ('hdpn').
    private static let headphonesSource: UInt32 = 0x6864706e
    private var listening = false
    private var listenedDevice = AudioDeviceID(kAudioDeviceUnknown)
    private var wasHeadphones = false
    var onUnplug: (() -> Void)?

    private static let deviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private static let sourceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    init() {
        wasHeadphones = Self.isHeadphones()
        start()
    }

    deinit {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var deviceAddress = Self.deviceAddress
        AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, Self.listener, context)
        if listenedDevice != kAudioDeviceUnknown {
            var address = Self.sourceAddress
            AudioObjectRemovePropertyListener(listenedDevice, &address, Self.listener, context)
        }
    }

    private static func defaultDevice() -> AudioDeviceID {
        var deviceAddress = Self.deviceAddress
        var device = AudioDeviceID(kAudioDeviceUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, 0, nil, &size, &device) == noErr else {
            return AudioDeviceID(kAudioDeviceUnknown)
        }
        return device
    }

    /// The default output's model (`HeadphoneSurround.isAppleBluetooth`).
    static func modelUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyModelUID, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var model: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(defaultDevice(), &address, 0, nil, &size, &model) == noErr else { return nil }
        return model?.takeRetainedValue() as String?
    }

    /// Whether the Mac's sound goes to headphones: its own jack, USB with a headphone terminal, or anything Bluetooth.
    static func isHeadphones() -> Bool {
        let device = defaultDevice()
        guard device != kAudioDeviceUnknown else { return false }
        var transport = UInt32(0)
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        var transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                          mScope: kAudioObjectPropertyScopeGlobal,
                                                          mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &transportSize, &transport) == noErr,
           transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
            return true
        }
        // USB EarPods report a headphone terminal on their output stream, not the built-in jack's data source.
        if transport == kAudioDeviceTransportTypeUSB, hasHeadphoneOutput(device) { return true }
        var source = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = Self.sourceAddress
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source) == noErr else { return false }
        return source == headphonesSource
    }

    private static func hasHeadphoneOutput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return false }
        let stride = MemoryLayout<AudioStreamID>.stride
        guard size > 0, Int(size).isMultiple(of: stride) else { return false }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / stride)
        let status = streams.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return false }
        var terminal = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyTerminalType, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        return streams.prefix(Int(size) / stride).contains { stream in
            var type: UInt32 = 0
            var bytes = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(stream, &terminal, 0, nil, &bytes, &type) == noErr && type == kAudioStreamTerminalTypeHeadphones
        }
    }

    private func start() {
        guard !listening else { return }
        listening = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        var deviceAddress = Self.deviceAddress
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, Self.listener, context)
        listenOnDefaultDevice()
    }

    private func listenOnDefaultDevice() {
        let device = Self.defaultDevice()
        if device != listenedDevice {
            if listenedDevice != kAudioDeviceUnknown {
                var address = Self.sourceAddress
                AudioObjectRemovePropertyListener(listenedDevice, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
            }
            listenedDevice = device
            if device != kAudioDeviceUnknown {
                var address = Self.sourceAddress
                AudioObjectAddPropertyListener(device, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
            }
        }
    }

    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, context in
        guard let context else { return noErr }
        Unmanaged<HeadphoneUnplugPause>.fromOpaque(context).takeUnretainedValue().deviceChanged()
        return noErr
    }

    private func deviceChanged() {
        // The default device may have changed: re-listen on the new device's data source.
        listenOnDefaultDevice()
        let headphones = Self.isHeadphones()
        defer { wasHeadphones = headphones }
        // Every change: from AirPods to other headphones both are headphones, but only one gets binaural sound.
        NotificationCenter.default.post(name: AudioOutput.changed, object: nil)
        guard wasHeadphones, !headphones else { return }
        onUnplug?()
    }
}
#endif

/// Where the sound goes, for Surround on Headphones (`HeadphoneSurround`).
enum AudioOutput {
    #if os(macOS)
    /// Posted by the player's CoreAudio watch (`HeadphoneUnplugPause`) when the output changes.
    static let changed = Notification.Name("AudioOutput.changed")
    static let changes = [changed]
    /// macOS doesn't say which headphones it plays Spatial Audio on: Apple's own Bluetooth ones count as those.
    static var isPlainHeadphones: Bool {
        HeadphoneUnplugPause.isHeadphones() && !HeadphoneSurround.isAppleBluetooth(modelUID: HeadphoneUnplugPause.modelUID())
    }
    #else
    /// Spatial Audio turned on or off in Control Center changes no route: it has its own notification.
    static let changes = [AVAudioSession.routeChangeNotification, AVAudioSession.spatialPlaybackCapabilitiesChangedNotification]
    static var isPlainHeadphones: Bool {
        HeadphoneSurround.fits(AVAudioSession.sharedInstance().currentRoute.outputs.map {
            .init(port: $0.portType.rawValue, spatial: $0.isSpatialAudioEnabled)
        })
    }
    #endif
}

/// The frames a second an item draws, asked away from the main thread: `currentVideoFrameRate` waits on the item's own
/// queue, as `accessLog()` does, and held the app for two seconds while a stream was opening (hang report 9c72941655cb).
@MainActor enum DrawnFrames {
    /// 0 while no enabled picture track draws.
    static func rate(_ item: AVPlayerItem) async -> Double {
        await rate(item.tracks.filter { $0.assetTrack?.mediaType == .video })
    }
    static func rate(_ video: [AVPlayerItemTrack]) async -> Double {
        let enabled = video.filter(\.isEnabled)
        guard !enabled.isEmpty else { return 0 }
        nonisolated(unsafe) let tracks = enabled
        return await withCheckedContinuation { answer in
            DispatchQueue.global(qos: .userInitiated).async {
                answer.resume(returning: tracks.map { Double($0.currentVideoFrameRate) }.max() ?? 0)
            }
        }
    }
}

/// An `AVPlayerItem`'s access and error logs, read on a background queue. Both calls wait on the item's own queue, and
/// while that queue was busy (a large file opening through a local stream) the once-a-second sample held the main
/// thread there until the system ended the app: "scene-update watchdog transgression", 0x8BADF00D, with the main
/// thread in `accessLog()` (#6517). The sample now takes the last reading and asks for the next; one read at a time
/// per item, so a read that waits doesn't pile up others behind it. `checkSegmentedPicture` reads the same way:
/// it asked `accessLog()` on the main actor at entry and then twice a second, in the slow-open window when the
/// item's queue is busiest.
final class ItemLogReader: @unchecked Sendable {
    struct Reading: Sendable {
        struct Event: Sendable {
            let averageVideoBitrate: Double
            let averageAudioBitrate: Double
            let indicatedBitrate: Double
            let uri: String?
            /// "VOD"/"LIVE" for a playlist, as `checkSegmentedPicture` tells one.
            let playbackType: String?
        }
        struct Failure: Sendable {
            let date: Date?
            let errorDomain: String
            let errorStatusCode: Int
            let errorComment: String?
        }
        /// The bytes of every access log event together.
        var received: Int64 = 0
        var last: Event?
        var error: Failure?
    }

    private let lock = NSLock()
    private var item: ObjectIdentifier?
    private var reading: Reading?
    private var pending: Set<ObjectIdentifier> = []

    /// `item`'s last reading (nil before its first), and the next one asked for unless one is under way.
    func latest(_ item: AVPlayerItem) -> Reading? {
        let id = ObjectIdentifier(item)
        lock.lock()
        if self.item != id { self.item = id; reading = nil }
        let last = reading
        let starts = pending.insert(id).inserted
        lock.unlock()
        guard starts else { return last }
        nonisolated(unsafe) let item = item
        DispatchQueue.global(qos: .utility).async { [self] in
            let next = Self.read(item)
            lock.lock()
            if self.item == id { reading = next }
            pending.remove(id)
            lock.unlock()
        }
        return last
    }

    private static func read(_ item: AVPlayerItem) -> Reading {
        let events = item.accessLog()?.events ?? []
        var reading = Reading(received: events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) })
        if let last = events.last {
            reading.last = .init(averageVideoBitrate: last.averageVideoBitrate, averageAudioBitrate: last.averageAudioBitrate,
                                 indicatedBitrate: last.indicatedBitrate, uri: last.uri, playbackType: last.playbackType)
        }
        if let error = item.errorLog()?.events.last {
            reading.error = .init(date: error.date, errorDomain: error.errorDomain, errorStatusCode: error.errorStatusCode,
                                  errorComment: error.errorComment)
        }
        return reading
    }
}

#if os(tvOS)
/// Every display mode the player asks for goes through here, so that closing it gives the TV its own mode back
/// (#2691). With Match Frame Rate on, the TV stayed at the video's 24 or 25 Hz after the player closed and the app's
/// pages stuttered: the player view took its mode back on the window it was in, which it had already left by then, so
/// on none. Now each manager asked on is remembered, and closing the player gives back every one of them and every
/// window's (AVKit's own matching asks on its window by itself).
@MainActor enum DisplayCriteria {
    private static var requests = DisplayModeRequests<AVDisplayManager>()

    /// `-qaDisplayCriteria 1`: the player applies the criteria itself (`DisplayCriteriaKeeper`) even where it can't
    /// smooth (the Simulator), and the log says what each window asks for once it closed.
    static var qa: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaDisplayCriteria")
        #else
        false
        #endif
    }

    /// `owner` asks for `criteria` (nil: the mode chosen in Settings) on `manager`.
    static func prefer(_ criteria: AVDisplayCriteria?, on manager: AVDisplayManager, by owner: AnyObject) {
        manager.preferredDisplayCriteria = criteria
        requests.record(manager, by: ObjectIdentifier(owner), asking: criteria != nil)
        if qa { Diagnostics.shared.record(.info, "player", "qa display criteria \(criteria == nil ? "withdrawn" : "asked") by=\(type(of: owner)) now=\(manager.preferredDisplayCriteria != nil)") }
    }

    /// `owner` goes away: its mode is taken back, unless someone asked for another on that manager since.
    static func withdraw(on manager: AVDisplayManager, by owner: AnyObject) {
        guard requests.owns(manager, ObjectIdentifier(owner)) else { return }
        prefer(nil, on: manager, by: owner)
    }

    /// Player views showing: one that opens before the last one's page has gone keeps its mode.
    private static var players = 0
    static func playerOpened() { players += 1 }
    /// A player view torn down: the last one gives every mode back, whichever way its page went.
    static func playerClosed() {
        players = max(0, players - 1)
        if players == 0 { release() }
    }
    /// The player's page went away: every mode back now, unless another player view opened over it meanwhile.
    static func playerPageClosed() { if players <= 1 { release() } }

    /// The Apple TV setting "Match Dynamic Range for HDR Only" (#3835), off unless chosen.
    static var hdrOnly: Bool { UserDefaults.standard.bool(forKey: DisplayModeRule.hdrOnlyKey) }

    /// Whether `asset` shows an HDR picture (`DisplayModeRule`): its tracks' tags, or for a stream, whose tracks only
    /// load as it plays, the VIDEO-RANGE its variants list.
    static func showsHDR(_ asset: AVAsset) async -> Bool {
        if (try? await VideoEnhancer.containsHDRVideo(asset)) == true { return true }
        guard let stream = asset as? AVURLAsset, let variants = try? await stream.load(.variants) else { return false }
        return DisplayModeRule.isHDR(videoRanges: variants.compactMap { $0.videoAttributes?.videoRange.rawValue })
    }

    /// Every manager a mode was asked on, and every window's, back to the mode chosen in Settings.
    private static func release() {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map(\.avDisplayManager)
        var released = 0
        for manager in requests.release(showing: windows) where manager.preferredDisplayCriteria != nil {
            manager.preferredDisplayCriteria = nil
            released += 1
        }
        if released > 0 { Diagnostics.shared.record(.info, "player", "display mode given back managers=\(released)") }
        if qa {
            let left = windows.filter { $0.preferredDisplayCriteria != nil }.count
            Diagnostics.shared.record(.info, "player", "qa display criteria after close windows=\(windows.count) asking=\(left)")
        }
    }
}

/// With Match Dynamic Range on, an Apple TV kept in SDR switches to HDR for an HDR video. AVKit asks for the switch
/// once the item has loaded, but AVPlayer refuses the HDR variant of a repackaged HLS stream (-11868/-17223) while the
/// display is still in SDR, before it loads. So the player asks for the switch itself first, and waits for it.
@MainActor enum HDRDisplay {
    /// The picture the display was last asked to show, until the player stops.
    private(set) static var requested: Remux.HDRPicture?
    /// The manager it was asked on, which `reset` gives back even when the key window has changed since.
    private static var requestedOn: AVDisplayManager?
    /// Who asks, for `DisplayCriteria`.
    private static let owner = NSObject()

    private static var manager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { scene -> UIWindow? in
            guard let scene = scene as? UIWindowScene else { return nil }
            return scene.keyWindow ?? scene.windows.first
        }.first?.avDisplayManager
    }

    /// Settings › Video and Audio › Match Content › Match Dynamic Range.
    static var matching: Bool { manager?.isDisplayCriteriaMatchingEnabled ?? false }

    /// Only with Match Dynamic Range on: otherwise tvOS keeps the mode, and waiting for a switch only costs a second.
    static func needsSwitch(to picture: Remux.HDRPicture) -> Bool { matching && requested != picture }

    /// Asks for `picture`'s dynamic range (and frame rate, with Match Frame Rate on) and returns once the TV has
    /// switched, or when it doesn't begin to (already in that mode).
    static func switchTo(_ picture: Remux.HDRPicture) async {
        guard let manager, manager.isDisplayCriteriaMatchingEnabled, let format = format(picture) else { return }
        requested = picture; requestedOn = manager
        let criteria = rangeCriteria(for: picture) ?? AVDisplayCriteria(refreshRate: Float(picture.frameRate), formatDescription: format)
        DisplayCriteria.prefer(criteria, on: manager, by: owner)
        let start = Date()
        var began = false
        while Date().timeIntervalSince(start) < 10 {
            if manager.isDisplayModeSwitchInProgress { began = true }
            else if began || Date().timeIntervalSince(start) > 1 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        Diagnostics.shared.record(.info, "player", "display hdr matching=\(manager.isDisplayCriteriaMatchingEnabled) transfer=\(picture.transfer) dv=\(picture.dolbyVision) rate=\(picture.frameRate) switched=\(began) \(state(manager)) ms=\(Int(Date().timeIntervalSince(start) * 1000))")
    }

    /// The request tvOS honours for Dolby Vision: refresh rate and a dynamic range number (0 SDR, 2 HDR10, 3 HLG,
    /// 5 Dolby Vision), as KSPlayer asks. A format description built here has no Dolby Vision configuration record,
    /// and the TV left its mode alone for it (log: switched=false, then AVPlayer refused the HDR stream). The
    /// initializer isn't in the public header, so it is looked up at run time; nil where the system lacks it.
    private static func rangeCriteria(for picture: Remux.HDRPicture) -> AVDisplayCriteria? {
        let range: Int32 = picture.dolbyVision ? 5 : picture.transfer == 18 ? 3 : 2
        let make = NSSelectorFromString("initWithRefreshRate:videoDynamicRange:")
        guard AVDisplayCriteria.instancesRespond(to: make),
              let fresh = (AVDisplayCriteria.self as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = fresh.method(for: make) else { return nil }
        typealias Make = @convention(c) (AnyObject, Selector, Float, Int32) -> Unmanaged<AnyObject>?
        let made = unsafeBitCast(imp, to: Make.self)(fresh, make, Float(picture.frameRate), range)
        return made?.takeRetainedValue() as? AVDisplayCriteria
    }

    private static func state(_ m: AVDisplayManager) -> String {
        "matching=\(m.isDisplayCriteriaMatchingEnabled) inProgress=\(m.isDisplayModeSwitchInProgress) asked=\(m.preferredDisplayCriteria != nil) eligible=\(AVPlayer.eligibleForHDRPlayback) hdrModes=\(AVPlayer.availableHDRModes.rawValue)"
    }

    /// Back to the mode chosen in Settings.
    static func reset() {
        guard requested != nil else { return }
        requested = nil
        if let asked = requestedOn ?? manager { DisplayCriteria.withdraw(on: asked, by: owner) }
        requestedOn = nil
    }

    private static func format(_ picture: Remux.HDRPicture) -> CMFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_TransferFunction: picture.transfer == 18
                ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
        ]
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                       codecType: picture.dolbyVision ? kCMVideoCodecType_DolbyVisionHEVC : kCMVideoCodecType_HEVC,
                                       width: Int32(max(picture.width, 1)), height: Int32(max(picture.height, 1)),
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        return format
    }
}
#endif



extension PlaybackSession {
    /// A file the repackager would convert from HDR to SDR (`Remux.convertsHDRPicture`) plays in mpv instead, at full
    /// size with nothing encoded again (`MPVPlayback`, `Docs/mpv-player-plan.md`). The repackager hands over its
    /// source, so drive links, headers and renewal stay as they were. False when the file stays with AVPlayer.
    /// Plays the file's audio track `id` in mpv, remembered for the next episode as the AVPlayer menus remember it.
    func chooseMPVAudio(_ id: Int) {
        guard let mpv, let track = mpv.audioTracks.first(where: { $0.id == id }), mpv.selectedAudio != id else { return }
        mpv.selectAudio(id)
        AudioChoice.remember(track.label, for: subtitleScope, source: trackSource)
    }

    /// Shows the file's subtitle track `id` in mpv (nil: Off), in place of any subtitle file, remembered.
    func chooseMPVSubtitle(_ id: Int?) {
        guard let mpv else { return }
        let track = id.flatMap { id in mpv.subtitleTracks.first { $0.id == id } }
        guard id == nil || track != nil else { return }
        if mpv.selectedSubtitle != id { mpv.selectSubtitle(id) }
        externalSubtitles.viewerChoseNative()
        SubtitleChoice.remember(track?.label, for: subtitleScope, source: trackSource)
    }

    /// The remembered audio and subtitle picks, put back once the file's tracks are known; mpv's own choice (the
    /// file's default tracks) stays where nothing was remembered or nothing matches.
    private func restoreMPVChoices(_ mpv: MPVPlayback) {
        let scope = subtitleScope
        let audio = mpv.audioTracks
        var restored: [String] = []
        if audio.count > 1, let choice = AudioChoice.preference(for: scope, source: trackSource),
           let index = choice.match(audio.map(\.label), in: scope) {
            mpv.selectAudio(audio[index].id)
            restored.append("audio=\(audio[index].id)")
        }
        let subtitles = mpv.subtitleTracks
        if externalSubtitles.selected != nil && (externalSubtitles.manuallyChoseFile || !SubtitlePriorityList.isSaved()) {
            mpv.selectSubtitle(nil)
            restored.append("subtitle=file")
        } else {
            switch SubtitleChoice.preference(for: scope, source: trackSource) {
            case .some(.off):
                if SubtitlePriorityList.isSaved() { externalSubtitles.nativeChosen() }
                mpv.selectSubtitle(nil)
                restored.append("subtitle=off")
            case .some(.track(let choice)):
                if let index = choice.match(subtitles.map(\.label), in: scope) {
                    if SubtitlePriorityList.isSaved() { externalSubtitles.nativeChosen() }
                    mpv.selectSubtitle(subtitles[index].id)
                    restored.append("subtitle=\(subtitles[index].id)")
                } else if let picked = prioritySubtitle(in: subtitles) {
                    mpv.selectSubtitle(subtitles[picked].id)
                    restored.append("subtitle=priority:\(subtitles[picked].id)")
                }
            case .none:
                if let picked = prioritySubtitle(in: subtitles) {
                    mpv.selectSubtitle(subtitles[picked].id)
                    restored.append("subtitle=priority:\(subtitles[picked].id)")
                }
            }
        }
        if !restored.isEmpty { Diagnostics.shared.record(.info, "mpv", "tracks restored \(restored.joined(separator: " "))") }
    }

    /// The mpv track the viewer's saved subtitle priority picks (#8289); nil with no saved order or nothing fitting.
    private func prioritySubtitle(in tracks: [MPVTrack]) -> Int? {
        guard let list = SubtitlePriorityList.automatic() else { return nil }
        guard let index = list.best(tracks, descriptor: { SubtitlePriority.Descriptor($0) }),
              externalSubtitles.acceptsEmbedded(.init(tracks[index]), list: list) else {
            if externalSubtitles.selected != nil { mpv?.selectSubtitle(nil) }
            return nil
        }
        return index
    }

    /// mpv or AetherEngine picked, and not failed on this episode yet: it plays the MP4s and HLS streams AVPlayer would
    /// open itself too (#7119). Not live TV or a replay: reopening them, renewing their addresses and the replay's seeks
    /// work on AVPlayer's item, and their HLS adapter serves AVPlayer.
    private func engineReadsDirectly(_ channel: Channel) -> Bool {
        MPVPlayback.enabled && engineChoice.readsDirectly(failed: failedEngines) && !isLive && channel.replay == nil
    }

    /// Whether mpv and AetherEngine can read the HLS stream at `url` themselves: one the app serves on this device's
    /// loopback, which sends the source's headers and cookies with every request and needs no TLS of the engine. The
    /// episode's HLS adapter (`prepare` starts one for them), a stream the repackager serves (not a live one), or a
    /// download's. A DASH stream (Bilibili, `.mpd`) has no such address: AVFoundation alone reads `DashStreams`.
    private func engineReadsStream(_ url: URL, channel: Channel) -> Bool {
        proxy?.serves(url) == true || Remux.isSegmented(url) && Remux.liveTransfer(for: url) == nil
            || channel.url.scheme == DownloadLibrary.scheme && HLSProxy.isLoopbackPlaylist(url)
    }

    fileprivate func startMPVIfConverting(_ channel: Channel, url: URL, generation active: UUID, refusedFile: Bool = false) -> Bool {
        let file = Remux.isRemuxed(url) && !Remux.isSegmented(url)
        // An AV1 picture AVPlayer can't show here: AetherEngine plays it, also with AVPlayer picked (#8060).
        let av1 = file && AV1Playback.playsInAether(unplayable: Remux.convertsAV1Picture(url), engine: engineChoice,
                                                    aetherRuns: AetherEngineLoader.isAvailable, failed: failedEngines)
        guard MPVPlayback.enabled || av1 else { return false }
        let input: MPVPlayback.Input, engine: PlayerEngine
        var vision: DolbyVisionSource?, fel = false, objects = false, converts = false
        if file {
            // Read before the hand-off, which forgets the file: what the tags say of its Dolby Vision, whichever engine plays.
            vision = Remux.dolbyVisionSource(url)
            // Dolby Vision 7 with a full enhancement layer: Automatic plays it in AetherEngine, which composes both layers.
            fel = DolbyVisionFEL.playsInAether(vision, engine: engineChoice, isOn: DolbyVisionFEL.composes(),
                                               aetherRuns: AetherEngineLoader.isAvailable, failed: failedEngines)
            converts = Remux.convertsHDRPicture(url)
            objects = ObjectAudio.playsInAether(Remux.hasLosslessObjects(url), engine: engineChoice, isOn: ObjectAudio.isOn(),
                                                aetherRuns: AetherEngineLoader.isAvailable, convertsPicture: converts, failed: failedEngines)
            guard let chosen = fel || av1 || objects ? .aether : engineChoice.engine(after: failedEngines) else { return false }
            // Dolby Vision 5 in an engine that would show it green and purple stays with AVPlayer, whatever is picked.
            if !refusedFile, vision?.showsColors(in: chosen) == false { return false }
            guard MPVPlayback.forced || [.mpv, .aether].contains(engineChoice) || converts || fel || av1 || objects || refusedFile,
                  let source = Remux.handOff(url) else { return false }
            if refusedFile {
                retrying(via: "container-mpv")
                detachItem(); observation = nil
            }
            engine = chosen; input = .file(source, name: channel.url.lastPathComponent)
        } else {
            // An HLS stream AVPlayer would read itself, with mpv picked (#7119): mpv reads it. Not AetherEngine: it takes
            // the playlist on its single-file path ("probe failed (HLS playlist supplied to the VOD loopback path)"), played
            // ten seconds of a film and stopped there, and the stopped engine took no seek (owner, 12-22). AVPlayer reads it.
            guard engineReadsDirectly(channel), engineReadsStream(url, channel: channel),
                  let chosen = engineChoice.engine(after: failedEngines), chosen != .aether else { return false }
            engine = chosen; input = .stream(url)
        }
        mpvByChoice = !converts && !fel && !av1 && !objects && !refusedFile
        aetherForFEL = fel
        aetherForObjects = objects
        aetherForAV1 = av1
        stopMPV()
        // Player Engine set to AetherEngine: every video it reads plays there (mpv once it failed); otherwise mpv.
        let playback = MPVPlayback(engine: engine)
        playback.dolbyVision = vision
        let start = pendingResume ?? requestedResumePosition
        pendingResume = nil; restoringPosition = false; exactResume = false
        player.replaceCurrentItem(with: nil); item = nil
        let reason = refusedFile ? "refused-file" : fel ? "dv7-fel" : av1 ? "av1" : objects ? "object-audio" : converts ? "hdr-to-sdr" : input.isStream ? "chosen-stream" : "chosen"
        Diagnostics.shared.record(.info, "player", "engine=\(playback.engine.rawValue) \(reason) resume=\(Int(start ?? 0))s")
        do {
            try playback.start(input, start: start, speed: chosenSpeed, volume: player.volume, muted: player.isMuted)
        } catch {
            Diagnostics.shared.failure(playback.engine.rawValue, "start", error)
            fallBackFromMPV(channel, reason: (error as? LocalizedError)?.errorDescription ?? "\(error)", generation: active,
                            engine: playback.engine)
            return true
        }
        mpv = playback; engineEnded = false
        // A reopen that must stay paused (an engine switch or a reconnect while paused) pauses the
        // engine it just started; a fresh start consumes nothing and plays.
        if recoveryPause.consumeStayPaused() { playback.pause(); paused = true } else { paused = false }
        #if os(macOS)
        // The engine plays with `player` empty, so its timeControlStatus observer — the only other
        // hold on the display — never fires for it, and the Mac could sleep mid-film (#8038).
        displayAwake.hold(!paused)
        #endif
        buffering = true
        playback.onTracks = { [weak self, weak playback] in
            guard let self, let playback, self.mpv === playback, self.generation == active else { return }
            self.restoreMPVChoices(playback)
            #if DEBUG
            // `-qaMPVPick sub:1,audio:2` (sub:0 = Off): those picks a moment later, as from the menus.
            let picks = (UserDefaults.standard.string(forKey: "qaMPVPick") ?? "").split(separator: ",").map { $0.split(separator: ":") }
            if !picks.isEmpty {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.mpv === playback else { return }
                    for pick in picks where pick.count == 2 {
                        guard let id = Int(pick[1]) else { continue }
                        Diagnostics.shared.record(.info, "mpv", "qa pick \(pick[0])=\(id)")
                        if pick[0] == "sub" { self.chooseMPVSubtitle(id == 0 ? nil : id) } else { self.chooseMPVAudio(id) }
                    }
                }
            }
            #endif
        }
        followSubtitleDelay()
        playback.setSoundDelay(sync.sound, commit: true)
        #if os(tvOS)
        standInForMPV(playback, generation: active)
        #endif
        playback.onFirstFrame = { [weak self] in
            guard let self, self.generation == active else { return }
            self.loading = false; self.buffering = false
            // The line playing counts as working only now, with its first frame on screen (#8326 review).
            self.noteLivePlay(.engineFirstFrame)
            guard !self.showsPicture else { return }
            self.showsPicture = true
            self.noticeDriveCopy()
            if self.aetherForAV1 { self.showNotice(AV1Playback.notice) }
            self.releaseSound()
            self.countPlay(.started)
            let waited = Date().timeIntervalSince(self.openedAt)
            Diagnostics.shared.record(.info, "player", "picture after=\(String(format: "%.2f", waited))s at=\(Int(playback.position))s frame=true engine=\(playback.engine.rawValue)")
        }
        #if DEBUG
        // `-qaMPVSeeks 30,-20,40`: those skips, 8 seconds apart, through the same path as the remote's.
        let seeks = (UserDefaults.standard.string(forKey: "qaMPVSeeks") ?? "").split(separator: ",").compactMap { Double($0) }
        if !seeks.isEmpty {
            Task { [weak self] in
                for seconds in seeks {
                    try? await Task.sleep(for: .seconds(8))
                    guard let self, self.generation == active, self.mpv === playback else { return }
                    Diagnostics.shared.record(.info, "mpv", "qa skip by=\(Int(seconds)) from=\(Int(playback.position))")
                    self.skip(seconds)
                }
            }
        }
        #endif
        playback.onEnd = { [weak self] in
            guard let self, self.generation == active else { return }
            self.engineEnded = true
            self.saveHistory(completed: true); self.scrobble(.ended)
            if SleepTimer.shared.endsWithItem { _ = SleepTimer.shared.itemEnded(); return }
            if self.sleepFadeRevision != nil { return }
            // Played to its end with items still to go: count it down, then move on as usual.
            _ = SleepTimer.shared.itemEnded()
            if self.looping { self.engineEnded = false; self.restartSkipPass(); playback.seek(to: 0); playback.play() } else { self.onPlaybackEnded?() }
        }
        playback.onFailure = { [weak self] message in
            guard let self, self.generation == active else { return }
            // Before the first frame it plays in the next engine instead (`fallBackFromMPV`); after it, the stream itself broke.
            if playback.started { self.error = message; self.loading = false }
            else { self.fallBackFromMPV(channel, reason: message, generation: active) }
        }
        // From the same place without the second layer: the engine is not at fault, so it stays the viewer's choice.
        playback.onLayersFailure = { [weak self] in
            guard let self, self.generation == active else { return }
            self.fallBackFromMPV(channel, reason: "both Dolby Vision layers are too much for the decoder", generation: active, keepsEngine: true)
        }
        // The views change the sound on `player` (sliders, the Mac wheel, the Sleep Timer's fade): mpv follows it.
        mpvSoundObservations = [
            player.observe(\.volume, options: [.new]) { [weak self] player, _ in
                let level = player.volume
                Task { @MainActor [weak self] in self?.volume = level; self?.mpv?.setVolume(level) }
            },
            player.observe(\.isMuted, options: [.new]) { [weak self] player, _ in
                let muted = player.isMuted
                Task { @MainActor [weak self] in self?.muted = muted; self?.mpv?.setMuted(muted) }
            },
        ]
        transfer = Transfer(); requiredRate.reset()
        sampler = Task { [weak self] in
            var tick = 0
            var history: [(date: Date, bytes: Int64)] = []
            // Whether the engine was last reported as playing; nil before its first play.
            var reported: Bool?
            while !Task.isCancelled {
                guard let self, self.generation == active, let mpv = self.mpv else { return }
                // A wait (a seek landing, the drive slowing) shows within a quarter second; the rest once a second.
                let waiting = mpv.started && mpv.buffering
                if self.buffering != waiting {
                    self.buffering = waiting
                    Diagnostics.shared.record(.info, "player", "engine waiting=\(waiting) at=\(Int(mpv.position))s engine=\(mpv.engine.rawValue)")
                }
                if tick % 4 == 0 {
                    self.sampleEngineTransfer(mpv, history: &history)
                    self.playCopyIfSlow(channel, waiting: !mpv.paused && (!mpv.started || mpv.buffering), generation: active)
                    self.position = mpv.position; self.duration = mpv.duration
                    // The engine reports zero until its first clock sample, even when resuming mid-episode.
                    if mpv.started, !mpv.buffering, mpv.position > 0 {
                        self.updateSkipping(time: mpv.position, duration: mpv.duration, playing: mpv.isPlaying)
                    }
                    // A file: the seek bar shows once its length is known.
                    if mpv.duration > 0, !self.hasTimeline { self.hasTimeline = true }
                    self.paused = mpv.paused
                    #if os(macOS)
                    self.displayAwake.hold(!mpv.paused)
                    #endif
                }
                if tick % 20 == 0 { self.saveHistory() }
                if mpv.started, mpv.duration > 0, mpv.position > 0 {
                    let playing = !mpv.paused
                    if playing != (reported ?? false) {
                        reported = playing
                        if !playing { self.saveHistory() }
                        self.scrobble(playing ? .playing : .paused)
                    } else if playing, tick % 4 == 0 { self.reportToServer(.tick) }
                }
                tick += 1
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return true
    }

    /// What the wait says while mpv or AetherEngine waits: the file's bytes as they come in, against the rate its size and
    /// length need. AVPlayer's logs have nothing while an engine plays, so the wait said the server hadn't answered
    /// at all, also while the bytes came in or the engine itself stood still (12-17).
    private func sampleEngineTransfer(_ mpv: MPVPlayback, history: inout [(date: Date, bytes: Int64)]) {
        // A stream the engine reads through the HLS adapter: the adapter counts its bytes.
        let adapter = proxy.map { (received: $0.stats.snapshot.received, host: $0.stats.snapshot.host) }
        guard let bytes = mpv.transfer ?? adapter else { transfer = Transfer(); return }
        let now = Date()
        var next = Transfer(received: bytes.received)
        next.local = savedDownload || playing?.url.isFileURL == true
        history.append((now, bytes.received))
        history.removeAll { now.timeIntervalSince($0.date) > 5 }
        if let first = history.first, now.timeIntervalSince(first.date) >= 1 {
            next.bytesPerSecond = Double(bytes.received - first.bytes) / now.timeIntervalSince(first.date)
        }
        if mpv.duration > 0, mpv.fileLength > 0 { next.required = Double(mpv.fileLength) / mpv.duration }
        next.host = bytes.host
        transfer = next
    }

    /// Where playback is now, in whichever engine plays.
    var currentSeconds: Double { mpv?.position ?? player.currentTime().seconds }

    /// Where to hand the video over to another screen (AirPlay, DLNA, Play On). `currentSeconds` is 0 while the
    /// video still opens or its engine or route changes: then it is where it is about to resume (#10608). Once it
    /// plays, a 0 is the viewer's own: they went back to the start.
    var castPosition: Double? {
        CastResume.position(live: isLive, current: currentSeconds,
                            fallbacks: loading ? [pendingResume, requestedResumePosition, playing?.resumePosition] : [pendingResume])
    }

    func pausePlayback() {
        if let mpv {
            mpv.pause(); paused = true
            #if os(macOS)
            displayAwake.hold(false)
            #endif
        } else { player.pause() }
    }

    /// A seek in whichever engine plays, landing up to `tolerance` seconds either side (exact at 0).
    func seekPlayback(to seconds: Double, tolerance: Double = 0) {
        if let mpv { return mpv.seek(to: seconds) }
        let window = CMTime(seconds: max(0, tolerance), preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: window, toleranceAfter: window)
    }

    /// `seekPlayback`, returning once AVPlayer's seek lands (mpv's is asked for at once).
    func seekPlaybackAndWait(to seconds: Double) async {
        if let mpv { return mpv.seek(to: seconds) }
        await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    fileprivate func stopMPV() {
        mpvSoundObservations = []
        #if os(tvOS)
        if let standIn = mpvStandIn {
            standIn.stop()
            if player.currentItem === standIn.item { player.replaceCurrentItem(with: nil) }
            mpvStandIn = nil
        }
        #endif
        guard let mpv else { return }
        mpv.stop()
        self.mpv = nil
    }

    #if os(tvOS)
    /// AVKit's player, with all its controls, over mpv: once mpv knows the file's length, a stand-in of that length
    /// becomes the AVPlayer's item and `MPVStandInSync` ties the two together.
    private func standInForMPV(_ playback: MPVPlayback, generation active: UUID) {
        Task { [weak self] in
            var waited = 0
            while playback.duration <= 0, waited < 600 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
                guard let self, self.mpv === playback, self.generation == active else { return }
            }
            guard playback.duration > 0 else { return }
            do {
                // A second longer than the file: mpv's own end (`onEnd`) ends the episode, never the stand-in's.
                let item = try await MPVStandInItem.make(duration: playback.duration + 1)
                guard let self, self.mpv === playback, self.generation == active else { return }
                self.player.actionAtItemEnd = .pause
                self.player.replaceCurrentItem(with: item)
                self.mpvStandIn = MPVStandInSync(item: item, player: self.player, playback: playback)
                Diagnostics.shared.record(.info, "mpv", "stand-in length=\(Int(playback.duration))s")
            } catch {
                Diagnostics.shared.failure("mpv", "stand-in", error)
            }
        }
    }
    #endif

    /// The engine picked in the player's menu (`PlayerEngine`), kept for the next video; the episode playing opens
    /// again in it from where it is.
    func switchEngine(to engine: PlayerEngine) {
        guard engine != PlayerEngine.current else { return }
        silentStallMPVFallback.reset()
        PlayerEngine.current = engine
        guard let channel = playing else { return }
        guard changesEngine(to: engine) else {
            // The choice is kept for the next video, but this one can't move: say so instead
            // of leaving the viewer with a ticked menu and no change (#7119). Live TV and replays
            // stay with AVPlayer (`engineReadsDirectly`).
            noticeEngineKept(engine)
            return
        }
        // Switching while paused stays paused: the reopened item (either engine) must not start
        // playing by itself. The AVPlayer paths consume this where they would play; mpv's start does.
        recoveryPause.noteReconnect(currentlyPaused: paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
        Diagnostics.shared.record(.info, "player", "engine switched to=\(engine.rawValue) at=\(currentSeconds.isFinite ? Int(currentSeconds) : -1)s")
        reopenInPlace(channel) { [weak self] in
            // AVPlayer opened it again after all: `prepare` found nothing mpv or AetherEngine reads (a DASH stream,
            // an address that sends no playlist and no MP4).
            guard let self, self.mpv == nil, self.item != nil, self.engineChoice.readsDirectly(failed: []) else { return }
            self.noticeEngineKept(engine)
        }
    }

    /// Opens the episode playing again where it is, prepared afresh, in whichever engine takes it.
    private func reopenInPlace(_ channel: Channel, opened: @escaping @MainActor () -> Void = {}) {
        let resume = pendingResume ?? currentSeconds
        let active = generation
        stopMPV()
        failedEngines = []
        detachItem()
        if let automatic { CloudStreams.stop(automatic); Remux.stop(automatic) }
        if resume.isFinite, resume > 1 { pendingResume = resume }
        showsPicture = false; loading = true
        sampler?.cancel(); sampler = nil
        preparation = Task { [weak self] in
            guard let self else { return }
            let prepared: Prepared
            do { prepared = try await self.prepare(channel, liveChannel: false) }
            catch {
                guard self.generation == active, !Task.isCancelled else { return }
                self.error = error.localizedDescription; self.loading = false; return
            }
            guard self.generation == active, !Task.isCancelled else { return Self.stopAdapter(prepared) }
            self.adoptHLSAdapter(prepared, channel: channel, generation: active)
            self.configure(channel, url: prepared.url, generation: active)
            self.automatic = prepared.url
            opened()
        }
    }

    /// A drive's original the player keeps waiting for because the drive slowed the account down (`SlowOriginal`,
    /// #10035): the drive's own smaller copy plays from the same place, with a line saying so (`noticeDriveCopy`).
    fileprivate func playCopyIfSlow(_ channel: Channel, waiting: Bool, generation active: UUID) {
        guard !isLive, !savedDownload, CloudFiles.mayPlayCopy(channel.url), driveCopy == nil,
              slowOriginal.update(waiting: waiting, file: channel.url, now: ProcessInfo.processInfo.systemUptime) else { return }
        let speed = transfer.bytesPerSecond ?? 0, length = duration
        Task { [weak self] in
            let plays = await CloudFiles.playsCopy(channel.url, speed: speed, duration: length)
            guard let self, self.generation == active, self.playing?.url == channel.url, self.error == nil else { return }
            Diagnostics.shared.record(.warning, "player", "original too slow speed=\(Int(speed)) at=\(self.currentSeconds.isFinite ? Int(self.currentSeconds) : -1)s copy=\(plays)")
            guard plays else { return }
            self.recoveryPause.noteReconnect(currentlyPaused: self.paused, fromFailure: false, at: ProcessInfo.processInfo.systemUptime)
            self.reopenInPlace(channel)
        }
    }

    /// The picked engine can't take the episode playing: the choice is kept for the next video (#7119).
    private func noticeEngineKept(_ engine: PlayerEngine) {
        Diagnostics.shared.record(.info, "player", "engine pick kept for next video to=\(engine.rawValue)")
        showNotice(L10n.text("This video stays with its current player engine. The choice applies to the next video it can play."))
    }

    /// Whether `engine` would play the episode in the other engine. Automatic keeps whichever already plays it for its
    /// own reason. HLS and MP4 that AVPlayer opens itself go to mpv or AetherEngine too (#7119), not live TV or a replay
    /// (`engineReadsDirectly`), nor DASH (only AVFoundation reads `DashStreams`); `switchEngine` says so, also when
    /// `prepare` found nothing the engine reads after all.
    private func changesEngine(to engine: PlayerEngine) -> Bool {
        if let mpv {
            switch engine {
            // AV1 that AVPlayer can't show stays in AetherEngine with either (`AV1Playback`).
            case .avPlayer: return !aetherForAV1
            // Automatic keeps mpv for a converted or refused file (`mpvByChoice` false).
            case .automatic: return aetherForFEL || aetherForAV1 || aetherForObjects ? false : mpvByChoice || mpv.engine != .mpv
            case .mpv, .aether: return mpv.engine != engine
            }
        }
        guard let url = automatic else { return false }
        guard Remux.isRemuxed(url), !Remux.isSegmented(url) else {
            guard let channel = playing, url.scheme != DashStreams.scheme else { return false }
            return engineChoice.readsDirectly(failed: []) && MPVPlayback.enabled && !isLive && channel.replay == nil
        }
        switch engine {
        case .avPlayer: return false
        case .mpv: return Remux.dolbyVisionSource(url)?.showsColors(in: .mpv) != false
        case .aether: return AetherEngineLoader.isAvailable && Remux.dolbyVisionSource(url)?.showsColors(in: .aether) != false
        case .automatic:
            return !failedEngines.contains(.mpv) && Remux.convertsHDRPicture(url)
                || DolbyVisionFEL.playsInAether(Remux.dolbyVisionSource(url), engine: .automatic, isOn: DolbyVisionFEL.composes(),
                                                aetherRuns: AetherEngineLoader.isAvailable, failed: failedEngines)
                || ObjectAudio.playsInAether(Remux.hasLosslessObjects(url), engine: .automatic, isOn: ObjectAudio.isOn(),
                                             aetherRuns: AetherEngineLoader.isAvailable, convertsPicture: Remux.convertsHDRPicture(url),
                                             failed: failedEngines)
                || AV1Playback.playsInAether(unplayable: Remux.convertsAV1Picture(url), engine: .automatic,
                                             aetherRuns: AetherEngineLoader.isAvailable, failed: failedEngines)
        }
    }

    /// The second engine couldn't play the file: AetherEngine's file plays in mpv, and mpv's converted through AVPlayer,
    /// as it did before the engines existed (`PlayerEngine.engine(after:)`).
    fileprivate func fallBackFromMPV(_ channel: Channel, reason: String, generation active: UUID, engine failed: PlayerEngine? = nil,
                                     keepsEngine: Bool = false) {
        let resume = mpv.map(\.position).flatMap { $0 > 1 ? $0 : nil }
        let engine = failed ?? mpv?.engine ?? .mpv
        stopMPV()
        if !keepsEngine { failedEngines.insert(engine) }
        let next = MPVPlayback.enabled ? engineChoice.engine(after: failedEngines) : nil
        retrying(via: "\(engine.rawValue)-\(next?.rawValue ?? "av")")
        Diagnostics.shared.record(.warning, "player", "\(engine.rawValue) failed, playing with \(next?.rawValue ?? "avplayer"): \(reason)")
        if let resume { pendingResume = resume }
        sampler?.cancel(); sampler = nil
        preparation = Task { [weak self] in
            guard let self else { return }
            let prepared: Prepared
            do { prepared = try await self.prepare(channel, liveChannel: self.isLive || self.startsFromLivePlaylist) }
            catch {
                guard self.generation == active, !Task.isCancelled else { return }
                self.error = error.localizedDescription; self.loading = false; return
            }
            guard self.generation == active, !Task.isCancelled, !prepared.matroska else { return Self.stopAdapter(prepared) }
            self.adoptHLSAdapter(prepared, channel: channel, generation: active)
            self.configure(channel, url: prepared.url, generation: active)
            self.automatic = prepared.url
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
