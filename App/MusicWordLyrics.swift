import CoreText
import SwiftUI
import TVCore

extension ScenePhase {
    /// Whether nothing the app draws is on screen: an iPhone, iPad or TV app in the background, still playing music.
    /// Animations stop there rather than drawing frames no one sees, at the cost of the listener's battery: the word
    /// sweep of the lyrics ran on at 60 frames a second. A Mac's lyrics panel stays on screen with the app hidden.
    var hidesApp: Bool {
        #if os(macOS)
        false
        #else
        self == .background
        #endif
    }
}

/// A singer's side is independent of text direction: CoreText still sweeps Hebrew/Arabic right to left.
enum MusicLyricAlignment: Hashable {
    /// Centre is for the floating lyrics window (#5169); a singer's side is only ever leading or trailing.
    case leading, trailing, center

    init(line: MusicLyricLine, primaryAgent: String?) {
        if let agent = line.agent, !agent.isEmpty, let primaryAgent, agent != primaryAgent {
            self = .trailing
        } else { self = .leading }
    }

    static func primaryAgent(in lyrics: MusicLyrics) -> String? {
        var first: String?
        for line in lyrics.lines where line.isBackground != true {
            guard let agent = line.agent, !agent.isEmpty else { continue }
            // AMLL uses v1/v2 by convention; v2 may sing before v1. Custom identifiers
            // use the first lead voice, and a background entrance never chooses the side.
            if agent == "v1" { return agent }
            if first == nil { first = agent }
        }
        return first
    }

    /// The side a line is drawn on. A second singer's lines go to the trailing side only when the
    /// `musicAlignsDuetLyrics` default is set: there is no switch for it yet, and until that look is chosen every
    /// line stays on the side it was.
    static func shown(for line: MusicLyricLine, primaryAgent: String?) -> MusicLyricAlignment {
        // The listener's own alignment (#10038) wins over the style's side and the duet sides.
        switch MusicLyricsLook.shared.appearance.alignment {
        case "center": return .center
        case "trailing": return .trailing
        case "leading": return .leading
        default: break
        }
        return UserDefaults.standard.bool(forKey: "musicAlignsDuetLyrics") ? MusicLyricAlignment(line: line, primaryAgent: primaryAgent) : .leading
    }

    var horizontal: HorizontalAlignment { switch self { case .leading: .leading; case .trailing: .trailing; case .center: .center } }
    var frame: Alignment { switch self { case .leading: .leading; case .trailing: .trailing; case .center: .center } }
    var text: TextAlignment { switch self { case .leading: .leading; case .trailing: .trailing; case .center: .center } }
    var anchor: UnitPoint { switch self { case .leading: .leading; case .trailing: .trailing; case .center: .center } }
    /// CoreText's flush factor.
    var flush: CGFloat { switch self { case .leading: 0; case .trailing: 1; case .center: 0.5 } }
}

/// Pronunciation lines (romaji, pinyin) under the lyrics. They are read and kept with the lyrics, and shown only when
/// this default is set: there is no switch for them yet, and until one is chosen the lyrics look as they did.
enum MusicLyricRomanization { static let key = "musicShowsRomanization" }
enum MusicLyricTranslation { static let key = "musicShowsTranslation" }

/// Shared by Now Playing and Apple TV. Background voices keep their own timing and row.
struct MusicLyricRow: View {
    @AppStorage(MusicLyricRomanization.key) private var showsRomanization = false
    let line: MusicLyricLine
    let fontSize: CGFloat
    let auxiliarySize: CGFloat
    let active: Bool
    let synced: Bool
    let color: Color
    let music: MusicPlaybackSession
    var alignment: MusicLyricAlignment = .leading
    var showsTranslation = true
    /// The translation's opacity under a line being sung, and under the others.
    var translationOpacity: (lit: Double, dim: Double) = (0.7, 0.25)
    /// Inside Now Playing, whose word clock stops when the player closes (see MusicLyricText.followsPlayer).
    var followsPlayer = false
    /// Words float up as they are sung, and long ones glow (MusicLyricText.floats).
    var floats = false
    /// Already sung, before the line being sung: drawn floated (MusicLyricText.sung).
    var sung = false

