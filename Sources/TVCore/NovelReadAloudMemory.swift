import Foundation

/// The voice and speed each book was read aloud with (#6825): stopping halfway and coming back reads on with the same
/// voice at the same speed, while another book keeps its own. A book never read aloud starts with the voice and speed
/// chosen last. Only the books read most recently are kept (`limit`).
public struct NovelReadAloudMemory: @unchecked Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        /// `NovelVoice.id` ("kokoro:zf_001", "system").
        public var voice: String
        public var rate: Double
        /// When the book was last read with them: the oldest go once there are more than `limit` books.
        public var used: Date

        public init(voice: String, rate: Double, used: Date) { self.voice = voice; self.rate = rate; self.used = used }
    }

    public static let key = "novel.readAloud.books"
    static let limit = 200
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func settings(for book: String) -> Settings? { all()[book] }

    /// Keeps `book`'s voice and speed, unless they are already kept as they are.
    public func remember(_ book: String, voice: String, rate: Double, now: Date = Date()) {
        guard !book.isEmpty else { return }
        var books = all()
        if let kept = books[book], kept.voice == voice, kept.rate == rate, now.timeIntervalSince(kept.used) < 3600 { return }
        books[book] = Settings(voice: voice, rate: rate, used: now)
        if books.count > Self.limit {
            for (old, _) in books.sorted(by: { $0.value.used < $1.value.used }).prefix(books.count - Self.limit) { books[old] = nil }
        }
        if let data = try? JSONEncoder().encode(books) { defaults.set(data, forKey: Self.key) }
    }

    private func all() -> [String: Settings] {
        guard let data = defaults.data(forKey: Self.key) else { return [:] }
        return (try? JSONDecoder().decode([String: Settings].self, from: data)) ?? [:]
    }
}

/// The speeds reading aloud can go at, between the panel's own ones (#9864): 0.75× too slow and 1× too fast leaves 0.85×.
public enum NovelReadAloudSpeed {
    public static let range = 0.5...2.5
    public static let step = 0.05

    /// `rate` moved by `steps`, on the next twentieth and inside `range`.
    public static func stepped(_ rate: Double, by steps: Int) -> Double {
        guard rate.isFinite, rate > 0 else { return 1 }
        return min(range.upperBound, max(range.lowerBound, ((rate * 20).rounded() + Double(steps)) / 20))
    }
}

/// Whether a book read aloud after its reader closed (#10124) can be taken over by a reader opening the same book
/// again (#10525). The shelf may hand the new reader a fresher chapter list than the kept model's — new chapters
/// appended while it read — and stopping for that alone lost the reading. The kept model is reused whole, so its
/// chapter list is the one on screen and the sentence being read stays where it was; that is only sound while the
/// chapter being read is the same chapter, at the same place, in both lists. A list that moved, replaced or dropped
/// that chapter does not take over, and the old reading stops as before.
public enum NovelReadAloudResume {
    public static func canResume(kept: [NovelChapter], reopened: [NovelChapter], chapter: Int) -> Bool {
        guard kept.indices.contains(chapter), reopened.indices.contains(chapter) else { return false }
        let before = kept[chapter], after = reopened[chapter]
        guard before.url == after.url, before.isVolume == after.isVolume else { return false }
        // A chapter with no address of its own (a local book's) is the same chapter only under the same title.
        return !before.url.isEmpty || before.title == after.title
    }
}
