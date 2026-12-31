#if !os(tvOS)
import SwiftUI
import TVCore

/// Lyrics on the Now Playing screen, as Music shows them: large and bold, the line being sung
/// bright and held a third of the way down, the rest faded. Tapping a line plays from it. Without
/// lyrics the panel says so in the same space, so nothing around it moves. Timed lyrics move as Music's do
/// (MusicSpringLyrics, #7385); Reduce Motion, iOS 17 and untimed lyrics keep the plain list below.
struct MusicNowPlayingLyrics: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fontScale: CGFloat { MusicLyricsLook.shared.scale }
    private var blurStrength: Double { MusicLyricsLook.shared.appearance.blurStrength }
    @State private var scrolled: Int?
    /// The panel's height, for the room under the last line (below).
    @State private var panelHeight: CGFloat = 0
    var showsTranslation = true
    /// Room over the first line, beside its own margin: the title floating over full-height lyrics.
    var topRoom: CGFloat = 0
    /// False while the controls are faded out (#8165): the first tap anywhere only brings them back,
    /// so it must not also play from the line under the finger and interrupt the song.
    var tapSeeks = true
    #if os(macOS)
    // A window's worth of room: larger lines.
    private var size: CGFloat { CGFloat(32 * fontScale) }
    private var translationSize: CGFloat { CGFloat(18 * fontScale) }
    private let spacing: CGFloat = 30
    #else
    private var size: CGFloat { CGFloat(28 * fontScale) }
    private var translationSize: CGFloat { CGFloat(17 * fontScale) }
    private let spacing: CGFloat = 24
    #endif

    var body: some View {
        let music = store.music
        if let lyrics = music.lyrics {
            if #available(iOS 18, macOS 15, *), lyrics.synced, !reduceMotion, !Self.qaPlain {
                MusicSpringLyrics(lyrics: lyrics, music: music, size: size, translationSize: translationSize,
                                  spacing: spacing * max(1, fontScale) * MusicLyricsLook.shared.lineSpacing,
                                  showsTranslation: showsTranslation, blurStrength: blurStrength, topRoom: topRoom, tapSeeks: tapSeeks)
            } else {
                plain(lyrics, music)
            }
        } else if music.lyricsLoading || music.busy {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if music.lyricsInstrumental {
                // A song with no words says so, rather than that its lyrics weren't found (#7417).
                EmptyResults(symbol: "music.note", title: L10n.text("Instrumental Music"), message: L10n.text("This song has no vocals, so there are no lyrics."), fills: true)
            } else {
                EmptyResults(symbol: "quote.bubble", title: L10n.text("No Lyrics"), message: L10n.text("None of the catalogs has lyrics for this song."), fills: true)
            }
        }
    }

    #if DEBUG
    /// `-qaPlainLyrics 1`: the plain list instead of MusicSpringLyrics, to compare the two (frame gaps, CPU).
    private static let qaPlain = UserDefaults.standard.bool(forKey: "qaPlainLyrics")
    #else
    private static let qaPlain = false
    #endif

    @ViewBuilder private func plain(_ lyrics: MusicLyrics, _ music: MusicPlaybackSession) -> some View {
        let activeIndices = music.currentLyricIndices
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: spacing * max(1, fontScale) * MusicLyricsLook.shared.lineSpacing) {
                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                    let faded = lyrics.synced && !activeIndices.contains(index)
                    let wordTimed = lyrics.synced && line.words?.isEmpty == false
                    let alignment = MusicLyricAlignment.shown(for: line, primaryAgent: primaryAgent)
                    MusicLyricRow(line: line, fontSize: size, auxiliarySize: translationSize, active: !faded,
                                  synced: lyrics.synced, color: .white, music: music,
                                  alignment: alignment, showsTranslation: showsTranslation,
                                  translationOpacity: (1, 0.32), followsPlayer: true)
                    .scaleEffect(wordTimed && faded && !reduceMotion ? 0.97 : 1, anchor: alignment.anchor)
                    // Reduce Motion: no scaling, the lines crossfade as they light up.
                    .animation(reduceMotion ? .easeInOut(duration: 0.3) : (wordTimed ? .spring(response: 0.55, dampingFraction: 0.86) : .easeOut(duration: 0.3)), value: faded)
                    .contentShape(.rect)
                    .onTapGesture { if tapSeeks, lyrics.synced { music.seek(toLyric: line) } }
                    .id(index)
                }
                Text(L10n.text("Lyrics from %@", lyrics.sourceName ?? lyrics.platform.name)).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }
            .scrollTargetLayout()
            .padding(.top, 28 + topRoom).padding(.bottom, 28)
        }
        .scrollPosition(id: $scrolled, anchor: UnitPoint(x: 0.5, y: 0.3))
        // Room under the last line, so it (and its translation under it) can scroll up to the
        // anchor instead of stopping at the panel's foot, cut by the fade (#6581). At a large
        // text size the fixed 28 pt left the last lines unreachable there (#6737).
        .contentMargins(.bottom, panelHeight * 0.7, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        // The lines fade in and out at the panel's edges instead of being cut.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        // Once the lines are laid out: set as the panel appeared, the position was dropped, and
        // reopening the player left the lyrics at the top until the next line.
        .task { try? await Task.sleep(for: .milliseconds(60)); scrolled = music.currentLyric }
        .onChange(of: music.currentLyric) { _, index in
            guard let index else { return }
            let wordTimed = lyrics.lines.indices.contains(index) && lyrics.lines[index].words?.isEmpty == false
            withAnimation(reduceMotion ? nil : (wordTimed ? .spring(response: 0.65, dampingFraction: 0.9) : .smooth(duration: 0.5))) { scrolled = index }
        }
    }
}