    var body: some View {
        let scale: CGFloat = line.isBackground == true ? 0.72 : 1
        // The listener's colours and face (#4604), when set; otherwise the style's own, as before.
        let look = MusicLyricsLook.shared
        // A sung colour alone leaves the other lines in the style's own faded colour, not the sung one faded.
        let lit = look.sung(color)
        let rest = look.upcomingOverride ?? (look.appearance.sungColor == nil ? nil : color.opacity(0.32))
        let lighted = active || !synced
        VStack(alignment: alignment.horizontal, spacing: 4) {
            MusicLyricText(line: line, fontSize: fontSize * scale, active: active, synced: synced,
                           color: lit, music: music, alignment: alignment, followsPlayer: followsPlayer, dim: rest, highlight: look.highlight,
                           floats: floats, sung: sung)
            if showsRomanization, let romanization = line.romanization, !romanization.isEmpty {
                Text(romanization)
                    .font(look.font(size: auxiliarySize * scale, weight: .medium))
                    .foregroundStyle(lighted ? lit.opacity(0.8) : rest.map { $0.opacity(0.8) } ?? color.opacity(0.32))
            }
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(look.font(size: auxiliarySize * scale, weight: .semibold))
                    .foregroundStyle(lighted ? lit.opacity(translationOpacity.lit) : rest.map { $0.opacity(0.8) } ?? color.opacity(translationOpacity.dim))
            }
        }
        .multilineTextAlignment(alignment.text)
        .padding(alignment == .trailing ? .trailing : .leading, line.isBackground == true ? fontSize * 0.4 : 0)
        .frame(maxWidth: .infinity, alignment: alignment.frame)
    }
}

/// The lyrics sheet's row on iPhone, iPad and Mac: only a line being sung lights up word by word; every other line
/// looks as an LRC line does, as before. A second singer's lines sit on the trailing side, background voices are smaller.
struct MusicLyricSheetRow: View {
    @AppStorage(MusicLyricRomanization.key) private var showsRomanization = false
    let line: MusicLyricLine
    let fontSize: CGFloat
    let auxiliarySize: CGFloat
    let active: Bool
    let synced: Bool
    let music: MusicPlaybackSession
    var alignment: MusicLyricAlignment = .leading
    var showsTranslation = true

    var body: some View {
        let scale: CGFloat = line.isBackground == true ? 0.72 : 1
        let quiet = active ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)
        // The listener's colours and face (#4604), when set; otherwise the sheet's own, as before.
        let look = MusicLyricsLook.shared
        let sung = look.appearance.sungColor.map(Color.init), rest = look.upcomingOverride
        VStack(alignment: alignment.horizontal, spacing: 4) {
            if active, line.words?.isEmpty == false {
                MusicLyricText(line: line, fontSize: fontSize * scale, active: true, synced: true, color: sung ?? .primary,
                               music: music, alignment: alignment, highlight: look.highlight)
            } else {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(look.font(size: fontSize * scale, weight: active ? .bold : .semibold))
                    .foregroundStyle(active ? (sung.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
                                     : (rest.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary.opacity(synced ? 0.6 : 1))))
            }
            if showsRomanization, let romanization = line.romanization, !romanization.isEmpty {
                Text(romanization).font(look.font(size: auxiliarySize * scale, weight: .regular)).foregroundStyle(quiet)
            }
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation).font(look.font(size: auxiliarySize * scale, weight: .regular)).foregroundStyle(quiet)
            }
        }
        .multilineTextAlignment(alignment.text)
        .padding(alignment == .trailing ? .trailing : .leading, line.isBackground == true ? fontSize * 0.4 : 0)
        .frame(maxWidth: .infinity, alignment: alignment.frame)
    }
}

