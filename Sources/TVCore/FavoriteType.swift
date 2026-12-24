import Foundation

/// What kind of title a favorite is, for the Favorites page's By Type order (#7636, #6928, #8885). Worked out from the
/// source's own category, or from the title's TMDB match when the source gives none that says.
public enum FavoriteType: String, Codable, CaseIterable, Sendable, Identifiable {
    case series, movie, anime, variety, short, documentary
    public var id: String { rawValue }

    /// From a source's category and tags (`Video.category`, comma-separated). The first tag that names a type decides:
    /// sources list the category first and genres after it, so a film tagged "电影,动画" is a movie.
    public init?(category: String?) {
        guard let category else { return nil }
        for tag in category.split(whereSeparator: { ",，/|、 ".contains($0) }) {
            if let type = Self.type(of: tag.lowercased()) { self = type; return }
        }
        return nil
    }

    /// From a title's TMDB details. TMDB's genre numbers are the same in every language.
    public init(details: TMDBMatch.Details) {
        let genres = Set((details.genreItems ?? []).map(\.id))
        if genres.contains(99) { self = .documentary; return }
        guard details.mediaType == .tv else { self = .movie; return }
        self = genres.contains(16) ? .anime : !genres.isDisjoint(with: [10764, 10767]) ? .variety : .series
    }

    /// Genres and stage works with 剧 in their names, which say nothing about being a series.
    private static let notSeries = ["剧情", "劇情", "喜剧", "喜劇", "悲剧", "悲劇", "歌剧", "歌劇", "音乐剧", "音樂劇",
                                    "舞台剧", "舞台劇", "话剧", "話劇", "剧场", "劇場"]

    private static func type(of tag: String) -> FavoriteType? {
        func has(_ words: String...) -> Bool { words.contains { tag.contains($0) } }
        if has("纪录", "紀錄", "记录片", "documentar") { return .documentary }
        if has("短剧", "短劇", "爽剧", "爽劇") { return .short }
        if has("剧场版", "劇場版") { return .movie }
        if has("动漫", "動漫", "动画", "動畫", "番剧", "番劇", "国漫", "國漫", "日漫", "anime") { return .anime }
        if has("综艺", "綜藝", "真人秀", "脱口秀", "脫口秀", "variety") { return .variety }
        if has("电影", "電影", "影片", "movie") || tag == "film" || tag.hasSuffix("片") { return .movie }
        let rest = notSeries.reduce(tag) { $0.replacingOccurrences(of: $1, with: "") }
        if rest.contains("剧") || rest.contains("劇") || has("series", "tvshow") { return .series }
        return nil
    }
}

/// One type's favorites, for the page's By Type order; `type` is nil for the ones whose type isn't known yet.
public struct FavoriteTypeGroup: Identifiable, Sendable {
    public var type: FavoriteType?
    public var items: [FavoriteItem]
    public var id: String { type?.rawValue ?? "" }

    /// `items` split by type, in the types' own order and the unknown last; each group keeps the items' order.
    public static func make(_ items: [FavoriteItem], types: [String: FavoriteType]) -> [FavoriteTypeGroup] {
        let groups = Dictionary(grouping: items) { $0.watchScope.flatMap { types[$0] } }
        return (FavoriteType.allCases.map(Optional.some) + [nil]).compactMap { type in
            groups[type].map { FavoriteTypeGroup(type: type, items: $0) }
        }
    }
}

extension Favorites {
    /// Keeps the types found for favorite titles, by their `watchScope`. Titles no longer in the list are dropped.
    public func setTypes(_ found: [String: FavoriteType]) {
        var next = types.merging(found) { _, new in new }
        guard next != types else { return }
        let scopes = Set(items.compactMap(\.watchScope))
        next = next.filter { scopes.contains($0.key) }
        guard next != types else { return }
        types = next
        saveTypes()
    }

    /// Types of titles whose subscription moved to a new address (#982).
    func rekeyTypes(_ moved: [String: String]) {
        guard types.keys.contains(where: { moved[$0] != nil }) else { return }
        types = Dictionary(types.map { (moved[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        saveTypes()
    }
}
