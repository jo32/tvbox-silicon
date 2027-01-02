import Foundation
import AVFoundation
import SwiftUI
import TVCore

/// AVFoundation brings AudioToolbox's `MusicTrack` (a sequencer track) into scope too; in this app the name means the song.
typealias MusicTrack = TVCore.MusicTrack

/// Plays a queue of songs, apart from the video player and its history, skipping and danmaku.
/// Each song's channel comes from `MusicResolver`; when playback fails the channel is resolved
/// once more, then another is tried, continuing at the same second only on a stream of the same
/// length. A song no channel can play is skipped, until several in a row fail. Songs that play go
/// into the history, and where listening is gets saved, to continue later.
/// A new song, or Stop, cancels everything for the old one, so a late answer never plays.
@MainActor @Observable final class MusicPlaybackSession: SkipTimesEditing {
    #if DEBUG && !os(tvOS)
    /// `-qaNowPlayingCycles` has run (it runs once).
    private static var qaCycled = false
    /// `-qaMusicPauseAfter` has run (it runs once).
    private static var qaPaused = false
    #endif
    enum Phase: Equatable {
        case idle
        /// Finding a channel.
        case resolving
        /// A stream is set; waiting for sound.
        case loading
        case playing
        case paused
        case failed(String)
    }

    private(set) var queue: MusicQueue?
    var track: MusicTrack? { queue?.current }
    private(set) var selection: MusicPlaybackSelection?
    private(set) var phase: Phase = .idle {
        // Between songs nothing plays, and iOS suspends an app in the background within seconds of its sound
        // stopping. Finding the next song often takes longer (channels that fail first), so the queue stopped until
        // the app was opened again (#1301). Ask for time while a song is found or loads; sound keeps the app running.
        didSet {
            if phase == .resolving || phase == .loading { grace.hold() } else { grace.release() }
            #if os(tvOS)
            holdScreenSaver()
            #endif
        }
    }
    /// Every channel tried for this song, with how it went.
    private(set) var attempts: [MusicAttempt] = []
    /// The play order when the song's source was found: the Audio Source sheet offers to find it again once it changes.
    private(set) var resolvedOrder: [MusicProviderID]?
    /// Diagnostics for the last failure; never holds addresses.
    private(set) var failureDetail: String?
    /// A short status — a song skipped and why, or songs just added to Up Next; cleared when the next one plays.
    private(set) var notice: String?
    private(set) var position: Double = 0
    private(set) var duration: Double?
    /// Where a seek in flight is going: until it lands, the clock still reports the old time, and
    /// showing that made the slider jump back and forth.
    private(set) var seekingTo: Double?
    private(set) var lyrics: MusicLyrics? {
        // A new song's lyrics, or none yet, aren't the last song's Instrumental: `showLoadedLyrics` says so again.
        didSet { lyricsHaveChinese = lyrics?.hasChinese ?? false; lyricsInstrumental = false; refreshLyricBoundaries() }
    }
    private(set) var lyricsLoading = false
    /// No lyrics were found and the song has no words (#7417): a catalog marks it instrumental, or the track says so
    /// (`MusicTrack.isInstrumental`). The lyrics area says Instrumental rather than No Lyrics.
    private(set) var lyricsInstrumental = false
    /// The lyrics on show have Chinese in them, so the Chinese Script choice applies (#3987).
    private(set) var lyricsHaveChinese = false
    /// The script Chinese lyrics show in, chosen by the viewer (#3987); Automatic (`.original`) follows the app's
    /// language (#3838). The lyrics on show are converted again at once, off the main thread.
    var lyricsScript = NovelScript(rawValue: UserDefaults.standard.string(forKey: MusicLyrics.scriptPreferenceKey) ?? "") ?? .original {
        didSet {
            guard lyricsScript != oldValue else { return }
            UserDefaults.standard.set(lyricsScript.rawValue, forKey: MusicLyrics.scriptPreferenceKey)
            rescriptLyrics()
        }
    }
    var onlineLyricsSettings = MusicOnlineTTMLSettings.load() {
        didSet {
            guard onlineLyricsSettings != oldValue else { return }
            onlineLyricsSettings.save()
            reloadAutomaticLyrics()
        }
    }
    /// The listener's own lyrics server (#2026); off until an address is saved.
    var lyricsAPISettings = MusicLyricsAPISettings.load() {
        didSet {
            guard lyricsAPISettings != oldValue else { return }
            lyricsAPISettings.save()
            reloadAutomaticLyrics()
        }
    }
    #if os(macOS)
    let windows = MusicMacWindows()
    var presentsPlayer: Bool {
        get { windows.presentsPlayer }
        set { windows.presentsPlayer = newValue }
    }
    #else
    /// tvOS shows playback full screen, where the remote reaches every control; set when a song
    /// starts, and by Now Playing.
    var presentsPlayer = false {
        // Each opening in Glass or Studio is one of a free member's tries.
        didSet {
            guard presentsPlayer != oldValue else { return }
            if presentsPlayer { MusicSkinAccess.shared.opened(returningFromVideo: beforeMusicVideo != nil) }
            else { MusicSkinAccess.shared.closed() }
        }
    }
    #endif
    /// What the Mac's Now Playing shows beside the cover.
    var nowPlayingPanel: MusicNowPlayingPanel = .lyrics
    /// Whether the song playing repeats and whether the list starts over after its last song (#7890): the play order
    /// button's Repeat One and the repeat button. Remembered across launches.
    private(set) var playModes = MusicPlayModes.load()
    /// Off, the whole queue again, or the one song again, as the two buttons set it.
    var repeatMode: MusicRepeatMode { playModes.repeatMode }
    /// The songs after this one play in random order; turning it off puts the queue back as it came.
    private(set) var shuffled = false
    /// The Similar Songs radio filling the queue (#7286); nil once something else is played.
    private(set) var radio: MusicRadioRun?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    /// Instrumental versions found for a song, for the listener to pick one (#7432).
    var instrumentalChoice: MusicInstrumentalChoice?
    private var unshuffled: [MusicTrack]?
    /// Shuffle as a mode, like Repeat (#5180): remembered across launches, and a new list of songs starts shuffled.
    /// Set by turning shuffle on or off while songs play. What a source sends (an audiobook's chapters, a podcast's
    /// episodes) always starts in its own order, and turning shuffle on there doesn't shuffle the next album.
    /// Repeat One is the play order instead of Shuffle (#7890): a list saved with both starts in order.
    private var shuffleMode = UserDefaults.standard.bool(forKey: "musicShuffle") && !MusicPlayModes.load().repeatsOne {
        didSet { UserDefaults.standard.set(shuffleMode, forKey: "musicShuffle") }
    }
    /// The player's own volume, under the system's; remembered across launches.
    var volume: Double = UserDefaults.standard.object(forKey: "musicVolume") == nil ? 1 : UserDefaults.standard.double(forKey: "musicVolume") {
        didSet {
            cancelSleepFade(); player.volume = Float(volume); UserDefaults.standard.set(volume, forKey: "musicVolume")
            tail?.volume = Float(volume); incoming?.player.volume = Float(volume)
        }
    }
    /// How fast the listening book playing goes; songs always play at 1× (#2540). Each book keeps its
    /// own speed (#10682), loaded as its chapters start (`loadCurrent`); a book with none of its own
    /// starts at the speed chosen last. Remembered across launches.
    private(set) var audiobookSpeed = MusicListeningSpeed.load()
    /// The book `audiobookSpeed` belongs to, by its playback-history identity; nil for a song or radio.
    private var speedBook: String? {
        guard let source = track?.source, !source.isRadio else { return nil }
        return source.context.id
    }
    /// Whether the track playing is a novel audiobook's chapter (a Legado book source's).
    var isAudiobook: Bool { track?.source.map { NovelListening.isAudiobook($0.context) } ?? false }
    /// Whether the track playing offers a speed: everything a source sent here — an audiobook's chapter,
    /// a radio or podcast episode, a TVBox listening source's — and never a song, whose source is nil.
    /// #2540's speed covered only novel audiobooks, so a TVBox audiobook source, the report's own path,
    /// never showed the menu and always played at 1× (#4986, #4873).
    /// Nor a live radio station (#9083): there is nothing ahead to play faster.
    var offersSpeed: Bool { track?.source.map { !$0.isRadio } ?? false }
    /// Whether the track playing is a podcast episode (#7406): the transport skips back 15 and ahead 30 seconds instead of
    /// going to the previous or next track.
    var isPodcast: Bool { track?.source?.podcastKey != nil }
    /// Whether the transport skips back 15 and ahead 30 seconds within the track instead of going to the previous
    /// or next one: a podcast episode (#7406), and a listening chapter — a novel audiobook's or a TVBox listening
    /// source's (#11834), which can run an hour or two, so a missed passage is a small step back, not a chapter.
    /// The same tracks that offer a speed; songs keep Previous and Next, and live radio has nowhere to skip to.
    /// Chapter jumping stays in Up Next.
    var skipsWithinTrack: Bool { offersSpeed }
    /// Repeat is for songs: an audiobook's chapters always go on to the next and stop at the book's end, whatever the
    /// songs repeat (#3907). A chapter played again, or the book from its first chapter, lost the listener's place.
    var offersRepeat: Bool { !isAudiobook }
    /// The repeat that applies to what plays now: what happens when a song ends.
    var activeRepeat: MusicRepeatMode { offersRepeat ? repeatMode : .off }
    /// Where Next and Previous go past the ends of the list: round to the other end when the list repeats, with Repeat
    /// One on too (#7890).
    var queueRepeat: MusicRepeatMode { offersRepeat ? playModes.queueRepeat : .off }
    /// The repeat button: the list starts over after its last song (#7890).
    var activeListRepeat: Bool { offersRepeat && playModes.listRepeats }
    /// The play order button (#7890): in order, shuffled, or the same song again.
    var playOrder: MusicPlayOrder {
        if offersRepeat && playModes.repeatsOne { return .repeatOne }
        return shuffled ? .shuffle : .inOrder
    }
    /// Whether a tap on the play order button changes anything: something to shuffle, or a song that can repeat.
    var changesPlayOrder: Bool { (queue?.tracks.count ?? 0) > 1 || offersRepeat }
    /// The speed the track playing goes at: the chosen speed for a listening chapter, 1x for a song.
    var playbackRate: Double { offersSpeed ? audiobookSpeed : 1 }

    /// The speed listening chapters play at. `play()` takes `defaultRate`, so a new chapter picks it up;
    /// a chapter already playing switches at once. Songs are never affected: the picker only shows
    /// where a speed is offered, and a new track resets the rate in `loadCurrent`.
    func setAudiobookSpeed(_ speed: Double) {
        // The sheet can still be closing when the queue advances to a song. Ignore any late adjustment.
        guard offersSpeed else { return }
        let rate = MusicListeningSpeed.normalized(speed)
        guard audiobookSpeed != rate else { return }
        audiobookSpeed = rate
        // The book's own speed, and the last chosen one a book without its own starts from (#10682).
        if let speedBook { MusicListeningSpeed.save(rate, book: speedBook) } else { MusicListeningSpeed.save(rate) }
        player.defaultRate = Float(rate)
        if player.rate != 0 { player.rate = Float(rate) }
    }
    var preferences = MusicPreferences.load() {
        didSet { if preferences != oldValue { preferences.save(); dropPrepared(); dropIncoming() } }
    }
    /// The quality for a song started now (#8155): the Wi‑Fi or cellular override for the network the app is on, else
    /// the default. A song already playing keeps its quality until the listener changes it or starts another song.
    private var onlinePreference: MusicQualityPreference { preferences.quality(for: MusicNetworkPath.shared.kind ?? .other) }
    @ObservationIgnored private var networkObserver: NSObjectProtocol?

    /// A path change can invalidate both a lookup in flight and the next player already buffering.
    private func discardStaleQuality() {
        if let quality = nextPreparation.quality, quality != onlinePreference { dropPrepared() }
        if let quality = incoming?.quality, quality != onlinePreference { dropIncoming() }
    }
    let library: MusicLibrary

    /// Made again when the system's media services restart (`replacePlayer`).
    private(set) var player = AVPlayer()
    /// When the player was last made again, so a player failing the same way at once is not made again forever.
    @ObservationIgnored private var playerReplacedAt: Date?
    @ObservationIgnored private var endWatch: Task<Void, Never>?
    /// The item playing is a FLAC stream opened without exact timing, whose clock a seek can send past the end.
    @ObservationIgnored private var clockMayPassEnd = false
    /// Seconds such a stream's clock runs ahead of the sound heard (negative: behind it) since a seek landed elsewhere
    /// than asked, found from the sound itself (`FlacLanding`, #6416, #6329): lyrics follow the sound with it. 0 when it
    /// plays from its start, or until the sound after a seek has been placed.
    private(set) var soundLag: Double = 0 {
        didSet { if soundLag != oldValue { refreshLyricBoundaries() } }
    }
    /// Where such a stream is read from (the item's address and headers), to place the sound after a seek.
    @ObservationIgnored private var landingStream: (url: URL, headers: [String: String])?
    @ObservationIgnored private var landingTask: Task<Void, Never>?
    private let grace = BackgroundGrace(name: "Next song")
    /// Background time while Similar Songs finds its next songs (#9162). The queue can end before a batch comes, and
    /// nothing plays then, so the app would be suspended with the asks still out and the radio would stop for good.
    private let radioGrace = BackgroundGrace(name: "Similar songs")
    private(set) var generation = UUID()
    private var task: Task<Void, Never>?
    private var startWatch: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var lyricsScriptTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var cache = MusicStreamCache()
    private var recovery = MusicRecovery()
    private var interruption = MusicInterruption()
    private var interruptionObserver: NSObjectProtocol?
    private var itemObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var timeObserver: Any?
    private var consecutiveFailures = 0
    /// The song that waited for channels' request budgets, and how often (#1309).
    private var budgetWaits: (track: String, count: Int)?
    /// When the song was asked for, and when its current stream was set, for the time-to-sound log.
    private var requestedAt = Date()
    private var streamSetAt: Date?
    private var recordedPlay = false
    /// A song of the listener's own server counted as played there, once it is half over (#4817).
    private var scrobbled = false
    /// The song counted for the music charts (MusicListenReporter), once per play.
    private var listenCounted = false
    /// The song playing was handed to the song cache once (#7151).
    private var cacheAsked = false
    private var lyricsFor: String?
    @ObservationIgnored private var lyricsAwaitingDuration: Int?
    private var lastSavedPosition: Double = -10
    /// One successor lookup, kept when Next arrives while it is still running (#7112).
    @ObservationIgnored private let nextPreparation = MusicNextPreparation()
    private var prepared: MusicPreparedSelection? { nextPreparation.prepared }
    /// The beginning of the next song's stream, fetched once its channel is found, which the song starts from: connecting
    /// to the stream and its first seconds kept the queue silent for seconds between songs, as the search did before
    /// #834 (`StreamPrecache`, as the video player fetches the next episode's).
    @ObservationIgnored private let precache = StreamPrecache()
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    /// How much of the next song is fetched ahead: a minute and more of a lossless song, most of a 320 kbps one.
    static let precacheMegabytes = 8
    /// AVPlayer gets this long from a stream being set to sound playing before the stream counts as failed.
    static let startWindow: Duration = .seconds(10)
    /// How long Similar Songs waits before asking again after a batch came back empty with nothing playing (#9162):
    /// long enough for an ask cut off by the app being suspended to be worth making again, short enough that the queue
    /// starts within a song's pause once the answer comes.
    static let radioRetryDelay: Double = 5

    // MARK: TVBox episodes (#289)

