import SwiftUI
import TVCore

/// A row of Watch Now: one of its own sections, a source the viewer added showing that source's home (#3808), or a
/// custom row the viewer named — one source's category, or it searched for a word (#4900).
enum WatchNowRow: Identifiable {
    case section(HomeSection)
    case source(Site)
    case custom(Site, WatchNowLayout.CustomRow)
    var id: String {
        switch self {
        case .section(let section): section.rawValue
        case .source(let site): "source." + site.key
        case .custom(_, let custom): WatchNowLayout.customRow(custom)
        }
    }
}

extension Store {
    /// Watch Now's rows in the viewer's order: the sections switched on in `shown`, and the rows added whose source is
    /// still in the subscription (a source gone from it leaves no row, and comes back with it).
    func watchNowRows(_ config: Subscription, shown: Set<HomeSection>) -> [WatchNowRow] {
        let sites = watchNowSites(config)
        return watchNowLayout.rows(sections: HomeSection.rowIDs).compactMap { id in
            if let section = HomeSection(rawValue: id) { return shown.contains(section) ? .section(section) : nil }
            if let custom = WatchNowLayout.parseCustom(id) {
                return sites[custom.sourceRow].map { .custom($0, custom) }
            }
            return sites[id].map { .source($0) }
        }
    }

