#if os(iOS)
import AVFoundation
import MediaPlayer
import TVCore
import UIKit

extension Store {
    /// The one store, which the Lock Screen controls reach outside any view.
    static let shared = Store()
}

/// The song playing, and its controls, on the Lock Screen, in Control Center, on headphones and
/// in the car's own Now Playing screen. Music holds the system's Now Playing
/// while it has a song and no video plays; the video player uses it otherwise.
@MainActor final class MusicRemoteControl {
    static let shared = MusicRemoteControl(store: .shared)

    private let store: Store
    private var active = false
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artworkURL: URL?
    /// Made once per cover: every new artwork object makes the Dynamic Island animate the cover again (#4099).
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
     private var marqueeTask: Task<Void, Never>?
     private var marqueeKey: String?
     private var marqueeOffset = 0
     private var marqueeLastElapsed = 0.0
     private var marqueeWasSeeking = false
     private var marqueeStepped = false
     private var marqueeCachedPlan: MarqueePlan?
     private var marqueeShortKey: String?
     private var marqueeScheduledKey: String?
     private var marqueeScheduledOffset = -1
     private var marqueeScheduledRate = 0.0
     private var marqueeGeneration = 0
    /// Music Settings › Lyrics in Now Playing (#5249): the line being sung as the title in the car and on the Lock
    /// Screen. Off unless the listener turns it on; off, the info is what it always was.
    nonisolated static let lyricLineKey = "musicLyricsInNowPlaying"
    nonisolated static let lyricModeKey = "musicLyricsInNowPlayingMode"
    // Width budget for slicing a long line in Scrolling mode, at the
    // title's 17pt semibold. No CarPlay scene/entitlement and Now Playing
    // exposes no title width, so this is a fixed budget: 187pt = eleven
    // Chinese characters, as the reporter's car shows. Narrower cars may
    // ellipsize the last character; wider ones still show eleven.
    static let carTitleWidth: CGFloat = 187
    /// Changes when the switch does, so the info follows at once.
    private let lyricLineSetting = StoredSettingSignal.signal(for: MusicRemoteControl.lyricLineKey, in: .standard)
    private let lyricModeSetting = StoredSettingSignal.signal(for: MusicRemoteControl.lyricModeKey, in: .standard)
    /// The last state written while the lyric line shows: the line watches the position, which ticks four times a
    /// second, but the info only needs rewriting when the line or anything else changes.
    private var written: State?
    private var writtenArtwork: ObjectIdentifier?
    private var routeObserver: NSObjectProtocol?
    private var isCar = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }

    private init(store: Store) {
        self.store = store
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                let isCar = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
                if self?.isCar != isCar { self?.isCar = isCar; self?.update() }
            }
        }
        update()
        observe()
    }

    /// What the Now Playing info depends on. The position is read when it is written, not
    /// watched: the system runs the clock on from the elapsed time and the rate.
    private struct State: Equatable {
        var track: String?
        var phase: MusicPlaybackSession.Phase
        var duration: Double?
        var index: Int?
        var count: Int
        var seekingTo: Double?
        var video: Bool
        var repeatMode: MusicRepeatMode
        var shuffled: Bool
        /// Liked (#5822), which the Lock Screen's heart shows and the row's own heart changes.
        var liked: Bool
        var advances: Bool
        var rate: Double
        var lyrics: String?
        /// Lyrics in Now Playing is on, and the line being sung (nil between lines and for lyrics without times).
        var showsLine: Bool
        var line: String?
        var lyricMode: String?
        var isCar: Bool
    }

    private var state: State {
        let music = store.music
        return State(track: music.track?.id, phase: music.phase, duration: music.duration, index: music.queue?.index,
                     count: music.queue?.tracks.count ?? 0, seekingTo: music.seekingTo, video: store.playing != nil,
                     repeatMode: music.activeRepeat, shuffled: music.shuffled,
                     liked: music.track.map { store.favorites.contains(.music($0)) } ?? false, advances: music.canAdvance,
                     rate: music.playbackRate, lyrics: music.lyrics?.plainText, showsLine: showsLine, line: showsLine ? line(music) : nil,
                     lyricMode: UserDefaults.standard.string(forKey: Self.lyricModeKey), isCar: isCar)
    }

    private var showsLine: Bool {
        lyricLineSetting.track()
        lyricModeSetting.track()
        return UserDefaults.standard.bool(forKey: Self.lyricLineKey)
    }

    /// The line being sung. Only read while the switch is on: reading it watches the position.
    private func line(_ music: MusicPlaybackSession) -> String? {
        guard let lyrics = music.lyrics, lyrics.synced, let index = music.currentLyric, lyrics.lines.indices.contains(index) else { return nil }
        let text = lyrics.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard UserDefaults.standard.string(forKey: Self.lyricModeKey) == "scrolling" else { return text }
         // Slice by measured font width against the width budget.
        guard isCar else { return text }
        guard music.lyricsTime.isFinite,
            music.seekingTo?.isFinite ?? true,
            let plan = marqueePlan(music) else { return text }
      // lyricsTime (with offset), not position, matches plan.start.
        let elapsed = music.lyricsTime - plan.start
        let rate = music.playbackRate.isFinite && music.playbackRate > 0 ? music.playbackRate : 1
        if let seekingTo = music.seekingTo {
            marqueeWasSeeking = true
            marqueeStepped = false
            marqueeOffset = plan.initialOffset(at: music.lyricsTime)
            marqueeLastElapsed = elapsed
            marqueeTask?.cancel()
            marqueeTask = nil
            marqueeScheduledKey = nil
        } else if marqueeKey != plan.key || marqueeWasSeeking || elapsed < marqueeLastElapsed - 0.5 || elapsed > marqueeLastElapsed + max(1.5, rate * 0.75) {
            marqueeWasSeeking = false
            marqueeStepped = false
            marqueeOffset = plan.initialOffset(at: music.lyricsTime)
            marqueeLastElapsed = elapsed
            marqueeTask?.cancel()
            marqueeTask = nil
            marqueeScheduledKey = nil
        } else {
            marqueeLastElapsed = max(marqueeLastElapsed, elapsed)
        }
        marqueeKey = plan.key
        return marqueeSlice(plan, offset: marqueeOffset)
    }

    private struct MarqueePlan {
        let key: String
        let characters: [Character]
        let maxOffset: Int
        let start: Double
        let startHold: Double
        let stepInterval: Double

        func initialOffset(at lyricsTime: Double) -> Int {
            let elapsed = lyricsTime - start
            guard elapsed.isFinite, elapsed > startHold else { return 0 }
            guard elapsed < startHold + stepInterval * Double(maxOffset) else { return maxOffset }
            return min(Int((elapsed - startHold) / stepInterval), maxOffset)
        }
    }

    private func marqueeWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]).width
    }

    private func marqueePlan(_ music: MusicPlaybackSession) -> MarqueePlan? {
        guard isCar, UserDefaults.standard.string(forKey: Self.lyricModeKey) == "scrolling", let lyrics = music.lyrics, lyrics.synced, let index = music.currentLyric, lyrics.lines.indices.contains(index) else { return nil }
        let text = lyrics.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let start = lyrics.lines[index].time
        let rawEnd = lyrics.lines[index].endTime ?? (index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].time : start + 4)
        guard start.isFinite, rawEnd.isFinite else { return nil }
        let rateBucket = music.playbackRate.isFinite && music.playbackRate > 0 ? (music.playbackRate * 20).rounded(.up) / 20 : 1
        guard text.utf8.count <= 3072 else {
            marqueeShortKey = "\(music.queue?.index ?? -1)|\(music.track?.id ?? "")|\(index)|\(start)|\(rawEnd)|\(text.utf8.count)"
            return nil
        }
        let key = "\(music.queue?.index ?? -1)|\(music.track?.id ?? "")|\(music.track?.title ?? "")|\(music.track?.artistLine ?? "")|\(music.track?.album ?? "")|\(music.track?.duration ?? -1)|\(index)|\(start)|\(rawEnd)|\(rateBucket)|\(text)"
        if let cached = marqueeCachedPlan, cached.key == key { return cached }
        if marqueeShortKey == key { return nil }
        let characters = Array(text)
        guard characters.count <= 1024 else { marqueeShortKey = key; return nil }
        let totalWidth = marqueeWidth(text)
        guard totalWidth.isFinite, totalWidth > Self.carTitleWidth else { marqueeShortKey = key; return nil }
        var low = 0
        var high = characters.count - 1
        while low < high {
            let mid = (low + high) / 2
            if marqueeWidth(String(characters[mid...])) <= Self.carTitleWidth { high = mid } else { low = mid + 1 }
        }
        let maxOffset = low
        guard maxOffset > 0 else { marqueeShortKey = key; return nil }
        let end = rawEnd > start ? rawEnd : start + 4
        let duration = end - start
        let startHold = min(0.6, duration * 0.15)
        let endHold = min(0.8, duration * 0.2)
        let active = duration - startHold - endHold
        guard duration > 0, active > 0 else { marqueeShortKey = key; return nil }
        // Step one character at a time, and only when that can reach the
        // tail within the line while updating at most 50 times a second
        // in real time at the current rate. Otherwise show the whole line
        // rather than skip characters or update faster.
        guard Double(maxOffset) * 0.02 * rateBucket <= active else { marqueeShortKey = key; return nil }
        let stepInterval = min(0.45, active / Double(maxOffset))
        let plan = MarqueePlan(key: key, characters: characters, maxOffset: maxOffset, start: start, startHold: startHold, stepInterval: stepInterval)
        marqueeCachedPlan = plan
        return plan
    }

    private func marqueeSlice(_ plan: MarqueePlan, offset: Int) -> String {
        let offset = min(max(offset, 0), plan.maxOffset)
        var low = offset + 1
        var high = plan.characters.count
        while low < high {
            let mid = (low + high + 1) / 2
            if marqueeWidth(String(plan.characters[offset..<mid])) <= Self.carTitleWidth { low = mid } else { high = mid - 1 }
        }
        return String(plan.characters[offset..<low])
    }

    private func scheduleMarquee(_ music: MusicPlaybackSession, showsLine: Bool) {
        let currentPlan = showsLine ? marqueePlan(music) : nil
        guard music.phase == .playing, music.seekingTo == nil, music.lyricsTime.isFinite, music.playbackRate.isFinite, let plan = currentPlan, marqueeKey == plan.key, marqueeOffset < plan.maxOffset, music.playbackRate > 0 else {
            marqueeTask?.cancel()
            marqueeTask = nil
            marqueeScheduledKey = nil
            marqueeStepped = false
            marqueeGeneration += 1
            if currentPlan == nil { marqueeKey = nil; marqueeWasSeeking = false }
            return
        }
        let rate = music.playbackRate
        if marqueeTask != nil, marqueeScheduledKey == plan.key, marqueeScheduledOffset == marqueeOffset, marqueeScheduledRate == rate { return }
        marqueeTask?.cancel()
        marqueeTask = nil
        let rawDelay: Double
        if marqueeStepped { rawDelay = plan.stepInterval / rate } else {
            let elapsed = music.lyricsTime - plan.start
            let nextStep = plan.startHold + Double(marqueeOffset + 1) * plan.stepInterval
            rawDelay = max(0, nextStep - elapsed) / rate
        }
        marqueeStepped = false
        guard rawDelay.isFinite else { marqueeScheduledKey = nil; marqueeGeneration += 1; return }
        let delay = max(0.02, rawDelay)
        marqueeScheduledKey = plan.key
        marqueeScheduledOffset = marqueeOffset
        marqueeScheduledRate = rate
        marqueeGeneration += 1
        let generation = marqueeGeneration
        marqueeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.marqueeStep(plan, music, generation: generation)
        }
    }

    private func marqueeStep(_ plan: MarqueePlan, _ music: MusicPlaybackSession, generation: Int) {
        guard generation == marqueeGeneration, marqueeKey == plan.key else { return }
        marqueeTask = nil
        marqueeScheduledKey = nil
        guard music.phase == .playing, music.seekingTo == nil, music.lyricsTime.isFinite, marqueePlan(music)?.key == plan.key else {
            marqueeStepped = false
            update()
            return
        }
        marqueeOffset = min(marqueeOffset + 1, plan.maxOffset)
        marqueeStepped = true
        update()
    }

    private func cancelMarquee(clearKey: Bool) {
        marqueeTask?.cancel()
        marqueeTask = nil
        marqueeScheduledKey = nil
        marqueeStepped = false
        marqueeGeneration += 1
        if clearKey {
            marqueeKey = nil
            marqueeOffset = 0
            marqueeLastElapsed = 0
            marqueeWasSeeking = false
            marqueeCachedPlan = nil
            marqueeShortKey = nil
        }
    }

    private func observe() {
        withObservationTracking { _ = state } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
    }

    private func update() {
        let music = store.music, center = MPNowPlayingInfoCenter.default()
        guard let track = music.track, store.playing == nil else {
            if active {
                active = false
                for (command, target) in targets { command.removeTarget(target) }
                targets = []
                center.nowPlayingInfo = nil; written = nil; writtenArtwork = nil
                center.playbackState = .stopped
                // Clear the like button too: its target is gone, and leaving `isActive` set would show a
                // filled heart for a song that is no longer in Now Playing, e.g. while a video holds it.
                let commands = MPRemoteCommandCenter.shared()
                commands.likeCommand.isEnabled = false
                commands.likeCommand.isActive = false
            }
        cancelMarquee(clearKey: true)
        return
        }
        if !active { active = true; addTargets() }
        let current = state
        scheduleMarquee(music, showsLine: current.showsLine)
        // With the lyric line on, this runs on every tick of the position: nothing is written again until the line, the
        // cover or anything else of the state changes (a seek, a pause and a new speed all do). With it off nothing
        // is skipped, as before.
        if current.showsLine {
            if current == written, artwork.map(ObjectIdentifier.init) == writtenArtwork { return }
            written = current; writtenArtwork = artwork.map(ObjectIdentifier.init)
        } else {
            written = nil; writtenArtwork = nil
        }
        let commands = MPRemoteCommandCenter.shared()
        commands.nextTrackCommand.isEnabled = music.canAdvance
        // Repeat One and All show on the Lock Screen, in Control Center and in the car; not for an audiobook (#3907).
        commands.changeRepeatModeCommand.isEnabled = music.offersRepeat
        commands.changeRepeatModeCommand.currentRepeatType = switch music.activeRepeat {
        case .off: .off
        case .all: .all
        case .one: .one
        }
        commands.changeShuffleModeCommand.currentShuffleType = music.shuffled ? .items : .off
        // The heart some systems draw beside the transport (#5822), as Apple Music's: filled when the song is liked.
        commands.likeCommand.isEnabled = true
        commands.likeCommand.isActive = current.liked
        commands.previousTrackCommand.isEnabled = true

        // CarPlay shows no lyrics of its own, so with Lyrics in Now Playing on the line being sung takes the title's
        // place there and on the Lock Screen, with the song and artist under it (#5249).
        let line = current.line
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: line ?? track.title,
            MPMediaItemPropertyArtist: line == nil ? track.artistLine : track.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: music.seekingTo ?? music.position,
            // An audiobook at 1.5x moves the Lock Screen's progress at 1.5x too, not ahead in jumps (#2540).
            MPNowPlayingInfoPropertyPlaybackRate: music.phase == .playing ? music.playbackRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: music.playbackRate,
        ]
        if let lyrics = music.lyrics?.plainText, !lyrics.isEmpty {
            info[MPMediaItemPropertyLyrics] = lyrics
        }
        if line != nil { info[MPMediaItemPropertyAlbumTitle] = track.artistLine }
        else if let album = track.album ?? music.queue?.source { info[MPMediaItemPropertyAlbumTitle] = album }
        if let duration = music.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let queue = music.queue, queue.tracks.count > 1 {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queue.index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.tracks.count
        }
        if track.artwork != artworkURL { loadArtwork(track.artwork) }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        center.playbackState = switch music.phase {
        case .playing: .playing
        case .idle: .stopped
        default: .paused
        }
    }

    private func loadArtwork(_ url: URL?) {
        artworkURL = url; artwork = nil
        artworkTask?.cancel()
        guard let url else { return }
        artworkTask = Task { [weak self] in
            // Sources hand out covers about 300 pixels on a side, soft on the Lock Screen: ask for the
            // size the Now Playing screen shows (`MusicArtwork`), which also finds its copy already decoded.
            let side = MusicArtwork.side(nil)
            let large = MusicCovers.upscaled(url, side: side) ?? url
            var image = await PosterPalette.image(large, pixels: side)
            if image == nil, large != url, !Task.isCancelled { image = await PosterPalette.image(url, pixels: side) }
            guard let bitmap = image, !Task.isCancelled, let self, self.artworkURL == url else { return }
            self.artwork = Self.artwork(UIImage(cgImage: bitmap))
            self.update()
        }
    }

    /// MediaPlayer asks for the image on its own queue: a closure made on the main actor would
    /// trap there, checking it runs on the main thread.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func addTargets() {
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MusicPlaybackSession, MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] event in
                MainActor.assumeIsolated {
                    guard let music = self?.store.music, music.track != nil else { return .noActionableNowPlayingItem }
                    return action(music, event)
                }
            }
            targets.append((command, target))
        }
        on(commands.playCommand) { music, _ in
            if music.phase != .playing && music.phase != .loading { music.toggle() }
            return .success
        }
        on(commands.pauseCommand) { music, _ in music.pause(); return .success }
        on(commands.togglePlayPauseCommand) { music, _ in music.toggle(); return .success }
        on(commands.nextTrackCommand) { music, _ in
            guard music.canAdvance else { return .noSuchContent }
            music.next(); return .success
        }
        on(commands.previousTrackCommand) { music, _ in music.previous(); return .success }
        // The car's and the Lock Screen's repeat and shuffle buttons (#1281).
        on(commands.changeRepeatModeCommand) { music, event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: MusicRepeatMode = switch event.repeatType {
            case .one: .one
            case .all: .all
            default: .off
            }
            music.setRepeat(mode)
            return .success
        }
        on(commands.changeShuffleModeCommand) { music, event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            music.setShuffle(event.shuffleType != .off)
            return .success
        }
        // One tap on the Lock Screen's heart, without opening the app (#5822). The page's own heart is the same call,
        // so a song starred on a server is starred there (`Favorites.musicToggled`).
        commands.likeCommand.isEnabled = true
        let likeTarget = commands.likeCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let track = self.store.music.track else { return .noActionableNowPlayingItem }
                self.store.favorites.toggle(.music(track))
                return .success
            }
        }
        targets.append((commands.likeCommand, likeTarget))
        on(commands.changePlaybackPositionCommand) { music, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            music.seek(to: event.positionTime); return .success
        }
    }
}
#endif