/// Timed lyrics in Now Playing on iOS 18, iPadOS 18 and macOS 15 and later, moving as Music's do (#7385; after the open
/// source AMLL player's behaviour, not its code). When the next line starts, the lines don't scroll as one sheet: each
/// springs to its new place a moment after the line above it, so they ripple up and settle with a small bounce. The
/// line being sung swells to full size; the others stand back, a little smaller and softly blurred the further they
/// are from it. Words float up as they are sung, and long held ones glow (MusicLyricText.floats).
///
/// Cost: one display-frame clock only for the line being sung (as before); the ripple is SwiftUI offsets on the rows
/// on screen, for about a second per line, and nothing runs while a line is held or the song is paused. Scrolling by
/// hand clears the blur, and the next line brings the view back.
@available(iOS 18, macOS 15, *)
struct MusicSpringLyrics: View {
    private static let space = "music.springLyrics"
    /// Where the line being sung is held: a third of the way down, as before.
    private static let anchor: CGFloat = 0.3

    let lyrics: MusicLyrics
    let music: MusicPlaybackSession
    let size: CGFloat
    let translationSize: CGFloat
    let spacing: CGFloat
    let showsTranslation: Bool
    let blurStrength: Double
    var topRoom: CGFloat = 0
    var tapSeeks = true

    @State private var position = ScrollPosition(idType: Int.self)
    @State private var panelHeight: CGFloat = 0
    /// The lines lit and the line being sung, copied from the session only when they change: reading them here would
    /// lay out every line again at each progress tick.
    @State private var active: Set<Int> = []
    @State private var current: Int?
    @State private var wave = MusicLyricsWave()
    /// Scrolled by hand since the view last followed the song: no blur, so every line reads.
    @State private var browsing = false
    @State private var layout = MusicLyricsLayout()