    /// Turns a TVBox episode into its stream through its source; set by the store, which has the subscriptions.
    @ObservationIgnored var resolveSource: ((MusicSourceEpisode) async throws -> Channel)?
    /// Opens a TVBox episode in the video player at a second: its stream has a picture (`true`), or this player
    /// can't play it and the video player, with more ways to play, might. The last is whether Now Playing was open.
    @ObservationIgnored var handOffSource: ((Channel, Double, Bool, Bool) -> Void)?
    /// An audiobook's chapter that didn't play, at a second: true when the store asks its source for the chapters again
    /// and plays on from them (#1840).
    @ObservationIgnored var renewAudiobook: ((MusicSourceEpisode, Double) -> Bool)?
    /// Told of a song made fuller while it played (#3865): the cover and other catalogs' IDs it lacked. The store keeps
    /// them for a liked song.
    @ObservationIgnored var trackWidened: ((MusicTrack) -> Void)?
    /// Songs without a cover already looked up in the other catalogs, so a replay doesn't search again.
    @ObservationIgnored private var coverLookups: Set<String> = []
    @ObservationIgnored private var musicSourceLookups: Set<String> = []
    /// Saves where a TVBox episode is under its book, as the video player saves a series.
    @ObservationIgnored var recordSource: ((MusicSourceEpisode, Double, Double) -> Void)?
    /// The stream of the TVBox episode playing.
    private(set) var sourceStream: Channel?
    /// The first episode's stream, which the page that started the queue already resolved.
    private var givenStream: (track: String, channel: Channel)?
    /// The next chapter's stream, resolved and warmed while this one plays (#10263), and when it was found:
    /// a source's signed addresses expire, so it is used only while fresh.
    @ObservationIgnored private var preparedSource: (track: String, channel: Channel, at: Date)?
    @ObservationIgnored private var sourcePreparationFailed: (track: String, at: Date)?
    @ObservationIgnored private var sourcePreparation: Task<Void, Never>?
    private var pictureObservation: NSKeyValueObservation?
    /// After the Sleep Timer or a music video, the song loads only when Play is pressed.
    private(set) var cued = false
    @ObservationIgnored private var beforeMusicVideo: (video: Channel, point: MusicResumePoint, duration: Double?, radioSeed: MusicTrack?)?

    // MARK: Sound (Docs/music-audio-effects.md)

    @ObservationIgnored private let sound = MusicSoundController.shared
    /// The song fading out under the one playing, on its own player, and its tap (crossfade, #4480).
    @ObservationIgnored private var tail: AVPlayer?
    @ObservationIgnored private var tailTap: MusicAudioTap?
    @ObservationIgnored private var tailEnd: Task<Void, Never>?
    /// The next song, set on its own player before the fade so it sounds at once.
    @ObservationIgnored private var incoming: MusicCrossfadeHandoff?
    /// The song is being found again at another quality (#4882); it plays on meanwhile.
    private(set) var changingQuality = false
    @ObservationIgnored private var qualityTask: Task<Void, Never>?

    // MARK: Intro and outro (#1486)

    /// Where intro and outro times are kept: the profile's, set by the store.
    @ObservationIgnored var skipDefaults: @MainActor () -> UserDefaults = { .standard }
    /// The intro and outro of the book playing (an audiobook's, or a TVBox listening source's, which the video player
    /// shares for the same title); none for a song.
    private(set) var skipSettings = EpisodeSkipSettings()
    private var skipPass = EpisodeSkipPass()
    private var editingSkip = false
    private var resumeAfterEditing = false
    private let sleepFade = PlaybackSleepFade()
    private var downloadRemovedObserver: NSObjectProtocol?
    private var sleepFadeRevision: UUID?
    private var sleepChangedObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    #if os(tvOS)
    /// Whether the music holds off the TV's screen saver (`holdScreenSaver`), and whether the app is in the background.
    @ObservationIgnored private var holdsScreenSaver = false
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var appStateObservers: [NSObjectProtocol] = []
    #endif

