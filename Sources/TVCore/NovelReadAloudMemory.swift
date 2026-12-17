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