/// Only voices that are currently singing install a display-frame timeline; inactive rows draw once.
struct MusicLyricText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`).
    @Environment(\.scenePhase) private var scenePhase
    let line: MusicLyricLine
    let fontSize: CGFloat
    let active: Bool
    let synced: Bool
    let color: Color
    let music: MusicPlaybackSession
    var alignment: MusicLyricAlignment = .leading
    /// Set inside Now Playing: the clock stops once the player closes, or it can keep the closing transition from
    /// finishing and leave the hidden player over the window (#5847, as Glass did before 569e5066). The lyrics sheet
    /// and the floating lyrics window draw while Now Playing is closed, so their clocks keep running.
    var followsPlayer = false
    /// The other lines' colour, when the listener picked one; otherwise `color` faded, as before.
    var dim: Color? = nil
    /// The listener's word-by-word colour: the line being sung shows in `color` and the words sung turn this colour.
    /// Without one, the line is `color` faded and the words sung turn `color`, as before.
    var highlight: Color? = nil
    /// Now Playing's lyrics (#7385), as in Music: each word floats up a little as it is sung and the line stays
    /// lifted until it ends, and a long held word swells and glows. Off for the other places lyrics show.
    var floats = false
    /// With `floats`, a line already sung keeps its words up, as they were when it ended.
    var sung = false
    /// A departing skin can stay mounted through its fade (#6356). Stop its clock as soon as it is no longer shown.
    var requiredSkin: MusicPlayerSkin? = nil
    /// Compact skins use at most two visual rows; draw the complete line's timing, then clip the visible rows.
    var maximumRows: Int? = nil
    @State private var width: CGFloat = 0
    @State private var drawing: MusicLyricDrawing?

    private struct LayoutKey: Hashable {
        var line: MusicLyricLine
        var size: CGFloat
        var width: CGFloat
        var alignment: MusicLyricAlignment
        var face: String
    }

    private var skinIsShowing: Bool {
        guard let requiredSkin else { return true }
        #if os(iOS)
        // Now Playing uses Standard when sideways, except for Turntable.
        if verticalSizeClass == .compact, requiredSkin != .turntable { return false }
        #endif
        return MusicSkinAccess.shared.showing == requiredSkin
    }

    var body: some View {
        let look = MusicLyricsLook.shared
        if synced, let words = line.words, !words.isEmpty {
            Group {
                if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !music.isPlaying || (followsPlayer && !music.presentsPlayer) || scenePhase.hidesApp || !skinIsShowing)) { _ in
                        // Observe seeks even while the timeline is paused. Each frame still samples AVPlayer,
                        // rather than interpolating the session's quarter-second progress updates.
                        let _ = music.position
                        canvas(time: music.lyricsTime, active: true)
                    }
                } else {
                    canvas(time: 0, active: false)
                }
            }
            .frame(height: drawing?.height ?? fontSize * 1.4)
            .modifier(CompactLyricRows(height: maximumRows.flatMap { drawing?.height(throughRows: $0) }))
            .frame(maxWidth: .infinity, alignment: alignment.frame)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .task(id: LayoutKey(line: line, size: fontSize, width: width, alignment: alignment, face: look.faceKey)) {
                guard width > 0 else { return }
                drawing = MusicLyricDrawing(line: line, fontSize: fontSize, width: width, alignment: alignment,
                                            font: look.lineFont(size: fontSize))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.text)
        } else {
            Text(line.text.isEmpty ? "♪" : line.text)
                .font(look.font(size: fontSize, weight: .bold))
                .foregroundStyle(active || !synced ? color : dim ?? color.opacity(0.32))
                .frame(maxWidth: .infinity, alignment: alignment.frame)
        }
    }

    private func canvas(time: Double, active: Bool) -> some View {
        Canvas { context, _ in
            guard let drawing else { return }
            let resolved = color.resolve(in: context.environment)
            let idle = dim?.resolve(in: context.environment).cgColor
            let sweep = highlight?.resolve(in: context.environment).cgColor
            context.withCGContext { cg in
                drawing.draw(in: cg, time: time, active: active,
                             color: resolved.cgColor, dim: idle, sweep: sweep, reduceMotion: reduceMotion, floats: floats, sung: sung)
            }
        }
    }
}

private struct CompactLyricRows: ViewModifier {
    let height: CGFloat?
    func body(content: Content) -> some View {
        if let height { content.frame(height: height, alignment: .top).clipped() }
        else { content }
    }
}

/// CoreText shapes the complete line before it is clipped into words. This retains kerning, fallback fonts,
/// bidirectional text and natural wrapping; a word that wraps advances through both visual rows in order.
struct MusicLyricDrawing {
    private struct Row {
        var line: CTLine
        var top: CGFloat
        var x: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
    }
    private struct Fragment {
        var row: Int
        var word: Int
        var run: CTRun
        var glyphRange: CFRange
        var x: CGFloat
        var width: CGFloat
        var preceding: CGFloat
        var rightToLeft: Bool
        var stringIndex: Int
        /// Only a glyph shared by two timed syllables needs clipping. Other glyphs retain their ink overhang.
        var clipLeft: CGFloat?
        var clipRight: CGFloat?
    }
    let width: CGFloat
    let height: CGFloat
    private let fontSize: CGFloat
    private let words: [MusicLyricWord]
    private let rows: [Row]
    private let fragments: [Fragment]
    private let wordWidths: [CGFloat]
    /// Words held long enough to glow when `floats` (`emphasizes`), worked out once.
    private let emphasized: [Bool]
    /// How far a sung word floats up, in ems (`floats`).
    static let floatHeight: CGFloat = 0.05

    /// A held note worth a glow: a second or longer, and for words in letters a short word (2 to 7 letters), as a long
    /// one sung slowly is several notes, not one held. Chinese, Japanese and Korean syllables have no such limit.
    static func emphasizes(_ word: MusicLyricWord) -> Bool {
        guard word.endTime - word.time >= 1 else { return false }
        let text = word.text.trimmingCharacters(in: .whitespaces)
        let cjk = text.unicodeScalars.contains { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
        return cjk || (2...7).contains(text.count)
    }

    /// `font` is the listener's face (#4604); nil is the system's bold face, as before.
    init(line: MusicLyricLine, fontSize: CGFloat, width: CGFloat, alignment: MusicLyricAlignment = .leading, font: CTFont? = nil) {
        self.width = max(1, width)
        self.fontSize = fontSize
        words = line.words ?? []
        emphasized = words.map(Self.emphasizes)
        let font = font ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let text = NSAttributedString(string: line.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var rows: [Row] = [], fragments: [Fragment] = [], widths = Array(repeating: CGFloat.zero, count: words.count)
        var ranges: [NSRange] = [], offset = 0
        for word in words {
            let length = word.text.utf16.count
            ranges.append(NSRange(location: offset, length: length))
            offset += length
        }
        var start = 0, top = fontSize * 0.12
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, self.width))
            let range = CFRange(location: start, length: min(count, text.length - start))
            let shaped = CTTypesetterCreateLine(typesetter, range)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(shaped, &ascent, &descent, &leading)
            let row = rows.count
            let x = CGFloat(CTLineGetPenOffsetForFlush(shaped, alignment.flush, Double(self.width)))
            rows.append(Row(line: shaped, top: top, x: x, ascent: ascent, descent: descent))
            // Caret offsets at a bidi boundary have two positions. Use the shaped glyph runs to
            // keep an RTL word's sweep inside its own glyphs, even in an otherwise LTR sentence.
            for run in CTLineGetGlyphRuns(shaped) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var indices = Array(repeating: CFIndex.zero, count: count)
                var positions = Array(repeating: CGPoint.zero, count: count)
                var advances = Array(repeating: CGSize.zero, count: count)
                CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
                let rtl = CTRunGetStatus(run).contains(.rightToLeft)
                var clusters: [CFIndex: (left: CGFloat, right: CGFloat, firstGlyph: Int, lastGlyph: Int)] = [:]
                for glyph in indices.indices {
                    let left = positions[glyph].x, right = left + advances[glyph].width
                    if let bounds = clusters[indices[glyph]] {
                        clusters[indices[glyph]] = (min(left, bounds.left), max(right, bounds.right),
                                                   min(glyph, bounds.firstGlyph), max(glyph, bounds.lastGlyph))
                    } else { clusters[indices[glyph]] = (left, right, glyph, glyph) }
                }
                let starts = clusters.keys.sorted()
                let runRange = CTRunGetStringRange(run)
                for (word, wordRange) in ranges.enumerated() {
                    var slices: [(left: CGFloat, right: CGFloat, index: Int)] = []
                    var firstGlyph = count, lastGlyph = -1
                    var clipLeft: CGFloat?, clipRight: CGFloat?
                    for (index, start) in starts.enumerated() {
                        let end = index + 1 < starts.count ? starts[index + 1] : runRange.location + runRange.length
                        let overlap = NSIntersectionRange(wordRange, NSRange(location: start, length: end - start))
                        guard overlap.length > 0, let bounds = clusters[start] else { continue }
                        // A ligature can cross a timed syllable boundary. Divide its advance rather
                        // than assigning the entire shaped glyph to the first syllable.
                        let advance = bounds.right - bounds.left
                        let a = CGFloat(overlap.location - start) / CGFloat(end - start)
                        let b = CGFloat(NSMaxRange(overlap) - start) / CGFloat(end - start)
                        let left = rtl ? bounds.right - advance * b : bounds.left + advance * a
                        let right = rtl ? bounds.right - advance * a : bounds.left + advance * b
                        slices.append((left, right, overlap.location))
                        firstGlyph = min(firstGlyph, bounds.firstGlyph)
                        lastGlyph = max(lastGlyph, bounds.lastGlyph)
                        if rtl ? b < 1 : a > 0 { clipLeft = max(clipLeft ?? left, left) }
                        if rtl ? a > 0 : b < 1 { clipRight = min(clipRight ?? right, right) }
                    }
                    guard let left = slices.map(\.left).min(), let right = slices.map(\.right).max(),
                          lastGlyph >= firstGlyph else { continue }
                    fragments.append(Fragment(row: row, word: word, run: run,
                                              glyphRange: CFRange(location: firstGlyph, length: lastGlyph - firstGlyph + 1),
                                              x: left, width: max(0, right - left), preceding: 0, rightToLeft: rtl,
                                              stringIndex: slices.map(\.index).min() ?? wordRange.location,
                                              clipLeft: clipLeft, clipRight: clipRight))
                }
            }
            top += max(fontSize, ascent + descent + leading) + fontSize * 0.12
            start += range.length
        }
        fragments.sort { $0.row == $1.row ? $0.stringIndex < $1.stringIndex : $0.row < $1.row }
        for index in fragments.indices {
            let word = fragments[index].word
            fragments[index].preceding = widths[word]
            widths[word] += fragments[index].width
        }
        self.rows = rows
        self.fragments = fragments
        wordWidths = widths
        height = max(fontSize * 1.4, ceil(top))
    }

    /// Clip only at row boundaries; don't reshape or shorten words, whose sweep can cross the cut.
    func height(throughRows count: Int) -> CGFloat {
        guard count > 0, rows.indices.contains(count) else { return height }
        return rows[count].top
    }

    /// No retained animation state: the same playback time always produces the same highlight, even after seeking.
    /// `dim` colours a line not being sung (default: `color` faded). With a `sweep` colour the line being sung shows in
    /// `color` and its words turn `sweep` as they are sung; without one it shows faded and they turn `color`, as before.
    func draw(in context: CGContext, time: Double, active: Bool, color: CGColor, dim idle: CGColor? = nil,
              sweep: CGColor? = nil, reduceMotion: Bool, floats: Bool = false, sung: Bool = false) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        let faded = color.copy(alpha: color.alpha * 0.32) ?? color
        let dim = active ? (sweep == nil ? faded : color) : (idle ?? faded)
        let color = sweep ?? color
        // Floating (Now Playing, #7385): sung words stay up, so a line already sung is drawn lifted as it was when
        // its last word ended, and handing over to the next line moves nothing.
        let floats = floats && !reduceMotion
        context.setTextDrawingMode(.fill)
        if !active {
            if floats && sung { context.translateBy(x: 0, y: Self.floatHeight * fontSize) }
            context.setFillColor(dim)
            // Keep color glyph placement identical to the animated path at fractional row offsets.
            // CTLineDraw can rasterize emoji differently from CTRunDraw when a trailing row starts.
            for row in rows {
                for run in CTLineGetGlyphRuns(row.line) as! [CTRun] {
                    context.saveGState()
                    context.setFillColor(dim)
                    context.textPosition = CGPoint(x: row.x, y: height - row.top - row.ascent)
                    CTRunDraw(run, context, CFRange(location: 0, length: 0))
                    context.restoreGState()
                }
            }
            return
        }
        // Text clipping keeps the gradient inside CoreText's shaped glyphs. No bitmap or
        // reshaping is needed per frame, and the same two-stop gradient serves every word.
        let gradient = CGGradient(colorsSpace: nil, colors: [color, color.copy(alpha: 0) ?? color] as CFArray,
                                  locations: [0, 1])
        for fragment in fragments {
            let word = words[fragment.word]
            let progress = word.progress(at: time)
            let row = rows[fragment.row]
            let baseline = height - row.top - row.ascent
            let duration = word.endTime - word.time
            var lift: CGFloat = 0, emphasis: CGFloat = 0, swell: CGFloat = 0, glow: CGFloat = 0
            if floats {
                // Each word rises as it is sung, over a second or the word's length if longer, and stays up with the
                // line. A long held word swells a little and glows while it is held, more for longer notes and most
                // for a line's last word.
                let rise = CGFloat(max(0, min(1, (time - word.time) / max(1, duration))))
                lift = Self.floatHeight * fontSize * (1 - (1 - rise) * (1 - rise))
                if emphasized[fragment.word] {
                    let last = fragment.word == words.count - 1
                    let held = sin(.pi * CGFloat(progress)) * CGFloat(min(1, (duration - 0.6) / 1.4)) * (last ? 1.3 : 1)
                    emphasis = held
                    swell = 0.05 * held
                    glow = 0.55 * held
                }
            } else {
                // A short syllable rises and settles; a held note stays gently lifted. Both the
                // dim and lit parts use this transform, so an unmoving copy never remains below.
                let ramp = min(0.22, duration * 0.3)
                let phase = ramp > 0 ? max(0, min(1, min(time - word.time, word.endTime - time) / ramp)) : 0
                emphasis = reduceMotion ? 0 : CGFloat(phase * phase * (3 - 2 * phase))
                lift = emphasis * fontSize * 0.045
                glow = 0.28 * emphasis
            }
            context.saveGState()
            if fragment.clipLeft != nil || fragment.clipRight != nil {
                let left = fragment.clipLeft.map { $0 + row.x } ?? -fontSize
                let right = fragment.clipRight.map { $0 + row.x } ?? width + fontSize
                context.clip(to: CGRect(x: left, y: -fontSize, width: max(0, right - left), height: height + fontSize * 2))
            }
            if swell > 0 {
                // Around the word's middle, so it grows in place; the sweep below is drawn in the same transform.
                let middle = CGPoint(x: row.x + fragment.x + fragment.width / 2, y: baseline + lift + (row.ascent - row.descent) / 2)
                context.translateBy(x: middle.x, y: middle.y)
                context.scaleBy(x: 1 + swell, y: 1 + swell)
                context.translateBy(x: -middle.x, y: -middle.y)
            }
            context.textPosition = CGPoint(x: row.x, y: baseline + lift)
            context.setFillColor(progress >= 1 ? color : dim)
            if emphasis > 0, glow > 0 {
                context.setShadow(offset: .zero, blur: fontSize * (floats ? 0.22 : 0.1),
                                  color: color.copy(alpha: color.alpha * glow) ?? color)
            }
            CTRunDraw(fragment.run, context, fragment.glyphRange)
            context.setShadow(offset: .zero, blur: 0, color: nil)
            if progress > 0, progress < 1 {
                let length = wordWidths[fragment.word]
                let feather = min(fontSize * 0.5, length * 0.5)
                // Travel slightly beyond each end: the first frame is completely dim and
                // the last completely lit. Logical distance continues across wrapped rows.
                let start = (length + feather) * progress - feather - fragment.preceding
                let end = start + feather
                if let gradient, length > 0 {
                    context.setTextDrawingMode(.clip)
                    context.textPosition = CGPoint(x: row.x, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                    let origin = row.x + (fragment.rightToLeft ? fragment.x + fragment.width : fragment.x)
                    let direction: CGFloat = fragment.rightToLeft ? -1 : 1
                    context.drawLinearGradient(gradient,
                        start: CGPoint(x: origin + direction * start, y: baseline),
                        end: CGPoint(x: origin + direction * end, y: baseline),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                } else if length == 0 {
                    // A standalone combining glyph can have ink but no advance to sweep through.
                    context.setFillColor(color.copy(alpha: color.alpha * progress) ?? color)
                    context.textPosition = CGPoint(x: row.x, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                }
            }
            context.restoreGState()
        }
    }
}
