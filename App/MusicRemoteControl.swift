#if os(iOS) || os(macOS)
import AVFoundation
import MediaPlayer
import TVCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

#if os(iOS)
extension Store {
    /// The one store, which the Lock Screen controls reach outside any view.
    static let shared = Store()
}
#endif

/// The song playing, and its controls, on the Lock Screen, in Control Center, on headphones and
/// in the car's own Now Playing screen; on the Mac in Control Centre's Now Playing and on the keyboard's
/// play/pause, next and previous keys (#5412, #6115). Music holds the system's Now Playing
/// while it has a song and no video plays; the video player uses it otherwise.
@MainActor final class MusicRemoteControl {
    #if os(iOS)
    static let shared = MusicRemoteControl(store: .shared)
    #else
    /// The Mac's, made for the app's store when its window first shows (`install`).
    private(set) static var shared: MusicRemoteControl?
    static func install(_ store: Store) {
        guard shared == nil else { return }
        shared = MusicRemoteControl(store: store)
    }
    #endif

    private let store: Store
    /// Music has the system's Now Playing: its song and its commands.
    private(set) var active = false
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artworkURL: URL?
    /// Made once per cover: every new artwork object makes the Dynamic Island animate the cover again (#4099).
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    /// Music Settings › Lyrics in Now Playing (#5249): the line being sung as the title in the car and on the Lock
    /// Screen. Off unless the listener turns it on; off, the info is what it always was.
    nonisolated static let lyricLineKey = "musicLyricsInNowPlaying"
    nonisolated static let lyricModeKey = "musicLyricsInNowPlayingMode"
    // Width budget for slicing a long line in Scrolling mode.
    static let carTitleWidth: CGFloat = 153
    /// Changes when the switch does, so the info follows at once.
    private let lyricLineSetting = StoredSettingSignal.signal(for: MusicRemoteControl.lyricLineKey, in: .standard)
    private let lyricModeSetting = StoredSettingSignal.signal(for: MusicRemoteControl.lyricModeKey, in: .standard)
    /// The last state written while the lyric line shows: the line watches the position, which ticks four times a
    /// second, but the info only needs rewriting when the line or anything else changes.
    private var written: State?
    private var writtenArtwork: ObjectIdentifier?
    /// Now Playing diagnostics already written this launch, so a changing lyric line does not fill the log (#10529).
    private var loggedNowPlaying: Set<String> = []
    private var routeObserver: NSObjectProtocol?
    #if os(iOS)
    private var isCar = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    #else
    /// No car on the Mac.
    private let isCar = false
    #endif

