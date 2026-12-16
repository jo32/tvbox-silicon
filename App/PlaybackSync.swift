import Foundation
import TVCore

/// The playing episode's subtitle and sound sync (#6030, #6819, #6620): the offsets in force, kept for the show's
/// next episodes unless the viewer keeps them to this one. `PlaybackSession` applies them to the engine that plays.
///
/// Three offsets, each remembered per show: a subtitle file's (`ExternalSubtitles`, `SubtitleTimingStore`, as before),
/// the video's own subtitles' and the sound's (`PlaybackSyncStore`). The video's own subtitles start at Settings'
/// Primary Subtitle Delay until the show is adjusted; from then on the show's offset replaces it, and Reset gives the
/// show back to Settings.
@MainActor @Observable final class PlaybackSync {
    /// The video's own subtitles: the show's offset, else Settings' Primary Subtitle Delay.
    private(set) var subtitles = SubtitleDelay.load()
    /// The show's own offset for them; nil while they follow Settings.
    private(set) var showSubtitles: Double?
    private(set) var sound = 0.0
    /// Changes are kept for the show's next episodes (#6819); off, for this episode only.
    private(set) var remembersShow = true
    /// The show the changes are kept for: nil for a video that isn't part of one (a pasted address).
    private(set) var scope: String?
    private(set) var showName: String?
    /// The Sync panel is open: AVPlayer hands its lines over ahead of time, so the panel lists the lines to come.
    var panelOpen = false { didSet { if panelOpen != oldValue { changed(false) } } }
    /// What the show had when this episode began, which "This Episode Only" puts back.
    @ObservationIgnored private var atBegin = PlaybackSyncStore.Entry()
    /// Runs when an offset changes; `commit` once the viewer lets go (a change that costs a re-anchor waits for it).
    @ObservationIgnored var changed: (_ commit: Bool) -> Void = { _ in }
    @ObservationIgnored weak var external: ExternalSubtitles?

    /// A new episode: the show's offsets.
    func begin(scope: String?, showName: String?) {
        self.scope = scope
        let name = showName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.showName = name.isEmpty ? nil : name
        atBegin = PlaybackSyncStore.load(scope: scope)
        showSubtitles = atBegin.subtitles
        subtitles = atBegin.subtitles ?? SubtitleDelay.load()
        sound = atBegin.sound ?? 0
        remembersShow = true
        changed(true)
    }

    /// Playback stopped: nothing is the show's any more.
    func end() {
        scope = nil; showName = nil; atBegin = PlaybackSyncStore.Entry()
        showSubtitles = nil; subtitles = SubtitleDelay.load(); sound = 0; remembersShow = true
    }

    func setSubtitles(_ value: Double, commit: Bool) {
        let next = PlaybackSyncMath.clamp(value, to: SubtitleDelay.range)
        if next != subtitles || showSubtitles != next {
            subtitles = next
            showSubtitles = next
            changed(commit)
        } else if commit {
            changed(true)
        }
        if commit { save() }
    }

    /// The show's subtitles follow Settings again.
    func resetSubtitles() {
        showSubtitles = nil
        subtitles = SubtitleDelay.load()
        changed(true)
        save()
    }

    func setSound(_ value: Double, range: ClosedRange<Double>, commit: Bool) {
        let next = PlaybackSyncMath.clamp(value, to: range)
        if next != sound { sound = next; changed(commit) } else if commit { changed(true) }
        if commit { save() }
    }

    /// Settings' Primary Subtitle Delay changed: a show that follows it moves with it.
    func defaultChanged() {
        guard showSubtitles == nil else { return }
        let next = SubtitleDelay.load()
        guard next != subtitles else { return }
        subtitles = next
        changed(true)
    }

    /// For every episode of the show, or this one only: the show then keeps what it had when this episode began,
    /// subtitle file timing included.
    func setRemembersShow(_ on: Bool) {
        guard on != remembersShow else { return }
        remembersShow = on
        if on { save() } else { PlaybackSyncStore.save(atBegin, scope: scope) }
        external?.setRemembersTiming(on)
    }

    private func save() {
        guard remembersShow else { return }
        PlaybackSyncStore.save(.init(subtitles: showSubtitles, sound: sound == 0 ? nil : sound), scope: scope)
    }
}