    var body: some View {
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        ScrollView(showsIndicators: false) {
            // Lazy: only the rows on screen exist, so long lyrics cost no more than short ones; a non-lazy stack laid
            // out every line again at each frame of the word sweep and dropped frames.
            LazyVStack(alignment: .leading, spacing: spacing) {
                // Room over the first line. In the lines, as the room under the last one, rather than padding: the
                // scroll view measures its kept position from the lines and nudged them by the padding otherwise.
                Color.clear.frame(height: max(0, 28 + topRoom - spacing))
                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                    // Only the rows whose look or motion changes are drawn again when a line changes: the others
                    // compare equal (MusicSpringLyricRow ==), however long the lyrics.
                    let lit = active.contains(index)
                    let distance = current.map { min(5, abs(index - $0)) } ?? 0
                    MusicSpringLyricRow(line: line, index: index, size: size, translationSize: translationSize,
                                        alignment: MusicLyricAlignment.shown(for: line, primaryAgent: primaryAgent),
                                        faceKey: MusicLyricsLook.shared.faceKey,
                                        showsTranslation: showsTranslation, lit: lit, sung: !lit && index < (current ?? -1),
                                        blur: CGFloat(MusicLyricsAppearance.springBlurRadius(strength: blurStrength, distance: distance,
                                                                                             size: Double(size), browsing: browsing, current: lit)),
                                        blurs: blurStrength > 0, motion: wave.motion(for: index), music: music,
                                        tapSeeks: tapSeeks)
                        .equatable()
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { layout.rows[index] = $0 }
                        .id(index)
                }
                Text(L10n.text("Lyrics from %@", lyrics.sourceName ?? lyrics.platform.name)).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                // Room under the last line, so it can reach the anchor (#6581, #6737). In the lines rather than a
                // content margin, for the same reason, and so the scroll view's anchors measure from the whole panel.
                Color.clear.frame(height: panelHeight * 0.7)
            }
            .scrollTargetLayout()
            .coordinateSpace(.named(Self.space))
        }
        .scrollPosition($position, anchor: UnitPoint(x: 0.5, y: Self.anchor))
        .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in layout.scroll = geometry }
        .onScrollPhaseChange { _, phase in
            layout.phase = phase
            if phase == .interacting, !browsing { withAnimation(.smooth(duration: 0.3)) { browsing = true } }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .background { MusicLyricsFollower(music: music, active: $active, current: $current) }
        // Once the lines are laid out, as before: set as the view appeared, the position was dropped.
        .task {
            try? await Task.sleep(for: .milliseconds(60))
            if let current { await reach(current, animated: false) }
        }
        .onChange(of: current) { _, index in follow(index) }
        // Kept frames of lines out of sight would be wrong at another size: they are measured again as they show.
        .onChange(of: [size, translationSize, spacing, showsTranslation ? 1 : 0]) { layout.rows = [:] }
    }

    /// The scroll offset that holds line `index` at the anchor, once the line is laid out: set as an offset, so the
    /// ripple knows exactly how far the lines jump.
    private func spot(for index: Int) -> (target: CGFloat, height: CGFloat)? {
        guard let row = layout.rows[index], let scroll = layout.scroll, scroll.containerSize.height > 0 else { return nil }
        // The panel's own height: the scroll geometry's container leaves out the room kept under the last line.
        let height = panelHeight > 0 ? panelHeight : scroll.containerSize.height + scroll.contentInsets.top + scroll.contentInsets.bottom
        let lowest = -scroll.contentInsets.top
        let highest = max(lowest, scroll.contentSize.height + scroll.contentInsets.bottom - height)
        return (min(highest, max(lowest, row.minY + Self.anchor * (row.height - height))), height)
    }

    /// Brings a line that may not be laid out yet to the anchor: first scrolled into view, so the lazy list lays it out.
    private func reach(_ index: Int, animated: Bool) async {
        if spot(for: index) == nil {
            position.scrollTo(id: index, anchor: .top)
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard let spot = spot(for: index) else { return }
        withAnimation(animated ? .smooth(duration: 0.45) : nil) { position.scrollTo(y: spot.target) }
    }

    /// Brings the line being sung to the anchor. A next line close by moves as a ripple: the scroll jumps there at once
    /// and every row on screen starts where it was drawn, then springs home after its own short wait. A seek, or a view
    /// scrolled away by hand, scrolls there in one smooth move instead.
    private func follow(_ index: Int?) {
        guard let index else { return }
        // Not from under a finger: the next line brings the view back.
        guard layout.phase != .interacting, layout.phase != .tracking else { return }
        let wasBrowsing = browsing
        if browsing { withAnimation(.smooth(duration: 0.5)) { browsing = false } }
        guard let spot = spot(for: index), let scroll = layout.scroll else {
            // A line not laid out yet (a seek far away).
            Task { await reach(index, animated: true) }
            return
        }
        let target = spot.target, height = spot.height
        let shift = target - scroll.contentOffset.y
        guard abs(shift) > 0.5 else { return }
        if wasBrowsing || abs(shift) > height * 0.75 {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) { position.scrollTo(y: target) }
            return
        }
        // The rows on screen before or after the jump, and a few past them that the lazy list lays out only once the
        // jump brings them in; the others are out of sight and stay put.
        let margin = abs(shift) + height * 0.25
        let seen = layout.rows.filter { $0.value.maxY > target - margin && $0.value.minY < target + height + margin }.keys
        var next = wave
        next.generation += 1
        next.shift = shift
        next.anchor = index
        next.start = Date.timeIntervalSinceReferenceDate
        next.before = wave.generation > 0 ? .init(shift: wave.shift, anchor: wave.anchor, start: wave.start, low: wave.low, high: wave.high) : nil
        next.low = max(0, (seen.min() ?? index) - 4)
        next.high = (seen.max() ?? index) + 6
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            position.scrollTo(y: target)
            wave = next
        }
        #if DEBUG && os(iOS)
        // Where the scroll landed against where the ripple assumed it would (`-qaFrameGaps 1`).
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            QAFrameGaps.note(String(format: "lyrics line %d shift %.1f target %.1f landed %.1f height %.1f rows %d-%d",
                                    index, shift, target, layout.scroll?.contentOffset.y ?? .nan, height, next.low, next.high))
        }
        #endif
    }
}

