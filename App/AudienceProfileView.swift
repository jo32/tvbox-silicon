import SwiftUI
import TVCore

/// Someone from a title's audience: their member card (as on their own Settings › Account, without its actions), what
/// they earned points with, the titles they recommend with a note, and what they watched, played and read lately. On the viewer's
/// own, a Share button sends its web page's link, or a picture of it. Opened from the Audience page; only people who share
/// what they watch have one (yingxia-accounts GET /v1/people/<id>).
struct AudienceProfileView: View {
    let id: String
    /// What the audience already said about them, drawn until the profile loads.
    let person: Audience.Person
    @State private var profile: Audience.Profile?
    @State private var gone = false
    @State private var failed = false
    @State private var sharing = false

    private var isMine: Bool { AccountStore.shared.account?.social?.id == id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                card.frame(maxWidth: .infinity)
                #if !os(tvOS)
                if isMine { RecapCards(name: profile.map { Audience.Person(name: $0.name, avatar: nil).shownName } ?? person.shownName) }
                #endif
                if let profile {
                    stats(profile.points)
                    if let list = profile.recommendations, !list.items.isEmpty { recommends(list) }
                    if let list = profile.watched {
                        if !list.items.isEmpty { watched(list) }
                        if let songs = profile.listened, !songs.items.isEmpty { ProfileListenedRow(list: songs) }
                        if let books = profile.read, !books.items.isEmpty { ProfileReadRow(list: books) }
                    } else if profile.history == false {
                        Label(L10n.text("%@ keeps their watch history private.", person.shownName), systemImage: "eye.slash")
                            .font(.system(size: Metrics.heading * 0.7, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity).padding(.top, 10)
                    }
                } else if gone {
                    message(L10n.text("This person no longer shares what they watch."))
                } else if failed {
                    VStack(spacing: 12) {
                        message(L10n.text("Couldn't load this profile."))
                        Button(L10n.text("Try Again")) { Task { await load() } }
                    }.frame(maxWidth: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(30)
                }
            }
            .padding(.horizontal, Metrics.gutter).padding(.top, Metrics.top).padding(.bottom, 40)
            .frame(maxWidth: Metrics.maxWidth).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { AudienceBackdrop(url: profile?.avatar ?? person.avatar) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(profile.map { Audience.Person(name: $0.name, avatar: nil).shownName } ?? person.shownName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .refreshable { await load() }
        #elseif os(tvOS)
        // The member card at the top carries the name. The TV's large title stayed put while the page scrolled, over
        // the rows under it.
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task { if profile == nil { await load() } }
        #if !os(tvOS)
        .toolbar {
            if isMine, profile != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { sharing = true } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(L10n.text("Share Profile"))
                        .accessibilityIdentifier("audience.profile.share")
                }
            }
        }
        .sheet(isPresented: $sharing) {
            if let profile { ProfileShareSheet(profile: profile) }
        }
        #if DEBUG
        .task(id: profile != nil) {
            // QA: -qaShareProfile 1 opens Share on the viewer's own profile once it loads.
            if profile != nil, isMine, UserDefaults.standard.bool(forKey: "qaShareProfile") { sharing = true }
        }
        #endif
        #endif
    }

    // MARK: Parts

    private var card: some View {
        let tier: MemberCard.Tier = switch profile?.tier {
        case "pro": .pro(until: profile?.tierUntil.map { Date(timeIntervalSince1970: $0) })
        case "core": .core(until: profile?.tierUntil.map { Date(timeIntervalSince1970: $0) })
        // Until the profile comes, the tier the list gave.
        default: profile != nil ? .member : person.isPro ? .pro(until: nil) : person.isCore ? .core(until: nil) : .member
        }
        return MemberCard(name: profile.map { Audience.Person(name: $0.name, avatar: nil).shownName } ?? person.shownName,
                          providers: profile?.providers ?? [], points: profile?.points.total ?? 0, tier: tier,
                          memberSince: profile?.memberSince.map { Date(timeIntervalSince1970: $0) },
                          avatarURL: profile?.avatar ?? person.avatar)
            .redacted(reason: profile == nil ? .placeholder : [])
            .animation(.easeOut(duration: 0.3), value: profile == nil)
            #if os(tvOS)
            // The page opens on the card, and Up from the rows scrolls back to it and the points under it. Focus used to
            // start on the first recommendation, scrolled past the points, and nothing above the rows could take it back.
            .modifier(AudienceTopFocus())
            .accessibilityIdentifier("audience.profile.card")
            #endif
    }

    private func stats(_ points: Audience.Profile.Points) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Points")).font(.system(size: Metrics.heading, weight: .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.tile), spacing: 12)], spacing: 12) {
                ProfileStatTile(symbol: "calendar", tint: .orange, artwork: "k-calendar-orange",
                                value: points.days, title: L10n.text("Days Active"))
                ProfileStatTile(symbol: "paperplane.fill", tint: Color(red: 0.45, green: 0.55, blue: 1), artwork: "k-send-violet",
                                value: points.sent, title: L10n.text("Feedback Sent"))
                ProfileStatTile(symbol: "checkmark.seal.fill", tint: .green, artwork: "k-badge-verified-green",
                                value: points.fixed + points.adopted, title: L10n.text("Feedback Adopted"))
                ProfileStatTile(symbol: "arrow.triangle.merge", tint: Color(red: 0.75, green: 0.5, blue: 1), artwork: "k-merge-purple",
                                value: points.pullRequests, title: L10n.text("Merged Pull Requests"))
            }
        }
    }

    private func watched(_ list: Audience.Profile.WatchedList) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // The whole history (every title they watched that matched TMDB), a page at a time.
            RouteLink { AudienceHistoryView(id: id, name: person.shownName, avatar: profile?.avatar ?? person.avatar) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.text("Recently Watched")).font(.system(size: Metrics.heading, weight: .bold))
                    Spacer()
                    Text(L10n.text("See All (%lld)", list.count)).font(.system(size: Metrics.heading * 0.75, weight: .medium))
                    Image(systemName: "chevron.forward").font(.system(size: Metrics.heading * 0.65, weight: .semibold))
                }
                .foregroundStyle(.white)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("audience.profile.history")
            #if os(tvOS)
            // Discover's own poster row: the same covers, size, focus lift and captions as Discover's rows.
            ProfileWatchedShelf(entries: list.items) { openRoute?(historyRoute) }
                .padding(.horizontal, -DiscoverLayout.gutter)
            #else
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.posterGap) {
                    ForEach(list.items, id: \.self) { entry in ProfileWatchedTile(entry: entry, width: Metrics.poster) }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #endif
        }
    }

    #if os(tvOS)
    @Environment(\.openRoute) private var openRoute
    private var historyRoute: Route {
        Route { [id, person, profile] in AnyView(AudienceHistoryView(id: id, name: person.shownName, avatar: profile?.avatar ?? person.avatar)) }
    }
    #endif

    /// What they recommend, each with their note; the whole list a page at a time when there are more.
    private func recommends(_ list: Audience.RecommendationList) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if list.count > list.items.count {
                RouteLink {
                    AudienceRecommendationsView(id: id, name: person.shownName, avatar: profile?.avatar ?? person.avatar, mine: isMine)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(L10n.text("Recommends")).font(.system(size: Metrics.heading, weight: .bold))
                        Spacer()
                        Text(L10n.text("See All (%lld)", list.count)).font(.system(size: Metrics.heading * 0.75, weight: .medium))
                        Image(systemName: "chevron.forward").font(.system(size: Metrics.heading * 0.65, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("audience.profile.recommendations")
            } else {
                Text(L10n.text("Recommends")).font(.system(size: Metrics.heading, weight: .bold))
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.posterGap) {
                    ForEach(list.items) { recommendation in
                        ProfileRecommendationCard(recommendation: recommendation, mine: isMine, width: Metrics.recommendation,
                                                  onRemove: removed, onEdited: { Task { await load() } })
                    }
                }
                #if os(tvOS)
                .padding(.vertical, 30)
                #endif
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func removed(_ recommendation: String) {
        guard var list = profile?.recommendations else { return }
        list.items.removeAll { $0.id == recommendation }
        list.count = max(0, list.count - 1)
        withAnimation(.easeOut(duration: 0.25)) { profile?.recommendations = list }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: Metrics.heading * 0.75, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 10)
    }

    private func load() async {
        do {
            // The viewer's own just after a change (a note edited, a recommendation removed) skips the two-minute copies.
            let loaded = try await Audience.profile(id, fresh: isMine)
            withAnimation(.easeOut(duration: 0.3)) { profile = loaded }
            gone = false; failed = false
        } catch Audience.ProfileFailure.notShared {
            gone = true
        } catch {
            failed = profile == nil
        }
    }

    enum Metrics {
        #if os(tvOS)
        static let gutter: CGFloat = 80, maxWidth: CGFloat = 1400, top: CGFloat = 30, gap: CGFloat = 50, heading: CGFloat = 34
        static let tile: CGFloat = 280, poster: CGFloat = 200, posterGap: CGFloat = 40, recommendation: CGFloat = 620
        #else
        static let gutter: CGFloat = 20, maxWidth: CGFloat = 720, top: CGFloat = 16, gap: CGFloat = 28, heading: CGFloat = 20
        static let tile: CGFloat = 150, poster: CGFloat = 104, posterGap: CGFloat = 14, recommendation: CGFloat = 300
        #endif
    }
}

/// One way they earned points, as a count: the Kubai icon, the number, what it counts.
private struct ProfileStatTile: View {
    let symbol: String
    let tint: Color
    let artwork: String
    let value: Int
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            KubaiArt(artwork: artwork, side: 30) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 30, height: 30).background(tint.opacity(0.16), in: Circle())
            }
            Text(value.formatted())
                .font(.system(size: AudienceProfileView.Metrics.heading * 1.3, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(value > 0 ? tint : .white.opacity(0.5))
                .contentTransition(.numericText())
            Text(title).font(.system(size: AudienceProfileView.Metrics.heading * 0.65, weight: .medium))
                .foregroundStyle(.white.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
        .accessibilityElement(children: .combine)
    }
}

/// A title they watched: its poster (looked up on TMDB by ID), how far they got, and when; opens the title's page.
struct ProfileWatchedTile: View {
    let entry: Audience.Profile.Watched
    let width: CGFloat
    /// In a grid the tile takes its column's width (the poster keeping 2:3) instead of the fixed `width` a shelf
    /// gives it, so a narrower page — fewer, wider columns — still fills the row edge to edge (#6189).
    var fillsColumn = false
    @State private var item: TMDBCatalog.Item?

    var body: some View {
        Group {
            if let item {
                RouteLink { DiscoverDetailView(item: item) } label: { tile }
                    #if os(tvOS)
                    .cardButton()
                    #else
                    .buttonStyle(.plain)
                    #endif
            } else {
                tile
            }
        }
        .task(id: entry.work) { await load() }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 5) {
            poster
            Text(item?.name ?? " ").font(.system(size: AudienceProfileView.Metrics.heading * 0.65, weight: .medium)).lineLimit(1)
            Group {
                if let season = entry.season, let episode = entry.episode {
                    Text(L10n.text("S%lld · E%lld", season, episode))
                } else {
                    Text(Date(timeIntervalSince1970: entry.last), format: .relative(presentation: .named))
                }
            }
            .font(.system(size: AudienceProfileView.Metrics.heading * 0.55)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        }
        .frame(width: fillsColumn ? nil : width, alignment: .leading)
        .frame(maxWidth: fillsColumn ? .infinity : nil, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var poster: some View {
        if fillsColumn {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).overlay { posterImage }
        } else {
            posterImage.frame(width: width, height: width * 1.5)
        }
    }

    private var posterImage: some View {
        PosterImage(url: item?.poster)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .bottom) {
                // How far they got, as a thin bar along the poster's foot.
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.25)).overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: proxy.size.width * min(1, max(0.04, (entry.progress ?? 0) / 100)))
                    }
                }
                .frame(height: 3).padding(.horizontal, 8).padding(.bottom, 7)
            }
    }

    private func load() async {
        guard item == nil, let title = entry.title,
              let details = try? await TMDBMatch.details(title.type, id: title.id, season: nil) else { return }
        item = TMDBCatalog.Item(id: details.id, mediaType: details.mediaType, name: details.name, originalName: details.originalName,
                                year: details.year, overview: details.overview, poster: details.poster, backdrop: details.backdrop,
                                rating: details.rating, genreIDs: [], date: details.date)
    }
}

