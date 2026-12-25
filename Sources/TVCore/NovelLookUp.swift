import Foundation

/// The word under a press, for the dictionary (#7562): the run of letters around the pressed
/// character, stopping at punctuation or space. Chinese text has no spaces to stop at, so the
/// run is capped — the reader can trim it in the sheet before looking it up.
public enum NovelLookUp {
    public static func term(in text: String, at offset: Int) -> String {
        let characters = Array(text)
        guard !characters.isEmpty else { return "" }
        let at = min(max(0, offset), characters.count - 1)
        func word(_ character: Character) -> Bool {
            character.isLetter || character.isNumber
        }
        guard word(characters[at]) else {
            // Pressed on punctuation: the word before it, if any.
            var before = at
            while before >= 0, !word(characters[before]) { before -= 1 }
            return before >= 0 ? term(in: text, at: before) : ""
        }
        var start = at, end = at
        while start > 0, word(characters[start - 1]), at - start < 8 { start -= 1 }
        while end < characters.count - 1, word(characters[end + 1]), end - at < 8 { end += 1 }
        return String(characters[start...end])
    }
}
