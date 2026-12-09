import SwiftUI
import TVCore

/// Someone from a title's audience: their member card (as on their own Settings › Account, without its actions), what
/// they earned points with, and the titles they watched lately. Opened from the Audience page; only people who share
/// what they watch have one (yingxia-accounts GET /v1/people/<id>).
struct AudienceProfileView: View {
    let id: String
    /// What the audience already said about them, drawn until the profile loads.
    let person: Audience.Person
    @State private var profile: Audience.Profile?
    @State private var gone = false
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                card.frame(maxWidth: .infinity)
                if let profile {
                    stats(profile.points)
                    if let list = profile.watched {
                        if !list.items.isEmpty { watched(list) }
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
        .navigationTitle(person.shownName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .refreshable { await load() }
        #endif
        .task { if profile == nil { await load() } }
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
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.posterGap) {
                    ForEach(list.items, id: \.self) { entry in ProfileWatchedTile(entry: entry, width: Metrics.poster) }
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

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: Metrics.heading * 0.75, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 10)
    }

    private func load() async {
        do {
            let loaded = try await Audience.profile(id)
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
        static let tile: CGFloat = 280, poster: CGFloat = 200, posterGap: CGFloat = 40
        #else
        static let gutter: CGFloat = 20, maxWidth: CGFloat = 720, top: CGFloat = 16, gap: CGFloat = 28, heading: CGFloat = 20
        static let tile: CGFloat = 150, poster: CGFloat = 104, posterGap: CGFloat = 14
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
            PosterImage(url: item?.poster)
                .frame(width: width, height: width * 1.5)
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
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard item == nil, let title = entry.title,
              let details = try? await TMDBMatch.details(title.type, id: title.id, season: nil) else { return }
        item = TMDBCatalog.Item(id: details.id, mediaType: details.mediaType, name: details.name, originalName: details.originalName,
                                year: details.year, overview: details.overview, poster: details.poster, backdrop: details.backdrop,
                                rating: details.rating, genreIDs: [], date: details.date)
    }
}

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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: poster, maximum: poster * 1.25), spacing: gap, alignment: .top)],
                          alignment: .leading, spacing: gap + 6) {
                    ForEach(items, id: \.self) { entry in ProfileWatchedTile(entry: entry, width: poster) }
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
