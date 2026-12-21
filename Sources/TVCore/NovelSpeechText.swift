import Foundation

/// One piece of a chapter read aloud: a sentence, or a part of a long one, and where it is in the text.
public struct NovelSpokenSentence: Hashable, Sendable {
    /// UTF-16 range in the text it was cut from: what the reader highlights while it is read.
    public let range: NSRange
    /// What is spoken.
    public let text: String
    /// Quoted dialogue, which Read Aloud can give a voice of its own.
    public let dialogue: Bool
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
    /// at the limit), in order. Line breaks end sentences; pieces with nothing to say (only punctuation and spaces)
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
            for part in dialogueParts(NSRange(location: lower, length: upper - lower), in: string) {
                for piece in cut(part.range, in: string, limit: limit) {
                    let spoken = string.substring(with: piece)
                    if spoken.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                        result.append(NovelSpokenSentence(range: piece, text: spoken, dialogue: part.dialogue))
                    }
                }
            }
        }

        while index < length {
            let character = string.character(at: index)
            if character == 0x0A || character == 0x0D || character == 0x2029 || character == 0x2028 {
                emit(index)
                index += 1
                start = index
                continue
            }
            let isFullStop = character == 0x2E && (index + 1 == length || isSpace(string.character(at: index + 1))
                                                   || closers.contains(string.character(at: index + 1)))
            if terminals.contains(character) || isFullStop {
                var end = index + 1
                // "？！", "……", "。”" and "!”)" stay together.
                while end < length, terminals.contains(string.character(at: end)) || string.character(at: end) == 0x2E { end += 1 }
                while end < length, closers.contains(string.character(at: end)) { end += 1 }
                emit(end)
                index = end
                continue
            }
            index += 1
        }
        emit(length)
        return result
    }

    /// A sentence in narration and quoted-dialogue parts (`NovelDialogueHighlight`'s pairs, the same ones the
    /// reader colours), so each part can be read in its own voice. A sentence with no dialogue is one part.
    private static func dialogueParts(_ range: NSRange, in string: NSString) -> [(range: NSRange, dialogue: Bool)] {
        let quoted = NovelDialogueHighlight.ranges(in: string.substring(with: range) as NSString)
        guard !quoted.isEmpty else { return [(range, false)] }
        var parts: [(range: NSRange, dialogue: Bool)] = []
        var cursor = range.location
        for quote in quoted {
            let start = range.location + quote.location
            if start > cursor { parts.append((NSRange(location: cursor, length: start - cursor), false)) }
            parts.append((NSRange(location: start, length: quote.length), true))
            cursor = start + quote.length
        }
        if cursor < NSMaxRange(range) { parts.append((NSRange(location: cursor, length: NSMaxRange(range) - cursor), false)) }
        return parts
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