/// One line of MusicSpringLyrics: its size, blur and ripple. Equal rows are not drawn again.
@available(iOS 18, macOS 15, *)
private struct MusicSpringLyricRow: View, Equatable {
    let line: MusicLyricLine
    let index: Int
    let size: CGFloat
    let translationSize: CGFloat
    let alignment: MusicLyricAlignment
    /// The picked face and weight (#10038): equal rows are not drawn again, so a change here must un-equal them.
    let faceKey: String
    let showsTranslation: Bool
    let lit: Bool
    let sung: Bool
    let blur: CGFloat
    /// Constant while lines light up and browsing changes, so those changes keep each row's view identity.
    let blurs: Bool
    let motion: MusicLyricsWave.Motion?
    let music: MusicPlaybackSession
    var tapSeeks = true
    /// Whether the lazy list has shown this row yet: a row laid out mid-move starts its part in it as it appears.
    @State private var appeared = false

    private struct Trigger: Equatable {
        var generation: Int
        var appeared: Bool
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.index == b.index && a.lit == b.lit && a.sung == b.sung && a.blur == b.blur && a.blurs == b.blurs && a.motion == b.motion && a.size == b.size
            && a.translationSize == b.translationSize && a.alignment == b.alignment && a.faceKey == b.faceKey && a.showsTranslation == b.showsTranslation
            && a.music === b.music && a.line == b.line && a.tapSeeks == b.tapSeeks
    }