    init(library: MusicLibrary = .shared) {
        self.library = library
        networkObserver = NotificationCenter.default.addObserver(forName: MusicNetworkPath.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.discardStaleQuality() }
        }
        configurePlayer()
        // A cached song removed while it plays from its saved file stops (#9913): the file is gone, and
        // AVPlayer would otherwise play on from it. A song streaming from a channel is untouched.
        downloadRemovedObserver = NotificationCenter.default.addObserver(
            forName: MusicDownloadLibrary.removedNotification, object: nil, queue: .main) { [weak self] note in
            let ids = note.userInfo?[MusicDownloadLibrary.removedIDsKey] as? [String] ?? []
            MainActor.assumeIsolated { self?.cachedSongsRemoved(ids) }
        }
        sound.mixingChanged = { [weak self] in
            // Only the music's own session: a video, or nothing, playing keeps the one it has.
            if let self, self.isPlaying { self.activateAudioSession() }
        }
        #if DEBUG
        SleepTimer.shared.qaStart()
        #endif
        sleepObserver = NotificationCenter.default.addObserver(forName: SleepTimer.fired, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepTimerFired() }
        }
        sleepChangedObserver = NotificationCenter.default.addObserver(forName: SleepTimer.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sleepFadeRevision != SleepTimer.shared.revision else { return }
                self.cancelSleepFade()
            }
        }
        #if os(tvOS)
        for (name, background) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            appStateObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.inBackground = background; self?.holdScreenSaver() }
            })
        }
        #endif
        #if !os(macOS)
        // An alarm, a call or Siri pauses the player; it plays again when the system says it may (#803).
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated { self?.interrupted(began: began, mayResume: options.contains(.shouldResume)) }
        }
        #endif
    }

    /// The player's settings and observers, again for each new player.
    private func configurePlayer() {
        player.volume = Float(volume)
        player.defaultRate = offersSpeed ? Float(audiobookSpeed) : 1
        // AirPlay gets the sound this player makes, not the stream's address. Allowed to, AVPlayer hands the address
        // to a receiver that can play video, and an Android TV box's AirPlay app then plays the FLAC itself: with
        // static on some songs, or not at all (-11870, "external playback not supported for asset") (#376).
        player.allowsExternalPlayback = false
        #if DEBUG
        // `-qaMute 1`: QA runs on a shared Mac play silently, as the video player does.
        if UserDefaults.standard.bool(forKey: "qaMute") { player.isMuted = true }
        #endif
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self, weak player] in
                // A status from a player made obsolete by `replacePlayer` says nothing about the new one.
                guard let self, let player, player === self.player else { return }
                self.statusChanged(status)
            }
        }
        refreshLyricBoundaries()
    }

    var busy: Bool { phase == .resolving || phase == .loading }
    /// A stream is set: a music channel's, or a TVBox episode's.
    var hasStream: Bool { selection != nil || sourceStream != nil }
    /// Sound is coming out: also while a manually chosen channel resolves, or after it failed, when the
    /// previous stream keeps playing under a phase that is not `.playing`.
    var isPlaying: Bool { phase == .playing || player.rate > 0 && (phase == .loading || phase == .resolving || failure != nil) }
    var failure: String? { if case .failed(let message) = phase { message } else { nil } }
    /// Seconds the lyrics run ahead of the audio for this song, set by the viewer: positive shows
    /// lines earlier. Covers lyrics timed a little off and slow outputs such as Bluetooth.
    private(set) var lyricsOffset: Double = 0 {
        didSet { refreshLyricBoundaries() }
    }
    private var lyricBoundaryRevision = 0
    @ObservationIgnored private var lyricBoundaryObserver: Any?
    @ObservationIgnored private var lyricBoundaryPlayer: AVPlayer?
    var currentLyric: Int? {
        // The usual progress observation handles seeks; exact line boundaries wake the lyric views
        // between its quarter-second ticks, without redrawing every lyric row at display frequency.
        _ = position
        _ = lyricBoundaryRevision
        return lyrics?.index(at: lyricsTime)
    }
    /// Every voice singing at this instant, refreshed at exact starts/ends as well as after seeks.
    var currentLyricIndices: Set<Int> {
        _ = position
        _ = lyricBoundaryRevision
        guard let lyrics else { return [] }
        let time = lyricsTime, singing = lyrics.activeIndices(at: time)
        // Between two lines the one sung last stays lit until the next starts, as an LRC line does, so the lyrics
        // don't all fade in a gap.
        if singing.isEmpty, lyrics.synced, let last = lyrics.index(at: time) { return [last] }
        return singing
    }

    /// Read by the active lyric's display frames, independently of the quarter-second progress observer.
    var lyricsTime: Double { (seekingTo ?? (player.currentItem == nil ? position : currentSeconds)) + lyricsOffset - soundLag }
    /// The lyrics the listener picked for this song instead of the ones found by themselves (#3995).
    private(set) var lyricsChoice: MusicLyricsCandidate?
    @ObservationIgnored private let lyricsPreferences = MusicLyricsPreferences()
    @ObservationIgnored private var lyricsChoiceRevision = 0
    var usesImportedLyrics: Bool {
        track.map { lyricsPreferences.hasImportedLyrics(for: $0.id) } ?? false
    }

    /// Loads the song's lyrics again after a choice or import fell through, without forgetting a listener's choice.
    private func reloadAutomaticLyrics() {
        guard let track else { return }
        // A saved choice may have failed, leaving an automatic request in flight. Invalidate it too;
        // the fresh load still tries the listener's choice first and keeps current lyrics on screen.
        lyricsChoiceRevision += 1
        lyricsTask?.cancel()
        lyricsScriptTask?.cancel()
        lyricsFor = nil
        if let selection { loadLyrics(for: selection) }
        else if sourceStream != nil, let duration { loadSourceLyrics(for: track, duration: duration) }
    }

    private func refreshLyricBoundaries() {
        if let lyricBoundaryObserver { lyricBoundaryPlayer?.removeTimeObserver(lyricBoundaryObserver) }
        lyricBoundaryObserver = nil; lyricBoundaryPlayer = nil
        guard let lyrics, lyrics.synced else { return }
        let seconds = Set(lyrics.lines.flatMap { [$0.time, $0.endTime].compactMap { $0 } }
            .map { $0 - lyricsOffset + soundLag }.filter { $0.isFinite && $0 > 0 }).sorted()
        guard !seconds.isEmpty else { return }
        lyricBoundaryPlayer = player
        lyricBoundaryObserver = player.addBoundaryTimeObserver(forTimes: seconds.map {
            NSValue(time: CMTime(seconds: $0, preferredTimescale: 60000))
        }, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.lyricBoundaryRevision &+= 1 }
        }
    }

    func adjustLyrics(by seconds: Double) {
        setLyricsOffset(lyricsOffset + seconds)
    }

    func resetLyricsOffset() { setLyricsOffset(0) }

    /// Plays from a lyric line, where it is heard with the offset.
    func seek(toLyric line: MusicLyricLine) { seek(to: max(0, line.time - lyricsOffset)) }

    private func setLyricsOffset(_ value: Double) {
        guard let id = track?.id else { lyricsOffset = MusicLyricsPreferences.clamped(value); return }
        lyricsOffset = lyricsPreferences.setOffset(value, for: id)
    }

    /// Shows `candidate`'s lyrics for this song from now on (#3995). False, and nothing changes, when that entry has no
    /// lyrics or its catalog doesn't answer.
    func useLyrics(_ candidate: MusicLyricsCandidate) async -> Bool {
        guard !Task.isCancelled, let songID = track?.id else { return false }
        lyricsChoiceRevision += 1
        let revision = lyricsChoiceRevision
        guard let found = await MusicLyricsSearch().lyrics(for: candidate) else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        guard !Task.isCancelled, lyricsChoiceRevision == revision, track?.id == songID else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        let shown = await inAppScript(found, songID: songID)
        guard !Task.isCancelled, lyricsChoiceRevision == revision, track?.id == songID else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        lyricsPreferences.setChoice(candidate, for: songID)
        lyricsChoice = candidate
        lyricsTask?.cancel()
        lyricsScriptTask?.cancel()
        lyricsFor = songID
        applyLyrics(shown, songID: songID)
        return true
    }

    /// Back to the lyrics found by themselves.
    func useFoundLyrics() {
        guard let track else { return }
        lyricsChoiceRevision += 1
        lyricsScriptTask?.cancel()
        lyricsPreferences.setChoice(nil, for: track.id)
        lyricsChoice = nil
        lyricsFor = nil
        if let selection { loadLyrics(for: selection) }
        else if sourceStream != nil, let duration { loadSourceLyrics(for: track, duration: duration) }
    }

    /// The picked lyrics, when the listener picked some for this song and they still load.
    private func chosenLyrics(for songID: String) async -> MusicLyrics? {
        if let imported = lyricsPreferences.importedLyrics(for: songID) { return imported }
        guard let choice = lyricsPreferences.choice(for: songID) else { return nil }
        return await MusicLyricsSearch().lyrics(for: choice)
    }

    func importLyrics(_ text: String, name: String, for songID: String) async -> Bool {
        await importLyrics(Data(text.utf8), name: name, for: songID)
    }

    /// Associates an imported file with the song that was playing when the file picker opened.
    func importLyrics(_ data: Data, name: String, for songID: String) async -> Bool {
        guard !Task.isCancelled, track?.id == songID else { return false }
        lyricsChoiceRevision += 1
        let revision = lyricsChoiceRevision
        guard var found = await Task.detached(priority: .userInitiated, operation: { () -> MusicLyrics? in
            if (name as NSString).pathExtension.lowercased() == "lrc" {
                return MusicLyrics.parseImportedLRC(data)
            }
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            return MusicLyrics.parseTTML(text, platform: .ext)
        }).value else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        guard !Task.isCancelled, lyricsChoiceRevision == revision, track?.id == songID else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        found.sourceName = name
        let shown = await inAppScript(found, songID: songID)
        guard !Task.isCancelled, lyricsChoiceRevision == revision, track?.id == songID else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        guard lyricsPreferences.setImportedLyrics(found, for: songID) else {
            if lyricsChoiceRevision == revision, track?.id == songID { reloadAutomaticLyrics() }
            return false
        }
        lyricsChoice = nil
        lyricsTask?.cancel()
        lyricsScriptTask?.cancel()
        lyricsFor = songID
        applyLyrics(shown, songID: songID)
        return true
    }

    /// The channels the viewer can switch to: those that played or were not tried.
    var alternatives: [MusicCandidate] {
        let playable = attempts.compactMap { attempt -> MusicCandidate? in
            if case .playable = attempt.outcome, attempt.candidate != selection?.candidate { return attempt.candidate }
            return nil
        }
        let skipped = attempts.compactMap { attempt -> MusicCandidate? in
            if case .skipped = attempt.outcome { return attempt.candidate }
            return nil
        }
        return playable + (selection?.untried ?? []).filter { !playable.contains($0) } + skipped.filter { !playable.contains($0) }
    }

    // MARK: - Viewer actions

    /// Plays one song on its own.
    func play(_ track: MusicTrack) { play(MusicQueue(tracks: [track])) }

    /// Plays a queue from its current song, at `position` when continuing; shuffled when shuffle is on for songs,
    /// unless `keepingOrder` (a saved queue played again as it was).
    func play(_ queue: MusicQueue, at position: Double? = nil, stream: Channel? = nil, keepingOrder: Bool = false) {
        guard let current = queue.current else { return }
        beforeMusicVideo = nil
        // Something else chosen: Similar Songs stops filling (#7286).
        endRadio()
        givenStream = stream.map { (current.id, $0) }
        if shuffleMode, !keepingOrder, current.source == nil, queue.tracks.count > 1 {
            // The chosen song first, then every other song of the list in random order, those before it too: a song
            // picked from the middle of an album doesn't leave the ones above it out. Shuffle off puts the list back (#5180).
            unshuffled = queue.tracks
            var others = queue.tracks
            others.remove(at: queue.index)
            self.queue = MusicQueue(tracks: [current] + others.shuffled(), start: 0, source: queue.source, collection: queue.collection, playlistID: queue.playlistID)
            shuffled = true
        } else {
            self.queue = queue
            shuffled = false; unshuffled = nil
        }
        consecutiveFailures = 0
        loadCurrent(at: position)
        #if os(tvOS)
        presentsPlayer = true
        #if DEBUG
        // `-qaMusicStayOnPage 1` keeps the list in view, for screenshots of the Now Playing card.
        if UserDefaults.standard.bool(forKey: "qaMusicStayOnPage") { presentsPlayer = false }
        #endif
        #elseif DEBUG
        // `-qaMusicPresent 1` opens Now Playing as the song starts, for screenshots of the player styles.
        if UserDefaults.standard.bool(forKey: "qaMusicPresent") { presentsPlayer = true }
        // `-qaNowPlayingCycles <n>` then closes and opens it again n times (6 s open, 7 s closed) and leaves it closed, to see
        // that a style lets its memory go when the player closes. Once per launch.
        // `-qaMusicPauseAfter <s>` pauses the song that many seconds after it is set, with Now Playing open (#6432). Once.
        let pauseAfter = UserDefaults.standard.double(forKey: "qaMusicPauseAfter")
        if pauseAfter > 0, !Self.qaPaused {
            Self.qaPaused = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(pauseAfter))
                print("[qa] pause")
                pause()
            }
        }
        let cycles = UserDefaults.standard.integer(forKey: "qaNowPlayingCycles")
        if cycles > 0, !Self.qaCycled {
            Self.qaCycled = true
            Task { @MainActor in
                for round in 1...cycles {
                    try? await Task.sleep(for: .seconds(6))
                    presentsPlayer = false
                    try? await Task.sleep(for: .seconds(4))
                    print("[perf] closed \(round)")
                    // Time to read the memory while it's closed.
                    try? await Task.sleep(for: .seconds(3))
                    if round < cycles { presentsPlayer = true }
                }
            }
        }
        #endif
    }

    /// Continues where listening stopped, even after the app was closed.
    func resume() {
        guard let point = library.resumePoint else { return }
        resume(point)
    }

    /// Continues at a given point: the Music page's two cards each resume their own kind (#10353).
    func resume(_ point: MusicResumePoint) {
        play(point.queue, at: point.position, keepingOrder: true)
        // `play` clears the shuffle flag, so put back what the point saved (#1728):
        // without this the queue stays shuffled but the App and CarPlay show it off.
        shuffled = point.shuffled; unshuffled = point.unshuffled
    }

    /// The next song, or the first again when the whole queue repeats.
    func next() { advance(resettingFailures: true) }

    private func advance(resettingFailures: Bool) {
        guard var queue, let next = queue.nextIndex(repeat: queueRepeat), queue.jump(to: next) != nil else { return }
        self.queue = queue
        if resettingFailures { consecutiveFailures = 0 }
        loadCurrent(at: nil, consumingPreparation: true)
    }

    var canAdvance: Bool { queue?.nextIndex(repeat: queueRepeat) != nil }

    /// The play order button (#7890): In Order, Shuffle, Repeat One, and back to In Order.
    func cyclePlayOrder() {
        setPlayOrder(playOrder.next(canShuffle: (queue?.tracks.count ?? 0) > 1, canRepeatOne: offersRepeat))
    }

    /// Repeat One plays the list in its order: Shuffle and Repeat One are one button's two settings, not both at once.
    func setPlayOrder(_ order: MusicPlayOrder) {
        var modes = playModes
        modes.repeatsOne = order == .repeatOne
        if modes != playModes { applyPlayModes(modes) }
        if shuffled != (order == .shuffle) { toggleShuffle() }
    }

    /// The repeat button (#7890): whether the list starts over after its last song.
    func toggleListRepeat() {
        var modes = playModes
        modes.listRepeats.toggle()
        applyPlayModes(modes)
    }

    /// For the Lock Screen and the car, which ask for Off, All or One.
    func setRepeat(_ mode: MusicRepeatMode) {
        var modes = playModes
        modes.set(mode)
        applyPlayModes(modes)
        if mode == .one, shuffled { toggleShuffle() }
    }

    private func applyPlayModes(_ modes: MusicPlayModes) {
        playModes = modes
        modes.save()
        dropPrepared(); dropIncoming()
    }

    /// For the Lock Screen and the car, which say which they want rather than toggling.
    func setShuffle(_ on: Bool) { setPlayOrder(on ? .shuffle : playOrder == .repeatOne ? .repeatOne : .inOrder) }

    /// Shuffles the songs after this one, or puts them back in their order.
    func toggleShuffle() {
        guard let queue, let current = queue.current else { return }
        if shuffled, let original = unshuffled {
            self.queue = MusicQueue(tracks: original, start: original.firstIndex(of: current) ?? 0, source: queue.source, collection: queue.collection, playlistID: queue.playlistID)
            unshuffled = nil
        } else {
            unshuffled = queue.tracks
            let upcoming = queue.tracks[(queue.index + 1)...].shuffled()
            self.queue = MusicQueue(tracks: Array(queue.tracks[...queue.index]) + upcoming, start: queue.index, source: queue.source, collection: queue.collection, playlistID: queue.playlistID)
        }
        shuffled.toggle()
        // Turned on or off while songs play, it's how the next list starts too (#5180).
        if current.source == nil { shuffleMode = shuffled }
        dropPrepared(); dropIncoming()
        saveResumePoint(force: true)
    }

    /// Plays `tracks` after this song; with nothing playing, plays them now.
    func playNext(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        guard var queue else { play(MusicQueue(tracks: tracks)); return }
        queue.insertNext(tracks)
        dropPrepared(); dropIncoming()
        self.queue = queue
        // The order shuffle returns to gets them after this song too, not at its end: turning shuffle
        // off must not send Play Next to the back of the queue.
        if var original = unshuffled {
            let at = queue.current.flatMap { original.firstIndex(of: $0) }.map { $0 + 1 } ?? original.count
            original.insert(contentsOf: tracks, at: at)
            unshuffled = original
        }
        saveResumePoint(force: true)
    }

    /// Plays `tracks` after everything already queued; with nothing playing, plays them now.
    func addToUpNext(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        guard var queue else { play(MusicQueue(tracks: tracks)); return }
        // The list that plays, or the one just added, again: nothing to add (#1896). Say so, so the
        // button doesn't look dead (#2136).
        if MusicQueue.ends(unshuffled ?? queue.tracks, with: tracks) {
            flash(L10n.text("Already in Up Next"))
            return
        }
        queue.append(tracks)
        dropPrepared(); dropIncoming()
        self.queue = queue
        unshuffled?.append(contentsOf: tracks)
        saveResumePoint(force: true)
        flash(tracks.count == 1 ? L10n.text("Added 1 song to Up Next") : L10n.text("Added %lld songs to Up Next", tracks.count))
    }

    // MARK: - Similar Songs (#7286)

    /// Starts a queue from `seed` that keeps filling with songs like it (`MusicRadio`). The seed playing now plays on,
    /// with the radio's songs after it instead of what was queued; any other song starts from the top.
    func startRadio(from seed: MusicTrack) {
        let source = L10n.text("Similar Songs")
        if let current = track, current.id == seed.id, phase != .idle {
            dropPrepared(); dropIncoming()
            queue = MusicQueue(tracks: [current], source: source)
            shuffled = false; unshuffled = nil
            endRadio()
            saveResumePoint(force: true)
        } else {
            play(MusicQueue(tracks: [seed], source: source))
        }
        radio = MusicRadioRun(seed: seed)
        flash(L10n.text("Finding similar songs…"))
        refillRadioIfDue()
    }

    private func endRadio() {
        radioTask?.cancel(); radioTask = nil
        radioGrace.release()
        radio = nil
    }

    /// Finds the radio's next songs once few are left after the one playing.
    private func refillRadioIfDue() {
        guard let run = radio, radioTask == nil, let queue, queue.tracks.count - queue.index - 1 < MusicRadio.lowWater else { return }
        let seeds = [queue.current, run.seed].compactMap { $0 }
        let since = Date().addingTimeInterval(-MusicRadio.recentWindow)
        let avoiding = queue.tracks + library.history.filter { $0.playedAt > since }.compactMap(\.track)
        let radio = MusicRadio(similar: CloudMusicSimilar(), catalogs: MusicRadio.defaultCatalogs())
        // The asks go out while the last songs play, and nothing plays once they end (#9162): hold background time so
        // the batch still lands, as finding the next song does (`Phase`).
        radioGrace.hold()
        radioTask = Task { [weak self] in
            let found = await radio.more(seeds: seeds, avoiding: avoiding)
            // Only this run's hold: a cancelled run's task must not release the hold a radio started since took
            // (`endRadio` released its own).
            guard let self, !Task.isCancelled, self.radio?.id == run.id else { return }
            self.radioTask = nil
            self.radioGrace.release()
            self.radioFound(found)
        }
    }

    private func radioFound(_ found: [MusicTrack]) {
        guard var run = radio, var queue else { return }
        Diagnostics.shared.record(.info, "music", "similar songs: \(found.count) more")
        guard !found.isEmpty else {
            // An empty batch while the queue waits may be the app suspended mid-ask, not a catalog with nothing left
            // (#9162): ask again after a pause, and end the radio as before once the asks run out.
            if run.waiting, run.wait.next() {
                Diagnostics.shared.record(.info, "music", "similar songs: no answer yet, asking again \(run.wait.asked)")
                radio = run
                flash(L10n.text("Finding similar songs…"))
                radioGrace.hold()
                radioTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.radioRetryDelay))
                    guard let self, !Task.isCancelled, self.radio?.id == run.id else { return }
                    self.radioTask = nil
                    self.radioGrace.release()
                    self.refillRadioIfDue()
                }
                return
            }
            // Nothing new like these songs: the queue plays out and ends as any other.
            endRadio()
            flash(L10n.text("No more similar songs were found."))
            return
        }
        let resumes = run.waiting
        run.waiting = false
        run.wait = MusicRadioWait()
        radio = run
        queue.append(found)
        self.queue = queue
        unshuffled?.append(contentsOf: found)
        saveResumePoint(force: true)
        if resumes, phase == .paused, queue.hasNext { next() }
    }

    /// Plays `track` now, the rest of the queue still after it: an instrumental version found for a song (#7432).
    func playNow(_ track: MusicTrack) {
        guard queue?.current != nil else { play(MusicQueue(tracks: [track])); return }
        playNext([track])
        next()
    }

    /// A notice that only confirms a tap: shown for a few seconds, not until the next song (#2136).
    private func flash(_ text: String) {
        notice = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if let self, self.notice == text { self.notice = nil }
        }
    }

    /// Whether `tracks` are already the tail of the queue, so adding them again would change nothing (#1896, #2136).
    func isUpNextTail(_ tracks: [MusicTrack]) -> Bool {
        guard !tracks.isEmpty, let queue else { return false }
        return MusicQueue.ends(unshuffled ?? queue.tracks, with: tracks)
    }

    /// Back to the start of the song once a few seconds played, otherwise to the song before; a book's chapter goes to
    /// the chapter before (`MusicQueue.restartsOnPrevious`). With Previous Always Goes to Previous Song on
    /// (#4895), it goes to the song before however far in this one is; on the first song it still restarts.
    func previous() {
        let always = UserDefaults.standard.bool(forKey: MusicQueue.previousAlwaysTrackKey)
        if queue?.restartsOnPrevious(at: currentSeconds, repeat: queueRepeat, alwaysPrevious: always) != false { seek(to: 0); return }
        guard var queue, let back = queue.previousIndex(repeat: queueRepeat), queue.jump(to: back) != nil else { return }
        self.queue = queue
        consecutiveFailures = 0
        loadCurrent(at: nil)
    }

    func jump(to index: Int) {
        guard var queue, queue.jump(to: index) != nil else { return }
        self.queue = queue
        consecutiveFailures = 0
        loadCurrent(at: nil)
    }

    /// Takes a song that still plays later out of the queue (#3329), as Up Next's long-press menu offers. The
    /// order to shuffle back to (`unshuffled`) loses the same song, so it doesn't return when shuffle goes off.
    @discardableResult
    func removeFromUpNext(at position: Int) -> Bool {
        guard var next = queue, next.tracks.indices.contains(position) else { return false }
        let track = next.tracks[position]
        guard next.removeUpcoming(at: position) else { return false }
        // One copy: a song queued twice keeps its other place.
        if let copy = unshuffled?.firstIndex(where: { $0.id == track.id }) { unshuffled?.remove(at: copy) }
        dropPrepared(); dropIncoming()
        queue = next
        saveResumePoint(force: true)
        return true
    }

    /// Plays a channel the viewer picked, at the same second when it is the same recording.
    func choose(_ candidate: MusicCandidate) {
        guard let track else { return }
        let previous = selection?.probe, at = currentSeconds
        let run = UUID(); generation = run
        task?.cancel(); startWatch?.cancel()
        // The listener's channel choice supersedes a quality switch still resolving.
        qualityTask?.cancel(); changingQuality = false
        phase = .resolving
        #if DEBUG
        // A `-qaMusicSources` demo song's made-up sources answer on this device (App/MusicQADemo.swift).
        if let demo = MusicQADemo.choose(candidate, track: track) {
            task = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard self.generation == run else { return }
                switch demo {
                case .success(var chosen):
                    chosen.untried = self.alternatives.filter { $0 != candidate }
                    self.record(chosen.attempts)
                    self.start(chosen, at: at, run: run)
                case .failure(let failure):
                    self.record([MusicAttempt(candidate: candidate, outcome: .failed(failure), seconds: 0)])
                    self.fail(failure)
                }
            }
            return
        }
        #endif
        let resolver = MusicResolver(preferences: preferences), preference = onlinePreference, cache = cache
        task = Task {
            do {
                var chosen = try await resolver.refresh(candidate, track: track, preference: preference, cache: cache)
                guard self.generation == run else { return }
                chosen.untried = self.alternatives.filter { $0 != candidate }
                self.record(chosen.attempts)
                MusicDownloadLibrary.shared.remember(candidate, for: track)
                MusicSongCache.shared.replace(track, with: candidate)
                self.start(chosen, at: previous.flatMap { MusicRecovery.canResume(from: $0, to: chosen.probe) ? at : nil }, run: run)
            } catch {
                guard self.generation == run else { return }
                let failure = MusicProviderError(error)
                self.record([MusicAttempt(candidate: candidate, outcome: .failed(failure), seconds: 0)])
                self.fail(failure)
            }
        }
    }

    func retry() {
        consecutiveFailures = 0
        loadCurrent(at: currentSeconds > 1 ? currentSeconds : nil)
    }

    func toggle() {
        cancelSleepFade()
        switch phase {
        case .playing, .loading: pause()
        case .paused:
            if cued {
                // After a music video this is still the same listen: what was counted before it isn't counted again.
                let counted = (scrobbled, listenCounted)
                loadCurrent(at: position > 0 ? position : nil, consumingPreparation: true)
                (scrobbled, listenCounted) = counted
                return
            }
            activateAudioSession(); player.play(); phase = .loading
        case .failed: if player.rate > 0 { pause() } else { retry() }
        case .resolving: if player.rate > 0 { pause() }
        case .idle: break
        }
    }

    func pause() {
        cancelSleepFade()
        guard phase == .playing || phase == .loading || player.rate > 0 && (phase == .resolving || failure != nil) else { return }
        // Pausing while a chosen channel resolves cancels that choice: its late answer must not restart
        // the song the listener just paused.
        if phase == .resolving { generation = UUID(); task?.cancel() }
        interruption.viewerPaused()
        endTail(quick: true)
        player.pause(); phase = .paused
        saveResumePoint(force: true)
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, (duration ?? seconds) - 0.5))
        position = target
        if cued { saveResumePoint(force: true); return }
        seekingTo = target
        saveResumePoint(force: true)
        endTail(quick: true)
        learnLanding(at: target, tap: sound.tap(for: player.currentItem))
        let run = generation
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                // A later seek owns the position until it lands.
                guard let self, self.generation == run, self.seekingTo == target else { return }
                self.seekingTo = nil
            }
        }
    }

    func skip(by seconds: Double) { seek(to: currentSeconds + seconds) }

    /// Whether the mini player or the Mac's bar shows: while a song is loaded, and never over a video, which
    /// has its own controls. The bar comes back when the video closes. A Mac video has a window of its own, and opening
    /// one stops the music: a song loaded beside it was started since, and needs its controls (#8959).
    func showsStrip(videoPlaying: Bool) -> Bool {
        #if os(macOS)
        track != nil && !windows.showsMini
        #else
        track != nil && !videoPlaying
        #endif
    }

    #if os(iOS)
    /// Pages with buttons of their own where the tab bar was (Edit Tab Bar, #9952), and a video's own pages
    /// (#10490), are open: the system floats the mini player there, over them, so it gives way until the last
    /// of them closes. Counted, since one such page can push another and the first to leave is not the last
    /// to close. The music plays on; only the strip goes.
    private var stripHiders = 0
    var stripGivesWay: Bool { stripHiders > 0 }
    func hideStrip() { stripHiders += 1 }
    func showStrip() { stripHiders = max(0, stripHiders - 1) }
    #endif

    /// Cached songs were removed (#9913): one prepared ahead is dropped, and the song playing stops when it
    /// is playing from the saved file that was just deleted.
    private func cachedSongsRemoved(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        dropPrepared()
        guard let track, ids.contains(track.id), let url = selection?.stream.url, url.isFileURL,
              url.path.hasPrefix(MusicDownloadLibrary.shared.root.path) else { return }
        stop()
    }

    #if os(iOS)
    /// Only a video opened from Now Playing takes the listener back there (#7915). Keep the queue here:
    /// in private listening the library's last saved song can be a different one.
    func stopForMusicVideo(_ video: Channel) {
        guard let queue else { return }
        let point = MusicResumePoint(queue: queue, position: position, shuffled: shuffled, unshuffled: unshuffled)
        let length = duration, seed = radio?.seed
        stop()
        beforeMusicVideo = (video, point, length, seed)
    }

    func returnFromMusicVideo() {
        guard let saved = beforeMusicVideo else { return }
        defer { beforeMusicVideo = nil }
        guard queue == nil else { return }
        let point = saved.point
        queue = point.queue
        position = point.position; duration = saved.duration
        shuffled = point.shuffled; unshuffled = point.unshuffled
        if let seed = saved.radioSeed { radio = MusicRadioRun(seed: seed) }
        lyricsLoading = false
        phase = .paused; cued = true
        presentsPlayer = true
    }
    #endif

    /// Stop already ran for this video. Another song or Stop (including a profile switch) cancels the return.
    func stoppedForMusicVideo(_ video: Channel) -> Bool { beforeMusicVideo?.video == video }

    /// The next video in the queue (#10945) still returns to the song the first one was opened from.
    func musicVideoAdvanced(from video: Channel, to next: Channel) {
        if stoppedForMusicVideo(video) { beforeMusicVideo?.video = next }
    }

    /// Stops and hides the player. Where listening was stays saved, to continue from the Music page.
    func stop() {
        beforeMusicVideo = nil
        playingCloudStream(nil, fading: false)
        saveResumePoint(force: true)
        generation = UUID()
        task?.cancel(); startWatch?.cancel(); lyricsTask?.cancel(); lyricsScriptTask?.cancel()
        tearDownItem()
        dropIncoming()
        qualityTask?.cancel(); changingQuality = false
        queue = nil; selection = nil; attempts = []; phase = .idle; failureDetail = nil; notice = nil; presentsPlayer = false; cued = false
        #if os(macOS)
        windows.stop()
        #endif
        endRadio(); instrumentalChoice = nil
        sourceStream = nil; givenStream = nil
        position = 0; duration = nil; seekingTo = nil; lyrics = nil; lyricsFor = nil
        dropPrepared()
        library.flush()
    }

    // MARK: - The next song, ready early (#834)

    /// Prepare one successor after sound settles, including for an early manual Next and an unknown song length.
    /// Failed speculation retries within a small budget; it never marks a song failed or skips it.
    private func prepareNextIfDue() {
        guard phase == .playing, activeRepeat != .one, !SleepTimer.shared.endsWithItem,
              MusicPreparedSelection.isDue(position: position, duration: duration), let next = upcoming else { return }
        // A listening queue's next chapter (#10263): its stream is resolved through its source and its
        // beginning fetched, as the next song's is, so the chapter starts without the source's wait.
        if let source = next.source {
            prepareSourceNext(next, source: source)
            return
        }
        guard selection != nil, MusicDownloadLibrary.shared.localSelection(for: next) == nil,
              !MusicSongCache.shared.has(next, preference: onlinePreference) else { return }
        guard next.isOwn || !needsInitialPath else { return }
        discardStaleQuality()
        let quality = onlinePreference
        if nextPreparation.contains(next.id), prepared.map({ $0.usable(for: next.id) }) != false { return }
        let preferences = preferences
        #if DEBUG
        let demo = MusicQADemo.selection(for: next)
        #else
        let demo: MusicPlaybackSelection? = nil
        #endif
        nextPreparation.prepare(for: next.id, quality: next.isOwn ? nil : quality) {
            let started = Date()
            let cache = MusicStreamCache()
            var selection = demo
            if selection == nil {
                if next.isOwn {
                    selection = try await MusicOwnPlayback.selection(for: next)
                    guard selection != nil else { throw MusicProviderError.noResource }
                } else { selection = try await MusicResolver(preferences: preferences).select(next, preference: quality, cache: cache) }
            }
            guard let selection else { throw MusicProviderError.noResource }
            Diagnostics.shared.record(.info, "music", String(format: "next song ready after %.1fs", Date().timeIntervalSince(started)))
            return MusicPreparedSelection(trackID: next.id, selection: selection, cache: cache)
        } ready: { [weak self] found in
            guard let self else { return }
            // Crossfade prepares its own native player near the fade; other songs start from the cached prefix.
            if !next.isOwn, !self.sound.settings.crossfade { self.warm(found.selection) }
        }
    }

    /// Resolves the next chapter's stream early and fetches its beginning (`precache`). Fails quietly:
    /// the chapter then resolves through its source when it starts, as before. Live radio has no next
    /// chapter to prepare, and a podcast episode's own place is kept by its library either way.
    private func prepareSourceNext(_ next: MusicTrack, source: MusicSourceEpisode) {
        guard sourceStream != nil, !source.isRadio, preparedSource?.track != next.id, sourcePreparation == nil,
              sourcePreparationFailed?.track != next.id || Date().timeIntervalSince(sourcePreparationFailed!.at) > 60,
              let resolve = resolveSource else { return }
        sourcePreparation = Task { [weak self] in
            defer { self?.sourcePreparation = nil }
            guard let channel = try? await resolve(source), !Task.isCancelled,
                  ["http", "https"].contains(channel.url.scheme?.lowercased() ?? "") else {
                // A source that would not resolve is not asked again on every tick.
                if !Task.isCancelled { self?.sourcePreparationFailed = (next.id, Date()) }
                return
            }
            guard let self, self.upcoming?.id == next.id else { return }
            self.preparedSource = (next.id, channel, Date())
            let ext = channel.url.pathExtension
            await self.precache.warm(channel.url, headers: channel.headers, megabytes: Self.precacheMegabytes,
                                     fileExtension: ext.isEmpty ? nil : ext)
        }
    }

    /// Fetches the beginning of the next song's stream (`precache`) while this one plays. Fails
    /// quietly: the song then plays from its address as before.
    private func warm(_ selection: MusicPlaybackSelection) {
        guard let fileExtension = selection.precacheExtension else { return }
        let precache = precache, stream = selection.stream, megabytes = Self.precacheMegabytes
        warmTask?.cancel()
        warmTask = Task { await precache.warm(stream.url, headers: stream.headers, megabytes: megabytes, fileExtension: fileExtension) }
    }

    /// The song `next()` plays after this one.
    private var upcoming: MusicTrack? {
        guard let queue, let next = queue.nextIndex(repeat: queueRepeat) else { return nil }
        return queue.tracks[next]
    }

    private func dropPrepared(keepingSource trackID: String? = nil) {
        nextPreparation.cancel()
        warmTask?.cancel(); warmTask = nil
        if preparedSource?.track != trackID {
            sourcePreparation?.cancel(); sourcePreparation = nil
            preparedSource = nil
        }
    }

    // MARK: - Playback

    private var currentSeconds: Double {
        if cued { return position }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : position
    }

    /// Finds a channel for the queue's current song and plays it.
    private func loadCurrent(at resumeAt: Double?, consumingPreparation: Bool = false) {
        cancelSleepFade()
        guard let track else { return }
        refillRadioIfDue()
        lyricsChoiceRevision += 1
        // This book's own speed, or the one chosen last for a book with none (#10682). Chapter to
        // chapter of one book it is the same speed, so nothing changes under the listener.
        if let speedBook { audiobookSpeed = MusicListeningSpeed.load(book: speedBook) ?? MusicListeningSpeed.load() }
        // Listening chapters play at the chosen speed, songs at 1× (#2540): play() takes
        // defaultRate, so set it before the new item is set.
        player.defaultRate = offersSpeed ? Float(audiobookSpeed) : 1
        let run = UUID(); generation = run
        cued = false
        task?.cancel(); startWatch?.cancel(); lyricsTask?.cancel(); lyricsScriptTask?.cancel()
        qualityTask?.cancel(); changingQuality = false
        // Only Next promotes the previous song's speculation. A fresh Play/retry uses its own request and preferences.
        discardStaleQuality()
        let takingPrepared = consumingPreparation && resumeAt == nil && nextPreparation.contains(track.id)
        if !takingPrepared { dropPrepared() }
        // The song already set on its own player for a crossfade takes over; the one playing fades out under it.
        let handoff = takeIncoming(for: track.id, at: resumeAt)
        if let handoff { retirePlayer(for: handoff) } else { tearDownItem() }
        selection = nil; attempts = []; failureDetail = nil; sourceStream = nil
        position = resumeAt ?? 0; duration = track.duration; seekingTo = nil
        // A newly loaded song must save its own place from the first tick, not the previous one's.
        lastSavedPosition = -10
        lyrics = nil; lyricsLoading = false; lyricsFor = nil; recordedPlay = false; scrobbled = false; listenCounted = false; cacheAsked = false
        lyricsOffset = lyricsPreferences.offset(for: track.id)
        lyricsChoice = lyricsPreferences.choice(for: track.id)
        cache = MusicStreamCache(); recovery = MusicRecovery()
        requestedAt = Date()
        phase = .resolving
        skipSettings = track.source.map { EpisodeSkipSettings.load(scope: $0.context.id, defaults: skipDefaults()) } ?? EpisodeSkipSettings()
        skipPass = EpisodeSkipPass()
        if let handoff {
            dropPrepared()
            Diagnostics.shared.record(.info, "music", String(format: "play crossfaded %@ over %.1fs", handoff.selection.probe.format.label, handoff.fading))
            self.cache = handoff.cache
            attempts = handoff.selection.attempts
            start(handoff.selection, at: nil, run: run, handoff: handoff)
            return
        }
        if let source = track.source { dropPrepared(keepingSource: track.id); loadSource(source, track: track, at: resumeAt, run: run); return }
        if !track.isOwn, needsInitialPath, MusicDownloadLibrary.shared.localSelection(for: track) == nil {
            task = Task {
                // NWPathMonitor delivers the first path asynchronously. Fall back to the default after half a second.
                for _ in 0..<20 where needsInitialPath && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(25))
                }
                guard self.generation == run, !Task.isCancelled else { return }
                loadSong(track, at: resumeAt, takingPrepared: false, run: run)
            }
        } else {
            loadSong(track, at: resumeAt, takingPrepared: takingPrepared, run: run)
        }
    }

    private var needsInitialPath: Bool {
        (preferences.wifiQuality != nil || preferences.cellularQuality != nil) && MusicNetworkPath.shared.kind == nil
    }

    private func loadSong(_ track: MusicTrack, at resumeAt: Double?, takingPrepared: Bool, run: UUID) {
        let resolver = MusicResolver(preferences: preferences), preference = onlinePreference, cache = cache
        // A song played lately plays from the copy kept on this device, at once and offline (#7151).
        if let kept = MusicSongCache.shared.selection(for: track, preference: preference) {
            dropPrepared()
            Diagnostics.shared.record(.info, "music", "play kept \(kept.probe.format.label)")
            let length = kept.probe.duration ?? track.duration
            start(kept, at: resumeAt.flatMap { seconds in length.map { seconds < $0 - 5 } == true ? seconds : nil }, run: run)
            return
        }
        #if DEBUG
        // `-qaMusicDemo <n>`'s made-up songs play their silence (App/MusicQADemo.swift).
        if let demo = MusicQADemo.selection(for: track) { dropPrepared(); attempts = demo.attempts; start(demo, at: resumeAt, run: run); return }
        #endif
        // A downloaded song plays from its file, with no channel to find.
        if let saved = MusicDownloadLibrary.shared.localSelection(for: track) {
            dropPrepared()
            Diagnostics.shared.record(.info, "music", "play downloaded \(saved.probe.format.label)")
            let length = saved.probe.duration ?? track.duration
            start(saved, at: resumeAt.flatMap { seconds in length.map { seconds < $0 - 5 } == true ? seconds : nil }, run: run)
            return
        }
        // A song of the listener's own server or folder plays from there, with no channel to find.
        if track.isOwn {
            task = Task {
                do {
                    var own = takingPrepared ? await self.nextPreparation.take(for: track.id)?.selection : nil
                    guard self.generation == run, !Task.isCancelled else { return }
                    if own == nil { own = try await MusicOwnPlayback.selection(for: track) }
                    guard let own else { throw MusicProviderError.noResource }
                    guard self.generation == run, !Task.isCancelled else { return }
                    Diagnostics.shared.record(.info, "music", "play own \(own.candidate.platform.rawValue) \(own.probe.format.label)")
                    let length = own.probe.duration ?? track.duration
                    self.start(own, at: resumeAt.flatMap { seconds in length.map { seconds < $0 - 5 } == true ? seconds : nil }, run: run)
                } catch {
                    guard self.generation == run else { return }
                    let failure = MusicProviderError(error)
                    self.songFailed(failure, run: run, message: MusicOwnModel.failure(failure, track: track), channelsAsked: false)
                }
            }
            return
        }
        Diagnostics.shared.record(.info, "music", "play \(track.ids.keys.map(\.rawValue).sorted().joined(separator: "+")) preference=\(preference.rawValue)")
        task = Task {
            let failedAttempts = MusicAttemptsBox()
            do {
                if takingPrepared, let ready = await self.nextPreparation.take(for: track.id) {
                    guard self.generation == run, !Task.isCancelled else { return }
                    let local = ready.selection.precacheExtension == nil ? nil : await self.precache.served(ready.selection.stream.url)
                    guard self.generation == run, !Task.isCancelled else { return }
                    guard preference == self.onlinePreference else {
                        return self.loadSong(track, at: resumeAt, takingPrepared: false, run: run)
                    }
                    self.cache = ready.cache
                    self.attempts = ready.selection.attempts
                    Diagnostics.shared.record(.info, "music", "play prepared \(ready.selection.candidate.provider.rawValue) cached=\(local != nil)")
                    self.start(ready.selection, at: nil, run: run, from: local)
                    return
                }
                guard self.generation == run, !Task.isCancelled else { return }
                let selection = try await resolver.select(track, preference: self.onlinePreference, cache: cache,
                                                          hedgeSlowLX: true,
                                                          onAttempts: { failedAttempts.value = $0 })
                guard self.generation == run else { return }
                self.attempts = selection.attempts
                // A saved position only applies to a stream as long as the song, well before its end.
                let length = selection.probe.duration ?? track.duration
                let at = resumeAt.flatMap { seconds in length.map { seconds < $0 - 5 } == true ? seconds : nil }
                self.start(selection, at: at, run: run)
            } catch {
                guard self.generation == run else { return }
                let failure = MusicProviderError(error), tried = failedAttempts.value
                if !tried.isEmpty { self.attempts = tried }
                // The channels asked for this song and why each failed (#6969). Not when one answered with a stream
                // that is not lossless: that reason is the error's own.
                let summary = failure == .notLossless ? nil : MusicAttempt.failureSummary(tried)
                // No channel could play it (offline, say): a copy kept in the song cache plays even below the
                // quality asked for, as a song saved for offline does.
                if failure != .cancelled, let kept = MusicSongCache.shared.selection(for: track, preference: preference, anyQuality: true) {
                    Diagnostics.shared.record(.info, "music", "no channel (\(failure.detail)): play kept \(kept.probe.format.label)")
                    let length = kept.probe.duration ?? track.duration
                    self.start(kept, at: resumeAt.flatMap { seconds in length.map { seconds < $0 - 5 } == true ? seconds : nil }, run: run)
                    return
                }
                self.songFailed(failure, run: run, message: summary, channelsAsked: resolver.hasChannels)
            }
        }
    }

    /// `local`: the relay's address of the stream's beginning fetched ahead (`precache`), played in its place.
    private func start(_ selection: MusicPlaybackSelection, at seconds: Double?, run: UUID, handoff: MusicCrossfadeHandoff? = nil,
                       from local: URL? = nil) {
        resolvedOrder = MusicSearchOrder.providers(in: .current)
        if handoff == nil { tearDownItem() }
        self.selection = selection
        duration = selection.probe.duration ?? track?.duration
        let stream = selection.stream
        setItem(url: stream.url, local: local, headers: stream.headers, precise: selection.probe.format.codec.needsPreciseTiming,
                metadata: track ?? selection.track, at: seconds, run: run, handoff: handoff)
        loadLyrics(for: selection)
        widen(after: selection)
        Diagnostics.shared.record(.info, "music", "start \(selection.candidate.provider.rawValue) host=\(stream.url.host() ?? "-") \(selection.probe.format.label)\(selection.degraded ? " degraded" : "") catalog=\(selection.candidate.platform.rawValue)")
    }

    /// A song saved without a cover (#3865: a liked one, opened from Favorites) kept none, nor any catalog but its own,
    /// while the same song found by search had both. The resolver's own lookup in the other catalogs may already have
    /// joined it to them; otherwise, once it plays, they are searched for it here, and what they add goes to the queue,
    /// the Channels list and, through `trackWidened`, the liked copy.
    private func widen(after selection: MusicPlaybackSelection) {
        guard let current = track, current.id == selection.track.id, current.source == nil, !current.isOwn else { return }
        // Its own source had no stream, and a catalog's copy found by title and artist alone plays (#9543): the song in
        // the queue and in Liked Songs stays its source's, whose stream another length would rule out next time.
        if current.matchesOnlyByName, current.ids[selection.candidate.platform] == nil {
            if var queue, current.artwork == nil, let artwork = selection.track.artwork {
                var covered = current
                covered.artwork = artwork
                if queue.widen(covered) { self.queue = queue }
            }
            return
        }
        if selection.track.ids.count > current.ids.count { adopt(selection.track) }
        findOnMusicSources()
        findCover()
    }

    private func findCover() {
        guard let track, track.artwork == nil else { return }
        // A spider's or an extension's entry may have no album or length to match. Save its one lookup
        // until the length is known (#7884, #8358).
        let bare = track.forCatalogMatch(playbackDuration: duration)
        guard !bare.needsCatalogMatch || bare.duration != nil || bare.album != nil,
              coverLookups.insert(bare.id).inserted else { return }
        let finder = MusicCompanionFinder(catalogs: MusicSearchModel.defaultCatalogs())
        Task { [weak self] in
            // Into the queue even when another song plays by then: the copy queued gets the cover too.
            // An extension song takes only the cover, length and album, never the catalog IDs, so its
            // own channel stays the one that plays it (`widenedByCatalogMatch`).
            guard let wider = await finder.find(bare), let self else { return }
            Diagnostics.shared.record(.info, "music", "song widened: cover=\(wider.artwork != nil) catalogs=\(wider.ids.count)")
            self.adopt(bare.widenedByCatalogMatch(wider))
        }
    }

    /// The listener's music sources (spider sources used as music) are asked for the playing song by title and artist
    /// as soon as it plays, so they are in the Channels list to choose even when another channel played it first. The
    /// resolver only asks them once every channel has failed. Kept to this playback: a source's own ID is not saved with
    /// the song, as a source can be removed or turned back into a video source.
    private func findOnMusicSources() {
        guard let current = track, current.ids[.spider] == nil, !MusicSpiders.shared.all.isEmpty,
              musicSourceLookups.insert(current.id).inserted else { return }
        let finder = MusicCompanionFinder(catalogs: [MusicSpiderCatalog()])
        Task { [weak self] in
            guard let wider = await finder.find(current), let self, var selection = self.selection,
                  selection.track.id == wider.id, let id = wider.ids[.spider] else { return }
            var fuller = selection.track
            fuller.ids[.spider] = id
            let known = Set([selection.candidate.id] + selection.attempts.map(\.candidate.id) + selection.untried.map(\.id))
            let more = MusicResolver(preferences: self.preferences).candidates(for: fuller).filter { !known.contains($0.id) }
            guard !more.isEmpty else { return }
            selection.untried += more
            selection.track = fuller
            self.selection = selection
            Diagnostics.shared.record(.info, "music", "music sources offer the playing song: \(more.count)")
        }
    }

    /// Takes a fuller copy of a song into the queue, and its new catalogs' channels into the Channels list while it plays.
    private func adopt(_ wider: MusicTrack) {
        if var queue, queue.widen(wider) {
            self.queue = queue
            unshuffled = unshuffled?.map { $0.id == wider.id ? wider : $0 }
        }
        if var selection, selection.track.id == wider.id {
            let known = Set([selection.candidate.id] + selection.attempts.map(\.candidate.id) + selection.untried.map(\.id))
            selection.untried += MusicResolver(preferences: preferences).candidates(for: wider).filter { !known.contains($0.id) }
            selection.track = wider
            self.selection = selection
        }
        trackWidened?(wider)
    }

    /// Plays a stream, watching for its failure and its end, and for no sound within the start window.
    /// `precise` for a stream AVFoundation would otherwise seek by guesswork (`MusicCodec.needsPreciseTiming`).
    /// `handoff`: the item already set on its own player for a crossfade, which is the session's player by now.
    /// `local`: the relay's address the stream plays from instead (`precache`); `url` stays the stream's own.
    @discardableResult private func setItem(url: URL, local: URL? = nil, headers: [String: String], precise: Bool, metadata track: MusicTrack,
                                            at seconds: Double?, run: UUID, handoff: MusicCrossfadeHandoff? = nil) -> AVPlayerItem {
        activateAudioSession()
        let item: AVPlayerItem
        if let handoff {
            item = handoff.item
            clockMayPassEnd = handoff.mayPassEnd
        } else {
            let made = Self.makeItem(url: local ?? url, headers: local == nil ? headers : [:], precise: precise)
            item = made.item
            clockMayPassEnd = made.mayPassEnd
        }
        landingStream = clockMayPassEnd ? (local ?? url, local == nil ? headers : [:]) : nil
        playingCloudStream(url, fading: handoff != nil)
        // Sound (equalizer, effects, levelling, crossfade) puts a tap on the item when it changes anything, before the
        // song plays, so its first sample is processed; with all of it off the song plays untouched, with no tap. A
        // crossfade's song has its tap already. A FLAC stream without exact timing gets one with Sound off too, neutral,
        // which hands over the sound heard after a seek (`learnLanding`).
        let tap = sound.playing(item, track: track, duration: duration ?? track.duration, url: url)
            ?? (clockMayPassEnd && handoff == nil ? sound.makeTap(for: item, track: track, duration: duration ?? track.duration) : nil)
        let installs = tap != nil && handoff == nil
        // The Studio skin's wave reads the sound from it while it shows.
        MusicAudioLevels.shared.playing(item)
        #if os(tvOS)
        // AVKit's transport bar and info panel show the song from these.
        item.externalMetadata = Self.metadata(for: track)
        loadArtwork(for: track, item: item, run: run)
        #endif
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed, detail = item.error.map { String(describing: type(of: $0)) + " " + (($0 as NSError).code.description) }
            let reset = (item.error as NSError?)?.code == Self.mediaServicesWereReset
            let soundOutput = SoundOutputFailure.isBehind(item.error), codes = SoundOutputFailure.summary(item.error)
            let unopened = ContainerRescue.refusedContainer(item.error)
            Task { @MainActor [weak self] in
                guard let self, self.generation == run, failed else { return }
                if reset {
                    if self.replacePlayer(run: run) { return }
                    self.mediaServicesStillDown(run: run)
                    return
                }
                if soundOutput, self.soundOutputFailed(codes, run: run) { return }
                let reason = "item failed \(detail ?? "-")"
                if unopened, self.reopenChapter(after: reason, run: run) { return }
                self.playbackFailed(reason, run: run)
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            let soundOutput = SoundOutputFailure.isBehind(error), codes = SoundOutputFailure.summary(error)
            MainActor.assumeIsolated {
                guard let self else { return }
                if soundOutput, self.soundOutputFailed(codes, run: run) { return }
                self.playbackFailed("interrupted \(codes)", run: run)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.songEnded(run: run) }
        })
        if player.currentItem !== item { player.replaceCurrentItem(with: item) }
        if let seconds { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        position = seconds ?? 0
        learnLanding(at: seconds ?? 0, tap: tap ?? handoff?.tap)
        if installs, let tap {
            // Played once the tap is on: what it waits for, the asset's tracks, is what playing waits for anyway.
            Task { [weak self] in
                guard let self else { return }
                await self.sound.install(tap, on: item, url: url)
                guard self.generation == run, self.player.currentItem === item, self.phase == .loading else { return }
                self.player.play()
            }
        } else {
            player.play()
        }
        phase = .loading
        streamSetAt = Date()
        // Podcast redirects can outlast the song start window. Let the item report failure or a picture:
        // handing a slow audio episode to the video player makes Back stop it (#8124).
        guard !isPodcast else { return item }
        startWatch = Task { [weak self] in
            try? await Task.sleep(for: Self.startWindow)
            guard let self, !Task.isCancelled, self.generation == run, self.phase == .loading, self.player.rate > 0 else { return }
            self.playbackFailed("no sound within 10 s", run: run)
        }
        return item
    }

    /// After a seek to `target` in a FLAC stream played without exact timing (a resume is one): the sound the tap hands
    /// over just after it is placed in the stream (`FlacLanding`), and `soundLag` keeps lyrics on it until the next seek
    /// (#6416, #6329). The player itself is left alone: exact timing for a stream is what kept FLAC silent (#4753).
    private func learnLanding(at target: Double, tap: MusicAudioTap?) {
        landingTask?.cancel(); landingTask = nil
        soundLag = 0
        // A seek to the start lands there.
        guard clockMayPassEnd, target >= 0.5, let tap, let stream = landingStream else { tap?.landing.disarm(); return }
        tap.landing.arm(at: target)
        let run = generation, length = duration, item = player.currentItem
        landingTask = Task { [weak self] in
            // The sound comes once the stream has buffered there.
            var heard: (clock: Double, samples: [Float])?
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                if let taken = tap.landing.take() { heard = taken; break }
            }
            guard let heard else { tap.landing.disarm(); return }
            let started = Date()
            let found = try? await FlacLanding.heardTime(of: heard.samples, clock: heard.clock, duration: length,
                                                        fetch: FlacLanding.httpFetch(stream.url, headers: stream.headers))
            guard let self, !Task.isCancelled, self.generation == run, self.player.currentItem === item else { return }
            self.landingTask = nil
            guard let found else {
                Diagnostics.shared.record(.info, "music", String(format: "flac seek to %.1fs: sound not placed", target))
                return
            }
            self.soundLag = heard.clock - found.seconds
            Diagnostics.shared.record(.info, "music", String(format: "flac seek to %.1fs landed at %.2fs: lyrics follow the sound (clock %+.2fs, %d KB read, %.2fs)",
                                                            target, found.seconds - (heard.clock - target), self.soundLag,
                                                            found.bytesRead >> 10, Date().timeIntervalSince(started)))
        }
    }

    /// The Cloud Files stream playing (#7896), whose chunks the app holds: let go once another song plays or the music
    /// stops, a few seconds later when the old song fades out under the new one.
    @ObservationIgnored private var cloudStream: URL?
    private func playingCloudStream(_ url: URL?, fading: Bool) {
        let next = url?.scheme == CloudStreams.scheme ? url : nil
        guard next != cloudStream else { return }
        if let old = cloudStream {
            if fading { Task { try? await Task.sleep(for: .seconds(15)); CloudStreams.stop(old) } } else { CloudStreams.stop(old) }
        }
        cloudStream = next
    }

    /// The item for a stream, and whether its clock can run past the song's end (`clockMayPassEnd`).
    private static func makeItem(url: URL, headers: [String: String], precise: Bool) -> (item: AVPlayerItem, mayPassEnd: Bool) {
        var options: [String: Any] = [:]
        if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        // What the address's first bytes said it holds, once AVPlayer refused it (`reopenChapter`).
        if let type = MediaTypeHint.mimeType(for: url) { options[AVURLAssetOverrideMIMETypeKey] = type }
        // Exact timing only for a file here. Asked of a stream, it kept most FLAC streams silent past the start window
        // on iPhone from the build that brought it (#4753, #4760, #4912): every FLAC stream had sounded within 5 s
        // before it, in each of those logs, while MP3 streams and downloaded FLACs went on as before. Without it a
        // stream's clock can run past the song's length after a seek, and `tick` ends the song then (#2346).
        let exact = precise && url.isFileURL
        // A song of Cloud Files streams from its drive through the app's own loader, as its videos do (#7896).
        if let cloud = CloudStreams.asset(for: url) { return (AVPlayerItem(asset: cloud), precise) }
        if exact { options[AVURLAssetPreferPreciseDurationAndTimingKey] = true }
        let asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        return (AVPlayerItem(asset: asset), precise && !exact)
    }

    /// AVError.mediaServicesWereReset, which the macOS SDK doesn't name.
    private static let mediaServicesWereReset = -11819

    /// The system's media services restarted (-11819, as after a crash of its media server): the player is dead, and
    /// every song set on it fails at once, on every channel and even from a download, until the app is quit (#3537,
    /// #3581). Makes a new player and sets the song again where it was, paused if it was. Not again within a minute,
    /// so a player that fails the same way at once takes the usual way of a failure.
    private func replacePlayer(run: UUID) -> Bool {
        guard playerReplacedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return false }
        playerReplacedAt = Date()
        let at = currentSeconds > 1 ? currentSeconds : position, paused = phase == .paused
        Diagnostics.shared.record(.warning, "music", String(format: "media services were reset: new player at %.1fs", at))
        startWatch?.cancel()
        tearDownItem()
        dropIncoming()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil; rateObservation = nil
        player = AVPlayer()
        configurePlayer()
        if let selection { start(selection, at: at >= 1 ? at : nil, run: run) }
        else if let stream = sourceStream, let track { startSource(stream, track: track, at: at >= 1 ? at : nil, run: run) }
        else { return true }
        if paused { player.pause(); phase = .paused }
        return true
    }

    /// The media services failed again within a minute of the new player: every channel and every song fails the same
    /// way at once while they are down, so trying the other channels and then the next songs only skipped through the
    /// queue every few seconds, for 18 minutes in #4760's log, and kept asking the system's media server for more
    /// (#4912). Stop on this song instead; playing it again tries again, with a new player once the minute is up.
    /// The Mac's sound output refuses every song (#8946): stops on this one and says so. Trying other channels and
    /// then other songs skipped through the whole queue and marked each source as failing. Mac only: elsewhere the
    /// system resets its media services, which has its own way back.
    private func soundOutputFailed(_ codes: String, run: UUID) -> Bool {
        #if os(macOS)
        guard generation == run else { return true }
        Diagnostics.shared.record(.warning, "music", "sound output failed \(codes): stopped on the song")
        startWatch?.cancel()
        failureDetail = "sound output \(codes)"
        tearDownItem()
        fail(MusicProviderError.invalidResponse("sound output \(codes)"),
             message: L10n.text("This Mac's sound output isn't working. Choose another output in System Settings › Sound, or restart the Mac."))
        return true
        #else
        return false
        #endif
    }

    private func mediaServicesStillDown(run: UUID) {
        guard generation == run else { return }
        Diagnostics.shared.record(.warning, "music", "media services still reset: stopped on the song")
        startWatch?.cancel()
        failureDetail = "media services were reset"
        tearDownItem()
        fail(MusicProviderError.invalidResponse("item failed -11819"), message: L10n.text("Playback stopped, and no other channel could continue it."))
    }

    /// A TVBox episode: its source gives the stream, unless the page that started the queue already has it.
    private func loadSource(_ source: MusicSourceEpisode, track: MusicTrack, at resumeAt: Double?, run: UUID) {
        // The stream prepared while the chapter before played (#10263), while its address is still fresh.
        let prepared = preparedSource.flatMap { $0.track == track.id && Date().timeIntervalSince($0.at) < 600 ? $0.channel : nil }
        preparedSource = nil
        let given = givenStream?.track == track.id ? givenStream?.channel : nil
        givenStream = nil
        let resolve = resolveSource
        task = Task {
            do {
                let stream: Channel
                if let given = given ?? prepared { stream = given }
                else if let resolve { stream = try await resolve(source) }
                else { throw CancellationError() }
                let local = given == nil && prepared != nil ? await self.precache.served(stream.url) : nil
                guard self.generation == run else { return }
                // The source's own place to continue from (a podcast episode's, #7406), unless the listener asked for one.
                // Live radio (#9083) always plays from now.
                self.startSource(stream, track: track, at: source.isRadio ? nil : resumeAt ?? (given == nil ? stream.resumePosition : nil), run: run, local: local)
            } catch {
                guard self.generation == run else { return }
                self.songFailed(MusicProviderError(error), run: run, message: error.localizedDescription)
            }
        }
    }

    /// `local`: the relay's address of the beginning fetched ahead (`prepareSourceNext`), played in its place.
    private func startSource(_ stream: Channel, track: MusicTrack, at seconds: Double?, run: UUID, local: URL? = nil) {
        tearDownItem()
        sourceStream = stream
        // Addresses only the video player can open (its own schemes for drives and remuxed streams) go there.
        guard ["http", "https", "file"].contains(stream.url.scheme?.lowercased() ?? "") else {
            handOff(stream, reason: "scheme \(stream.url.scheme ?? "-")", picture: false)
            return
        }
        let item = setItem(url: stream.url, local: local, headers: stream.headers,
                           precise: stream.url.pathExtension.lowercased() == "flac", metadata: track, at: seconds, run: run)
        Diagnostics.shared.record(.info, "music", "start source host=\(stream.url.host() ?? "-")")
        // A stream with a picture belongs in the video player. AVPlayer gives the picture's size once it has one:
        // at once for a file, and for HLS when a variant with video loads; a song's cover art has none.
        pictureObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            guard size.width > 0, size.height > 0 else { return }
            Task { @MainActor [weak self] in
                // An audiobook has no place in the video player: its chapter goes on here, picture or not.
                guard let self, self.generation == run, self.sourceStream == stream, stream.historyContext != nil else { return }
                self.handOff(stream, reason: "picture \(Int(size.width))x\(Int(size.height))", picture: true)
            }
        }
    }

    /// An audiobook chapter AVPlayer couldn't open: some hosts send sound as `application/octet-stream` under a name it
    /// doesn't know (`.m4s`), and it goes by those two alone (-11828). The first bytes say what it is, and it opens again
    /// told so (`ContainerRescue`), as the video player does; an episode of a TVBox source goes there for that. Once an
    /// address. False when there is nothing to try.
    private func reopenChapter(after reason: String, run: UUID) -> Bool {
        guard let stream = sourceStream, stream.historyContext == nil, let track, ["http", "https"].contains(stream.url.scheme?.lowercased() ?? ""),
              MediaTypeHint.mimeType(for: stream.url) == nil else { return false }
        let at = currentSeconds > 1 ? currentSeconds : position
        startWatch?.cancel()
        task = Task { [weak self] in
            let type = await ContainerRescue.containerType(of: stream.url, headers: stream.headers)
            guard let self, !Task.isCancelled, self.generation == run, self.sourceStream == stream else { return }
            guard let type else { self.playbackFailed(reason, run: run); return }
            Diagnostics.shared.record(.info, "music", "audiobook chapter opens again as \(type): \(reason)")
            MediaTypeHint.set(type, for: stream.url)
            self.startSource(stream, track: track, at: at > 1 ? at : nil, run: run)
        }
        return true
    }

    /// An audiobook chapter that can't play: stops on it and says so. Now Playing used to close without a word (#9669).
    func chapterFailed(_ reason: String) {
        tearDownItem()
        sourceStream = nil
        fail(MusicProviderError.invalidResponse(reason), message: L10n.text("This file can't be played."))
    }

    /// The source's episode playing, in the video player instead.
    func openInVideoPlayer() {
        guard let stream = sourceStream, stream.historyContext != nil else { return }
        handOff(stream, reason: "viewer", picture: false)
    }

    /// Stops here and opens the episode in the video player where it was. Nothing of it stays in Continue Playing.
    /// An audiobook's chapter never goes there: it has no history entry to keep its place under.
    private func handOff(_ stream: Channel, reason: String, picture: Bool) {
        guard stream.historyContext != nil else { chapterFailed(reason); return }
        let at = currentSeconds > 1 ? currentSeconds : position, covered = presentsPlayer
        Diagnostics.shared.record(.info, "music", "source to the video player: \(reason)")
        sourceStream = nil
        stop()
        handOffSource?(stream, at, picture, covered)
    }

    private func loadLyrics(for selection: MusicPlaybackSelection) {
        let songID = selection.track.id
        // Recovering or switching channels keeps the song, and its lyrics.
        guard lyricsFor != songID else { return }
        lyricsAwaitingDuration = nil
        lyricsFor = songID
        lyricsTask?.cancel()
        lyricsLoading = true
        let saved = MusicDownloadLibrary.shared.lyrics(for: selection.track)
        let loader = MusicLyricsLoader(onlineSettings: onlineLyricsSettings, apiSettings: lyricsAPISettings)
        let track = selection.track.forCatalogMatch(playbackDuration: duration)
        // A catalog song a music server plays keeps the catalogs' lyrics, none of them preferred (#8264).
        let platform: MusicPlatform? = selection.candidate.platform == .server && !selection.track.isOwn ? nil : selection.candidate.platform
        let revision = lyricsChoiceRevision
        lyricsTask = Task {
            // Lyrics the listener picked come first, even before a saved song's own (#3995).
            if let chosen = await self.chosenLyrics(for: songID) {
                _ = await self.showLoadedLyrics(chosen, songID: songID, revision: revision)
                return
            }
            guard !Task.isCancelled, self.lyricsChoiceRevision == revision else { return }
            // Show saved/catalog lyrics as soon as they arrive. A slow TTML server never holds them up.
            // Untimed lyrics from the listener's own server are only a fallback: held back while the
            // saved/own/catalog load runs, shown only if it finds nothing, and never cancelling it.
            await withTaskGroup(of: (online: Bool, lyrics: MusicLyrics?, instrumental: Bool).self) { group in
                group.addTask { (true, await loader.onlineLyrics(for: track, playing: platform), false) }
                group.addTask {
                    if let saved { return (false, saved, false) }
                    // A server's lyrics, or those beside or inside a local file; else the catalogs', found by name.
                    if track.isOwn, let own = await MusicOwnPlayback.lyrics(for: track) { return (false, own, false) }
                    let answer = await loader.catalogAnswer(for: track, playing: platform)
                    return (false, answer.lyrics, answer.isInstrumental)
                }
                var showedLyrics = false, untimed: MusicLyrics?, instrumental = track.isInstrumental
                for await result in group {
                    guard !Task.isCancelled, self.lyricsChoiceRevision == revision, self.lyricsFor == songID else {
                        group.cancelAll()
                        return
                    }
                    instrumental = instrumental || result.instrumental
                    guard let found = result.lyrics else { continue }
                    if result.online, !found.synced { untimed = untimed ?? found; continue }
                    guard await self.showLoadedLyrics(found, songID: songID, revision: revision) else {
                        group.cancelAll()
                        return
                    }
                    showedLyrics = true
                    if result.online { group.cancelAll(); break }
                }
                if !showedLyrics, let untimed {
                    guard await self.showLoadedLyrics(untimed, songID: songID, revision: revision) else { return }
                    showedLyrics = true
                }
                if !showedLyrics, await self.showLoadedLyrics(nil, songID: songID, revision: revision, instrumental: instrumental),
                   track.needsCatalogMatch, track.duration == nil {
                    self.lyricsAwaitingDuration = revision
                    self.retryLyricsWithDuration()
                }
            }
        }
    }

    /// The player can learn the length before or after the first lookup misses. Retry once for that choice.
    private func retryLyricsWithDuration() {
        guard lyricsAwaitingDuration == lyricsChoiceRevision, let duration, duration.isFinite, duration > 0,
              let selection, lyricsFor == selection.track.id, lyrics == nil else { return }
        lyricsFor = nil
        loadLyrics(for: selection)
    }

    /// Both the lookup and script conversion can finish after a song, choice or source changes.
    private func showLoadedLyrics(_ found: MusicLyrics?, songID: String, revision: Int, instrumental: Bool = false) async -> Bool {
        guard !Task.isCancelled, lyricsChoiceRevision == revision, lyricsFor == songID else { return false }
        lyricsScriptTask?.cancel()
        let shown = await inAppScript(found, songID: songID)
        guard !Task.isCancelled, lyricsChoiceRevision == revision, lyricsFor == songID,
              track?.id == songID || selection?.track.id == songID else { return false }
        lyricsScriptTask?.cancel()
        applyLyrics(shown, songID: songID)
        lyricsInstrumental = shown == nil && instrumental
        return true
    }

    /// Lyrics as last shown, by song, with the script they were shown in: replaying a song converts nothing again,
    /// and a new choice of script starts from the lyrics as the catalog sent them.
    @ObservationIgnored private var scriptedLyrics: [String: (original: MusicLyrics, script: NovelScript, shown: MusicLyrics)] = [:]

    /// The script lyrics show in now: the viewer's choice, or the app's language's.
    private var shownScript: NovelScript {
        MusicLyrics.script(preference: lyricsScript, appLanguage: L10n.resolvedLanguage())
    }

    /// `found` with its Chinese in the chosen script, by default the app's (#3838): Traditional in a zh-Hant app,
    /// Simplified in a zh-Hans one, untouched otherwise. Converted off the main thread, once per song and script.
    private func inAppScript(_ found: MusicLyrics?, songID: String) async -> MusicLyrics? {
        guard let found else { return nil }
        let revision = lyricsChoiceRevision
        let script = shownScript
        if let cached = scriptedLyrics[songID], cached.original == found, cached.script == script { return cached.shown }
        let shown = script == .original ? found : await Task.detached(priority: .userInitiated) { found.written(in: script) }.value
        guard !Task.isCancelled, lyricsChoiceRevision == revision else { return shown }
        if scriptedLyrics.count >= 64 { scriptedLyrics.removeAll() }
        scriptedLyrics[songID] = (found, script, shown)
        return shown
    }

    /// The lyrics on show in the script just chosen, converted from the catalog's own. Lyrics still loading take it
    /// up when they land (`applyLyrics`).
    private func rescriptLyrics() {
        guard let songID = lyricsFor, lyrics != nil, let original = scriptedLyrics[songID]?.original else { return }
        lyricsScriptTask?.cancel()
        let revision = lyricsChoiceRevision, script = shownScript
        lyricsScriptTask = Task {
            let shown = script == .original ? original : await Task.detached(priority: .userInitiated) {
                original.written(in: script)
            }.value
            guard !Task.isCancelled, self.lyricsChoiceRevision == revision, self.lyricsFor == songID,
                  self.lyrics != nil, self.scriptedLyrics[songID]?.original == original else { return }
            self.scriptedLyrics[songID] = (original, script, shown)
            self.lyrics = shown
        }
    }

    /// Shows lyrics a load found; when the script was changed while they were converted, converts them again.
    private func applyLyrics(_ shown: MusicLyrics?, songID: String) {
        lyrics = shown; lyricsLoading = false
        if shown != nil, scriptedLyrics[songID]?.script != shownScript { rescriptLyrics() }
        #if DEBUG
        qaImportLyrics(songID: songID)
        #endif
    }

    #if DEBUG
    /// `-qaLyricsTTML <path of a .ttml file>` imports that file for each song once its lyrics load, as Choose Lyrics ›
    /// Import Lyrics… does, so word-timed lyrics can be checked on a simulator.
    @ObservationIgnored private var qaImportedLyrics: Set<String> = []
    private func qaImportLyrics(songID: String) {
        guard let path = UserDefaults.standard.string(forKey: "qaLyricsTTML"), !path.isEmpty,
              qaImportedLyrics.insert(songID).inserted,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        Task { _ = await self.importLyrics(text, name: (path as NSString).lastPathComponent, for: songID) }
    }
    #endif

    /// A source's song has no catalog entry: its lyrics are found from its name and length once the stream says how
    /// long it is (#491). Once per song; nothing for a book's chapter.
    private func loadSourceLyrics(for track: MusicTrack, duration: Double) {
        lyricsFor = track.id
        lyricsTask?.cancel()
        lyricsLoading = true
        let songID = track.id, revision = lyricsChoiceRevision
        let loader = MusicLyricsLoader(onlineSettings: onlineLyricsSettings, apiSettings: lyricsAPISettings)
        lyricsTask = Task {
            var lyrics = await self.chosenLyrics(for: songID)
            if lyrics == nil, !MusicSourceSong.guesses(for: track).isEmpty {
                lyrics = await MusicSourceSong.lyrics(for: track, duration: duration, loader: loader,
                    onCatalogLyrics: { [weak self] baseline in
                        _ = await self?.showLoadedLyrics(baseline, songID: songID, revision: revision)
                    })
            }
            _ = await self.showLoadedLyrics(lyrics, songID: songID, revision: revision)
        }
    }

    private func songEnded(run: UUID) {
        guard generation == run else { return }
        #if DEBUG
        qaNearEndDone = false
        #endif
        Diagnostics.shared.record(.info, "music", String(format: "song ended at %.1fs of %.1fs repeat=%@", currentSeconds, duration ?? 0.0, repeatMode.rawValue))
        // Sleep Timer, End of Song: stop here, with the next song ready to play in the morning.
        if SleepTimer.shared.endsWithItem {
            dropIncoming()
            cueNext()
            _ = SleepTimer.shared.itemEnded()
            return
        }
        if sleepFadeRevision != nil { cueNext(); return }
        // Played to its end, so an item-count timer counts it down; the last one took the branch
        // above. A manual Next, a jump and a failed song skipped over never reach here, so they
        // don't count. Repeat One replays through here too: each pass counts.
        _ = SleepTimer.shared.itemEnded()
        switch queue?.afterSongEnds(repeat: activeRepeat) ?? .stop {
        case .replay:
            skipPass = EpisodeSkipPass()
            // A fresh pass counts as a play again, as skipping away and back does.
            recordedPlay = false; scrobbled = false; listenCounted = false; lastSavedPosition = -10
            seek(to: 0); activateAudioSession(); player.play(); phase = .loading
            return
        case .play: next(); return
        case .stop:
            // Similar Songs ran out before its next songs came: they play as soon as they do. Nothing plays until
            // then, and iOS suspends an app in the background within seconds of its sound stopping (`Phase`), so the
            // wait for the batch is held as finding a song is (#9162).
            if radio != nil {
                radio?.waiting = true
                Diagnostics.shared.record(.info, "music", "similar songs: queue ended, waiting for the next batch")
                refillRadioIfDue()
            }
        }
        phase = .paused
        recordedPlay = false; scrobbled = false; listenCounted = false; lastSavedPosition = -10
        seek(to: 0)
        saveResumePoint(force: true)
    }

    /// Moves to the next song without playing it, or back to the start of the last one.
    private func cueNext() {
        guard canAdvance, var queue else {
            phase = .paused; seek(to: 0); saveResumePoint(force: true)
            return
        }
        if let next = queue.nextIndex(repeat: queueRepeat) { _ = queue.jump(to: next) }
        dropIncoming()
        generation = UUID()
        task?.cancel(); startWatch?.cancel(); lyricsTask?.cancel(); lyricsScriptTask?.cancel()
        tearDownItem()
        self.queue = queue
        selection = nil; attempts = []; failureDetail = nil; sourceStream = nil
        position = 0; duration = queue.current?.duration; seekingTo = nil
        lyrics = nil; lyricsLoading = false; lyricsFor = nil
        lastSavedPosition = 0; scrobbled = false; listenCounted = false
        library.saveResumePoint(MusicResumePoint(queue: queue, position: 0, shuffled: shuffled, unshuffled: unshuffled))
        phase = .paused
        cued = true
    }

    /// The Sleep Timer ran out: the song fades away and pauses.
    private func sleepTimerFired() {
        guard phase == .playing || phase == .loading else { return }
        guard sleepFadeRevision != SleepTimer.shared.revision else { return }
        sleepFadeRevision = SleepTimer.shared.revision
        sleepFade.start(player) { [weak self] in self?.pause() }
    }

    private func cancelSleepFade() {
        sleepFade.cancel(); sleepFadeRevision = nil
    }

    /// What the Sleep Timer's "end" is here: a song, or a source's episode.
    var sleepItem: SleepTimerItem { track?.source == nil ? .song : .episode }

    /// No channel could play the song: skip it while a queue goes on, otherwise stop and say why.
    private func songFailed(_ error: MusicProviderError, run: UUID, message: String? = nil, channelsAsked: Bool = true) {
        // Channels out of requests answer again within a minute or so: ask again for this song then, rather than
        // skipping songs that would fail the same way until the queue stops (#1309). Not a failure of the song.
        if let id = track?.id {
            let waited = budgetWaits?.track == id ? budgetWaits?.count ?? 0 : 0
            if let wait = MusicQueue.budgetWait(after: error, retries: waited) {
                budgetWaits = (id, waited + 1)
                notice = L10n.text("Music channels are busy. Trying again in %@ seconds.", String(Int(wait.rounded(.up))))
                Diagnostics.shared.record(.info, "music", "waiting \(Int(wait.rounded(.up)))s for request budgets")
                phase = .resolving
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard let self, self.generation == run else { return }
                    self.loadCurrent(at: nil)
                }
                return
            }
        }
        consecutiveFailures += 1
        // With no channel at all, the next song fails the same way: stop and say so. LX Music sources that had nothing
        // for this song may have the next one (#1206).
        if let queue, queue.skipsAfterFailure(error, consecutive: consecutiveFailures, channelsAsked: channelsAsked, wraps: queueRepeat == .all), let title = track?.title {
            let reason = error == .noChannels ? L10n.text("No LX Music source could play it.") : message ?? error.localizedDescription
            notice = L10n.text("Skipped “%@”: %@", title, reason)
            Diagnostics.shared.record(.warning, "music", "skipped after: \(error.detail)")
            phase = .resolving
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.generation == run else { return }
                self.advance(resettingFailures: false)
            }
            return
        }
        fail(error, message: message)
    }

    /// A stream that stopped working: refresh it, then try another channel, then give up.
    private func playbackFailed(_ reason: String, run: UUID) {
        // The video player has more ways to play a source's stream (its own demuxer, proxies).
        if generation == run, let stream = sourceStream {
            // An audiobook's saved chapter address may have expired; the video player has no more ways for it (#1840).
            if let source = queue?.current?.source, let renew = renewAudiobook, renew(source, currentSeconds > 1 ? currentSeconds : position) {
                Diagnostics.shared.record(.info, "music", "audiobook chapter failed: \(reason); asking its source again")
                startWatch?.cancel(); tearDownItem(); sourceStream = nil
                phase = .resolving
                return
            }
            handOff(stream, reason: reason, picture: false); return
        }
        guard generation == run, let selection, let track else { return }
        Diagnostics.shared.record(.warning, "music", "playback failed \(selection.candidate.provider.rawValue): \(reason)")
        let at = currentSeconds, previous = selection.probe
        startWatch?.cancel()
        let step = recovery.next(failed: selection.candidate, untried: alternatives)
        let resolver = MusicResolver(preferences: preferences), preference = onlinePreference, cache = cache
        switch step {
        case .giveUp:
            failureDetail = reason
            tearDownItem()
            songFailed(MusicProviderError.invalidResponse(reason), run: run, message: L10n.text("Playback stopped, and no other channel could continue it."))
        case .refresh(let candidate), .switchTo(let candidate):
            let next = UUID(); generation = next
            phase = .resolving
            task = Task {
                do {
                    var chosen = try await resolver.refresh(candidate, track: track, preference: preference, cache: cache,
                                                            requireCompleteLossless: preference == .losslessOnly)
                    guard self.generation == next else { return }
                    chosen.untried = self.alternatives.filter { $0 != candidate }
                    self.record(chosen.attempts)
                    if candidate == selection.candidate || MusicRecovery.canContinue(at: at, from: previous, to: chosen.probe) {
                        self.start(chosen, at: at >= 1 ? at : nil, run: next)
                    } else {
                        // Another version must not take over at the same second: the viewer decides.
                        self.tearDownItem()
                        self.selection = chosen
                        self.fail(MusicProviderError.differentRecording(chosen.probe.duration ?? 0),
                                  message: L10n.text("The other channel has a different version. Choose a channel to continue."))
                    }
                } catch {
                    guard self.generation == next else { return }
                    self.record([MusicAttempt(candidate: candidate, outcome: .failed(MusicProviderError(error)), seconds: 0)])
                    self.playbackFailedAgain(candidate, reason: MusicProviderError(error).detail, run: next)
                }
            }
        }
    }

    private func playbackFailedAgain(_ candidate: MusicCandidate, reason: String, run: UUID) {
        guard var selection else { return }
        selection.candidate = candidate
        self.selection = selection
        playbackFailed(reason, run: run)
    }

    private func fail(_ error: MusicProviderError, message: String? = nil) {
        startWatch?.cancel()
        failureDetail = failureDetail ?? error.detail
        phase = .failed(message ?? error.localizedDescription)
        // Another version of the song waiting for the listener's choice is not a failure.
        let expected: Bool
        // Nor is having no music channel at all: the listener's subscriptions list none, and the message says so.
        switch error { case .differentRecording, .cancelled, .noChannels: expected = true; default: expected = false }
        Diagnostics.shared.record(expected ? .warning : .error, "music", "failed provider=\(selection?.candidate.provider.rawValue ?? "-"): \(error.detail)")
    }

    private func record(_ new: [MusicAttempt]) {
        for attempt in new {
            if let index = attempts.firstIndex(where: { $0.candidate == attempt.candidate }) { attempts[index] = attempt } else { attempts.append(attempt) }
        }
    }

    private func tick(_ time: CMTime) {
        guard time.seconds.isFinite, track != nil, seekingTo == nil, !cued else { return }
        position = time.seconds
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0, duration != itemDuration {
            let learned = duration == nil
            duration = itemDuration
            if learned, selection != nil, track?.needsCatalogMatch == true { findCover() }
        }
        // A FLAC stream seeked without exact timing runs its clock ahead of the sound, past the song's length, and
        // never posts its end (#2346, #2605): once the clock is further past it than it can lead, the song is over.
        // With the sound placed after the seek, by where the sound is: a clock ahead of it would cut the song's last seconds.
        if clockMayPassEnd, phase == .playing, MusicQueue.isPastEnd(position: position - soundLag, duration: duration) {
            Diagnostics.shared.record(.warning, "music", String(format: "clock at %.1fs (sound %+.1fs), past the end at %.1fs: the song ends here",
                                                                position, -soundLag, duration ?? 0.0))
            songEnded(run: generation)
            return
        }
        retryLyricsWithDuration()
        if sourceStream != nil, let track, lyricsFor != track.id, let duration { loadSourceLyrics(for: track, duration: duration) }
        saveResumePoint(force: false)
        skipIfDue(time.seconds)
        prepareNextIfDue()
        keepIfDue()
        sound.follow(player.currentItem)
        crossfadeIfDue()
        if !scrobbled, let track, track.ids[.server] != nil, MusicServerScrobble.isDue(position: position, duration: duration) {
            scrobbled = true
            MusicServerLibrary.shared.scrobble(track, submission: true)
        }
        // Counted for Popular Songs on Yingxia once 2% of it played, as a title for its audience (MusicCommunityViews.swift).
        if !listenCounted, let track, let duration, duration > 0, position >= duration * MusicListenReporter.minimumProgress / 100 {
            listenCounted = true
            MusicListenReporter.shared.played(track)
        }
        #if DEBUG
        qaSeekNearEnd()
        #endif
    }

    /// A song that played on for a while goes to the song cache (#7151), once per play.
    private func keepIfDue() {
        guard !cacheAsked, phase == .playing, position >= MusicSongCache.playedSeconds, let selection else { return }
        cacheAsked = true
        MusicSongCache.shared.keep(selection)
    }

    #if DEBUG
    /// `-qaMusicNearEnd <s>` jumps to `s` seconds before the end once in each play of a song, so a QA run reaches song
    /// ends, Repeat and the next song in seconds.
    @ObservationIgnored private var qaNearEndDone = false
    private func qaSeekNearEnd() {
        let before = UserDefaults.standard.double(forKey: "qaMusicNearEnd")
        guard before > 0, !qaNearEndDone, phase == .playing, let duration, duration > before + 2, position < duration - before - 1 else { return }
        qaNearEndDone = true
        Diagnostics.shared.record(.info, "music", String(format: "qa seek to %.0fs of %.0fs", duration - before, duration))
        seek(to: duration - before)
    }
    #endif

    /// The book's intro skipped as a chapter starts, and its outro as the end: the next chapter, as when one ends.
    /// Once each per chapter, so going back into either plays it (`EpisodeSkipPass`). Only while sound plays: not
    /// before a saved place is reached, nor during a seek.
    private func skipIfDue(_ time: Double) {
        guard skipSettings.enabled, skipSettings.hasTimes, sourceStream != nil, phase == .playing, !editingSkip,
              let length = player.currentItem?.duration.seconds else { return }
        guard let target = skipPass.target(time: time, duration: length, playing: player.rate > 0, settings: skipSettings) else { return }
        if target < length - 1 {
            Diagnostics.shared.record(.info, "music", "skip intro from=\(Int(time)) to=\(Int(target))")
            seek(to: target)
        } else {
            Diagnostics.shared.record(.info, "music", "skip outro at=\(Int(time))")
            songEnded(run: generation)
        }
    }

    /// Whether the book playing keeps intro and outro times: a source's, not a song.
    var canSkip: Bool { track?.source.map { !$0.isRadio } ?? false && sourceStream != nil }
    var skipPosition: Double { position }
    var skipDuration: Double { duration ?? 0 }

    func beginEditingSkip() {
        editingSkip = true
        resumeAfterEditing = isPlaying
        if resumeAfterEditing { pause() }
    }

    func endEditingSkip() {
        editingSkip = false
        if resumeAfterEditing { toggle() }
        resumeAfterEditing = false
    }

    /// Saves the book's times, for all its chapters.
    func applySkipSettings(_ settings: EpisodeSkipSettings) {
        guard let source = track?.source else { return }
        settings.save(scope: source.context.id, defaults: skipDefaults())
        skipSettings = settings
        skipPass = EpisodeSkipPass()
    }

    /// The intro ends, or the outro starts, where the sound is now (Apple TV, which has no keyboard for a time).
    func markSkip(intro: Bool) {
        guard let settings = skipSettings.marking(intro: intro, at: currentSeconds, duration: skipDuration) else { return }
        applySkipSettings(settings)
    }

    /// Saves where listening is every few seconds of playback, and at once on pause and stop.
    private func saveResumePoint(force: Bool) {
        guard let queue else { return }
        guard force || abs(position - lastSavedPosition) >= 5 else { return }
        lastSavedPosition = position
        library.saveResumePoint(MusicResumePoint(queue: queue, position: position, shuffled: shuffled, unshuffled: unshuffled))
        if let source = queue.current?.source { recordSource?(source, position, duration ?? 0) }
    }

    private func statusChanged(_ status: AVPlayer.TimeControlStatus) {
        guard track != nil, !cued else { return }
        switch status {
        case .playing:
            if !sleepFade.isActive, sleepFadeRevision != nil { cancelSleepFade() }
            if phase == .loading || phase == .paused { phase = .playing; startWatch?.cancel() }
            if let set = streamSetAt {
                streamSetAt = nil
                Diagnostics.shared.record(.info, "music", String(format: "sound after %.1fs (stream %.1fs) at %.0fs", Date().timeIntervalSince(requestedAt), Date().timeIntervalSince(set), position))
            }
            if !recordedPlay, let track {
                recordedPlay = true; consecutiveFailures = 0; budgetWaits = nil; notice = nil
                // A source's episodes are kept under their book in the playback history instead.
                if let collection = queue?.collection { library.recordPlay(collection) } else if track.source == nil { library.recordPlay(track) }
                // Now playing on the listener's server.
                if track.ids[.server] != nil { MusicServerLibrary.shared.scrobble(track, submission: false) }
            }
        case .waitingToPlayAtSpecifiedRate:
            if phase == .playing { phase = .loading }
            watchForStallAtEnd()
        case .paused:
            // Only when it still is: the status comes through a task, and the one from a song's end lands after
            // Repeat has started it again, which read as the system pausing it (#2605).
            if phase == .playing, player.timeControlStatus == .paused {
                Diagnostics.shared.record(.info, "music", String(format: "paused without the viewer at %.1fs", currentSeconds))
                phase = .paused; interruption.systemPaused()
            }
        @unknown default: break
        }
    }

    /// Ends the song when the player waits at its very end and no sound comes (`MusicQueue.isAtEnd`, #3677, #3678).
    private func watchForStallAtEnd() {
        endWatch?.cancel()
        let run = generation
        endWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MusicQueue.endStallWait))
            guard let self, !Task.isCancelled, self.generation == run, self.phase == .loading, self.seekingTo == nil,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  MusicQueue.isAtEnd(position: self.currentSeconds, duration: self.duration) else { return }
            Diagnostics.shared.record(.warning, "music", String(format: "stuck at %.1fs of %.1fs: the song ends here", self.currentSeconds, self.duration ?? 0.0))
            self.songEnded(run: run)
        }
    }

    #if os(tvOS)
    /// The TV's screen saver starting broke the music off for a moment (#2397), and an Apple TV left alone dims to it
    /// mid-song. The video player's AVPlayer holds it off for a film by itself, but not for sound alone, so hold it
    /// while a song plays or the next one is found, and let it go when the music pauses, stops or fails, and in the
    /// background. Nothing else on Apple TV sets the idle timer, so this doesn't undo another hold.
    private func holdScreenSaver() {
        let hold = !inBackground && (phase == .playing || phase == .loading || phase == .resolving)
        guard hold != holdsScreenSaver else { return }
        holdsScreenSaver = hold
        var disabled = hold
        #if DEBUG
        // `-qaKeepAwake 1` keeps a QA Apple TV awake whatever plays (QALaunch).
        disabled = disabled || UserDefaults.standard.bool(forKey: "qaKeepAwake")
        #endif
        UIApplication.shared.isIdleTimerDisabled = disabled
        Diagnostics.shared.record(.info, "music", hold ? "holds the screen saver off" : "lets the screen saver come")
    }
    #endif

    #if !os(macOS)
    private func interrupted(began: Bool, mayResume: Bool) {
        if began {
            interruption.began(playing: phase == .playing || phase == .loading)
            return
        }
        let paused = phase == .paused || phase == .loading && player.timeControlStatus == .paused
        guard interruption.ended(shouldResume: mayResume, paused: paused), track != nil, hasStream else { return }
        Diagnostics.shared.record(.info, "music", "plays again after an interruption")
        activateAudioSession(); player.play(); phase = .loading
    }
    #endif

    private func tearDownItem() {
        artworkTask?.cancel()
        landingTask?.cancel(); landingTask = nil
        soundLag = 0
        endWatch?.cancel(); endWatch = nil
        cancelSleepFade()
        // A seek lands through the item it was made on. Replacing that item while the seek is out leaves its
        // completion to be dropped, since the generation has moved on, so clear it here or the clock stays
        // stopped for the rest of the session (#2349).
        seekingTo = nil
        itemObservation = nil; pictureObservation = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        endTail(quick: true)
        sound.finish(player.currentItem)
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - Crossfade (#4480)

    /// The next song is set on its own player a little before the fade; at the fade the queue moves on to it, and this
    /// song fades out under it on the old player. Only songs (not a source's chapters), not Repeat One, not between
    /// tracks of an album played in order, not when the Sleep Timer stops at this song's end, and only into a song
    /// ready by then: one that isn't starts when this one ends, as without crossfade, so a song's end that stalls still
    /// counts as its end (#3779).
    private func crossfadeIfDue() {
        let settings = sound.settings
        guard settings.crossfade, phase == .playing, seekingTo == nil, !cued, sleepFadeRevision == nil, !SleepTimer.shared.endsWithItem,
              let track, let queue, selection != nil, let next = upcoming, let duration,
              let item = player.currentItem, let tap = sound.tap(for: item), tap.prepared,
              MusicCrossfade.applies(current: track, next: next, queue: queue, shuffled: shuffled, repeatOne: activeRepeat == .one,
                                     duration: duration, seconds: settings.crossfadeSeconds) else { return }
        let seconds = settings.crossfadeSeconds
        // Made once an early start could come: silence counts from `quietWindow` before the planned fade.
        let makeFrom = duration - seconds - MusicCrossfade.quietWindow - MusicCrossfade.preroll
        if position < makeFrom - 10 { dropIncoming(); return }
        discardStaleQuality()
        if incoming?.trackID != next.id, position >= makeFrom { makeIncoming(next, seconds: seconds) }
        // The time the tap has processed to runs ahead of what is heard: the fade starts there, never on sound
        // already gone out at full level.
        let now = tap.processor.processedTime ?? position
        guard let incoming, incoming.trackID == next.id, incoming.ready, incoming.item.status == .readyToPlay,
              let start = MusicCrossfade.start(duration: duration, seconds: seconds, quietSince: tap.processor.quietSince, now: now)
        else { return }
        let length = min(seconds, max(0.5, duration - start))
        tap.processor.fadeOut(from: start, over: length)
        incoming.fading = length
        incoming.outgoing = tap
        Diagnostics.shared.record(.info, "music", String(format: "crossfade at %.1fs of %.1fs over %.1fs%@", start, duration, length,
                                                         start < duration - seconds - 0.5 ? " (quiet end)" : ""))
        // The crossfade is this song's natural end, a few seconds early: an item-count timer counts
        // it down here, since `songEnded` never fires for it. The last song is held back above
        // (`endsWithItem`), so this only ever counts down to one still to go, never stops playback.
        advance(resettingFailures: true)
        // `track` is still the song fading out; `self.track` is the queue's, moved on.
        if self.track?.id != track.id { _ = SleepTimer.shared.itemEnded() }
    }

    /// The next song on its own player, paused, its tap fading it in from its first sound. Needs its channel found
    /// (`prepared`) or its file downloaded; otherwise tried again on the next tick.
    private func makeIncoming(_ next: MusicTrack, seconds: Double) {
        dropIncoming()
        let selection: MusicPlaybackSelection, cache: MusicStreamCache
        let downloaded = MusicDownloadLibrary.shared.localSelection(for: next)
        let quality = onlinePreference
        if let saved = downloaded ?? MusicSongCache.shared.selection(for: next, preference: quality) {
            selection = saved; cache = MusicStreamCache()
        } else if let prepared, prepared.usable(for: next.id) {
            selection = prepared.selection; cache = prepared.cache
        } else { return }
        let stream = selection.stream
        let made = Self.makeItem(url: stream.url, headers: stream.headers, precise: selection.probe.format.codec.needsPreciseTiming)
        guard let tap = sound.makeTap(for: made.item, track: next, duration: selection.probe.duration ?? next.duration) else { return }
        tap.processor.fadeIn(over: seconds)
        let player = AVPlayer()
        player.allowsExternalPlayback = false
        player.volume = Float(volume)
        player.defaultRate = 1
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaMute") { player.isMuted = true }
        #endif
        let handoff = MusicCrossfadeHandoff(trackID: next.id, selection: selection, cache: cache, player: player, item: made.item,
                                            tap: tap, mayPassEnd: made.mayPassEnd)
        handoff.quality = next.isOwn || downloaded != nil ? nil : quality
        incoming = handoff
        // Set on its player it loads and buffers while paused; the tap goes on before it plays.
        player.replaceCurrentItem(with: made.item)
        handoff.task = Task { [weak self, weak handoff] in
            guard let self, let handoff else { return }
            // A stream the tap can't reach (HLS) can't fade in: it waits for this song's end instead.
            let tapped = await self.sound.install(tap, on: handoff.item, url: stream.url)
            guard !Task.isCancelled else { return }
            handoff.ready = tapped
            Diagnostics.shared.record(.info, "music", "crossfade: next song \(tapped ? "ready" : "not tappable")")
        }
    }

    private func dropIncoming() {
        guard let handoff = incoming else { return }
        incoming = nil
        handoff.task?.cancel()
        handoff.player.pause()
        handoff.player.replaceCurrentItem(with: nil)
        sound.finish(handoff.item)
    }

    /// The crossfade's song, when it is the one to play now, from its start, and ready; dropped otherwise.
    private func takeIncoming(for trackID: String, at resumeAt: Double?) -> MusicCrossfadeHandoff? {
        guard let handoff = incoming else { return nil }
        guard handoff.trackID == trackID, resumeAt == nil, handoff.ready, handoff.item.status == .readyToPlay else {
            dropIncoming()
            return nil
        }
        incoming = nil
        return handoff
    }

    /// The crossfade's song becomes the session's player. The old player plays its fade out and is let go, or, when
    /// the song ended before a fade (the next song only became ready then), stops now and the new one starts without
    /// fading in.
    private func retirePlayer(for handoff: MusicCrossfadeHandoff) {
        artworkTask?.cancel()
        endWatch?.cancel(); endWatch = nil
        cancelSleepFade()
        seekingTo = nil
        itemObservation = nil; pictureObservation = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        endTail(quick: true)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil; rateObservation = nil
        let old = player
        sound.finish(old.currentItem)
        if handoff.fading > 0, let outgoing = handoff.outgoing {
            tail = old; tailTap = outgoing
            let wait = handoff.fading + 1
            tailEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.endTail(quick: false)
            }
        } else {
            old.pause()
            old.replaceCurrentItem(with: nil)
            handoff.tap.processor.fadeIn(over: 0)
        }
        player = handoff.player
        configurePlayer()
    }

    /// Lets the fading song go: once its fade is over, or, `quick`, now (a skip, pause or seek), faded away within
    /// 80 ms from wherever its fade is rather than cut, which would click.
    private func endTail(quick: Bool) {
        tailEnd?.cancel(); tailEnd = nil
        guard let tail else { return }
        self.tail = nil
        let tap = tailTap; tailTap = nil
        if quick, tail.rate > 0, let tap, let at = tap.processor.processedTime {
            tap.processor.fadeAway(at: at, within: 0.08)
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                tail.pause(); tail.replaceCurrentItem(with: nil)
            }
        } else {
            tail.pause(); tail.replaceCurrentItem(with: nil)
        }
    }

    // MARK: - Quality (#4882)

    /// Plays this song at another quality, from the same second when it is the same recording. The song plays on while
    /// the channels are asked, and stays as it is when none has it at that quality. Not for a downloaded song, which is
    /// its file.
    func playQuality(_ preference: MusicQualityPreference) {
        guard let track, track.source == nil, let current = selection, !current.stream.url.isFileURL else { return }
        qualityTask?.cancel()
        changingQuality = true
        let resolver = MusicResolver(preferences: preferences), cache = MusicStreamCache(), trackID = track.id, run = generation
        Diagnostics.shared.record(.info, "music", "quality asked: \(preference.rawValue)")
        qualityTask = Task { [weak self] in
            let found = try? await resolver.select(track, preference: preference, cache: cache,
                                                   hedgeSlowLX: true)
            guard let self, !Task.isCancelled, self.track?.id == trackID, let playing = self.selection else { return }
            self.changingQuality = false
            // Paused, or superseded by a channel choice / another song, while resolving: the answer is
            // stale and must not restart or override what the listener did since.
            guard self.generation == run, self.phase == .playing || self.phase == .loading else { return }
            guard let found, found.stream.url != playing.stream.url,
                  !(preference.wantsLossless && !found.probe.format.isLossless) else {
                self.flash(found == nil || preference.wantsLossless ? L10n.text("No channel has this song in that quality.")
                                                                    : L10n.text("Already playing in that quality."))
                return
            }
            let at = self.currentSeconds
            self.cache = cache
            self.record(found.attempts)
            self.start(found, at: MusicRecovery.canResume(from: playing.probe, to: found.probe) && at > 1 ? at : nil, run: self.generation)
        }
    }

    /// Whether this song can be played at another quality: a channel's stream, not a file or a source's.
    var offersQuality: Bool {
        #if DEBUG
        // `-qaMusicQuality 1`: the entry for the QA demo's local songs too, for screenshots of the menu.
        if MusicQADemo.count > 0, UserDefaults.standard.bool(forKey: "qaMusicQuality") { return track != nil }
        #endif
        return track?.source == nil && selection.map { !$0.stream.url.isFileURL } == true
    }

    #if os(tvOS)
    /// The media box on Apple TV shows the cover from the item's artwork metadata, which `metadata(for:)` cannot
    /// fill: the cover loads over the network. Fetch it and add it to the item once it arrives, so the box shows
    /// the album cover instead of a blank area (#2640). The small app icon in the corner is the system's own
    /// badge and may remain.
    private func loadArtwork(for track: MusicTrack, item: AVPlayerItem, run: UUID) {
        artworkTask?.cancel()
        guard let url = track.artwork else { return }
        artworkTask = Task { [weak self, weak item] in
            guard let bitmap = await PosterPalette.image(url), !Task.isCancelled,
                  // JPEG: a cover encodes several times faster than as PNG, and this runs on the main actor.
                  let data = UIImage(cgImage: bitmap).jpegData(compressionQuality: 0.85),
                  let self, self.generation == run, let item, player.currentItem === item else { return }
            let artwork = AVMutableMetadataItem()
            artwork.identifier = .commonIdentifierArtwork
            artwork.value = data as NSData
            artwork.extendedLanguageTag = "und"
            item.externalMetadata = (item.externalMetadata ?? []) + [artwork.copy() as! AVMetadataItem]
        }
    }

    private static func metadata(for track: MusicTrack) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value, !value.isEmpty else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item.copy() as? AVMetadataItem
        }
        return [entry(.commonIdentifierTitle, track.title), entry(.commonIdentifierArtist, track.artistLine),
                entry(.commonIdentifierAlbumName, track.album)].compactMap { $0 }
    }
    #endif

    private func activateAudioSession() {
        #if !os(macOS)
        // Play Alongside Other Apps (#8266): mix instead of interrupting, when the listener asked for it.
        // Respect Silent Switch (#7707) picks the category that obeys the switch, mixing still if asked.
        try? SilentSwitch.session(movie: false, mixesWithOthers: sound.settings.mixWithOthers).apply()
        try? AVAudioSession.sharedInstance().setActive(true)
        // Beside the video player's line, for reports of video far louder than music (#5314, #5768).
        Diagnostics.shared.record(.info, "music", "audio start player=\(player.volume) route=\(PlaybackSession.audioRoute())\(PlaybackSession.audioLevels())")
        #endif
    }
}

