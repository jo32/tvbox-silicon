import Foundation

/// An episode's notes as a page shows them. Many feeds open (or close) every episode's notes with the same lines about the
/// show, "📙 欢迎来到《…》，这是一档…出品的播客节目", which say nothing about the episode and read the same on every one:
/// `boilerplate` finds those lines across the feed and `clean` takes them off, with any emoji the notes start with.
public enum PodcastNotes {
    /// The lines most of a feed's notes start and end with.
    public struct Boilerplate: Equatable, Sendable {
        public var head: String
        public var tail: String
        public static let none = Boilerplate()
        public init(head: String = "", tail: String = "") { self.head = head; self.tail = tail }
        public var isEmpty: Bool { head.isEmpty && tail.isEmpty }
    }

    /// Fewer notes than this share nothing worth calling the show's: two episodes of a new show may well start alike.
    static let minimumNotes = 3
    /// Shorter shared text is an episode's own opening ("本期", "Today"), not the show's.
    static let minimumLength = 6

    /// The longest start and end shared by at least half of `notes` (and by three of them), cut back to the end of a line
    /// or sentence, so an episode's own first words that happen to match ("本期我们聊…") stay.
    public static func boilerplate(_ notes: [String]) -> Boilerplate {
        let texts = notes.map { Array(normalized($0)) }.filter { !$0.isEmpty }
        guard texts.count >= minimumNotes else { return .none }
        let quorum = max(minimumNotes, (texts.count + 1) / 2)

        var head = ""
        let start = shared(texts, quorum: quorum)
        // The start ends at a line or sentence end it shares, or where one of the notes ends (notes that are only it).
        var cut = start.count
        while cut > 0, !isBoundary(start[cut - 1]), !(cut == start.count && texts.contains { $0.count == cut }) { cut -= 1 }
        if trimmedCount(start[0..<cut]) >= minimumLength { head = String(start[0..<cut]) }

        var tail = ""
        let end = shared(texts.map { Array($0.reversed()) }, quorum: quorum)
        // Reversed: the end starts just after a line or sentence end that the notes share, or at the start of a note.
        var length = end.count
        while length > 0, !(length < end.count && isBoundary(end[length])), !(length == end.count && texts.contains { $0.count == length }) {
            length -= 1
        }
        if trimmedCount(end[0..<length]) >= minimumLength { tail = String(end[0..<length].reversed()) }
        // Notes that are all boilerplate would otherwise count the same text as both.
        if !head.isEmpty, head == tail { tail = "" }
        return Boilerplate(head: head, tail: tail)
    }

    /// `notes` without the show's shared lines and the emoji they start with; nil when nothing of the episode's own is left.
    public static func clean(_ notes: String?, removing boilerplate: Boilerplate = .none) -> String? {
        guard let notes else { return nil }
        var text = normalized(notes)
        if !boilerplate.head.isEmpty, text.hasPrefix(boilerplate.head) { text.removeFirst(boilerplate.head.count) }
        if !boilerplate.tail.isEmpty, text.hasSuffix(boilerplate.tail) { text.removeLast(boilerplate.tail.count) }
        text = withoutLeadingEmoji(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return text.isEmpty ? nil : text
    }

    /// The text without the emoji and spaces it opens with ("📙 欢迎…" → "欢迎…"). Digits, which Unicode also counts as
    /// emoji, stay.
    public static func withoutLeadingEmoji(_ text: String) -> String {
        var rest = Substring(text)
        while let first = rest.first, first.isWhitespace || isEmoji(first) { rest = rest.dropFirst() }
        return String(rest)
    }

    static func isEmoji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        if scalar.properties.isEmojiPresentation { return true }
        // Text-style symbols drawn as emoji with a variation selector or keycap ("❤️", "1️⃣"), or pictographs (U+2100 up).
        return scalar.properties.isEmoji && (character.unicodeScalars.count > 1 || scalar.value >= 0x2100)
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmedCount(_ characters: ArraySlice<Character>) -> Int {
        characters.filter { !$0.isWhitespace && !isEmoji($0) }.count
    }

    /// Where a line or sentence ends.
    private static func isBoundary(_ character: Character) -> Bool {
        character.isNewline || "。！？!?…；;.".contains(character)
    }

    /// The longest start that at least `quorum` of `texts` share. Sorted, the texts sharing a start sit together, and a
    /// run's shared start is what its first and last have in common.
    private static func shared(_ texts: [[Character]], quorum: Int) -> [Character] {
        let sorted = texts.sorted { $0.lexicographicallyPrecedes($1) }
        var best: ArraySlice<Character> = []
        for index in 0...(sorted.count - quorum) {
            let first = sorted[index], last = sorted[index + quorum - 1]
            var count = 0
            while count < first.count, count < last.count, first[count] == last[count] { count += 1 }
            if count > best.count { best = first[0..<count] }
        }
        return Array(best)
    }
}
