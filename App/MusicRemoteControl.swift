#if os(iOS)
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
    /// Music Settings › Lyrics in Now Playing (#5249): the line being sung as the title in the car and on the Lock
    /// Screen. Off unless the listener turns it on; off, the info is what it always was.
    nonisolated static let lyricLineKey = "musicLyricsInNowPlaying"
    nonisolated static let liveActivityKey = "musicLyricsLiveActivity"
    /// Changes when the switch does, so the info follows at once.
    private let liveActivitySetting = StoredSettingSignal.signal(for: MusicRemoteControl.liveActivityKey, in: .standard)
    private let lyricLineSetting = StoredSettingSignal.signal(for: MusicRemoteControl.lyricLineKey, in: .standard)
    /// The last state written while the lyric line shows: the line watches the position, which ticks four times a
    /// second, but the info only needs rewriting when the line or anything else changes.
    private var written: State?
    private var writtenArtwork: ObjectIdentifier?

    private init(store: Store) {
        self.store = store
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
        var advances: Bool
        var rate: Double
        var lyrics: String?
        /// Lyrics in Now Playing is on, and the line being sung (nil between lines and for lyrics without times).
        var showsLine: Bool
        var line: String?
        var activityLine: String?
        var nextLine: String?
        var activityEnabled: Bool
        var hasLyrics: Bool
        var lyricsLoading: Bool
    }

    private var state: State {
        let music = store.music
        return State(track: music.track?.id, phase: music.phase, duration: music.duration, index: music.queue?.index,
                     count: music.queue?.tracks.count ?? 0, seekingTo: music.seekingTo, video: store.playing != nil,
                     repeatMode: music.activeRepeat, shuffled: music.shuffled, advances: music.canAdvance,
                     rate: music.playbackRate, lyrics: music.lyrics?.plainText, showsLine: showsLine, line: showsLine ? line(music) : nil, activityLine: activityEnabled ? line(music) : nil, nextLine: activityEnabled ? nextLine(music) : nil, activityEnabled: activityEnabled, hasLyrics: music.lyrics?.synced == true, lyricsLoading: music.lyricsLoading)
    }

    private var showsLine: Bool {
        lyricLineSetting.track()
        return UserDefaults.standard.bool(forKey: Self.lyricLineKey)    }    private var activityEnabled: Bool { liveActivitySetting.track(); return UserDefaults.standard.object(forKey: Self.liveActivityKey) as? Bool ?? true
    }

    /// The line being sung. Only read while the switch is on: reading it watches the position.
    private func nextLine(_ music: MusicPlaybackSession) -> String? { guard music.lyrics?.synced == true, let lines = music.lyrics?.lines else { return nil }; return lines.first { $0.time > music.position }?.text.trimmingCharacters(in: .whitespacesAndNewlines) }      private func line(_ music: MusicPlaybackSession) -> String? {
        guard let lyrics = music.lyrics, lyrics.synced, let index = music.currentLyric, lyrics.lines.indices.contains(index) else { return nil }
        let text = lyrics.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func observe() {
        withObservationTracking { _ = state } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.update(); self?.observe() }
        }
    }

    private func update() {
        let music = store.music, center = MPNowPlayingInfoCenter.default()
        guard let track = music.track, store.playing == nil else { PlaybackLiveActivity.shared.end(matchingPrefix: "music:");
            if active {
                active = false
                for (command, target) in targets { command.removeTarget(target) }
                targets = []
                center.nowPlayingInfo = nil; written = nil; writtenArtwork = nil
                center.playbackState = .stopped
            }
            return
        }
        if !active { active = true; addTargets() }
        let current = state; PlaybackLiveActivity.shared.sync(enabled: current.activityEnabled, sourceID: "music:" + track.id, title: track.title, subtitle: track.artists.joined(separator: " / "), kind: "music", line: current.activityLine ?? "", next: current.nextLine ?? "", playing: current.phase == .playing || current.phase == .loading, hasContent: current.hasLyrics, pending: current.phase == .loading || current.lyricsLoading)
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
        on(commands.changePlaybackPositionCommand) { music, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            music.seek(to: event.positionTime); return .success
        }
    }
}
#endif