/// What the Sync panel reads and moves on the session.
extension PlaybackSession {
    /// What the panel's Subtitles row moves: the primary subtitle file the app draws, or the video's own subtitles.
    enum SyncSubtitles: Equatable {
        case none
        /// A file beside the video, with its whole list of lines.
        case file
        /// The video's own subtitles, drawn by whichever engine plays.
        case track
    }

    var syncSubtitles: SyncSubtitles {
        if externalSubtitles.document != nil { return .file }
        if let mpv { return mpv.selectedSubtitle != nil ? .track : .none }
        return mediaTracks.legible.flatMap { mediaTracks.selected(in: $0) } != nil ? .track : .none
    }

    /// The sound can be moved here (#6620): mpv, and AetherEngine on the routes it holds the timestamps of. AVPlayer has
    /// no way to delay a stream's sound (no audio delay on an item, and no track an audio mix could hold for HLS).
    var canSyncSound: Bool { !isLive && (mpv?.canDelaySound ?? false) }
    var soundSyncRange: ClosedRange<Double> { mpv?.soundRange ?? PlaybackSyncMath.soundRange }

    /// The Subtitles row's offset in force.
    var syncSubtitleOffset: Double {
        syncSubtitles == .file ? externalSubtitles.timing.delay : sync.subtitles
    }

    func setSyncSubtitleOffset(_ value: Double, commit: Bool) {
        switch syncSubtitles {
        case .file:
            let timing = externalSubtitles.timing
            externalSubtitles.setTiming(SubtitleTiming(delay: PlaybackSyncMath.clamp(value, to: SubtitleTiming.delays), scale: timing.scale),
                                        saves: commit)
        case .track: sync.setSubtitles(value, commit: commit)
        case .none: break
        }
    }

    func resetSyncSubtitles() {
        switch syncSubtitles {
        case .file: externalSubtitles.setTiming(SubtitleTiming(delay: 0, scale: externalSubtitles.timing.scale))
        case .track: sync.resetSubtitles()
        case .none: break
        }
    }

    /// The Subtitles row's offset is what it starts at: 0 for a file, Settings' for the video's own subtitles.
    var syncSubtitlesAtStart: Bool {
        syncSubtitles == .file ? externalSubtitles.timing.delay == 0 : sync.showSubtitles == nil
    }

    /// The position now, as the engine that plays has it.
    func syncNow() -> Double {
        if let mpv { return mpv.currentTime() }
        let time = player.currentTime().seconds
        return time.isFinite ? time : 0
    }

    /// The lines the panel lists and where they stand now: each line's own time, the scale a file's clock is played at,
    /// and the subtitle's own clock now.
    struct SyncLines {
        var lines: [SyncLine]
        var scale: Double
        var now: Double
        /// The line up now.
        var showing: SyncLine?
    }

    func syncLines(before: Int = 8, after: Int = 8) -> SyncLines {
        let now = syncNow()
        switch syncSubtitles {
        case .none:
            return SyncLines(lines: [], scale: 1, now: now)
        case .file:
            guard let document = externalSubtitles.document else { return SyncLines(lines: [], scale: 1, now: now) }
            let timing = externalSubtitles.timing
            let own = timing.source(at: now)
            let lines = document.cues(from: own - 120_000_000, to: own + 120_000_000).map {
                SyncLine(start: Double($0.start) / 1_000_000, end: Double($0.end) / 1_000_000, text: $0.text)
            }
            let time = Double(own) / 1_000_000
            return SyncLines(lines: SyncLine.around(lines, time: time, before: before, after: after), scale: timing.scale, now: time,
                             showing: SyncLine.showing(lines, at: time))
        case .track:
            let time = now - sync.subtitles
            let lines = mpv.map { $0.syncLines(near: time) } ?? subtitles.heard.lines
            return SyncLines(lines: SyncLine.around(lines, time: time, before: before, after: after), scale: 1, now: time,
                             showing: SyncLine.showing(lines, at: time))
        }
    }

    /// Pick the line you just heard: the Subtitles row moves so that `line` shows now (less a moment to tap).
    func syncSubtitles(to line: SyncLine, scale: Double) {
        let offset = PlaybackSyncMath.offset(lineStart: line.start, scale: scale, heardAt: syncNow())
        Diagnostics.shared.record(.info, "sync", "picked line at=\(String(format: "%.1f", line.start)) offset=\(offset)")
        setSyncSubtitleOffset(offset, commit: true)
    }
}
