import SwiftUI
import TVCore

/// Which sites' scores the app shows (#5393): every site it knows, until the viewer turns one off in Settings ›
/// Appearance › Rating Sources. Kept in the defaults as the names turned off, so a site added later starts on.
enum RatingSites {
    static let key = "ratings.hidden"
    /// The dark plate behind the scores on Discover's large pictures (#9959); on unless switched off.
    static let plateKey = "ratings.plate"

    /// The sites a viewer chooses between, in the order the badges put them.
    enum Kind: String, CaseIterable, Identifiable {
        case douban, bangumi, imdb, tmdb, trakt, tomatoes, metascore, letterboxd
        var id: String { rawValue }

        var title: String {
            switch self {
            case .douban: L10n.text("Douban")
            case .bangumi: L10n.text("Bangumi")
            case .imdb: L10n.text("IMDb")
            case .tmdb: L10n.text("TMDB")
            case .trakt: L10n.text("Trakt")
            // Both of Rotten Tomatoes' meters, which share a site: the critics' and the audience's.
            case .tomatoes: L10n.text("Rotten Tomatoes")
            case .metascore: L10n.text("Metacritic")
            case .letterboxd: L10n.text("Letterboxd")
            }
        }

        var tint: Color {
            switch self {
            case .douban: .green
            case .bangumi: .pink
            case .imdb: .yellow
            case .tmdb: .blue
            case .trakt: .red
            case .tomatoes: .orange
            case .metascore: .indigo
            case .letterboxd: .teal
            }
        }
    }

    static func kind(of site: RatingValue.Site) -> Kind {
        switch site {
        case .douban: .douban
        case .bangumi: .bangumi
        case .imdb: .imdb
        case .tmdb: .tmdb
        case .trakt: .trakt
        case .tomatometer, .popcornmeter: .tomatoes
        case .metacritic: .metascore
        case .letterboxd: .letterboxd
        }
    }

    static func hidden(in defaults: UserDefaults = .standard) -> Set<String> {
        Set((defaults.string(forKey: key) ?? "").split(separator: ",").map(String.init))
    }

    static func save(_ hidden: Set<String>, in defaults: UserDefaults = .standard) {
        defaults.set(hidden.sorted().joined(separator: ","), forKey: key)
    }

    static func isOn(_ kind: Kind, in defaults: UserDefaults = .standard) -> Bool {
        !hidden(in: defaults).contains(kind.rawValue)
    }

    /// The scores left once the viewer's choices are applied.
    static func shown(_ values: [RatingValue], in defaults: UserDefaults = .standard) -> [RatingValue] {
        let hidden = hidden(in: defaults)
        guard !hidden.isEmpty else { return values }
        return values.filter { !hidden.contains(kind(of: $0.site).rawValue) }
    }
}

/// One site's score as every rating in the app shows it: the site's logo, then the score. The logos are the sites' own
/// marks as vector art in Assets.xcassets/Ratings (sources in Docs/THIRD_PARTY_NOTICES.md); nothing is fetched.
struct RatingValue: Hashable, Identifiable {
    enum Site: Hashable {
        case douban, bangumi, imdb, tmdb, trakt, metacritic, letterboxd
        case tomatometer(fresh: Bool)
        case popcornmeter(upright: Bool)
    }
    let site: Site
    let score: String
    /// Read out as "IMDb 6.1".
    let label: String
    var id: String { "\(site)" }

    private static func decimal(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }

    /// Every score known for a title, most wanted first: Douban for our viewers (the device's, else the Worker's), then
    /// Bangumi's for anime, IMDb and Trakt, Rotten Tomatoes, TMDB, Metacritic and Letterboxd. A row drops from the end
    /// what doesn't fit (`RatingBadgeRow`).
    static func all(tmdb: Double?, douban: DoubanRating.Score?, external: ExternalRatings?, bangumi: Double? = nil) -> [RatingValue] {
        var values: [RatingValue] = []
        if let douban = Self.douban(douban, external) { values.append(douban) }
        if let bangumi = bangumi.flatMap(Self.bangumi) { values.append(bangumi) }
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
        return RatingSites.shown(values)
    }

    /// What a poster card has room for: Douban, Bangumi's for anime, then IMDb (else TMDB), then Trakt; a title with
    /// fewer than two of those gets the others' (Rotten Tomatoes, Metacritic, Letterboxd), so as many cards as can
    /// show a score.
    static func compact(tmdb: Double?, douban: DoubanRating.Score?, external: ExternalRatings?, bangumi: Double? = nil) -> [RatingValue] {
        var values: [RatingValue] = []
        if let douban = Self.douban(douban, external) { values.append(douban) }
        if let bangumi = bangumi.flatMap(Self.bangumi) { values.append(bangumi) }
        if let imdb = external?.imdb { values.append(RatingValue(site: .imdb, score: decimal(imdb.rating), name: L10n.text("IMDb"))) }
        else if let tmdb = tmdb.flatMap(Self.tmdb) { values.append(tmdb) }
        if let trakt = external?.trakt { values.append(.trakt(trakt)) }
        // The viewer's own choice first, as the cards' two places are filled from what is left (#5393).
        values = RatingSites.shown(values)
        if values.count < 2 {
            let others = all(tmdb: nil, douban: nil, external: external).filter { value in
                ![.imdb, .trakt, .douban].contains(value.site) && !values.contains(value)
            }
            values += others.prefix(2 - values.count)
        }
        return values
    }