    private init(store: Store) {
        self.store = store
        #if os(iOS)
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                let isCar = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
                if self?.isCar != isCar { self?.isCar = isCar; self?.update() }
            }
        }
        #endif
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
        /// The novel reader is reading aloud: it has the Lock Screen's controls meanwhile.
        var readAloud: Bool
    }

    private var state: State {
        let music = store.music
        return State(track: music.track?.id, phase: music.phase, duration: music.duration, index: music.queue?.index,
                     count: music.queue?.tracks.count ?? 0, seekingTo: music.seekingTo, video: store.playing != nil || store.videoFloats,
                     repeatMode: music.activeRepeat, shuffled: music.shuffled,
                     liked: music.track.map { store.favorites.contains(.music($0)) } ?? false, advances: music.canAdvance,
                     rate: music.playbackRate, lyrics: music.lyrics?.plainText, showsLine: showsLine, line: showsLine ? line(music) : nil,
                     lyricMode: UserDefaults.standard.string(forKey: Self.lyricModeKey), isCar: isCar,
                     readAloud: NovelReadAloud.shared.isActive)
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
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        let budget = Self.carTitleWidth
        let characters = Array(text)
        let totalWidth = (text as NSString).size(withAttributes: [.font: font]).width
        guard totalWidth > budget else { return text }
        let start = lyrics.lines[index].time
        let rawEnd = lyrics.lines[index].endTime ?? (index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].time : start + 4)
        let end = rawEnd > start ? rawEnd : start + 4
        // The line index comes from `lyricsTime`, which already includes the listener's timing offset; the
        // scroll must use the same clock or a calibrated line scrolls from the wrong place.
        let elapsed = music.lyricsTime - start
        let duration = min(end - start, max(2, Double(characters.count) * 0.25))
        let ratio = elapsed.isFinite && duration.isFinite && duration > 0 ? min(max(elapsed / duration, 0), 1) : 0
        func fits(_ range: Range<Int>) -> Bool {
            (String(characters[range]) as NSString).size(withAttributes: [.font: font]).width <= budget
        }
        func slice(from offset: Int) -> String {
            var sliceEnd = offset + 1
            while sliceEnd < characters.count, fits(offset..<(sliceEnd + 1)) { sliceEnd += 1 }
            return String(characters[offset..<sliceEnd])
        }
        var maxOffset = 0
        while maxOffset < characters.count - 1, !fits(maxOffset..<characters.count) { maxOffset += 1 }
        let hold = 0.15
        let t = min(max((ratio - hold) / (1 - 2 * hold), 0), 1)
        return slice(from: min(Int(t * Double(maxOffset + 1)), maxOffset))
        #else
        return text
        #endif
    }

    private func observe() {
        withObservationTracking { _ = state } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
    }

    /// The message is built only when it is written: this runs with every lyric line.
    private func logNowPlaying(_ signature: String, _ message: @autoclosure () -> String) {
        guard loggedNowPlaying.insert(signature).inserted else { return }
        Diagnostics.shared.record(.info, "music", message())
    }

    private func update() {
        let music = store.music, center = MPNowPlayingInfoCenter.default()
        guard let track = music.track, store.playing == nil, !store.videoFloats, !NovelReadAloud.shared.isActive else {
            if music.track != nil || active {
                logNowPlaying("blocked \(active) \(store.playing != nil) \(store.videoFloats) \(NovelReadAloud.shared.isActive) \(isCar)",
                              "now playing \(active ? "released by music" : "not held by music"): track=\(music.track != nil) video=\(store.playing != nil) floats=\(store.videoFloats) readAloud=\(NovelReadAloud.shared.isActive) wasActive=\(active) car=\(isCar) lyricsInNowPlaying=\(UserDefaults.standard.bool(forKey: Self.lyricLineKey)) currentLyric=\(music.track == nil ? "-" : music.currentLyric.map(String.init) ?? "nil")")
            }
            if active {
                active = false
                for (command, target) in targets { command.removeTarget(target) }
                targets = []
                written = nil; writtenArtwork = nil
                #if os(macOS)
                // A video that just opened has written its own (`MacNowPlaying`): leave it.
                let videoHolds = store.playing != nil
                #else
                // A video floating in Picture in Picture keeps its own (`VideoNowPlaying`).
                let videoHolds = store.videoFloats
                #endif
                if !videoHolds {
                    center.nowPlayingInfo = nil
                    center.playbackState = .stopped
                }
                // Clear the like button too: its target is gone, and leaving `isActive` set would show a
                // filled heart for a song that is no longer in Now Playing, e.g. while a video holds it.
                let commands = MPRemoteCommandCenter.shared()
                commands.likeCommand.isEnabled = false
                commands.likeCommand.isActive = false
            }
            return
        }
        if !active { active = true; addTargets() }
        let current = state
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
        // A podcast's or a listening chapter's Lock Screen skips back 15 and ahead 30 seconds, as Podcasts' does
        // (#7406, #11834); songs keep Previous and Next.
        commands.skipBackwardCommand.isEnabled = music.skipsWithinTrack
        commands.skipForwardCommand.isEnabled = music.skipsWithinTrack

        // CarPlay shows no lyrics of its own, so with Lyrics in Now Playing on the line being sung takes the title's
        // place there and on the Lock Screen, with the song and artist under it (#5249).
        let line = current.line
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: line ?? track.title,
            MPMediaItemPropertyArtist: line == nil ? track.artistLine : track.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: music.seekingTo ?? music.position,
            // An audiobook at 1.5x moves the Lock Screen's progress at 1.5x too, not ahead in jumps (#2540).
            MPNowPlayingInfoPropertyPlaybackRate: music.isPlaying ? music.playbackRate : 0.0,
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
        logNowPlaying("write \(current.showsLine) \(line != nil) \(music.currentLyric == nil) \(isCar)",
                      "now playing written: title=\(info[MPMediaItemPropertyTitle] != nil) artist=\(info[MPMediaItemPropertyArtist] != nil) album=\(info[MPMediaItemPropertyAlbumTitle] != nil) lyricsInNowPlaying=\(current.showsLine) mode=\(current.lyricMode ?? "-") line=\(line == nil ? "nil" : "present") currentLyric=\(music.currentLyric.map(String.init) ?? "nil") lyrics=\(music.lyrics.map { $0.synced ? "synced" : "plain" } ?? "none") lyricsText=\(info[MPMediaItemPropertyLyrics] == nil ? "absent" : "present") car=\(isCar) playing=\(music.isPlaying)")
        center.playbackState = if music.isPlaying {
            .playing
        } else {
            switch music.phase {
            case .idle: .stopped
            default: .paused
            }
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
            #if os(iOS)
            self.artwork = Self.artwork(UIImage(cgImage: bitmap))
            #else
            self.artwork = Self.artwork(NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height)))
            #endif
            self.update()
        }
    }

    /// MediaPlayer asks for the image on its own queue: a closure made on the main actor would
    /// trap there, checking it runs on the main thread.
    #if os(iOS)
    private typealias Picture = UIImage
    #else
    private typealias Picture = NSImage
    #endif
    private nonisolated static func artwork(_ image: Picture) -> MPMediaItemArtwork {
        // Never changed once made, so MediaPlayer's queue may read it.
        nonisolated(unsafe) let image = image
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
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
        commands.skipBackwardCommand.preferredIntervals = [15]
        commands.skipForwardCommand.preferredIntervals = [30]
        on(commands.skipBackwardCommand) { music, event in
            music.skip(by: -((event as? MPSkipIntervalCommandEvent)?.interval ?? 15)); return .success
        }
        on(commands.skipForwardCommand) { music, event in
            music.skip(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 30); return .success
        }
        // Only while a podcast plays (`update`).
        commands.skipBackwardCommand.isEnabled = false
        commands.skipForwardCommand.isEnabled = false
    }
}
#endif
