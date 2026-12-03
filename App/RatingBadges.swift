import SwiftUI
import TVCore

/// One site's score as every rating in the app shows it: the site's logo, then the score. The logos are the sites' own
/// marks as vector art in Assets.xcassets/Ratings (sources in Docs/THIRD_PARTY_NOTICES.md); nothing is fetched.
struct RatingValue: Hashable, Identifiable {
    enum Site: Hashable {
        case douban, imdb, tmdb, trakt, metacritic, letterboxd
        case tomatometer(fresh: Bool)
        case popcornmeter(upright: Bool)
    }
    let site: Site
    let score: String
    /// Read out as "IMDb 6.1".
    let label: String
    var id: String { "\(site)" }

    private static func decimal(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }

    /// Every score known for a title, most wanted first: Douban for our viewers, then IMDb and Trakt, Rotten Tomatoes,
    /// TMDB, Metacritic and Letterboxd. A row drops from the end what doesn't fit (`RatingBadgeRow`).
    static func all(tmdb: Double?, douban: DoubanRating.Score?, external: ExternalRatings?) -> [RatingValue] {
        var values: [RatingValue] = []
        if let douban { values.append(.douban(douban)) }
        if let imdb = external?.imdb { values.append(RatingValue(site: .imdb, score: decimal(imdb.rating), name: L10n.text("IMDb"))) }
        if let trakt = external?.trakt { values.append(.trakt(trakt)) }
        if let tomatoes = external?.rottenTomatoes {
            if let critics = tomatoes.critics {
                values.append(RatingValue(site: .tomatometer(fresh: tomatoes.criticsFresh), score: "\(critics)%", name: L10n.text("Rotten Tomatoes")))
            }
            if let audience = tomatoes.audience {
                values.append(RatingValue(site: .popcornmeter(upright: tomatoes.audienceUpright), score: "\(audience)%", name: L10n.text("Popcornmeter")))
            }
        }
        if let tmdb = tmdb.flatMap(Self.tmdb) { values.append(tmdb) }
        if let metascore = external?.metascore { values.append(RatingValue(site: .metacritic, score: "\(metascore)", name: L10n.text("Metacritic"))) }
        if let letterboxd = external?.letterboxd {
            values.append(RatingValue(site: .letterboxd, score: decimal(letterboxd.rating), name: L10n.text("Letterboxd")))
        }
        return values
    }

    /// What a poster card has room for: Douban, then IMDb (else TMDB), then Trakt.
    static func compact(tmdb: Double?, douban: DoubanRating.Score?, external: ExternalRatings?) -> [RatingValue] {
        var values: [RatingValue] = []
        if let douban { values.append(.douban(douban)) }
        if let imdb = external?.imdb { values.append(RatingValue(site: .imdb, score: decimal(imdb.rating), name: L10n.text("IMDb"))) }
        else if let tmdb = tmdb.flatMap(Self.tmdb) { values.append(tmdb) }
        if let trakt = external?.trakt { values.append(.trakt(trakt)) }
        return values
    }

    static func douban(_ score: DoubanRating.Score) -> RatingValue {
        RatingValue(site: .douban, score: decimal(score.value), label: score.caption)
    }
    static func tmdb(_ rating: Double) -> RatingValue? {
        rating > 0 ? RatingValue(site: .tmdb, score: decimal(rating), name: L10n.text("TMDB")) : nil
    }
    /// As Trakt shows its own score: a percent.
    static func trakt(_ score: ExternalRatings.Score) -> RatingValue {
        RatingValue(site: .trakt, score: "\(Int((score.rating * 10).rounded()))%", name: L10n.text("Trakt"))
    }

    init(site: Site, score: String, label: String) { self.site = site; self.score = score; self.label = label }
    init(site: Site, score: String, name: String) { self.init(site: site, score: score, label: "\(name) \(score)") }
}

extension RatingValue.Site {
    var asset: String {
        switch self {
        case .douban: "RatingDouban"
        case .imdb: "RatingIMDb"
        case .tmdb: "RatingTMDB"
        case .trakt: "RatingTrakt"
        case .metacritic: "RatingMetacritic"
        case .letterboxd: "RatingLetterboxd"
        case .tomatometer(let fresh): fresh ? "RatingTomatoFresh" : "RatingTomatoRotten"
        case .popcornmeter(let upright): upright ? "RatingPopcornUpright" : "RatingPopcornSpilled"
        }
    }

    /// The logo's width over its height (its SVG's viewBox), and its height in the badge's: a wordmark sits a little
    /// lower than a round mark, so each reads the same size.
    var shape: (aspect: CGFloat, height: CGFloat) {
        switch self {
        case .douban: (1, 0.92)
        case .imdb: (575 / 289.83, 0.92)
        case .tmdb: (190.24 / 81.52, 0.8)
        case .trakt: (1, 0.96)
        case .metacritic: (1, 1)
        case .letterboxd: (113.5 / 42, 0.5)
        case .tomatometer(let fresh): fresh ? (138.75 / 141.25, 1) : (145 / 140, 1)
        case .popcornmeter(let upright): upright ? (106 / 140, 1.04) : (144 / 109, 0.9)
        }
    }
}