    /// The subscription's sources by their Watch Now row ID.
    func watchNowSites(_ config: Subscription) -> [String: Site] {
        Dictionary(orderedSites(config).map { (WatchNowLayout.row($0, origin: config.origin), $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Each added source's home, kept for the app's life as category rows are (`WatchNowRows`): older than ten minutes, it
/// loads again when its row comes on screen, showing the old covers until then.
@MainActor @Observable final class WatchNowHomes {
    static let shared = WatchNowHomes()
    struct Home { var items: [Recommendation]; var categories: [TVCore.Category]; var failed: Bool; var date: Date }
    private(set) var homes: [String: Home] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    static func key(_ client: CatalogClient) -> String { "\(client.origin)|\(client.site.key)" }

    func load(_ client: CatalogClient) {
        let key = Self.key(client)
        // A failed load asks again the next time the row shows, not after ten minutes: the script runtime stopped while the
        // app was away failed every source row at once, and they said "nothing to show" though the sources worked (#4609).
        if let home = homes[key], !home.failed, Date().timeIntervalSince(home.date) < 600 { return }
        guard loading.insert(key).inserted else { return }
        Task {
            defer { loading.remove(key) }
            do {
                let page = try await PluginQueue.retrying { try await client.recommendationPage() }
                homes[key] = Home(items: page.items, categories: page.categories, failed: false, date: Date())
            } catch {
                Diagnostics.shared.failure("catalog", "watch now home \(client.reportContext)", error)
                // Keep covers already shown.
                if homes[key]?.items.isEmpty ?? true { homes[key] = Home(items: [], categories: [], failed: true, date: Date()) } else { homes[key]?.date = Date() }
            }
            if homes.count > 30, let oldest = homes.min(by: { $0.value.date < $1.value.date })?.key { homes[oldest] = nil }
        }
    }

    /// The source's page, opening on the picks already shown, as the Recommendations row's source does.
    static func page(_ site: Site, config: Subscription, home: Home?) -> Route {
        var preview: (videos: [Video], categories: [TVCore.Category], hasRecommendations: Bool)?
        if let home, !home.failed {
            let videos = home.items.compactMap { item -> Video? in if case .detail(let video) = item.destination { video } else { nil } }
            if !videos.isEmpty, videos.count == home.items.count { preview = (videos, home.categories, true) }
        }
        return Route { AnyView(SiteView(site: site, origin: config.origin, jarURL: config.spiderURL, preview: preview)) }
    }
}

/// What an added source's row says when its home gave nothing to show.
private var emptyHomeMessage: String { L10n.text("This source has nothing to show here right now. Open it to browse.") }

#if os(tvOS)
/// An added source on Apple TV's Watch Now: its picks as a row under its name; See All opens the source. A source whose
/// home only names categories shows its first one.
struct WatchNowTVSourceRail: View {
    @Environment(Store.self) private var store
    let site: Site
    let config: Subscription

    var body: some View {
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
        let home = WatchNowHomes.shared.homes[WatchNowHomes.key(client)]
        let page = WatchNowHomes.page(site, config: config, home: home)
        Group {
            if let home, home.items.isEmpty, let first = home.categories.first {
                WatchNowTVCategoryRail(title: site.name, category: first.id, client: client, seeAll: page)
            } else if let home, home.items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowTVHeading(title: site.name)
                    Text(emptyHomeMessage).font(.system(size: 24)).foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, DiscoverLayout.gutter)
                }
            } else {
                WatchNowTVRail(title: site.name, seeAll: home == nil ? nil : WatchNowTVSeeAll(height: WatchNowTVCover.height, route: page)) {
                    if let home {
                        ForEach(home.items.prefix(20)) { item in
                            let cover = WatchNowTVCover(title: item.name, detail: item.remarks, poster: item.poster?.url, headers: item.poster?.headers ?? [:],
                                                        landscape: site.landscapeCovers)
                            switch item.destination {
                            case .search(let keyword):
                                Button { store.searchVideos(keyword) } label: { cover }.cardButton()
                            case .detail(let video):
                                RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.cardButton()
                            }
                        }
                    } else {
                        ForEach(0..<6, id: \.self) { _ in
                            SkeletonBlock(cornerRadius: 12).frame(width: WatchNowTVCover.width, height: WatchNowTVCover.height)
                                .frame(height: WatchNowTVCover.height + DiscoverLayout.captionHeight, alignment: .top)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("home.source." + site.key)
        .task(id: WatchNowHomes.key(client)) { WatchNowHomes.shared.load(client) }
    }
}
#else
/// An added source on Watch Now on iPhone and the Mac: its picks as a row under its name, which opens the source.
struct WatchNowPhoneSourceRail: View {
    @Environment(Store.self) private var store
    let site: Site
    let config: Subscription

    var body: some View {
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
        let home = WatchNowHomes.shared.homes[WatchNowHomes.key(client)]
        let page = WatchNowHomes.page(site, config: config, home: home)
        Group {
            if let home, home.items.isEmpty, let first = home.categories.first {
                WatchNowPhoneCategoryRail(title: site.name, category: first.id, client: client, seeAll: page)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowPhoneHeading(title: site.name, route: page)
                    if let home, !home.items.isEmpty {
                        WatchNowPhoneRow {
                            ForEach(home.items.prefix(20)) { item in
                                WatchNowRecommendationLink(item: item, client: client) {
                                    WatchNowPhoneCover(title: item.name, detail: item.remarks, poster: item.poster?.url, headers: item.poster?.headers ?? [:],
                                                       landscape: site.landscapeCovers)
                                }
                                .tmdbCardButton()
                            }
                        }
                    } else if home != nil {
                        Text(emptyHomeMessage).font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, DiscoverLayout.gutter)
                    } else {
                        WatchNowPhoneSkeletonRow()
                    }
                }
            }
        }
        .accessibilityIdentifier("home.source." + site.key)
        .task(id: WatchNowHomes.key(client)) { WatchNowHomes.shared.load(client) }
    }
}
#endif

/// An added source in Watch Now's grid (a full-width iPad): its name, which opens it, over a row of its picks.
struct WatchNowClassicSourceRow: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    let site: Site
    let config: Subscription

    var body: some View {
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
        let home = WatchNowHomes.shared.homes[WatchNowHomes.key(client)]
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: site.name) { openRoute?(WatchNowHomes.page(site, config: config, home: home)) }
            if let home, !home.items.isEmpty {
                ChipRow {
                    HStack(alignment: .top, spacing: Layout.cardSpacing) {
                        ForEach(home.items.prefix(20)) { item in
                            WatchNowRecommendationLink(item: item, client: client) { PosterCard(recommendation: item) }
                                .cardButton()
                                .frame(width: Layout.posterMin)
                        }
                    }
                    .padding(.vertical, 6)
                }
            } else if home != nil {
                Text(emptyHomeMessage).foregroundStyle(.secondary)
            } else {
                HStack(spacing: Layout.cardSpacing) {
                    ForEach(0..<5, id: \.self) { _ in
                        SkeletonBlock(cornerRadius: 12).frame(width: Layout.posterMin, height: Layout.posterMin * 1.5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).clipped()
                .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("home.source." + site.key)
        .task(id: WatchNowHomes.key(client)) { WatchNowHomes.shared.load(client) }
    }
}

/// Where a custom row's heading goes: the source opened on its category, or searching for its word.
private func customPage(_ site: Site, _ custom: WatchNowLayout.CustomRow, _ config: Subscription) -> Route {
    Route {
        AnyView(SiteView(site: site, origin: config.origin, jarURL: config.spiderURL,
                         initialQuery: custom.kind == .search ? custom.value : "",
                         category: custom.kind == .category ? TVCore.Category(id: custom.value, name: custom.title) : nil))
    }
}

#if os(tvOS)
/// A custom row on Apple TV's Watch Now (#4900): the category rail, searching instead when the row says so.
struct WatchNowTVCustomRail: View {
    let site: Site
    let custom: WatchNowLayout.CustomRow
    let config: Subscription
    var body: some View {
        WatchNowTVCategoryRail(title: custom.title, category: custom.kind == .category ? custom.value : "",
                               query: custom.kind == .search ? custom.value : "",
                               client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL),
                               seeAll: customPage(site, custom, config))
            .accessibilityIdentifier("home.custom." + site.key)
    }
}
#else
/// A custom row on Watch Now on iPhone and the Mac (#4900): the category rail, searching instead when the row says so.
struct WatchNowPhoneCustomRail: View {
    let site: Site
    let custom: WatchNowLayout.CustomRow
    let config: Subscription
    var body: some View {
        WatchNowPhoneCategoryRail(title: custom.title, category: custom.kind == .category ? custom.value : "",
                                  query: custom.kind == .search ? custom.value : "",
                                  client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL),
                                  seeAll: customPage(site, custom, config))
            .accessibilityIdentifier("home.custom." + site.key)
    }
}
#endif

/// A custom row in Watch Now's grid (a full-width iPad): its title, which opens the source on it, over its covers.
struct WatchNowClassicCustomRow: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    let site: Site
    let custom: WatchNowLayout.CustomRow
    let config: Subscription

    var body: some View {
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
        let category = custom.kind == .category ? custom.value : ""
        let query = custom.kind == .search ? custom.value : ""
        let key = WatchNowRows.key(category: category, query: query, client: client)
        let row = WatchNowRows.shared.rows[key]
        Group {
            if let row, row.videos.isEmpty {
                Color.clear.frame(height: 0)
            } else {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    SectionHeader(title: custom.title) { openRoute?(customPage(site, custom, config)) }
                    if let row {
                        ChipRow {
                            HStack(alignment: .top, spacing: Layout.cardSpacing) {
                                ForEach(row.videos.prefix(20)) { video in
                                    let card = PosterCard(name: video.displayName, poster: video.poster,
                                                          headers: video.posterHeaders, remarks: video.displayRemarks)
                                    if (site.raw["indexs"]?.int ?? 0) == 1 && video.namesTitle {
                                        Button { store.searchVideos(video.name) } label: { card }
                                            .cardButton().frame(width: Layout.posterMin)
                                    } else {
                                        RouteLink { CatalogDestination(video: video, client: client) } label: { card }
                                            .cardButton().frame(width: Layout.posterMin)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    } else {
                        HStack(spacing: Layout.cardSpacing) {
                            ForEach(0..<5, id: \.self) { _ in
                                SkeletonBlock(cornerRadius: 12).frame(width: Layout.posterMin, height: Layout.posterMin * 1.5)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).clipped()
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityIdentifier("home.custom." + site.key)
        .task(id: key) { WatchNowRows.shared.load(category: category, query: query, client: client) }
    }
}

/// A pick from a source's home: its page, or for a list-only source a search for it across sources.
private struct WatchNowRecommendationLink<Label: View>: View {
    @Environment(Store.self) private var store
    let item: Recommendation
    let client: CatalogClient
    @ViewBuilder let label: () -> Label
    var body: some View {
        switch item.destination {
        case .search(let keyword):
            Button { store.searchVideos(keyword) } label: { label() }
        case .detail(let video):
            RouteLink { CatalogDestination(video: video, client: client) } label: { label() }
        }
    }
}

/// A source's long-press menu: put its home on Watch Now as a row, or take it off (#3808).
struct WatchNowRowButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    var body: some View {
        let shown = store.watchNowLayout.contains(site, origin: origin)
        Button { store.watchNowLayout.toggle(site, origin: origin, sections: HomeSection.rowIDs) } label: {
            Label(L10n.text(shown ? "Remove from Watch Now" : "Show on Watch Now"),
                  systemImage: shown ? "rectangle.stack.badge.minus" : "rectangle.stack.badge.plus")
        }
        .accessibilityIdentifier("source.watchNow." + site.key)
    }
}

/// The foot of Watch Now: opens the page's editor, as Edit Layout does on Discover.
struct WatchNowEditButton: View {
    var body: some View {
        RouteLink { WatchNowEditor() } label: {
            Label(L10n.text("Edit Watch Now"), systemImage: "slider.horizontal.3")
                #if !os(tvOS)
                .font(.subheadline).padding(18).glassSurface(.regular, in: Capsule())
                #endif
        }
        #if os(tvOS)
        .controlButton()
        #else
        .buttonStyle(.plain)
        #endif
        .frame(maxWidth: .infinity).padding(.top, 10)
        .accessibilityIdentifier("home.edit")
    }
}
