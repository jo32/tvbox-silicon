import Foundation
import NaturalLanguage

/// The word under a press, for the dictionary (#7562). The system's tokenizer finds it, so Chinese, Japanese and other
/// text without spaces gives a word too, not a run of the sentence.
public enum NovelLookUp {
    /// The sentence under a press, for Remove Text (#8868): an ad a site adds is a sentence of its own more often than a
    /// word. Without the spaces around it.
    public static func sentence(in text: String, at offset: Int) -> String {
        token(in: text, at: offset, unit: .sentence).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `offset` counts UTF-16 units, as the reader's text positions do. A press on punctuation or a space takes the word
    /// before it in the same paragraph; empty when there is none.
    public static func term(in text: String, at offset: Int) -> String { token(in: text, at: offset, unit: .word) }

    private static func token(in text: String, at offset: Int, unit: NLTokenUnit) -> String {
        let whole = text as NSString
        guard whole.length > 0 else { return "" }
        let at = min(max(0, offset), whole.length - 1)
        let paragraph = whole.substring(with: whole.paragraphRange(for: NSRange(location: at, length: 0)))
        let start = whole.paragraphRange(for: NSRange(location: at, length: 0)).location
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = paragraph
        var found = ""
        tokenizer.enumerateTokens(in: paragraph.startIndex..<paragraph.endIndex) { range, _ in
            guard range.lowerBound.utf16Offset(in: paragraph) <= at - start else { return false }
            found = String(paragraph[range])
            return true
        }
        return found
    }
}
