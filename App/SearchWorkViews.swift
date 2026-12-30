import SwiftUI
import TVCore

/// One work among the results of a search of every source, with every copy of it the sources gave, best first
/// (`SearchTitleGroups`). A card on the results page; with more than one copy it opens `SearchWorkSourcesView`.
struct SearchCard: Identifiable, Sendable {
    let id: String
    /// Best first; never empty.
    let posters: [SearchPoster]
    var best: SearchPoster { posters[0] }
    /// Another card on the page has the same name (a remake): the caption leads with the year to tell them apart.
    var showsYear = false
    /// The cover: the plainest-named copy that has one (a forum post titled with every note came with its poster's
    /// avatar), so a source without covers never leaves the work blank.
    var cover: Video {
        posters.filter { $0.video.poster != nil }.min { $0.video.name.count < $1.video.name.count }?.video ?? best.video
    }
    /// The work's name: the plainest any copy gives ("凡人修仙传", not "凡人修仙传【4K高码】"), which the copies' own
    /// names only add notes to.
    var title: String {
        posters.map(\.video.name).min { $0.count < $1.count } ?? best.video.name
    }
    /// The first year a copy gives: a remake of the same name is another card, and the year tells the two apart.
    var year: String? {
        posters.lazy.compactMap { (SearchTitleGroups.firstYear($0.video.year) ?? SearchTitleGroups.titleYear($0.video.name)).map(String.init) }.first
    }
    /// "4K", "1080P HDR": what the best copy says of its picture.
    var quality: String? { VideoQualityHint.label(best.video.name + " " + best.video.remarks) }

    /// Every recognized media server with a copy, not just the best-ranked source. Stable order and
    /// one badge per kind even when several configured servers returned the work.
    var mediaServers: [CloudFilesSource.MediaServerKind] {
        let kinds = Set(posters.compactMap { CloudFilesSource.mediaServerKind(of: $0.site) })
        return CloudFilesSource.MediaServerKind.allCases.filter { kinds.contains($0) }
    }

    /// A copy on one of the viewer's own media servers (Emby/Jellyfin, Plex, fnOS in Cloud Files, #11163).
    var hasMediaServer: Bool { posters.contains { CloudFilesSource.mediaServerKind(of: $0.site) != nil } }

    /// The same card with the viewer's own servers' copies first, in their order among themselves, so the
    /// card's best copy, its remarks and the list it opens all lead with the copy at home.
    func prioritisingMediaServers() -> SearchCard {
        guard hasMediaServer else { return self }
        let mine = posters.filter { CloudFilesSource.mediaServerKind(of: $0.site) != nil }
        let rest = posters.filter { CloudFilesSource.mediaServerKind(of: $0.site) == nil }
        return SearchCard(id: id, posters: mine + rest, showsYear: showsYear)
    }

    /// The results as two sections (#11163): the works a media server of the viewer's own has, first and
    /// with that copy leading each card, then everything else. Each section keeps the order it came in
    /// (the sources' own, Quality's, or AI Sort's), and no work is in both.
    static func sections(_ cards: [SearchCard]) -> (mine: [SearchCard], rest: [SearchCard]) {
        var mine: [SearchCard] = [], rest: [SearchCard] = []
        for card in cards {
            if card.hasMediaServer { mine.append(card.prioritisingMediaServers()) } else { rest.append(card) }
        }
        return (mine, rest)
    }

    /// What goes under the card: the source for a single copy; for several, how many and the best picture.
    var caption: String { caption(withYear: showsYear) }

    /// A row already gives the year on a line of its own, so its caption never repeats it.
    func caption(withYear: Bool) -> String {
        // One copy: its source, and how long it runs when it says (#7409).
        guard posters.count > 1 else {
            return [SourceLabel(best.site.name).text, best.video.durationMinutes.map { L10n.text("%lld min", $0) }]
                .compactMap { $0 }.joined(separator: " · ")
        }
        // Three short parts don't fit under a phone's poster: the year, when it's needed, wins over the picture.
        return (withYear ? [year, L10n.text("%lld sources", posters.count)] : [L10n.text("%lld sources", posters.count), quality]).compactMap { $0 }.joined(separator: " · ")
    }