enum MusicNowPlayingPanel: Hashable { case lyrics, queue }


/// Background time for work that must finish while the app is off screen and silent. Held until `release`, or until
/// the system ends it (about 30 seconds).
@MainActor final class BackgroundGrace {
    #if !os(macOS)
    private let name: String
    private var task: UIBackgroundTaskIdentifier = .invalid
    init(name: String) { self.name = name }
    func hold() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.release() }
        }
    }
    func release() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
    #else
    init(name: String) {}
    func hold() {}
    func release() {}
    #endif
}


/// The next song's player, item and tap, made before a crossfade (`MusicPlaybackSession.makeIncoming`).
@MainActor private final class MusicCrossfadeHandoff {
    let trackID: String
    let selection: MusicPlaybackSelection
    let cache: MusicStreamCache
    let player: AVPlayer
    let item: AVPlayerItem
    let tap: MusicAudioTap
    let mayPassEnd: Bool
    var quality: MusicQualityPreference?
    /// The tap is on, so the song can fade in.
    var ready = false
    var task: Task<Void, Never>?
    /// Set when the fade starts: its length, and the outgoing song's tap.
    var fading = 0.0
    var outgoing: MusicAudioTap?

    init(trackID: String, selection: MusicPlaybackSelection, cache: MusicStreamCache, player: AVPlayer, item: AVPlayerItem,
         tap: MusicAudioTap, mayPassEnd: Bool) {
        self.trackID = trackID; self.selection = selection; self.cache = cache; self.player = player; self.item = item
        self.tap = tap; self.mayPassEnd = mayPassEnd
    }
}


/// Carries the channels tried out of a failed selection, synchronously (#6969).
private final class MusicAttemptsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [MusicAttempt] = []
    var value: [MusicAttempt] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