    var body: some View {
        content
            .animation(.smooth(duration: 0.5), value: blur)
            // The line coming in swells into place with a little overshoot; the one leaving settles back.
            .scaleEffect(lit ? 1 : 0.97, anchor: alignment.anchor)
            .animation(.spring(response: 0.6, dampingFraction: 0.75), value: lit)
            .keyframeAnimator(initialValue: motion?.offset(at: Date.timeIntervalSinceReferenceDate) ?? 0,
                              trigger: Trigger(generation: motion?.generation ?? -1, appeared: appeared)) { content, offset in
                content.offset(y: offset)
            } keyframes: { _ in
                MusicLyricsWave.track(motion)
            }
            .onAppear { appeared = true }
            .contentShape(.rect)
            .onTapGesture { if tapSeeks { music.seek(toLyric: line) } }
    }

    /// Off omits the blur altogether: no softening and no offscreen rendering pass.
    @ViewBuilder private var content: some View {
        let row = MusicLyricRow(line: line, fontSize: size, auxiliarySize: translationSize, active: lit, synced: true,
                                color: .white, music: music, alignment: alignment, showsTranslation: showsTranslation,
                                translationOpacity: (1, 0.32), followsPlayer: true, floats: true, sung: sung)
        if blurs {
            row.blur(radius: blur)
        } else {
            row
        }
    }
}

/// Copies the lit lines and the line being sung out of the session, which changes them at its progress ticks, so the
/// lyrics are laid out only when a line changes.
@available(iOS 18, macOS 15, *)
private struct MusicLyricsFollower: View {
    let music: MusicPlaybackSession
    @Binding var active: Set<Int>
    @Binding var current: Int?

    var body: some View {
        Color.clear
            .onChange(of: music.currentLyricIndices, initial: true) { _, indices in active = indices }
            .onChange(of: music.currentLyric, initial: true) { _, index in current = index }
    }
}

/// Frames kept between line changes without drawing anything again: each row's frame in the lines, and the scroll
/// view's geometry and phase.
@available(iOS 18, macOS 15, *)
private final class MusicLyricsLayout {
    var rows: [Int: CGRect] = [:]
    var scroll: ScrollGeometry?
    var phase: ScrollPhase = .idle
}

/// One move to the next line: how far the lines jumped, and the rows on screen that spring back from there.
struct MusicLyricsWave: Equatable {
    var generation = 0
    var shift: CGFloat = 0
    var anchor = 0
    /// When the jump happened (seconds since the reference date): rows the lazy list lays out later join in step.
    var start: Double = 0
    var low = 0
    var high = -1
    /// The move before this one, for rows still settling from it when this one starts.
    var before: Earlier?

    struct Earlier: Equatable {
        var shift: CGFloat
        var anchor: Int
        var start: Double
        var low: Int
        var high: Int
    }

    /// Slightly under-damped: lines overshoot their place by a point or two and settle.
    static let spring = Spring(response: 0.5, dampingRatio: 0.8)
    /// From the line being sung on, in the direction of travel, each row waits a little longer than the one before it:
    /// 50 ms more for the first, each step a little shorter than the last.
    static let stagger = 0.05
    static let decay = 1.05
    static let longestWait = 0.4

    /// A row's part in this move, when it is on screen. Its offset from its place is a function of time alone, so a
    /// row the lazy list lays out mid-move, or a move that starts before the last one settled, picks up exactly where
    /// the row is drawn.
    struct Motion: Equatable {
        var generation: Int
        /// The jump, plus what was left of the move before.
        var from: CGFloat
        var wait: Double
        var start: Double

        func offset(at time: Double) -> CGFloat {
            let elapsed = time - start
            guard elapsed > wait else { return from }
            return MusicLyricsWave.spring.value(fromValue: from, toValue: 0, initialVelocity: 0, time: elapsed - wait)
        }
    }

    func motion(for index: Int) -> Motion? {
        guard index >= low && index <= high else { return nil }
        var left: CGFloat = 0
        if let before, index >= before.low && index <= before.high {
            let earlier = Motion(generation: 0, from: before.shift,
                                 wait: Self.wait(index, anchor: before.anchor, shift: before.shift), start: before.start)
            left = earlier.offset(at: start)
        }
        return Motion(generation: generation, from: shift + left, wait: Self.wait(index, anchor: anchor, shift: shift), start: start)
    }