    static func douban(_ score: DoubanRating.Score) -> RatingValue {
        RatingValue(site: .douban, score: decimal(score.value), label: score.caption)
    }
    /// The device's Douban score, else the one the Worker read.
    static func douban(_ score: DoubanRating.Score?, _ external: ExternalRatings?) -> RatingValue? {
        if let score { return .douban(score) }
        return external?.douban.map { RatingValue(site: .douban, score: decimal($0.rating), name: L10n.text("Douban")) }
    }
    static func bangumi(_ rating: Double) -> RatingValue? {
        rating > 0 ? RatingValue(site: .bangumi, score: decimal(rating), name: L10n.text("Bangumi")) : nil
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
        case .bangumi: "RatingBangumi"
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
        case .bangumi: (1, 0.96)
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
    #if os(iOS)
    @Environment(\.displayScale) private var scale
    #endif
    #if !os(tvOS)
    /// Set on detail pages (`RatingLinkContext`): the badge opens the title's page on its site when tapped (#8751).
    @Environment(\.ratingLinkContext) private var linkContext
    #endif
    var body: some View {
        #if os(tvOS)
        badge
        #else
        if let url = linkContext?.url(for: value.site) {
            Button { RatingLinkContext.open(url) } label: { badge }
                .buttonStyle(.plain)
                // The button reads the score again: the label inside already does.
                .accessibilityLabel(value.label)
        } else {
            badge
        }
        #endif
    }

    private var badge: some View {
        let shape = value.site.shape
        return HStack(spacing: size * 0.26) {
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
        #elseif os(iOS)
        // A bitmap drawn once per logo and size: the SVG drawn again for every badge that scrolled into view cost
        // Discover's rows frames as they appeared.
        let shape = value.site.shape
        Image(uiImage: RatingLogoCache.image(value.site.asset, size: CGSize(width: size * shape.height * shape.aspect, height: size * shape.height), scale: scale))
            .resizable()
        #else
        Image(value.site.asset).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        #endif
    }
}

#if os(iOS)
/// The rating sites' SVG logos as bitmaps at the size they are shown, drawn once each.
@MainActor enum RatingLogoCache {
    private static var images: [String: UIImage] = [:]

    static func image(_ asset: String, size: CGSize, scale: CGFloat) -> UIImage {
        let key = "\(asset) \(size.width)x\(size.height)@\(scale)"
        if let image = images[key] { return image }
        guard let logo = UIImage(named: asset), size.width > 0, size.height > 0 else { return UIImage() }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in logo.draw(in: CGRect(origin: .zero, size: size)) }
        images[key] = image
        return image
    }
}
#endif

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
                row.environment(\.colorScheme, .dark).foregroundStyle(.white).modifier(RatingPlate(size: size))
            } else {
                row
            }
        }
    }
}

/// What the scores on a picture sit on: a dark capsule, or a shadow of their own with it switched off (#9959), so white
/// scores still read on a light picture. A view of its own, so only these rows watch the setting.
private struct RatingPlate: ViewModifier {
    let size: CGFloat
    #if os(tvOS)
    /// Always there on Apple TV: it has no switch for it, and a backup from an iPhone can bring the setting along.
    private let shows = true
    #else
    @StoredSetting(RatingSites.plateKey) private var shows = true
    #endif
    func body(content: Content) -> some View {
        if shows {
            content.padding(.horizontal, size * 0.6).padding(.vertical, size * 0.32)
                .background(.black.opacity(0.42), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        } else {
            content.shadow(color: .black.opacity(0.7), radius: 3, y: 1)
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
    /// The facts are cut short beside one badge rather than given up for it (a followed series' next episode).
    var keepsFacts = false

    var body: some View {
        let badges = Array(values.prefix(2))
        let shown = facts.filter { !$0.isEmpty }
        let facts = firstFactOnly && !badges.isEmpty ? Array(shown.prefix(1)) : shown
        if badges.isEmpty {
            text(facts).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(Self.candidates(facts.count, badges.count, keepsFacts: keepsFacts), id: \.self) { pair in
                    HStack(spacing: size * 0.4) {
                        if pair[0] > 0 { text(Array(facts.prefix(pair[0])) + [""]).fixedSize() }
                        row(Array(badges.prefix(pair[1])))
                    }
                }
                // The last view is what shows when none fits: the facts cut short beside one badge, or the facts alone.
                if keepsFacts, !facts.isEmpty {
                    HStack(spacing: size * 0.4) {
                        text(facts).lineLimit(1)
                        row(Array(badges.prefix(1)))
                    }
                } else {
                    text(facts).lineLimit(1)
                }
            }
        }
    }

    /// (facts, badges) to try, the fullest first.
    static func candidates(_ facts: Int, _ badges: Int, keepsFacts: Bool = false) -> [[Int]] {
        var list: [[Int]] = []
        for count in stride(from: badges, through: 1, by: -1) {
            for kept in stride(from: facts, through: min(facts, 1), by: -1) { list.append([kept, count]) }
        }
        if facts > 0, !keepsFacts { list.append([0, 1]) }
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