#if os(tvOS)
/// What they watched lately on the TV, as Discover's poster rows draw titles (`DiscoverTVNativeShelf`): the same cover,
/// size, focus lift and captions. Under each title, the episode they reached or when they watched it. The row's See All
/// (Left from the first title) opens the whole history, as the heading does.
private struct ProfileWatchedShelf: View {
    let entries: [Audience.Profile.Watched]
    let seeAll: () -> Void
    @State private var titles = WorkTitles.shared
    /// Every title was looked up: the row fills at once rather than reloading for each poster.
    @State private var loaded = false
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        let shown: [(entry: Audience.Profile.Watched, item: TMDBCatalog.Item)] =
            loaded ? entries.compactMap { entry in titles.item(entry.work).map { (entry: entry, item: $0) } } : []
        DiscoverTVNativeShelf(entries: shown.map { .init(key: $0.item.key, title: $0.item.name, detail: Self.detail($0.entry), image: $0.item.poster) },
                              identifier: "profile.watched") { index in
            if let index {
                let item = shown[index].item
                openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
            } else {
                seeAll()
            }
        }
        .frame(height: DiscoverTVNativeShelf.posterSize(landscape: false).height + DiscoverLayout.captionHeight + 48)
        .task(id: entries) { await load() }
    }

    /// "S1 · E3" for a show, else when they watched it ("3 days ago").
    private static func detail(_ entry: Audience.Profile.Watched) -> String {
        if let season = entry.season, let episode = entry.episode { return L10n.text("S%lld · E%lld", season, episode) }
        return Date(timeIntervalSince1970: entry.last).formatted(.relative(presentation: .named).locale(L10n.locale))
    }

    private func load() async {
        // All at once, then the row in one go.
        let lookups = entries.filter { titles.item($0.work) == nil }.map { entry in Task { await titles.load(entry.work) } }
        for lookup in lookups { _ = await lookup.value }
        loaded = true
    }
}
#endif