/// A site's logo and its score. `size` is the logo's height; the score is set to match it.
struct RatingBadge: View {
    let value: RatingValue
    let size: CGFloat
    var body: some View {
        let shape = value.site.shape
        HStack(spacing: size * 0.26) {
            logo.frame(width: size * shape.height * shape.aspect, height: size * shape.height)
                .frame(height: size)
            Text(value.score)
                .font(.system(size: size * 0.92, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.label)
    }

    @ViewBuilder private var logo: some View {
        #if os(tvOS)
        // Drawn, not an Image: a card button's borderless style lifts every Image in its label with focus, and that lift
        // reads the card's place in the grid. In a lazy grid still sizing its cards (Discover's See All pages) the
        // badges' logos then made SwiftUI's graph cyclic, and the app aborted on opening the page.
        Canvas { context, size in
            context.draw(context.resolve(Image(value.site.asset).resizable().interpolation(.high)),
                         in: CGRect(origin: .zero, size: size))
        }
        #else
        Image(value.site.asset).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        #endif
    }
}

/// A title's scores on one line, never wrapped and never cut: what doesn't fit is dropped from the end, the least wanted
/// first (`RatingValue.all`). `limit` caps it further, as on poster cards.
struct RatingBadgeRow: View {
    let values: [RatingValue]
    let size: CGFloat
    var limit = Int.max
    /// On a picture (the hero, a banner): white scores in one dark capsule, so they read on any backdrop.
    var onPicture = false
    var body: some View {
        let shown = Array(values.prefix(limit))
        if !shown.isEmpty {
            let row = ViewThatFits(in: .horizontal) {
                ForEach((1...shown.count).reversed(), id: \.self) { count in
                    HStack(spacing: size * 0.62) {
                        ForEach(shown.prefix(count)) { RatingBadge(value: $0, size: size) }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if onPicture {
                row.environment(\.colorScheme, .dark).foregroundStyle(.white)
                    .padding(.horizontal, size * 0.6).padding(.vertical, size * 0.32)
                    .background(.black.opacity(0.42), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
            } else {
                row
            }
        }
    }
}

/// A facts line (2026 · Drama …) with the scores' badges after it, on one line: the badges give way first.
struct FactsLine<Facts: View>: View {
    let values: [RatingValue]
    let size: CGFloat
    @ViewBuilder let facts: Facts
    var body: some View {
        HStack(spacing: size * 0.7) {
            facts.lineLimit(1).layoutPriority(1)
            RatingBadgeRow(values: values, size: size)
        }
    }
}

/// A card's second line: its facts (year, genres) and then its scores' badges, "2026 · [IMDb] 8.1 [Trakt] 82%", on one
/// line at the card's width. What doesn't fit goes, least wanted first: the later facts (genres), then the second
/// badge, then the year; with no scores the facts alone are cut short as before. Every Discover row's cards use it.
struct CardFactsLine: View {
    let facts: [String]
    let values: [RatingValue]
    let size: CGFloat
    /// Only the first fact beside badges (a card's genres only without scores), so every card in a row reads the same.
    var firstFactOnly = false
    var factsColor = Color.primary.opacity(0.56)
    var badgeColor = Color.primary.opacity(0.8)

    var body: some View {
        let badges = Array(values.prefix(2))
        let shown = facts.filter { !$0.isEmpty }
        let facts = firstFactOnly && !badges.isEmpty ? Array(shown.prefix(1)) : shown
        if badges.isEmpty {
            text(facts).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(Self.candidates(facts.count, badges.count), id: \.self) { pair in
                    HStack(spacing: size * 0.4) {
                        if pair[0] > 0 { text(Array(facts.prefix(pair[0])) + [""]).fixedSize() }
                        row(Array(badges.prefix(pair[1])))
                    }
                }
                text(facts).lineLimit(1)
            }
        }
    }

    /// (facts, badges) to try, the fullest first.
    static func candidates(_ facts: Int, _ badges: Int) -> [[Int]] {
        var list: [[Int]] = []
        for count in stride(from: badges, through: 1, by: -1) {
            for kept in stride(from: facts, through: min(facts, 1), by: -1) { list.append([kept, count]) }
        }
        if facts > 0 { list.append([0, 1]) }
        return list
    }

    /// The facts joined with middle dots; an empty last part leaves a dot before the badges.
    private func text(_ parts: [String]) -> some View {
        Text(parts.joined(separator: " · ").trimmingCharacters(in: .whitespaces))
            .font(.system(size: size, design: .rounded)).foregroundStyle(factsColor)
    }

    private func row(_ values: [RatingValue]) -> some View {
        HStack(spacing: size * 0.62) { ForEach(values) { RatingBadge(value: $0, size: size) } }
            .foregroundStyle(badgeColor).fixedSize()
    }
}

extension TMDBMatch.Details {
    /// The work's scores, Douban's first (`RatingValue.all`). TMDB's own counts from 10 votes.
    func ratingValues(douban: DoubanRating.Score?) -> [RatingValue] {
        RatingValue.all(tmdb: voteCount >= 10 ? rating : nil, douban: douban, external: ratings)
    }
}

extension TMDBCatalog.Item {
    /// TMDB's own score, from 10 votes (lists cached before votes came along show theirs).
    var tmdbScore: Double? { (votes ?? 10) >= 10 ? rating : nil }

    /// The item with the details' scores when the list's item came without any.
    func addingRatings(_ other: ExternalRatings?) -> Self {
        var copy = self
        if copy.ratings == nil { copy.ratings = other }
        return copy
    }
}
