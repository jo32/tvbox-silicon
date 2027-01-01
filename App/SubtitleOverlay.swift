import AVFoundation
import SwiftUI
import TVCore

/// The subtitle lines on screen now, which the app draws itself in the chosen `SubtitleStyle` (#547). Each item gets a
/// legible output that stops AVPlayer drawing them (its renderer keeps the system's box behind the letters whatever
/// the item's text style rules say) and hands over the text of the cues as they come and go. Nothing runs between
/// cues, and nothing at all while no subtitle is chosen.
@MainActor @Observable final class SubtitleCues: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private(set) var lines: [String] = []
    /// The picture's size, to place the lines on the picture rather than on the whole view.
    private(set) var pictureSize: CGSize = .zero
    private(set) var style: SubtitleStyle
    @ObservationIgnored let slot: SubtitleStyle.Slot
    /// How late (positive) or early (negative) the item's own lines show (#599, #6030), set by the session from the
    /// show's sync (`PlaybackSync`). 0 keeps AVPlayer's own timing.
    private(set) var delay = 0.0
    /// How far ahead of their time AVPlayer hands the lines over: as far as they show early, and more while the Sync
    /// panel lists what is coming (`setDelay`). 0 while neither, as before.
    @ObservationIgnored private(set) var ahead = 0.0
    /// The lines are held to the player's clock (`advance`) rather than shown as AVPlayer hands them over.
    private var schedules: Bool { delay != 0 || ahead > 0 }
    /// What AVPlayer handed over, waiting for its turn while `schedules`.
    @ObservationIgnored private var schedule = SubtitleSchedule()
    /// The item's own lines as AVPlayer handed them over, by their own time, for the Sync panel's list ("pick the line
    /// you just heard"): the video's own subtitles have no list the app can read.
    @ObservationIgnored private(set) var heard = SyncLineHistory()
    /// The playback time `advance(to:)` saw last: what is due there when the delay is turned off.
    @ObservationIgnored private var lastAdvanced: Double?
    /// A subtitle file the app shows itself (`ExternalSubtitles`, #576), at the player's clock: while there is one,
    /// what AVPlayer hands over is ignored (its own subtitles are off then).
    private(set) var document: SubtitleDocument?
    /// `document` for the translator, which reads the lines ahead from it: a generated track grows while it shows.
    @ObservationIgnored private let live = LiveSubtitleDocument()
    /// A second independent renderer, advanced by the same player clock and drawn by every player surface.
    @ObservationIgnored var secondary: SubtitleCues?
    private(set) var secondaryTrackID: String?
    @ObservationIgnored private var secondaryText: ((Int64) -> [String])?
    /// The repackaged track drawn here (`showSecondaryTrack`), for its cues ahead and its styled renderer.
    @ObservationIgnored private var secondaryTrack: SecondaryTrack?
    /// The assistant translating what this renderer draws (`AssistantSubtitles`): a file, or a repackaged text track.
    @ObservationIgnored private var translator: LiveSubtitleTranslator?
    /// Translate with Assistant is on for this slot; it applies to whatever file or track is drawn here.
    private(set) var translates: Bool
    /// What the translation is doing, for the menu.
    private(set) var translationState: LiveSubtitleTranslator.State?
    /// The video's name, which the model is told.
    @ObservationIgnored var videoTitle: () -> String? = { nil }
    /// Whether what is drawn here can be translated: a file, a repackaged text track whose cues are at hand, or the
    /// item's own text subtitle, read ahead as AVPlayer hands its lines over (#5946, #4667).
    var canTranslate: Bool { document != nil || (secondaryTrackID != nil && secondaryTrack?.window != nil) || translatesNativeText }
    /// One of the item's own subtitles is chosen (HLS WebVTT, an MP4's text track, a repackaged file's SRT): the app
    /// draws its lines, so it can draw them translated.
    private(set) var nativeText = false {
        didSet { if nativeText != oldValue, translates, document == nil, secondaryTrackID == nil { restartTranslation() } }
    }
    /// The item's own subtitle can be translated here: a text one, not a track libass or pictures draw. Not on Apple
    /// TV, which has no translation of its own (#4659).
    private var translatesNativeText: Bool {
        #if os(tvOS)
        false
        #else
        nativeText && document == nil && secondaryTrackID == nil && styled.trackName == nil
        #endif
    }
    /// How far ahead of their time AVPlayer hands the item's own lines over while they are translated: the
    /// translation is ready when a line shows, and a batch holds a minute of lines rather than one.
    static let translationAhead = 60.0
    /// The item's own line up now, as AVPlayer handed it over (before its translation), and its own time: a
    /// translation that comes while it is up replaces it, and the translator reads it with the lines to come.
    @ObservationIgnored private var nativeShown: (time: Double, lines: [String])?
    /// What the session last asked `setDelay` for, so the translation's lookahead can be added and taken away.
    @ObservationIgnored private var asked = (delay: 0.0, lookAhead: 0.0)
    @ObservationIgnored var timing = SubtitleTiming() {
        didSet { if let lastAdvanced, document != nil || secondaryTrackID != nil { advance(to: lastAdvanced) } }
    }
    /// Refreshes menu checkmarks when AVKit or automatic restoration changes the selected track.
    @ObservationIgnored var mediaSelectionChanged: () -> Void = {}
    /// Runs when one of the item's own subtitles is chosen while a file shows: the file makes way.
    @ObservationIgnored var nativeChosen: () -> Void = {}
    /// ASS/SSA the app draws itself through libass (#576 M3): a chosen ASS file, or the item's own ASS track of a
    /// repackaged Matroska file. While it shows, `lines` stays empty.
    @ObservationIgnored let styled = StyledSubtitles()
    /// Where the item's ASS track stops being whole, while libass draws it: its events ran past the budget
    /// (`StyledSubtitleEvents.firstDroppedStart`), so from there the plain lines take over (`advance`).
    @ObservationIgnored private var styledTruncatedFrom: (() -> Int64?)?
    /// That track, once its plain lines have taken over, by name: it isn't drawn styled again for this item,
    /// not even after a seek back before the dropped events.
    @ObservationIgnored private var styledFallbackTrack: String?
    /// The plain lines AVPlayer handed over while libass drew the track, kept so the fallback shows the line
    /// already up instead of waiting for the next cue.
    @ObservationIgnored private var suppressedLines: [String] = []
    /// The secondary track's plain lines took over the same way; it isn't drawn styled again either.
    @ObservationIgnored private var secondaryStyledFallback = false
    /// Whether the player's clock must tick for the subtitles (`advance`): a file or styled subtitles show.
    var needsClock: Bool { document != nil || styled.isActive || secondaryTrackID != nil || secondary?.needsClock == true }
    /// Runs when `needsClock` may have changed without a file being chosen (an ASS track came or went).
    @ObservationIgnored var clockChanged: () -> Void = {}
    /// Whether the item's ASS tracks were looked for since it began to play.
    @ObservationIgnored private var lookedForStyled = false
    /// AVPlayer draws the subtitles itself while the picture is somewhere the app's overlay isn't: Picture in Picture.
    var native = false {
        didSet {
            guard native != oldValue else { return }
            for output in outputs.allObjects { output.suppressesPlayerRendering = !native }
        }
    }
    @ObservationIgnored private let outputs = NSHashTable<AVPlayerItemLegibleOutput>.weakObjects()
    @ObservationIgnored private weak var item: AVPlayerItem?
    @ObservationIgnored private var sizeObservation: NSKeyValueObservation?
    @ObservationIgnored private var readyObservation: NSKeyValueObservation?

    init(slot: SubtitleStyle.Slot = .primary) {
        self.slot = slot
        style = SubtitleStyle.load(for: slot)
        translates = AssistantSubtitles.isOn(slot)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged), name: SubtitleStyle.changed, object: nil)
    }

    /// Gives a new item its output; every item the queue may play needs one.
    func attach(_ item: AVPlayerItem) {
        let output = AVPlayerItemLegibleOutput()
        output.suppressesPlayerRendering = !native
        output.advanceIntervalForDelegateInvocation = ahead
        output.setDelegate(self, queue: .main)
        item.add(output)
        outputs.add(output)
    }

    /// The item now playing: its lines show, the last item's go.
    func follow(_ item: AVPlayerItem?) {
        guard item !== self.item else { return }
        // A file belongs to an episode; the session shows it again on the next one's item, if it is the same episode.
        if let old = self.item { NotificationCenter.default.removeObserver(self, name: AVPlayerItem.mediaSelectionDidChangeNotification, object: old) }
        self.item = item
        // An embedded secondary belongs to this item; a file can survive a recovery of the same episode.
        if let secondary, secondary.secondaryTrackID != nil { secondary.show(nil, timing: secondary.timing, at: nil) }
        lines = []
        pictureSize = .zero
        lookedForStyled = false
        styledTruncatedFrom = nil
        styledFallbackTrack = nil
        suppressedLines = []
        secondaryStyledFallback = false
        if styled.trackName != nil { styled.show(nil); clockChanged() }
        schedule.reset()
        heard.reset()
        lastAdvanced = nil
        nativeShown = nil
        nativeText = false
        readNativeSelection()
        sizeObservation = item?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor [weak self] in if self?.pictureSize != size { self?.pictureSize = size } }
        }
        // Subtitles turned off: the output says nothing more about the last lines.
        if let item { NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: AVPlayerItem.mediaSelectionDidChangeNotification, object: item) }
        lookForStyledTrack()
        // The track AVPlayer picks by itself is known only once the item is ready, and no notification tells of it. An ASS
        // track's first lines do (`legibleOutput`); a bitmap track has none, and stayed off until picked again (#11598).
        readyObservation = item?.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.item === item else { return }
                self.lookForStyledTrack()
            }
        }
    }

    /// The picture's whole rect in a view `bounds` big: fitted inside it, or filling it and running past its edges
    /// (cropped), which styled subtitles need to land where their script places them.
    /// Stretched to the view's shape, the picture is the view.
    func videoRect(in bounds: CGSize, fills: Bool, stretches: Bool = false, aspectRatio: CGFloat? = nil) -> CGRect {
        let whole = CGRect(origin: .zero, size: bounds)
        let proportions = aspectRatio.map { CGSize(width: $0, height: 1) } ?? pictureSize
        guard !stretches, proportions.width > 0, proportions.height > 0 else { return whole }
        let fit = AVMakeRect(aspectRatio: proportions, insideRect: whole)
        guard fills, fit.width > 0, fit.height > 0 else { return fit }
        let scale = max(bounds.width / fit.width, bounds.height / fit.height)
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                   nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
        let handed = SubtitleStyle.lines(strings.map(\.string))
        // The delegate queue is the main queue (`attach`), so the style the script comes from is at hand here.
        MainActor.assumeIsolated {
            guard let item, item.outputs.contains(where: { $0 === output }), document == nil else { return }
            // An ASS track libass draws: its plain lines stay off screen. The first lines tell which track is on.
            if !lookedForStyled { lookedForStyled = true; lookForStyledTrack() }
            if styled.trackName != nil {
                // Kept, not shown: if the ASS events ran past their budget, these plain lines take over from
                // the first dropped event (`advance`), starting with the line already up.
                suppressedLines = style.script.convert(handed)
                if !self.lines.isEmpty { self.lines = [] }
                return
            }
            // Converted here, once (#2725): what the schedule holds and the screen shows is already in the chosen script.
            let lines = style.script.convert(handed)
            heard.record(lines.joined(separator: "\n"), at: itemTime.seconds)
            if !lines.isEmpty, !nativeText { nativeText = true }
            if schedules {
                // Held until its turn. AVPlayer repeats a cue it is still showing; `schedule` keeps the last word.
                schedule.enqueue(lines, at: itemTime.seconds)
            } else if self.lines != lines {
                self.lines = lines
            }
        }
    }

    /// Shows the lines whose delay has passed, at the player's own clock: a paused video holds them, and so does
    /// one still buffering. Call it while `schedules`; otherwise the lines go up as AVPlayer hands them over.
    func advance(to time: Double) {
        secondary?.advance(to: time)
        if secondaryTrackID != nil, time.isFinite {
            lastAdvanced = time
            let sourceTime = timing.source(at: time)
            if styled.isActive, let from = secondaryTrack?.truncatedFrom?(), sourceTime >= from {
                // The ASS events ran past their budget: libass has nothing from here on, so the track's plain
                // lines (kept without that budget) show instead of nothing.
                secondaryStyledFallback = true
                styled.show(nil)
                Diagnostics.shared.record(.warning, "subtitles", "ass over budget: secondary plain text from \(from / 1_000_000)s")
            }
            if styled.isActive {
                styled.render(at: sourceTime)
            } else {
                let next = style.script.convert(SubtitleStyle.lines(translated(secondaryText?(sourceTime) ?? [], at: sourceTime)))
                if next != lines { lines = next }
            }
            return
        }
        if let document, time.isFinite {
            lastAdvanced = time
            if styled.isActive {
                styled.render(at: timing.source(at: time))
                return
            }
            let sourceTime = timing.source(at: time)
            let next = style.script.convert(SubtitleStyle.lines(translated(document.texts(at: sourceTime), at: sourceTime)))
            if next != lines { lines = next }
            return
        }
        if styled.trackName != nil, time.isFinite {
            // The item's own ASS track: AVPlayer's clock, less the subtitle delay (#599).
            lastAdvanced = time
            let styledTime = Int64(((time - delay) * 1_000_000).rounded())
            guard let from = styledTruncatedFrom?(), styledTime >= from else {
                styled.render(at: styledTime)
                return
            }
            // The ASS events ran past their budget: libass has nothing from here on, so AVPlayer's plain lines
            // for the same track (kept without that budget) show instead of nothing, starting with the line
            // already up. With a delay the schedule takes over from the next hand-over.
            styledFallbackTrack = styled.trackName
            styledTruncatedFrom = nil
            styled.show(nil)
            clockChanged()
            Diagnostics.shared.record(.warning, "subtitles", "ass over budget: plain text from \(from / 1_000_000)s")
            if !schedules {
                if lines != suppressedLines { lines = suppressedLines }
                return
            }
        }
        guard schedules, time.isFinite else { return }
        // A seek is the schedule's to tell: it clears the line and what waited for the old place.
        lastAdvanced = time
        // No script conversion here: the schedule only holds what `legibleOutput` enqueued, already converted once
        // (#2725). A second pass would read Traditional text as if it needed converting again.
        let due = schedule.lines(at: time)
        guard translator != nil else {
            if let due, due != lines { lines = due }
            return
        }
        // The item's own lines translated (#5946): the line up now is kept as handed over, so its translation
        // replaces it when it comes. A translation is converted into the style's script; an original isn't again.
        if let due { nativeShown = due.isEmpty ? nil : (time - delay, due) }
        let original = nativeShown.map { [$0.lines.joined(separator: "\n")] } ?? []
        let shown = translated(original, at: SubtitleSchedule.micro(time - delay))
        let next = shown == original ? nativeShown?.lines ?? [] : style.script.convert(SubtitleStyle.lines(shown))
        if next != lines { lines = next }
    }

    /// Shows `document` (nil: back to the item's own subtitles) from `time` on.
    func show(_ document: SubtitleDocument?, timing: SubtitleTiming, at time: Double?) {
        let hadTrack = secondaryTrackID != nil
        secondaryTrackID = nil
        secondaryText = nil
        secondaryTrack = nil
        secondaryStyledFallback = false
        self.timing = timing
        guard document != self.document || hadTrack else { return }
        self.document = document
        live.document = document
        schedule.reset()
        lines = []
        updateTranslator()
        showStyled(document, at: time)
        clockChanged()
        if let time { advance(to: time) }
    }

    /// The document shown, with more lines (a generated track as it is heard): drawn from now on, and its translation
    /// goes on where it was instead of starting over.
    func grow(_ document: SubtitleDocument) {
        guard secondaryTrackID == nil, self.document?.id == document.id, self.document != document else { return }
        self.document = document
        live.document = document
        if let lastAdvanced { advance(to: lastAdvanced) }
    }

    /// Turns Translate on or off for this slot.
    func setTranslates(_ on: Bool) {
        guard on != translates else { return }
        translates = on
        AssistantSubtitles.set(on, for: slot)
        restartTranslation()
    }

    /// Starts the translation again, by the engine now chosen (`SubtitleTranslationEngine`), or stops it.
    func restartTranslation() {
        updateTranslator()
        // A styled file or track goes back to libass, or shows as plain lines while it is translated.
        if let document {
            showStyled(document, at: lastAdvanced)
        } else if let secondaryTrack, secondaryTrackID != nil {
            styled.show(translator == nil && !secondaryStyledFallback ? secondaryTrack.make?() : nil, track: secondaryTrack.name)
        }
        lines = []
        clockChanged()
        if let lastAdvanced { advance(to: lastAdvanced) }
    }

    /// A translator for what is drawn now, when Translate is on and the device or the assistant translates here.
    private func updateTranslator() {
        translator?.stop()
        translator = nil
        translationState = nil
        // The item's own lines are handed over a minute ahead while they are translated, and as before otherwise.
        defer { setDelay(asked.delay, lookAhead: asked.lookAhead) }
        guard translates, AssistantSubtitles.isAvailable else { return }
        let cues: ((Int64, Int64) -> [SubtitleDocument.Cue])?
        if document != nil {
            cues = { [live] in live.document?.cues(from: $0, to: $1) ?? [] }
        } else if secondaryTrackID != nil {
            cues = secondaryTrack?.window
        } else if translatesNativeText {
            // The item's own lines: the one up now, and those AVPlayer handed over ahead of their time.
            cues = { [weak self] from, to in
                MainActor.assumeIsolated { self.map { $0.schedule.cues(current: $0.nativeShown, from: from, to: to) } ?? [] }
            }
        } else {
            cues = nil
        }
        guard let cues, let translator = AssistantSubtitles.translator(title: videoTitle(), cues: cues) else { return }
        translator.stateChanged = { [weak self, weak translator] in self?.translationState = translator?.state }
        // A line translated while the picture is paused shows at once.
        translator.linesChanged = { [weak self] in if let self, let time = self.lastAdvanced { self.advance(to: time) } }
        self.translator = translator
        Diagnostics.shared.record(.info, "subtitles", "ai translate on slot=\(slot == .secondary ? "secondary" : "primary") engine=\(translator.isOnDevice ? "device" : "assistant") target=\(translator.target)")
    }

    /// The lines through the assistant's translation when it is on, which also learns where playback is.
    private func translated(_ lines: [String], at time: Int64) -> [String] {
        guard let translator else { return lines }
        translator.advance(to: time)
        return translator.lines(lines)
    }

    /// A repackaged track the app can draw without changing AVPlayer's primary selection.
    struct SecondaryTrack: Identifiable {
        let name: String
        let position: Int
        var id: String { "\(position):\(name)" }
        var title: String
        fileprivate let make: (() -> (any StyledSubtitleSource)?)?
        /// Where an ASS track stops being whole (its events ran past the budget), for the plain-text fallback.
        fileprivate let truncatedFrom: (() -> Int64?)?
        fileprivate let texts: ((Int64) -> [String])?
        /// The cues between two times, which the assistant translates ahead of the playhead.
        fileprivate var window: ((Int64, Int64) -> [SubtitleDocument.Cue])?
    }

    static func secondaryTracks(_ url: URL) -> [SecondaryTrack] {
        let textTracks = Remux.textSubtitles(url)
        let styled = styledTracks(url).map { track in
            let fallback = textTracks.first { $0.position == track.position }
            return SecondaryTrack(name: track.name, position: track.position, title: track.name, make: track.make,
                                  truncatedFrom: track.truncatedFrom,
                                  texts: fallback.map { text in { text.texts(at: $0) } },
                                  window: fallback.map { text in { text.cues(from: $0, to: $1) } })
        }
        let positions = Set(styled.map(\.position))
        let text = textTracks.filter { !positions.contains($0.position) }.map { track in
            SecondaryTrack(name: track.name, position: track.position, title: track.name, make: nil, truncatedFrom: nil, texts: { track.texts(at: $0) },
                           window: { track.cues(from: $0, to: $1) })
        }
        return (styled + text).sorted { $0.position < $1.position }
    }

    func showSecondaryTrack(_ track: SecondaryTrack, timing: SubtitleTiming, at time: Double?) {
        document = nil
        secondaryTrackID = track.id
        secondaryText = track.texts
        secondaryTrack = track
        secondaryStyledFallback = false
        schedule.reset()
        lines = []
        self.timing = timing
        updateTranslator()
        // Translated or overridden, an ASS track shows as plain lines styled by SubtitleStyle (#10649, #11008).
        styled.show(translator == nil && !style.overridesASS ? track.make?() : nil, track: track.name)
        clockChanged()
        if let time { advance(to: time) }
    }

    /// An ASS/SSA file is drawn by libass when it starts here; otherwise (or for any other format) as plain lines.
    /// The script is read off the main thread: a karaoke-heavy one runs to megabytes.
    private func showStyled(_ document: SubtitleDocument?, at time: Double?) {
        styledTruncatedFrom = nil
        styled.show(nil)
        guard let document, let script = document.styledScript, ASSRenderer.isAvailable, translator == nil, !style.overridesASS else {
            // A file put away: the item's own ASS track, if one is on, is drawn again.
            if document == nil { lookForStyledTrack() }
            return
        }
        Task { [weak self] in
            let renderer = await Task.detached(priority: .userInitiated) { ASSRenderer(script: script) }.value
            guard let self, self.document == document, self.translator == nil, !self.style.overridesASS else { return }
            guard let renderer else {
                Diagnostics.shared.record(.warning, "subtitles", "libass refused file=\(document.format.rawValue)")
                if let time = self.lastAdvanced ?? time { self.advance(to: time) }
                return
            }
            self.styled.show(renderer)
            self.lines = []
            Diagnostics.shared.record(.info, "subtitles", "styled file events=\(renderer.eventCount)")
            if let time = self.lastAdvanced ?? time { self.advance(to: time) }
        }
    }

    /// Draws the item's chosen subtitle itself when it is one AVPlayer can't style or show: an ASS track (libass) or a
    /// bitmap track (PGS, VobSub) of a repackaged file. Stops when another (or none) is chosen.
    private func lookForStyledTrack() {
        guard let item, document == nil, let url = (item.asset as? AVURLAsset)?.url else { return }
        let tracks = Self.styledTracks(url, includeASS: !style.overridesASS)
        guard !tracks.isEmpty || styled.trackName != nil else { return }
        Task { [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let self, self.item === item, self.document == nil else { return }
            let option = item.currentMediaSelection.selectedMediaOption(in: group)
            let track = option.flatMap { Self.track(tracks, for: $0, in: group) }
            guard track?.name != self.styled.trackName else { return }
            if let track, track.name != self.styledFallbackTrack, let renderer = track.make() {
                self.styledTruncatedFrom = track.truncatedFrom
                self.styled.show(renderer, track: track.name)
                self.lines = []
                self.schedule.reset()
                Diagnostics.shared.record(.info, "subtitles", "styled track \(track.detail)")
            } else {
                // No styled track, or the one whose plain lines already took over after its events ran past
                // the budget: AVPlayer's lines for it stay on screen.
                self.styledTruncatedFrom = nil
                self.styled.show(nil)
            }
            self.clockChanged()
            self.advance(to: self.lastAdvanced ?? item.currentTime().seconds)
        }
    }

    /// A subtitle track of a repackaged file that the app draws itself.
    private struct StyledTrack {
        let name: String
        let position: Int
        let detail: String
        /// Where an ASS track stops being whole (its events ran past the budget), for the plain-text fallback.
        let truncatedFrom: (() -> Int64?)?
        let make: () -> (any StyledSubtitleSource)?
    }

    private static func styledTracks(_ url: URL, includeASS: Bool = true) -> [StyledTrack] {
        let ass = includeASS && ASSRenderer.isAvailable ? Remux.styledSubtitles(url).map { track in
            StyledTrack(name: track.name, position: track.position,
                        detail: "ass fonts=\(track.fonts.count) events=\(track.count)\(track.droppedCount > 0 ? " dropped=\(track.droppedCount)" : "")",
                        truncatedFrom: { track.firstDroppedStart }) { ASSRenderer(track: track) }
        } : []
        let bitmaps = Remux.bitmapSubtitles(url).map { track in
            StyledTrack(name: track.name, position: track.position, detail: "bitmap cues=\(track.count)", truncatedFrom: nil) { BitmapSubtitleRenderer(track: track) }
        }
        return ass + bitmaps
    }

    /// The track an option of the item's subtitles is: by its NAME in the master playlist (the option's title;
    /// its `displayName` is the language's name when it has one), else by its place among the subtitle renditions.
    private static func track(_ tracks: [StyledTrack], for option: AVMediaSelectionOption, in group: AVMediaSelectionGroup) -> StyledTrack? {
        let title = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).first?.stringValue
        if let title, let track = tracks.first(where: { $0.name == title }) { return track }
        guard let position = group.options.firstIndex(of: option) else { return nil }
        return tracks.first { $0.position == position && (title == nil || $0.name == title) }
    }

    @objc private func styleChanged() {
        let previous = style
        style = SubtitleStyle.load(for: slot)
        // A file's lines can be worked out again from where the player is, so a new script (#2725) applies to the line
        // on screen at once. AVPlayer's own lines are converted as they arrive and the schedule keeps them converted,
        // so those change with the next cue instead of being converted a second time.
        if style.overridesASS != previous.overridesASS {
            if let track = secondaryTrack {
                styled.show(translator == nil && !style.overridesASS && !secondaryStyledFallback ? track.make?() : nil, track: track.name)
                clockChanged()
            } else {
                showStyled(document, at: lastAdvanced)
            }
            if let lastAdvanced { advance(to: lastAdvanced) }
        } else if style.script != previous.script, document != nil || secondaryTrackID != nil, let lastAdvanced {
            advance(to: lastAdvanced)
        }
    }

    /// The item's own lines `delay` seconds later (negative: earlier), handed over `lookAhead` seconds sooner than
    /// that needs, for the Sync panel's list of what is coming.
    func setDelay(_ next: Double, lookAhead: Double = 0) {
        // In whole 10 s steps: each change costs AVPlayer a new start on the track (`revive`), so dragging the ruler
        // through the negatives changes it once in a while, not at every tick.
        asked = (next, lookAhead)
        // While the item's own lines are translated, they come a minute ahead (`translationAhead`).
        let reading = translator != nil && translatesNativeText ? Self.translationAhead : 0
        let needed = max(0, -next) + max(0, lookAhead, reading)
        let nextAhead = needed > 0 ? (needed / 10).rounded(.up) * 10 : 0
        guard next != delay || nextAhead != ahead else { return }
        let wasScheduling = schedules
        let aheadChanged = nextAhead != ahead
        delay = next
        ahead = nextAhead
        schedule.delay = next
        schedule.ahead = nextAhead
        if aheadChanged {
            for output in outputs.allObjects { output.advanceIntervalForDelegateInvocation = nextAhead }
            revive()
        }
        guard wasScheduling, !schedules else { return }
        // Off again: what is up now is whatever the player's clock has due, not what was queued last.
        if let lastAdvanced, let now = schedule.lines(at: lastAdvanced) { lines = now }
        schedule.reset()
        nativeShown = nil
    }

    /// Whether one of the item's own subtitles is chosen (`nativeText`), once its selection can be read.
    private func readNativeSelection() {
        guard let item else { return }
        Task { [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let self, self.item === item else { return }
            self.nativeText = item.currentMediaSelection.selectedMediaOption(in: group) != nil
        }
    }
    /// When `revive` chose the track again: the selection changes it causes are not the viewer's.
    @ObservationIgnored private var revivedAt: Date?

    /// AVPlayer hands an output nothing more once its interval changes during playback (a new output, or a seek, does
    /// not help either), until the track is chosen again: off and straight back on, which also hands over the line up
    /// now and those ahead.
    private func revive() {
        guard let item else { return }
        Task { [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let self, self.item === item, document == nil,
                  let option = item.currentMediaSelection.selectedMediaOption(in: group) else { return }
            revivedAt = Date()
            item.select(nil, in: group)
            item.select(option, in: group)
        }
    }

    /// Clears the lines once no subtitle is chosen. A newly chosen one sends its own lines, sometimes before this.
    @objc private func selectionChanged() {
        mediaSelectionChanged()
        guard let item else { return }
        Task { [weak self, weak item] in
            guard let item, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let self, self.item === item else { return }
            // `revive` turning the track off and on: the same lines, still wanted.
            if let revivedAt, Date().timeIntervalSince(revivedAt) < 2, item.currentMediaSelection.selectedMediaOption(in: group) != nil { return }
            // A track change too: the old track's lines must not wait behind the new one's.
            self.schedule.reset()
            self.heard.reset()
            self.nativeShown = nil
            self.nativeText = item.currentMediaSelection.selectedMediaOption(in: group) != nil
            self.lookForStyledTrack()
            if let option = item.currentMediaSelection.selectedMediaOption(in: group) {
                if self.document != nil, !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { self.nativeChosen() }
                return
            }
            guard self.document == nil else { return }
            self.lines = []
        }
    }
}

/// The playing video's subtitle lines over its picture, in the chosen style.
struct SubtitleOverlay: View {
    let cues: SubtitleCues
    /// The picture fills the view and is cropped, rather than fitting inside it.
    var fills = false
    /// The picture is stretched to the view's shape.
    var stretches = false
    /// iPhone and iPad (#4187): the subtitles keep the size they have at Fit and go on the part of the picture on
    /// screen, so Fill, Stretch or a zoom (`zoom`, over Fit) never crops them or makes them grow.
    var keepsFitSize = false
    var zoom: PictureZoom? = nil
    var aspectRatio: CGFloat? = nil
    /// Keep the two reading bands apart, including when the main subtitles are placed at the top.
    static func secondaryStyle(for primary: SubtitleStyle) -> SubtitleStyle {
        SubtitleStyle.defaultStyle(for: .secondary, primary: primary)
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let fit = cues.videoRect(in: proxy.size, fills: false, aspectRatio: aspectRatio)
            let video = cues.videoRect(in: proxy.size, fills: fills, stretches: stretches, aspectRatio: aspectRatio)
            let shown = keepsFitSize ? shownRect(in: bounds, fit: fit, video: video) : nil
            let textPicture = !keepsFitSize && (fills || stretches) ? bounds : fit
            // With the black bars (#11460): the same picture for the letters' size, a taller one for their place.
            let primaryShown = cues.style.usesScreenMargins ? cues.style.area(around: shown ?? textPicture, in: bounds) : shown
            if !cues.native, cues.styled.isActive {
                StyledSubtitleCanvas(styled: cues.styled, picture: keepsFitSize ? fit : video, visible: bounds,
                                     style: cues.style, video: cues.pictureSize, shown: primaryShown)
            }
            // Following the primary (#10246), the secondary's plain lines stack right beside them at the
            // primary's place: above a primary in the lower half, below one in the upper half. Alone, they
            // keep that place, so the band doesn't jump when a primary line comes and goes.
            // An ASS primary is drawn where its script puts it, so then the secondary keeps its own band.
            let following = !cues.native && !cues.styled.isActive && cues.secondary.map { $0.style.followsPrimary && !$0.styled.isActive } == true
            if following, let secondary = cues.secondary {
                let style = cues.style.effectiveTextStyle
                let secondStyle = secondary.style.clamped.effectiveTextStyle
                let primary = SubtitleLines(lines: cues.lines, style: style,
                                            letters: max(12, textPicture.height * style.size / 100))
                let second = SubtitleLines(lines: secondary.lines, style: secondStyle,
                                           letters: max(12, textPicture.height * secondStyle.size / 100))
                if !cues.lines.isEmpty || !secondary.lines.isEmpty {
                    VStack(spacing: max(12, textPicture.height * style.size / 100) * 0.15) {
                        if style.y >= 0.5 {
                            if !secondary.lines.isEmpty { second }
                            if !cues.lines.isEmpty { primary }
                        } else {
                            if !cues.lines.isEmpty { primary }
                            if !secondary.lines.isEmpty { second }
                        }
                    }
                    .subtitlePlacement(style, in: primaryShown ?? textPicture, width: textPicture.width * style.width)
                }
            } else {
                if !cues.native, !cues.lines.isEmpty {
                    let style = cues.style.effectiveTextStyle
                    SubtitleLines(lines: cues.lines, style: style, letters: max(12, textPicture.height * style.size / 100))
                        .subtitlePlacement(style, in: primaryShown ?? textPicture, width: textPicture.width * style.width)
                }
                if !cues.native, let secondary = cues.secondary {
                    let style = secondary.style.clamped
                    let secondaryShown = style.usesScreenMargins ? style.area(around: shown ?? textPicture, in: bounds) : shown
                    if secondary.styled.isActive {
                        StyledSubtitleCanvas(styled: secondary.styled, picture: textPicture, visible: bounds,
                                             style: style, video: cues.pictureSize, anchorsToStyle: true, shown: secondaryShown)
                    }
                    if !secondary.lines.isEmpty {
                        let textStyle = style.effectiveTextStyle
                        SubtitleLines(lines: secondary.lines, style: textStyle, letters: max(12, textPicture.height * textStyle.size / 100))
                            .subtitlePlacement(style, in: secondaryShown ?? textPicture, width: textPicture.width * style.width)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// The part of the picture on screen (#4187): its filled, stretched or zoomed rect within the view. At Fit it is
    /// the fitted picture, so nothing moves.
    private func shownRect(in bounds: CGRect, fit: CGRect, video: CGRect) -> CGRect {
        let picture = zoom.map { $0.rect(of: fit, in: bounds.size) } ?? video
        let shown = picture.intersection(bounds)
        return shown.isNull || shown.isEmpty ? fit : shown
    }
}

/// A subtitle's lines in `style`, the letters `letters` points tall, each line on its own box when the style has one.
struct SubtitleLines: View {
    let lines: [String]
    let style: SubtitleStyle
    let letters: CGFloat
    /// Keeps each line on one line, shrinking it to fit: the preview's sample.
    var oneLine = false

    var body: some View {
        let style = self.style.effectiveTextStyle
        let backdrop = style.backgroundRGBA
        VStack(spacing: letters * 0.15) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(font)
                    .foregroundStyle(Color(subtitleRGBA: style.foregroundRGBA))
                    .subtitleEdge(style, letters: letters)
                    .padding(.horizontal, backdrop.alpha == 0 ? 0 : letters * 0.3)
                    .padding(.vertical, backdrop.alpha == 0 ? 0 : letters * 0.06)
                    .background(Color(subtitleRGBA: backdrop), in: RoundedRectangle(cornerRadius: letters * 0.12, style: .continuous))
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(oneLine ? 1 : nil)
        .minimumScaleFactor(oneLine ? 0.5 : 1)
        .fixedSize(horizontal: false, vertical: true)
        .subtitleDynamicRange(style)
        .opacity(style.opacity)
    }

    private var font: Font {
        let style = self.style.effectiveTextStyle
        var font = style.font.map { Font.custom($0, fixedSize: letters) } ?? .system(size: letters)
        if style.bold { font = font.bold() }
        if style.italic { font = font.italic() }
        return font
    }

}

private extension Color {
    init(subtitleRGBA rgba: SubtitleStyle.RGBA) {
        let rgba = rgba.clamped
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

extension View {
    /// Multiplication happens inside an extended-linear floating-point drawing group, preserving RGB above 1.
    /// The compositor maps those EDR values to the current display headroom; SDR displays remain SDR.
    @ViewBuilder func subtitleDynamicRange(_ style: SubtitleStyle) -> some View {
        if style.hdrEnabled {
            let gain = style.clamped.hdrBrightness
            colorMultiply(Color(.sRGBLinear, red: gain, green: gain, blue: gain))
                .drawingGroup(opaque: false, colorMode: .extendedLinear)
                .allowedDynamicRange(.high)
        } else { self }
    }

    /// Places a subtitle on `picture` (a rect in the parent's space) where `style` says: its lines in a box
    /// `style.width` of the picture wide centred on `x`, and the point `y` of the way through its height `y` of the
    /// way down the picture.
    func subtitlePlacement(_ style: SubtitleStyle, in picture: CGRect, width: CGFloat? = nil) -> some View {
        // `width`: the lines' own width when it comes from another rect than the one they are placed on (#4187).
        frame(width: min(picture.width, width ?? picture.width * style.width))
            .alignmentGuide(.leading) { d in d.width / 2 - picture.minX - picture.width * style.x }
            .alignmentGuide(.top) { d in d.height * style.y - picture.minY - picture.height * style.y }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The subtitle edge styles, near enough to how AVPlayer's renderer draws them.
    @ViewBuilder func subtitleEdge(_ style: SubtitleStyle, letters: CGFloat) -> some View {
        let step = max(1, letters * 0.04)
        let shadowColor = Color(subtitleRGBA: style.shadowColor).opacity(0.85)
        let outlineColor = Color(subtitleRGBA: style.outlineColor)
        switch style.edge {
        case .none: self
        case .shadow: subtitleDropShadow(color: shadowColor, radius: style.shadowRadius, step: step)
        case .outline: subtitleOutline(color: outlineColor, width: step * style.outlineWidth)
        case .outlineAndShadow:
            subtitleOutline(color: outlineColor, width: step * style.outlineWidth)
                .subtitleDropShadow(color: shadowColor, radius: style.shadowRadius, step: step)
        case .raised: shadow(color: shadowColor, radius: 0, x: step, y: step)
        case .depressed: shadow(color: shadowColor, radius: 0, x: -step, y: -step)
        }
    }

    @ViewBuilder private func subtitleOutline(color: Color, width: CGFloat) -> some View {
        if width > 0 {
            shadow(color: color, radius: 0, x: width, y: 0).shadow(color: color, radius: 0, x: -width, y: 0)
                .shadow(color: color, radius: 0, x: 0, y: width).shadow(color: color, radius: 0, x: 0, y: -width)
        } else { self }
    }

    @ViewBuilder private func subtitleDropShadow(color: Color, radius: Double, step: CGFloat) -> some View {
        if radius > 0 { shadow(color: color, radius: step * radius, x: step * 0.6, y: step * 0.6) }
        else { self }
    }
}

/// The item's audio tracks and subtitles, for the options menu.
@MainActor @Observable final class MediaTracks {
    struct Group {
        let group: AVMediaSelectionGroup
        let options: [AVMediaSelectionOption]
        /// The menu's names for them (`TrackLabel`): the language and what else is known, not just the language.
        let names: [AVMediaSelectionOption: String]
        let descriptions: [TrackLabel.Option]
        init(group: AVMediaSelectionGroup, options: [AVMediaSelectionOption], details: [String: TrackDetail]) {
            self.group = group; self.options = options
            var shown: [TrackLabel.Option] = []
            descriptions = options.map { option in
                let title = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: .commonIdentifierTitle).first?.stringValue
                let detail = title.flatMap { details[$0] }
                // A file that wasn't repackaged has no details: its audio codec comes from the option itself (#2204).
                let format = detail?.format ?? (detail == nil ? TrackLabel.format(subTypes: option.mediaSubTypes.map(\.uint32Value)) : nil)
                // Forced, SDH and commentary as the stream marks them, besides what the title names (#6818).
                let shownTitle = detail?.title.isEmpty == false ? detail?.title : title
                var kind = TrackKind.named(shownTitle ?? title)
                if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { kind.insert(.forced) }
                if option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) { kind.insert(.sdh) }
                if option.hasMediaCharacteristic(.isAuxiliaryContent) { kind.insert(.commentary) }
                let description = TrackLabel.Option(displayName: option.displayName, language: option.extendedLanguageTag ?? option.locale?.identifier,
                                                    title: shownTitle, format: format, rendition: title, kind: kind)
                // A repackaged track without a title of its own is NAMEd after its language or format ("AAC 2.0 (2)"):
                // that isn't a title, and showing it as one printed the format twice, "AAC 2.0 (2) · AAC 2.0" (#3095).
                // The description keeps it, so a remembered pick still matches.
                var label = description
                if detail?.title.isEmpty == true { label.title = nil }
                shown.append(label)
                return description
            }
            names = Dictionary(zip(options, TrackLabel.names(shown))) { first, _ in first }
        }
        func name(_ option: AVMediaSelectionOption) -> String { names[option] ?? option.displayName }
    }
    private(set) var audio: Group?
    private(set) var legible: Group?
    /// Bumped by a selection, so the menus show the new choice.
    private var revision = 0
    @ObservationIgnored private weak var item: AVPlayerItem?

    func follow(_ item: AVPlayerItem?) {
        self.item = item
        audio = nil; legible = nil
    }

    static func subtitleGroup(_ item: AVPlayerItem) async -> Group? {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return nil }
        let details = (item.asset as? AVURLAsset).map { Remux.trackDetails($0.url).subtitles } ?? [:]
        return Group(group: group, options: group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }, details: details)
    }

    static func audioGroup(_ item: AVPlayerItem) async -> Group? {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return nil }
        let details = (item.asset as? AVURLAsset).map { Remux.trackDetails($0.url).audio } ?? [:]
        return Group(group: group, options: group.options, details: details)
    }

    func load(_ item: AVPlayerItem) async {
        let subtitles = await Self.subtitleGroup(item)
        guard self.item === item else { return }
        legible = subtitles
        // AVKit's native tvOS Audio menu only shows each option's display name. The transport bar also gets
        // our detailed, selectable Audio Tracks menu, using the same labels as iOS and macOS (#2388).
        let audio = await Self.audioGroup(item)
        guard self.item === item else { return }
        self.audio = audio
    }

    func selectionChanged() { revision += 1 }

    func selected(in group: Group) -> AVMediaSelectionOption? {
        _ = revision
        return item?.currentMediaSelection.selectedMediaOption(in: group.group)
    }

    func select(_ option: AVMediaSelectionOption?, in group: Group) {
        item?.select(option, in: group.group)
        revision += 1
    }
}

/// The same explicit track choices on Mac, iPhone and iPad, including same-language renditions.
struct EmbeddedSubtitlePicker: View {
    let session: PlaybackSession
    var title = L10n.text("Subtitles")

    /// Whether it draws anything, and so names the set.
    static func shows(_ session: PlaybackSession) -> Bool {
        if let mpv = session.mpv, !mpv.subtitleTracks.isEmpty { return true }
        if let group = session.mediaTracks.legible, !group.options.isEmpty { return true }
        return false
    }

    var body: some View {
        if let mpv = session.mpv, !mpv.subtitleTracks.isEmpty {
            // The mpv engine's own tracks (`MPVPlayback`); it draws them itself.
            let tracks = mpv.subtitleTracks, names = MPVTrack.names(tracks)
            Picker(title, selection: Binding(
                get: { session.externalSubtitles.selected == nil ? mpv.selectedSubtitle : nil },
                set: { session.chooseMPVSubtitle($0) }
            )) {
                Text(L10n.text("Off")).tag(Int?.none)
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in Text(names[index]).tag(Optional(track.id)) }
            }
            .pickerStyle(.inline)
        } else if let group = session.mediaTracks.legible, !group.options.isEmpty {
            Picker(title, selection: Binding(
                get: { session.externalSubtitles.selected == nil ? session.mediaTracks.selected(in: group) : nil },
                set: { session.chooseSubtitle($0, in: group.group) }
            )) {
                if group.group.allowsEmptySelection { Text(L10n.text("Off")).tag(AVMediaSelectionOption?.none) }
                ForEach(group.options, id: \.self) { Text(group.name($0)).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
        } else if session.externalSubtitles.selected != nil {
            Button(L10n.text("Off")) { session.externalSubtitles.select(nil) }
        }
    }
}

/// The document a slot shows, read by its translator: swapped for a longer one as a generated track grows.
final class LiveSubtitleDocument: @unchecked Sendable {
    var document: SubtitleDocument?
}