    /// `posters` (in page order) as one card per work, or one card per result while a single source is shown.
    /// The source ranks are the caller's reading of `SourceHealth` (2 failing, 1 unstable, 0 the rest, by site id),
    /// taken once per source; `memo` keeps what each title came to between rebuilds (`SearchTitleGroups.Memo`).
    static func cards(_ posters: [SearchPoster], merged: Bool, sourceRank rank: [String: Int],
                      memo: SearchTitleGroups.Memo? = nil) -> [SearchCard] {
        guard merged else { return posters.map { SearchCard(id: $0.id, posters: [$0]) } }
        var cards = SearchTitleGroups.group(
            posters, id: \.id, name: \.video.name, year: \.video.year, note: \.video.remarks,
            // A plugin's setting or button stays a card of its own; a source's folder is one more copy.
            mergeable: { $0.video.action == nil },
            // A source answering slowly or failing lately goes after the others with the same picture.
            sourceRank: { rank[$0.site.id] ?? 0 }, memo: memo
        ).map { SearchCard(id: $0.id, posters: $0.items) }
        let names = Dictionary(grouping: cards.indices) { TitleMatch.normalize(cards[$0].title) }
        for indices in names.values where indices.count > 1 {
            for index in indices { cards[index].showsYear = true }
        }
        return cards
    }
}

/// Kept separate from the caption: narrow poster columns already use its single line for source
/// count and quality (or year). Wrap badges rather than dropping either brand when both have a copy.
struct SearchMediaServerBadges: View {
    let kinds: [CloudFilesSource.MediaServerKind]

