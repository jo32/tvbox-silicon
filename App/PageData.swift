#if os(iOS)
import SwiftUI
import TVCore

/// What a page's script of a layout project may know and do: titles, progress and covers as the page itself shows them, and
/// a short list of questions. No addresses, sign-ins or sources' keys: an item is an id that only the app can read, and
/// so is a cover.
@MainActor @Observable final class PageData {
    /// A cover's address in the script, `https://layout.local/cover/<n>`, and what it stands for here.
    final class Covers: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [(url: URL, headers: [String: String])] = [], places: [URL: Int] = [:]
        func name(_ url: URL?, _ headers: [String: String] = [:]) -> JSONValue {
            guard let url else { return .null }
            return lock.withLock {
                let place = places[url] ?? { pictures.append((url, headers)); places[url] = pictures.count - 1; return pictures.count - 1 }()
                return .string("https://layout.local/cover/\(place)")
            }
        }
        func find(_ url: URL) -> (url: URL, headers: [String: String])? {
            guard url.host() == "layout.local", url.pathComponents.count == 3, url.pathComponents[1] == "cover", let place = Int(url.lastPathComponent) else { return nil }
            return lock.withLock { pictures.indices.contains(place) ? pictures[place] : nil }
        }
    }
    struct Refusal: LocalizedError { let errorDescription: String?; init(_ words: String) { errorDescription = words } }

    let page: LayoutProject.Page
    @ObservationIgnored let named = Covers()
    /// Where a 3D page was left, for when it starts again.
    @ObservationIgnored var kept: JSONValue?
    private(set) var value: JSONValue = .object([:])
    @ObservationIgnored private var opens: [String: () -> Void] = [:]
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var push: (Route) -> Void = { _ in }
    @ObservationIgnored private var search: () -> Void = {}

    init(_ page: LayoutProject.Page) { self.page = page }
    func connect(_ store: Store, push: @escaping (Route) -> Void, search: @escaping () -> Void) { self.store = store; self.push = push; self.search = search }
    func open(_ id: String) {
        if id == "search" { search() }
        // A layout can put its own Edit Watch Now entry where it likes (#11354); the editor is Watch Now's, so
        // "edit" does nothing on the other pages.
        else if id == "edit", page == .watchNow { push(Route(page: WatchNowEditor.self) { AnyView(WatchNowEditor()) }) }
        else { opens[id]?() }
    }

    // MARK: Items

    private func item(_ title: TMDBCatalog.Item) -> JSONValue {
        let id = "title/" + title.key
        opens[id] = { [weak self] in self?.push(Route(page: DiscoverDetailView.self) { AnyView(DiscoverDetailView(item: title)) }) }
        return .object(["id": .string(id), "name": .string(title.displayName), "overview": .string(title.displayOverview), "kind": .string(title.mediaType.rawValue),
                        "year": title.year.map { .number(Double($0)) } ?? .null, "rating": title.rating.flatMap { $0 > 0 ? .number($0) : nil } ?? .null,
                        "genres": .string(title.genreNames), "poster": named.name(title.poster), "backdrop": named.name(title.backdrop)])
    }
    private func item(_ entry: PlaybackHistoryEntry) -> JSONValue {
        let id = "history/\(entry.id.hashValue)", context = entry.context
        opens[id] = { [weak self] in
            guard let self, let store = self.store else { return }
            if let client = store.historyClient(entry), !store.resumesInMusicPlayer(entry, client: client), UIDevice.current.userInterfaceIdiom == .phone {
                self.push(Route(page: VideoDetailView.self) { AnyView(VideoDetailView(video: entry.listVideo, client: client, resume: entry)) })
            } else { store.resume(entry) }
        }
        return .object(["id": .string(id), "name": .string(context.displayVideoName), "episode": .string(context.episodeName), "progress": .number(entry.progress),
                        "position": .number(entry.position), "duration": .number(entry.duration), "source": .string(context.sourceName),
                        "poster": named.name(context.poster, context.posterHeaders ?? [:])])
    }
    private func item(_ favorite: FavoriteItem) -> JSONValue? {
        guard case .video(let video) = favorite, let store, let listing = video.listingVideo(), let client = store.catalogClient(for: video) else { return nil }
        let id = "favorite/\(video.videoName.hashValue)/\(video.sourceName.hashValue)"
        opens[id] = { [weak self] in self?.push(Route(page: VideoDetailView.self) { AnyView(VideoDetailView(video: listing, client: client)) }) }
        return .object(["id": .string(id), "name": .string(video.videoName), "source": .string(video.sourceName), "poster": named.name(video.poster, video.posterHeaders ?? [:])])
    }
    private func list(_ id: String, _ title: String, _ items: [JSONValue]) -> JSONValue { .object(["id": .string(id), "title": .string(title), "items": .array(items)]) }

    // MARK: The page's own data

    /// What a title's or a video's page is about.
    struct Title: Equatable {
        var name = "", overview = "", kind = "", genres = "", source = "", year: Int?, rating: Double?, minutes: Double?, poster: URL?, backdrop: URL?, headers: [String: String] = [:]
    }
    func show(_ title: Title) {
        set(["title": .object(["name": .string(title.name), "overview": .string(title.overview), "kind": .string(title.kind), "genres": .string(title.genres), "source": .string(title.source),
                               "year": title.year.map { .number(Double($0)) } ?? .null, "rating": title.rating.map(JSONValue.number) ?? .null, "minutes": title.minutes.map(JSONValue.number) ?? .null,
                               "poster": named.name(title.poster, title.headers), "backdrop": named.name(title.backdrop)])])
    }

    /// Explore: its lists, those that have loaded, the featured titles first.
    func explore(_ lists: [(id: String, title: String, items: [TMDBCatalog.Item])]) {
        set(["lists": .array(lists.filter { !$0.items.isEmpty }.map { one in list(one.id, one.title, one.items.prefix(20).map(item)) })])
    }
    /// Watch Now: what is being watched, and favorites.
    func watchNow() {
        guard let store else { return }
        let watching = store.continueWatching.prefix(20).map(item), favorites = store.homeFavorites.prefix(30).compactMap(item)
        set(["lists": .array([list("continue", L10n.text("Continue Watching"), Array(watching)), list("favorites", store.homeFavoritesTitle, Array(favorites))])])
    }
    /// Made-up titles, for a trial.
    func sample() {
        let titles = (1...8).map { JSONValue.object(["id": .string("sample/\($0)"), "name": .string("Title \($0)"), "overview": .string("What it is about."), "kind": .string("movie"), "year": .number(2026), "rating": .number(7.5),
                                                       "genres": .string("Drama"), "episode": .string("Episode \($0)"), "source": .string("A Source"), "progress": .number(0.4), "position": .number(600), "duration": .number(1500), "poster": .null, "backdrop": .null]) }
        set(["lists": .array((page == .explore ? ["featured", "trending"] : ["continue", "favorites"]).map { list($0, "A List", titles) })])
    }
    private func set(_ fields: [String: JSONValue]) {
        let next = JSONValue.object(fields.merging(["page": .string(page.rawValue), "language": .string(TMDBMatch.language)]) { $1 })
        if next != value { value = next }
    }

    // MARK: Questions

    func answer(_ name: String, _ options: [String: JSONValue]) async throws -> JSONValue {
        let page = min(50, max(1, options["page"]?.int ?? 1))
        switch name {
        case "explore.list":
            let asked = options["list"]?.string ?? ""
            guard let feed = TMDBCatalog.Feed(rawValue: asked) else { throw Refusal("There is no list “\(asked)”. The lists are: \(TMDBCatalog.Feed.allCases.map(\.rawValue).joined(separator: ", ")).") }
            let found = try await TMDBCatalog.page(feed, page: page)
            return .object(["items": .array(found.items.map(item)), "page": .number(Double(found.page)), "pages": .number(Double(found.totalPages))])
        case "explore.search":
            let words = String((options["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
            guard !words.isEmpty else { throw Refusal("explore.search needs a query.") }
            let found = try await TMDBCatalog.search(query: words, kind: options["kind"]?.string == "tv" ? .tv : .movie, page: page)
            return .object(["items": .array(found.items.map(item)), "page": .number(Double(page))])
        case "watch.history":
            return .object(["items": .array((store?.visibleHistory ?? []).prefix(min(200, max(1, options["limit"]?.int ?? 50))).map(item))])
        case "watch.favorites":
            return .object(["items": .array((store?.homeFavorites ?? []).prefix(min(200, max(1, options["limit"]?.int ?? 50))).compactMap(item))])
        default: throw Refusal("There is no question “\(name)”. The questions are: explore.list, explore.search, watch.history, watch.favorites.")
        }
    }
}
#endif
