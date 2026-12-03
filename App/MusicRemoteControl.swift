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
    private var artwork: MPMediaItemArtwork?
    private var baseArtwork: UIImage?
    private var renderedLyricArtwork: (track: String, line: Int?)?
    private var artworkTask: Task<Void, Never>?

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
        var seeking: Bool
        var video: Bool
        var repeatMode: MusicRepeatMode
        var shuffled: Bool
        var advances: Bool
        var rate: Double
        var lyrics: String?
    }

    private var state: State {
        let music = store.music
        return State(track: music.track?.id, phase: music.phase, duration: music.duration, index: music.queue?.index,
                     count: music.queue?.tracks.count ?? 0, seeking: music.seekingTo != nil, video: store.playing != nil,
                     repeatMode: music.activeRepeat, shuffled: music.shuffled, advances: music.canAdvance,
                     rate: music.playbackRate, lyrics: music.lyrics?.plainText)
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
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
            }
            return
        }
        if !active { active = true; addTargets() }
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

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistLine,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: music.seekingTo ?? music.position,
            // An audiobook at 1.5x moves the Lock Screen's progress at 1.5x too, not ahead in jumps (#2540).
            MPNowPlayingInfoPropertyPlaybackRate: music.phase == .playing ? music.playbackRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: music.playbackRate,
        ]
        if let lyrics = music.lyrics?.plainText, !lyrics.isEmpty {
            info[MPMediaItemPropertyLyrics] = lyrics
        }
        if let album = track.album ?? music.queue?.source { info[MPMediaItemPropertyAlbumTitle] = album }
        if let duration = music.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let queue = music.queue, queue.tracks.count > 1 {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queue.index
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.tracks.count
        }
        if track.artwork != artworkURL { loadArtwork(track.artwork) }
        // The cover used to be redrawn with the current lyric line on every line change (#3743), and each
        // new artwork made the Dynamic Island animate — the cover spun for the whole song (#4099). Keep
        // the plain cover here; the lyrics themselves still travel via MPMediaItemPropertyLyrics above.
        if let baseArtwork { info[MPMediaItemPropertyArtwork] = Self.artwork(baseArtwork) }
        center.nowPlayingInfo = info
        center.playbackState = switch music.phase {
        case .playing: .playing
        case .idle: .stopped
        default: .paused
        }
    }

    private func loadArtwork(_ url: URL?) {
        artworkURL = url; artwork = nil; baseArtwork = nil; renderedLyricArtwork = nil
        artworkTask?.cancel()
        guard let url else { return }
        artworkTask = Task { [weak self] in
            // Sources hand out covers about 300 pixels on a side, soft on the Lock Screen and under its lyric: ask for the
            // size the Now Playing screen shows (`MusicArtwork`), which also finds its copy already decoded.
            let side = MusicArtwork.side(nil)
            let large = MusicCovers.upscaled(url, side: side) ?? url
            var image = await PosterPalette.image(large, pixels: side)
            if image == nil, large != url, !Task.isCancelled { image = await PosterPalette.image(url, pixels: side) }
            guard let bitmap = image, !Task.isCancelled, let self, self.artworkURL == url else { return }
            self.baseArtwork = UIImage(cgImage: bitmap)
            self.renderedLyricArtwork = nil
            self.update()
        }
    }

    /// Now Playing has no synchronized lyric layer; redraw its artwork only when the current LRC line changes.
    private func observeLyricArtwork() {
        withObservationTracking { _ = store.music.currentLyric } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.refreshLyricArtwork() { self.update() }
                self.observeLyricArtwork()
            }
        }
    }

    @discardableResult private func refreshLyricArtwork() -> Bool {
        let music = store.music
        guard let track = music.track, store.playing == nil, let baseArtwork else { return false }
        let index = music.currentLyric
        let lyric = index.flatMap { index -> String? in
            guard let lyrics = music.lyrics, lyrics.lines.indices.contains(index) else { return nil }
            let text = lyrics.lines[index].text
            return text.isEmpty ? nil : text
        }
        let key = (track: track.id, line: lyric == nil ? nil : index)
        guard renderedLyricArtwork?.track != key.track || renderedLyricArtwork?.line != key.line else { return false }
        renderedLyricArtwork = key
        artwork = Self.artwork(baseArtwork, lyric: lyric)
        return true
    }

    /// The Lock Screen shows the artwork about 1000 pixels wide: a lyric drawn into a smaller cover is enlarged with it
    /// and blurs, so it is drawn at least this many pixels on the shorter side.
    private nonisolated static let lyricArtworkSide: CGFloat = 1200

    /// The cover with the line under way drawn into its lower part. It is drawn when MediaPlayer first asks for it, on
    /// its own queue, so a new line costs the main thread nothing and a line nobody sees is never drawn.
    private nonisolated static func artwork(_ cover: UIImage, lyric: String?) -> MPMediaItemArtwork {
        guard let lyric else { return artwork(cover) }
        let pixels = CGSize(width: cover.size.width * cover.scale, height: cover.size.height * cover.scale)
        let factor = max(1, lyricArtworkSide / max(1, min(pixels.width, pixels.height)))
        let size = CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded())
        let drawn = LyricArtwork()
        return MPMediaItemArtwork(boundsSize: size) { _ in drawn.image { renderArtwork(cover, lyric: lyric, size: size) } }
    }

    private nonisolated static func renderArtwork(_ cover: UIImage, lyric: String, size: CGSize) -> UIImage {
        let side = min(size.width, size.height)
        let maxWidth = side * 0.86
        let baseFontSize = min(72, max(18, side * 0.07))
        let font = UIFont.systemFont(ofSize: baseFontSize, weight: .bold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
        ]
        var outline = attributes
        outline[.foregroundColor] = UIColor.black.withAlphaComponent(0.72)
        outline[.strokeColor] = UIColor.black.withAlphaComponent(0.72)
        outline[.strokeWidth] = 2.0
        let drawOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
        let textHeight = font.lineHeight * 2
        let textRect = CGRect(x: (size.width - maxWidth) / 2, y: size.height * 0.82 - textHeight / 2,
                              width: maxWidth, height: textHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.interpolationQuality = .high
            cover.draw(in: CGRect(origin: .zero, size: size))
            (lyric as NSString).draw(with: textRect, options: drawOptions, attributes: outline, context: nil)
            (lyric as NSString).draw(with: textRect, options: drawOptions, attributes: attributes, context: nil)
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

/// A Lock Screen artwork with a lyric, drawn once, on the first request from whichever queue MediaPlayer asks on.
private final class LyricArtwork: @unchecked Sendable {
    private let lock = NSLock()
    private var drawn: UIImage?

    func image(_ draw: () -> UIImage) -> UIImage {
        lock.withLock {
            if let drawn { return drawn }
            let image = draw()
            drawn = image
            return image
        }
    }
}
#endif