    static func wait(_ index: Int, anchor: Int, shift: CGFloat) -> Double {
        let steps = shift >= 0 ? index - anchor : anchor - index
        guard steps > 0 else { return 0 }
        let wait = stagger * (1 - pow(1 / decay, Double(steps))) / (1 - 1 / decay)
        return min(longestWait, wait)
    }

    /// Held where it was drawn for its wait, then sprung home; a row laid out during the move starts where the move
    /// has got to. A row that left the screen just goes home.
    static func track(_ motion: Motion?) -> some Keyframes<CGFloat> {
        let now = Date.timeIntervalSinceReferenceDate
        let start = motion?.offset(at: now) ?? 0
        let wait = motion.map { max(0, $0.wait - (now - $0.start)) } ?? 0
        return KeyframeTrack(\CGFloat.self) {
            MoveKeyframe(start)
            LinearKeyframe(start, duration: max(wait, 0.001))
            SpringKeyframe(0, spring: motion == nil ? Spring(duration: 0.001) : spring)
        }
    }
}

/// The list repeat's glyph, shared by the player's button and Up Next's (#10661): two arrows pointing
/// right while it is off, so it reads apart from Repeat All, and the repeat arrows while it is on.
struct MusicRepeatSymbol: View {
    let on: Bool
    var size: CGFloat = 17

    var body: some View {
        if !on {
            let arrowScale = size / 12
            Canvas { context, size in
                let lineWidth = 1.34 * arrowScale
                let start = lineWidth / 2
                let tip = size.width
                let headBase = tip - 4 * arrowScale
                let headHalfHeight = 3 * arrowScale
                let cornerRadius = 0.65 * arrowScale
                var shafts = Path()
                var heads = Path()
                for centerY in [size.height / 4, size.height * 3 / 4] {
                    let center = CGPoint(x: headBase, y: centerY)
                    let top = CGPoint(x: headBase, y: centerY - headHalfHeight)
                    let point = CGPoint(x: tip, y: centerY)
                    let bottom = CGPoint(x: headBase, y: centerY + headHalfHeight)
                    shafts.move(to: CGPoint(x: start, y: centerY))
                    shafts.addLine(to: CGPoint(x: headBase + start, y: centerY))
                    heads.move(to: center)
                    heads.addArc(tangent1End: top, tangent2End: point, radius: cornerRadius)
                    heads.addArc(tangent1End: point, tangent2End: bottom, radius: cornerRadius)
                    heads.addArc(tangent1End: bottom, tangent2End: center, radius: cornerRadius)
                    heads.closeSubpath()
                }
                context.stroke(shafts, with: .foreground, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                context.fill(heads, with: .foreground)
            }
            .frame(width: 13 * arrowScale, height: 12 * arrowScale)
        } else {
            Image(systemName: "repeat")
                .font(.system(size: size, weight: .semibold))
        }
    }
}

/// The whole queue of what is playing; tapping a song plays it. A listening source's queue is a book's chapters, so its
/// panel showed the chapters already heard first (#5448); songs now do too (#7859): the ones played stay above the one
/// playing, dimmed, so going back to one no longer means finding it in its playlist. The count is still what is to come.
struct MusicUpNext: View {
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let queue = music.queue
        let rows = queue?.upNextRows(listsLone: music.offersSpeed) ?? []
        VStack(alignment: .leading, spacing: 0) {
            header(music, upcoming: queue?.upcomingCount ?? 0)
            if rows.isEmpty {
                EmptyResults(symbol: "list.bullet", title: L10n.text("Nothing Up Next"),
                             message: L10n.text("Play a song from search results, an album or a playlist, and the songs after it play next."), fills: true)
            } else {
                list(rows, music: music)
            }
        }
    }

