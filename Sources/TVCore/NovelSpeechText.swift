import Foundation

/// One piece of a chapter read aloud: a sentence, or a part of a long one, and where it is in the text.
public struct NovelSpokenSentence: Hashable, Sendable {
    /// UTF-16 range in the text it was cut from: what the reader highlights while it is read.
    public let range: NSRange
    /// What is spoken.
    public let text: String
}

/// Cuts a novel's text into the sentences Read Aloud speaks and highlights one at a time.
public enum NovelSpeechText {
    /// Marks that end a sentence: Chinese and Western full stops, question and exclamation marks, the ellipsis and
    /// the semicolon (a long Chinese sentence often runs on with one).
    private static let terminals: Set<unichar> = Set("。！？!?；;…".utf16)
    /// Closing quotes and brackets that stay with the sentence they close: “……。”
    private static let closers: Set<unichar> = Set("”’」』）)》〉】〕\"'".utf16)
    /// Where a long sentence may be cut.
    private static let clauses: Set<unichar> = Set("，,、：:—".utf16)

    /// The sentences of `text`, each at most about `limit` characters (a longer one is cut after a comma, or else
    /// at the limit), in order. Line breaks end sentences, unless a text file broke the line inside one; pieces with nothing to say (only punctuation and spaces)
    /// are left out.
    public static func sentences(in text: String, limit: Int = 64) -> [NovelSpokenSentence] {
        let string = text as NSString
        let length = string.length
        var result: [NovelSpokenSentence] = []
        var start = 0
        var index = 0

        func emit(_ end: Int) {
            var lower = start, upper = end
            while lower < upper, isSpace(string.character(at: lower)) { lower += 1 }
            while upper > lower, isSpace(string.character(at: upper - 1)) { upper -= 1 }
            start = end
            guard upper > lower else { return }
            for piece in cut(NSRange(location: lower, length: upper - lower), in: string, limit: limit) {
                let spoken = spoken(string.substring(with: piece))
                if spoken.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                    result.append(NovelSpokenSentence(range: piece, text: spoken))
                }
            }
        }

        while index < length {
            let character = string.character(at: index)
            if character == 0x0A || character == 0x0D || character == 0x2029 || character == 0x2028 {
                if !runsOn(from: start, to: index, in: string) {
                    emit(index)
                    start = index + 1
                }
                index += 1
                continue
            }
            let isFullStop = character == 0x2E && (index + 1 == length || isSpace(string.character(at: index + 1))
                                                   || closers.contains(string.character(at: index + 1)))
            if terminals.contains(character) || isFullStop {
                var end = index + 1
                // "？！", "……", "。”" and "!”)" stay together.
                while end < length, terminals.contains(string.character(at: end)) || string.character(at: end) == 0x2E { end += 1 }
                let mark = end
                while end < length, closers.contains(string.character(at: end)) { end += 1 }
                // “我……我不知道” is one sentence: a word or two on their own came out garbled.
                if end == mark, end - start <= 8, end < length, !isBreak(string.character(at: end)),
                   string.substring(with: NSRange(location: index, length: end - index)).allSatisfy({ $0 == "\u{2026}" || $0 == "." }) {
                    index = end
                    continue
                }
                emit(end)
                index = end
                continue
            }
            index += 1
        }
        emit(length)
        return result
    }

    /// What is said for a piece. An ellipsis is a pause: as it stood, the voice was given its six full stops in a row and
    /// made noises of them (#10126). A line break inside a sentence says nothing.
    static func spoken(_ text: String) -> String {
        // A private character stands for the ellipsis, so a comma of the text's own stays as it is.
        text.replacing(/[\n\r\u{2028}\u{2029}][ \t\u{3000}\u{A0}]*/, with: "")
            .replacing(/(?:\u{2026}|\.{3,}|\u{3002}{2,}|\u{B7}{3,})+/, with: "\u{E000}")
            .replacing(/^([\u{201C}\u{2018}"'\u{300C}\u{300E}]*)\u{E000}/) { String($0.output.1) }
            // Beside another mark that mark is the pause.
            .replacing(/\u{E000}(?=[\u{FF0C},\u{3002}\u{FF01}\u{FF1F}!?;\u{FF1B}])/, with: "")
            .replacing(/([\u{FF0C},\u{3002}\u{FF01}\u{FF1F}!?;\u{FF1B}])\u{E000}/) { String($0.output.1) }
            .replacing(/\u{E000}(?=[\u{201D}\u{2019}"'\u{300D}\u{300F}\u{FF09})]*$)/, with: "\u{3002}")
            .replacing("\u{E000}", with: "\u{FF0C}")
    }

    /// Whether the line break at `end` is only where a text file wrapped its lines: the line stops at a comma, or it is
    /// long and stops at a word. A heading is short, and a paragraph ends with its mark.
    private static func runsOn(from start: Int, to end: Int, in string: NSString) -> Bool {
        var last = end
        while last > start, isSpace(string.character(at: last - 1)) { last -= 1 }
        guard last > start, end + 1 < string.length else { return false }
        // An empty line is a break whatever comes before it.
        guard !isBreak(string.character(at: end + 1)) || string.character(at: end) == 0x0D else { return false }
        let mark = string.character(at: last - 1)
        if mark == 0xFF0C || mark == 0x3001 || mark == 0x2C { return true }
        guard last - start >= 24, let scalar = Unicode.Scalar(mark) else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    private static func isBreak(_ character: unichar) -> Bool {
        character == 0x0A || character == 0x0D || character == 0x2028 || character == 0x2029
    }

    /// A sentence longer than `limit` in pieces: each cut after the last comma before the limit (not too near the
    /// start), or at the limit when there is none.
    private static func cut(_ range: NSRange, in string: NSString, limit: Int) -> [NSRange] {
        guard range.length > limit else { return [range] }
        var pieces: [NSRange] = []
        var lower = range.location
        let upper = NSMaxRange(range)
        while upper - lower > limit {
            var cutAt = -1
            var probe = lower + limit
            while probe > lower + limit / 3 {
                if clauses.contains(string.character(at: probe - 1)) { cutAt = probe; break }
                probe -= 1
            }
            if cutAt < 0 {
                cutAt = lower + limit
                // Never between the halves of a surrogate pair.
                if UTF16.isTrailSurrogate(string.character(at: cutAt)) { cutAt -= 1 }
            }
            pieces.append(NSRange(location: lower, length: cutAt - lower))
            lower = cutAt
            while lower < upper, isSpace(string.character(at: lower)) { lower += 1 }
        }
        if upper > lower { pieces.append(NSRange(location: lower, length: upper - lower)) }
        return pieces
    }

    private static func isSpace(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09 || character == 0x3000 || character == 0xA0 || character == 0x0A || character == 0x0D
    }
}