    var body: some View {
        if !kinds.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(kinds, id: \.self) { kind in
                        badge(kind).fixedSize(horizontal: true, vertical: false)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(kinds, id: \.self) { kind in
                        badge(kind).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func badge(_ kind: CloudFilesSource.MediaServerKind) -> some View {
        Text(verbatim: kind.label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.16), in: Capsule())
    }
}

/// Every source's copy of one work, best first: the sharpest picture the source admits to, then the healthy
/// sources. Choosing one opens it as the results page would.
struct SearchWorkSourcesView: View {
    @Environment(Store.self) private var store
    /// The badges each copy's name gives (4K, DV, Atmos), as the video's page shows them (#5912): the quality capsule
    /// says one word, and a copy's range and sound tell the rest.
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    let card: SearchCard
    let config: Subscription
    /// Which subscription each copy's source came from, shown under the source's name when there are several (#7895).
    var owners = SubscriptionOwners()
    /// Copies whose source the viewer hasn't hidden; hiding one from its row (#4385) takes it off this page too.
    private var visiblePosters: [SearchPoster] {
        card.posters.filter { !store.hiddenSources.contains($0.site, origin: config.origin) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                LazyVStack(spacing: rowSpacing) {
                    ForEach(visiblePosters) { item in
                        RouteLink {
                            CatalogDestination(video: item.video, client: CatalogClient(site: item.site, origin: config.origin, jarURL: config.spiderURL))
                        } label: { row(item) }
                        .glassRow()
                        .contextMenu {
                            HideSourceButton(site: item.site, origin: config.origin)
                            SourceHistoryMenu(site: item.site, origin: config.origin)
                        }
                        .accessibilityIdentifier("search.work.source")
                    }
                }
                .glassRowInsets()
                .tvFocusSection()
            }
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(card.title)
        #if !os(tvOS)
        .modifier(DiscoverToastHost())
        #endif
    }

    private var rowSpacing: CGFloat {
        #if os(tvOS)
        16
        #else
        10
        #endif
    }

    private var posterWidth: CGFloat {
        #if os(tvOS)
        150
        #else
        96
        #endif
    }

    private var header: some View {
        let video = card.best.video
        let detail = [video.year, video.category?.split(separator: ",").first.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 18) {
                Color.clear.frame(width: posterWidth, height: posterWidth * 1.5)
                    .overlay { PosterImage(url: card.cover.poster, headers: card.cover.posterHeaders) }
                    .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    #if os(tvOS)
                    // The TV's page title is a small label at the top; the work's name leads here, beside its cover.
                    Text(card.title).font(.title2.weight(.bold)).lineLimit(2)
                    #endif
                    if !detail.isEmpty {
                        Text(detail.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(L10n.text("%lld sources", visiblePosters.count)).font(.headline)
                }
                Spacer(minLength: 0)
            }
            #if !os(tvOS)
            // Only this visible copy's existing match, never a search by the group's displayed name. If it
            // has no fresh match, choosing a source opens its normal detail lookup and the same follow action.
            if let best = visiblePosters.first, best.video.action == nil, !best.video.isFolder,
               TMDBLookup.applies(to: best.site) {
                SearchFollowControl(key: TMDBMatchStore.key(source: best.site.key, video: best.video.id),
                                    cacheOnly: true)
            }
            #endif
        }
    }

    private func row(_ item: SearchPoster) -> some View {
        let video = item.video
        let quality = VideoQualityHint.label(video.name + " " + video.remarks)
        let detail = [video.remarks, video.year ?? "", video.durationMinutes.map { L10n.text("%lld min", $0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let badges = showsMediaBadges ? MediaTags(video.displayName + " " + video.remarks).badges : []
        return HStack(alignment: .center, spacing: 14) {
            Color.clear.frame(width: posterWidth / 2, height: posterWidth * 0.75)
                .overlay { PosterImage(url: video.poster, headers: video.posterHeaders) }
                .posterClip(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(SourceLabel(item.site.name).text).font(.headline).lineLimit(1)
                    SourceHealthDot(status: store.health(of: item.site))
                }
                if let kind = CloudFilesSource.mediaServerKind(of: item.site) {
                    SearchMediaServerBadges(kinds: [kind])
                }
                // Whose source it is: two subscriptions often bring sources of the same name (#7895).
                if let owner = owners.shown(for: item.site) {
                    Text(owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                // The copy's own title: 【4K高码】, [国语] and the like tell copies apart.
                Text(video.displayName).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                if !badges.isEmpty {
                    MediaBadgeRow(badges: badges, size: MediaBadgeMetrics.row, limit: 4).opacity(0.8)
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let quality {
                Text(quality).font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.primary.opacity(0.1), in: Capsule())
            }
            #if !os(tvOS)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .padding(10)
        #if !os(tvOS)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        #endif
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

#if !os(tvOS)
/// The confirmed work's name is shown alongside the action so adding it is deliberate. The multi-source page
/// reads one current cached answer; the opened detail page supplies the existing lookup instead. Neither
/// path starts another TMDB lookup or writes a choice or cache.
struct SearchFollowControl: View {
    @Environment(Store.self) private var store
    let key: String
    var details: TMDBMatch.Details? = nil
    var answer: TMDBMatch.Answer? = nil
    var cacheOnly = false

    private struct Context: Equatable {
        let key: String
        let origin: SubscriptionImportCheck.Origin
        let privateSession: UUID?
        let details: TMDBMatch.Details?
        let answer: TMDBMatch.Answer?
        let cacheOnly: Bool
    }

    @State private var confirmed: TMDBCatalog.Item?
    @State private var resolvedContext: Context?
    @State private var pending: Task<Void, Never>?
    @State private var intent: UUID?

    private var context: Context {
        Context(key: key, origin: store.importOrigin, privateSession: Incognito.shared.sessionID,
                details: details, answer: answer, cacheOnly: cacheOnly)
    }

    var body: some View {
        let current = context
        VStack(alignment: .leading, spacing: 0) {
            if resolvedContext == current, let item = confirmed {
                let following = store.followedShows.contains(item.id)
                Button {
                    toggle(item, wasFollowing: following, context: current)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: following ? "calendar.badge.checkmark" : "calendar.badge.plus")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text(following ? "Unfollow Show" : "Follow Show"))
                            Text([item.displayName, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .controlButton()
                .disabled(intent != nil)
                .accessibilityHint(L10n.text(following ? "Removes it from My Shows." : "Adds it to My Shows."))
                .accessibilityIdentifier("search.followShow")
            }
        }
        .task(id: current) {
            cancelAction()
            confirmed = nil
            resolvedContext = nil
            let item = await resolve(current)
            guard !Task.isCancelled, context == current else { return }
            confirmed = item
            resolvedContext = current
        }
        .onChange(of: current) { _, _ in cancelAction() }
        .onDisappear { cancelAction(); confirmed = nil; resolvedContext = nil }
    }

    private func resolve(_ context: Context) async -> TMDBCatalog.Item? {
        let answer = context.cacheOnly ? await TMDBMatchStore.shared.answer(for: context.key) : context.answer
        let choice = await TMDBMatchStore.shared.choice(for: context.key)
        return SearchFollow.item(details: context.cacheOnly ? answer?.details : context.details,
                                 choice: choice, answer: answer)
    }

    private func toggle(_ item: TMDBCatalog.Item, wasFollowing: Bool, context asked: Context) {
        guard intent == nil else { return }
        let id = UUID()
        intent = id
        pending = Task {
            defer {
                if intent == id { intent = nil; pending = nil }
            }
            let fresh = await resolve(asked)
            guard !Task.isCancelled, intent == id, context == asked, store.importOrigin == asked.origin,
                  Incognito.shared.sessionID == asked.privateSession, TMDBMatch.enabled else { return }
            // Re-read the explicit choice after the tap: another page may have changed or rejected the match.
            guard let fresh, fresh.id == item.id else { confirmed = fresh; return }
            // Explicit following is allowed in Incognito (as on Discover); it is not browsing history.
            guard store.followedShows.contains(item.id) == wasFollowing else { return }
            DiscoverFollowing.toggle(fresh, in: store)
        }
    }

    private func cancelAction() {
        pending?.cancel()
        pending = nil
        intent = nil
    }
}
#endif

/// ✨ AI Sort on the search page: the assistant's model orders the cards (`SearchAIRanking`). Offered only when the
/// assistant is on and connected, so it never asks anyone to set something up.
@MainActor enum SearchAISort {
    static var isAvailable: Bool { AgentSettings.isEnabled && AgentSettings.connection != nil }

    static func rank(keyword: String, cards: [SearchCard]) async throws -> SearchAIRanking.Ranking {
        guard let connection = AgentSettings.connection else {
            throw AgentFailure(.notSignedIn, L10n.text("Choose how the assistant connects to a model in Settings › Assistant."))
        }
        let client = try AgentClients.make(connection)
        var model = AgentSettings.model ?? ""
        if model.isEmpty { model = try await client.models().first?.id ?? "" }
        let entries = cards.map { card in
            SearchAIRanking.Entry(id: card.id, title: card.title, year: card.best.video.year, note: card.best.video.remarks,
                                  kind: card.best.video.category, sources: card.posters.count, quality: card.quality)
        }
        return try await SearchAIRanking.rank(keyword: keyword, entries: entries, client: client, model: model)
    }
}

/// `GlobalSearchView`'s last cards (not observed: filling it while drawing must not draw again), and what each title
/// came to, so the next rebuild of a growing search reads only its new titles (#3993).
final class SearchCardCache {
    var key: String?
    /// `mine`: how many of `cards` lead, as the viewer's own media servers' section (#11163).
    var value: (cards: [SearchCard], others: Int, mine: Int) = ([], 0, 0)
    let titles = TitleMatch.Memo()
    let works = SearchTitleGroups.Memo()
    /// What each title, note and source name came to for the Quality sort (`VideoQualityHint.tier`): it runs regular
    /// expressions, and a streaming search re-sorts on every batch. Let go now and then, as the memos above are.
    private var tiers: [String: Int] = [:]

    func tier(_ text: String) -> Int {
        if let known = tiers[text] { return known }
        if tiers.count > 20_000 { tiers = [:] }
        let found = VideoQualityHint.tier(text)
        tiers[text] = found
        return found
    }
}
