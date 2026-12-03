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
        var x: CGFloat
        var width: CGFloat
        var preceding: CGFloat
        var rightToLeft: Bool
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
            for (word, wordRange) in ranges.enumerated() {
                let overlap = NSIntersectionRange(wordRange, NSRange(location: range.location, length: range.length))
                guard overlap.length > 0 else { continue }
                let left = CTLineGetOffsetForStringIndex(shaped, overlap.location, nil)
                let right = CTLineGetOffsetForStringIndex(shaped, NSMaxRange(overlap), nil)
                let advance = abs(right - left)
                fragments.append(Fragment(row: row, word: word, x: min(left, right), width: advance,
                                          preceding: widths[word], rightToLeft: right < left))
                widths[word] += advance
            }
            top += max(fontSize, ascent + descent + leading) + fontSize * 0.12
            start += range.length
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
        context.setFillColor(color.copy(alpha: 0.32) ?? color)
        for row in rows {
            context.textPosition = CGPoint(x: 0, y: height - row.top - row.ascent)
            CTLineDraw(row.line, context)
        }
        guard active else { return }
        for fragment in fragments {
            let word = words[fragment.word]
            let progress = word.progress(at: time)
            let filled = max(0, min(fragment.width, wordWidths[fragment.word] * progress - fragment.preceding))
            guard filled > 0 else { continue }
            let row = rows[fragment.row]
            let baseline = height - row.top - row.ascent
            let lift = reduceMotion ? 0 : CGFloat(sin(progress * .pi)) * fontSize * 0.045
            context.saveGState()
            context.clip(to: CGRect(x: fragment.rightToLeft ? fragment.x + fragment.width - filled : fragment.x,
                                   y: baseline - row.descent - fontSize * 0.12,
                                   width: filled, height: row.ascent + row.descent + fontSize * 0.36))
            context.setFillColor(color)
            if !reduceMotion, progress > 0, progress < 1 {
                context.setShadow(offset: .zero, blur: fontSize * 0.12, color: color.copy(alpha: 0.35))
            }
            context.textPosition = CGPoint(x: 0, y: baseline + lift)
            CTLineDraw(row.line, context)
            context.restoreGState()
        }
    }
}