/// Everything a person watched that matched TMDB, newest first, as a grid of posters; more load as it scrolls.
struct AudienceHistoryView: View {
    let id: String
    let name: String
    let avatar: URL?
    @State private var items: [Audience.Profile.Watched] = []
    @State private var count = 0
    @State private var next: Int? = 0
    @State private var loading = false
    @State private var failed = false
    @State private var gone = false
    @State private var hidden = false

    #if os(tvOS)
    private let poster: CGFloat = 200, gap: CGFloat = 40, gutter: CGFloat = 80
    #else
    private let poster: CGFloat = 104, gap: CGFloat = 14, gutter: CGFloat = 20
    #endif

    var body: some View {
        ScrollView {
            // Lazy, so the spinner at the end appears (and asks for the next page) only when scrolled to.
            LazyVStack(alignment: .leading, spacing: 18) {
                if count > 0 {
                    Text(L10n.text("Titles watched: %lld", count)).font(.system(size: poster * 0.15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                // No maximum: the columns stretch to the page's width and the tiles fill them, so a page too
                // narrow for three posters gets two wide ones edge to edge, not two small ones and dead
                // space on the right (#6189).
                LazyVGrid(columns: [GridItem(.adaptive(minimum: poster), spacing: gap, alignment: .top)],
                          alignment: .leading, spacing: gap + 6) {
                    ForEach(items, id: \.self) { entry in ProfileWatchedTile(entry: entry, width: poster, fillsColumn: true) }
                }
                if gone {
                    Text(L10n.text("This person no longer shares what they watch.")).foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                } else if hidden {
                    Label(L10n.text("%@ keeps their watch history private.", name), systemImage: "eye.slash").foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                } else if failed {
                    Button(L10n.text("Try Again")) { Task { await loadMore() } }.frame(maxWidth: .infinity)
                } else if next != nil {
                    // A new spinner for every page: the same one wouldn't appear again.
                    ProgressView().frame(maxWidth: .infinity).padding(20).id(items.count).onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, gutter).padding(.vertical, 16)
            .frame(maxWidth: 1600).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { AudienceBackdrop(url: avatar) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
    }

    private func loadMore() async {
        guard !loading, let offset = next else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await Audience.history(id, offset: offset)
            items += page.items
            count = page.count
            next = page.next
            failed = false
        } catch Audience.ProfileFailure.notShared {
            gone = true; next = nil
        } catch Audience.ProfileFailure.historyHidden {
            // They hid it since the profile was opened.
            hidden = true; next = nil
        } catch {
            failed = true
        }
    }
}


/// A title they recommend: its poster, their note, and when; opens the title's page. Pressed and held, the viewer's own
/// can be edited, shared or deleted, and someone else's reported (enough reports hide it).
struct ProfileRecommendationCard: View {
    let recommendation: Audience.Recommendation
    let mine: Bool
    /// Nil: as wide as the list.
    var width: CGFloat?
    var onRemove: (String) -> Void = { _ in }
    var onEdited: () -> Void = {}
    @State private var titles = WorkTitles.shared
    @State private var reported = false
    @State private var failure: String?
    #if !os(tvOS)
    @State private var confirmingReport = false
    @State private var editing = false
    #endif

    #if os(tvOS)
    private let poster: CGFloat = 140, title: CGFloat = 26, note: CGFloat = 24, small: CGFloat = 20, pad: CGFloat = 20
    #else
    private let poster: CGFloat = 80, title: CGFloat = 15, note: CGFloat = 14, small: CGFloat = 11.5, pad: CGFloat = 12
    #endif

    private var item: TMDBCatalog.Item? { titles.item(recommendation.work) }
    private var text: String { recommendation.note.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let item {
                RouteLink { DiscoverDetailView(item: item) } label: { card }
                    #if os(tvOS)
                    .buttonStyle(AudienceTVFocusStyle(corner: 18, inset: 0, scale: 1.04))
                    #else
                    .buttonStyle(.plain)
                    #endif
            } else {
                card
            }
        }
        .contextMenu { menu }
        .task(id: recommendation.work) { _ = await titles.load(recommendation.work) }
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Report this note?"), isPresented: $confirmingReport, titleVisibility: .visible) {
            Button(L10n.text("Report Note"), role: .destructive) { Task { await report() } }
        } message: {
            Text(L10n.text("Report it if it's spam, abusive, or not about the title."))
        }
        .sheet(isPresented: $editing, onDismiss: onEdited) {
            if let item { RecommendSheet(item: item) }
        }
        #endif
    }

    private var card: some View {
        HStack(alignment: .top, spacing: pad) {
            PosterImage(url: item?.poster)
                .frame(width: poster, height: poster * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: poster * 0.11, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item?.name ?? " ").font(.system(size: title, weight: .semibold)).lineLimit(1)
                    Text(item?.cardSubtitle ?? " ").font(.system(size: small, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                if reported {
                    Label(L10n.text("Reported. Thanks, we'll take a look."), systemImage: "flag.fill")
                        .font(.system(size: small, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                } else if !text.isEmpty {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "quote.opening").font(.system(size: note * 0.7, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                        Text(text).font(.system(size: note, design: .serif)).italic().foregroundStyle(.white.opacity(0.88))
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Group {
                    if let failure {
                        Text(failure).foregroundStyle(.orange)
                    } else {
                        Text(Date(timeIntervalSince1970: recommendation.updated ?? recommendation.created), format: .relative(presentation: .named))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .font(.system(size: small)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(pad)
        .frame(width: width, height: poster * 1.5 + pad * 2, alignment: .topLeading)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audience.recommendation.\(recommendation.id)")
    }

    @ViewBuilder private var menu: some View {
        if mine {
            #if !os(tvOS)
            if item != nil { Button(L10n.text("Edit"), menuIcon: "square.and.pencil") { editing = true } }
            ShareLink(item: Audience.shareURL(recommendation: recommendation.id)) { Label(L10n.text("Share Link"), menuIcon: "link") }
            #endif
            Button(L10n.text("Delete"), menuIcon: "trash", role: .destructive) { Task { await delete() } }
        } else if AccountStore.shared.signedIn, !reported {
            Button(L10n.text("Report Note"), menuIcon: "flag", role: .destructive) {
                #if os(tvOS)
                // No dialog on Apple TV: an alert over a pushed page there never goes away (tvOS 27).
                Task { await report() }
                #else
                confirmingReport = true
                #endif
            }
        }
    }

    private func delete() async {
        do {
            try await AccountStore.shared.deleteRecommendation(recommendation.id)
            onRemove(recommendation.id)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func report() async {
        do {
            try await AccountStore.shared.reportRecommendation(recommendation.id)
            withAnimation { reported = true }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Everything a person recommends, newest first; more load as it scrolls.
struct AudienceRecommendationsView: View {
    let id: String
    let name: String
    let avatar: URL?
    let mine: Bool
    @State private var items: [Audience.Recommendation] = []
    @State private var count = 0
    @State private var next: Int? = 0
    @State private var loading = false
    @State private var failed = false
    @State private var gone = false

    #if os(tvOS)
    private let column: CGFloat = 620, gap: CGFloat = 40, gutter: CGFloat = 80
    #else
    private let column: CGFloat = 300, gap: CGFloat = 14, gutter: CGFloat = 20
    #endif

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if count > 0 {
                    Text(L10n.text("Recommendations: %lld", count)).font(.system(size: column * 0.05, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: column), spacing: gap, alignment: .top)], alignment: .leading, spacing: gap) {
                    ForEach(items) { recommendation in
                        ProfileRecommendationCard(recommendation: recommendation, mine: mine, onRemove: { removed in
                            items.removeAll { $0.id == removed }
                            count = max(0, count - 1)
                        })
                    }
                }
                if gone {
                    Text(L10n.text("This person no longer shares what they watch.")).foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity)
                } else if failed {
                    Button(L10n.text("Try Again")) { Task { await loadMore() } }.frame(maxWidth: .infinity)
                } else if next != nil {
                    ProgressView().frame(maxWidth: .infinity).padding(20).id(items.count).onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, gutter).padding(.vertical, 16)
            .frame(maxWidth: 1600).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { AudienceBackdrop(url: avatar) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(L10n.text("Recommends"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
    }

    private func loadMore() async {
        guard !loading, let offset = next else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await Audience.recommendations(id, offset: offset, fresh: mine)
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            count = page.count
            next = page.next
            failed = false
        } catch Audience.ProfileFailure.notShared {
            gone = true; next = nil
        } catch {
            failed = true
        }
    }
}
