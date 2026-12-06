import CoreText
import SwiftUI
import TVCore

/// Shared by Now Playing, the lyrics sheet and Apple TV. Only the active timed line requests frames.
struct MusicLyricText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: MusicLyricLine
    let fontSize: CGFloat
    let active: Bool
    let synced: Bool
    let color: Color
    let music: MusicPlaybackSession
    @State private var width: CGFloat = 0
    @State private var drawing: MusicLyricDrawing?

    private struct LayoutKey: Hashable {
        var line: MusicLyricLine
        var size: CGFloat
        var width: CGFloat
    }

    var body: some View {
        if synced, let words = line.words, !words.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active || !music.isPlaying)) { _ in
                let time = music.lyricsTime
                Canvas { context, _ in
                    guard let drawing else { return }
                    let resolved = color.resolve(in: context.environment)
                    context.withCGContext { cg in
                        drawing.draw(in: cg, time: time, active: active,
                                     color: resolved.cgColor, reduceMotion: reduceMotion)
                    }
                }
            }
            .frame(height: drawing?.height ?? fontSize * 1.4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .task(id: LayoutKey(line: line, size: fontSize, width: width)) {
                guard width > 0 else { return }
                drawing = MusicLyricDrawing(line: line, fontSize: fontSize, width: width)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.text)
        } else {
            Text(line.text.isEmpty ? "♪" : line.text)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(color.opacity(active || !synced ? 1 : 0.32))
        }
    }
}

/// CoreText shapes the complete line before it is clipped into words. This retains kerning, fallback fonts,
/// bidirectional text and natural wrapping; a word that wraps advances through both visual rows in order.
struct MusicLyricDrawing {
    private struct Row {
        var line: CTLine
        var top: CGFloat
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

    init(line: MusicLyricLine, fontSize: CGFloat, width: CGFloat) {
        self.width = max(1, width)
        self.fontSize = fontSize
        words = line.words ?? []
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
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
            rows.append(Row(line: shaped, top: top, ascent: ascent, descent: descent))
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

    /// No retained animation state: the same playback time always produces the same highlight, even after seeking.
    func draw(in context: CGContext, time: Double, active: Bool, color: CGColor, reduceMotion: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        let dim = color.copy(alpha: color.alpha * 0.32) ?? color
        context.setTextDrawingMode(.fill)
        if !active {
            context.setFillColor(dim)
            for row in rows {
                context.textPosition = CGPoint(x: 0, y: height - row.top - row.ascent)
                CTLineDraw(row.line, context)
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
            // A short syllable rises and settles; a held note stays gently lifted. Both the
            // dim and lit parts use this transform, so an unmoving copy never remains below.
            let duration = word.endTime - word.time
            let ramp = min(0.22, duration * 0.3)
            let phase = ramp > 0 ? max(0, min(1, min(time - word.time, word.endTime - time) / ramp)) : 0
            let emphasis = reduceMotion ? 0 : CGFloat(phase * phase * (3 - 2 * phase))
            let lift = emphasis * fontSize * 0.045
            context.saveGState()
            if fragment.clipLeft != nil || fragment.clipRight != nil {
                let left = fragment.clipLeft ?? -fontSize
                let right = fragment.clipRight ?? width + fontSize
                context.clip(to: CGRect(x: left, y: -fontSize, width: max(0, right - left), height: height + fontSize * 2))
            }
            context.textPosition = CGPoint(x: 0, y: baseline + lift)
            context.setFillColor(progress >= 1 ? color : dim)
            if emphasis > 0 {
                context.setShadow(offset: .zero, blur: fontSize * 0.1,
                                  color: color.copy(alpha: color.alpha * 0.28 * emphasis))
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
                    context.textPosition = CGPoint(x: 0, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                    let origin = fragment.rightToLeft ? fragment.x + fragment.width : fragment.x
                    let direction: CGFloat = fragment.rightToLeft ? -1 : 1
                    context.drawLinearGradient(gradient,
                        start: CGPoint(x: origin + direction * start, y: baseline),
                        end: CGPoint(x: origin + direction * end, y: baseline),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                } else if length == 0 {
                    // A standalone combining glyph can have ink but no advance to sweep through.
                    context.setFillColor(color.copy(alpha: color.alpha * progress) ?? color)
                    context.textPosition = CGPoint(x: 0, y: baseline + lift)
                    CTRunDraw(fragment.run, context, fragment.glyphRange)
                }
            }
            context.restoreGState()
        }
    }
}