    /// "Up Next" with its count and Shuffle and Repeat beside it, as in Music (#1281). Repeat One applies even to a single song;
    /// an audiobook's chapters don't repeat (#3907).
    private func header(_ music: MusicPlaybackSession, upcoming: Int) -> some View {
    HStack(spacing: 10) {
        Text(L10n.text("Up Next")).font(.headline)
        // How many songs are still to come, so a long queue reads at a glance (#1898).
        if upcoming > 0 { Text("\(upcoming)").font(.headline).monospacedDigit().foregroundStyle(.secondary) }
        Spacer()
        mode(music.playOrder.symbol, label: music.playOrder.label, on: music.playOrder != .inOrder) { music.cyclePlayOrder() }
            .disabled(!music.changesPlayOrder)
        // The same glyph as the player's repeat button (#10661): rightward arrows while off, repeat arrows while on.
        modeGlyph(label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), on: music.activeListRepeat) {
            MusicRepeatSymbol(on: music.activeListRepeat, size: 15)
        } action: { music.toggleListRepeat() }
            .disabled(!music.offersRepeat)
    }
    .padding(.top, 12).padding(.bottom, 6)
}

private func mode(_ symbol: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
    modeGlyph(label: label, on: on, glyph: {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
    }, action: action)
}

private func modeGlyph<Glyph: View>(label: String, on: Bool, @ViewBuilder glyph: () -> Glyph,
                                    action: @escaping () -> Void) -> some View {
    Button(action: action) {
        glyph()
            .foregroundStyle(on ? Color.black : Color.white)
            .frame(width: 46, height: 30)
            .background(Capsule().fill(on ? Color.white.opacity(0.9) : Color.white.opacity(0.14)))
            .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(on ? .isSelected : [])
}

private func list(_ rows: [MusicQueueRow], music: MusicPlaybackSession) -> some View {
        ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    let index = row.position, track = row.track
                    let current = row.state == .current
                    let heard = row.state == .heard
                    Button { music.jump(to: index) } label: {
                        HStack(spacing: 12) {
                            MusicArtwork(url: track.artwork, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                                Text(track.displayArtistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if current {
                                Image(systemName: "speaker.wave.2.fill").font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let duration = track.duration {
                                Text(MusicTime.text(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                        .opacity(heard ? 0.55 : 1)
                    }
                    .buttonStyle(.plain)
                    .id(index)
                    // Long-press (right-click on the Mac) takes a song that plays later back out of the queue (#3329);
                    // a song or chapter already heard, or playing, is not the queue's to drop.
                    .contextMenu {
                        if row.state == .upcoming {
                            // The queue's order is the viewer's to change (#11198): one place at a time,
                            // as a playlist is arranged. The song playing and the ones heard stay put.
                            if index > (music.queue?.index ?? 0) + 1 {
                                Button { music.moveInUpNext(at: index, by: -1) } label: {
                                    Label(L10n.text("Move Up"), menuIcon: "arrow.up")
                                }
                            }
                            if index < rows.count - 1 {
                                Button { music.moveInUpNext(at: index, by: 1) } label: {
                                    Label(L10n.text("Move Down"), menuIcon: "arrow.down")
                                }
                            }
                            Button(role: .destructive) {
                                music.removeFromUpNext(at: index)
                            } label: {
                                Label(L10n.text("Remove"), menuIcon: "trash")
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 12)
        }
        // When the song changes, the one now playing goes to the top, the songs after it below, as the list read
        // before the played ones stayed in it (#7858, #7859). A chapter's change leaves the scroll alone, as before.
        .onChange(of: music.queue?.index) { _, index in
            guard !music.offersSpeed, let index else { return }
            proxy.scrollTo(index, anchor: .top)
        }
        // Open on the song or chapter playing, the played ones above it: set as the panel appeared, the scroll was
        // dropped before the rows were laid out, as with the lyrics.
        .task {
            guard let index = music.queue?.index, index > 0 else { return }
            try? await Task.sleep(for: .milliseconds(60))
            proxy.scrollTo(index, anchor: music.offersSpeed ? .center : .top)
        }
        }
    }
}
#endif 
