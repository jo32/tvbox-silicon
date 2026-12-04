import Foundation

/// Other sites' scores for a TMDB title, as our Worker adds them to lists, the calendar and details (Trakt's
/// `extended=all` ratings, Services/tmdb-match/src/ratings.ts). Every part is optional: a title has what Trakt knows.
public struct ExternalRatings: Codable, Hashable, Sendable {
    public struct Score: Codable, Hashable, Sendable {
        public let rating: Double
        public let votes: Int
        public init(rating: Double, votes: Int) { self.rating = rating; self.votes = votes }
    }

    public struct RottenTomatoes: Codable, Hashable, Sendable {
        /// The Tomatometer, 0–100, and its state: fresh, certified_fresh or rotten.
        public var critics: Int?
        public var criticsState: String?
        /// The Popcornmeter, 0–100, and its state: upright or spilled.
        public var audience: Int?
        public var audienceState: String?
        public init(critics: Int? = nil, criticsState: String? = nil, audience: Int? = nil, audienceState: String? = nil) {
            self.critics = critics; self.criticsState = criticsState; self.audience = audience; self.audienceState = audienceState
        }

        /// Rotten Tomatoes' own rule when the state is missing: 60% and up is fresh.
        public var criticsFresh: Bool {
            if let criticsState { return !criticsState.contains("rotten") }
            return (critics ?? 0) >= 60
        }
        public var audienceUpright: Bool {
            if let audienceState { return audienceState != "spilled" }
            return (audience ?? 0) >= 60
        }
    }

    /// Trakt's own score, out of 10.
    public var trakt: Score?
    public var imdb: Score?
    /// Out of 5.
    public var letterboxd: Score?
    /// 0–100.
    public var metascore: Int?
    public var rottenTomatoes: RottenTomatoes?
    /// Douban's score, out of 10, which the Worker reads only for titles none of the others score.
    public var douban: Score?

    public init(trakt: Score? = nil, imdb: Score? = nil, letterboxd: Score? = nil, metascore: Int? = nil, rottenTomatoes: RottenTomatoes? = nil,
                douban: Score? = nil) {
        self.trakt = trakt; self.imdb = imdb; self.letterboxd = letterboxd; self.metascore = metascore; self.rottenTomatoes = rottenTomatoes
        self.douban = douban
    }
}
