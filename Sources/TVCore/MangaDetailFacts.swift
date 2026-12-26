import Foundation

/// What a comic's page says about it, sorted out of the tag groups its source sends: who made it (for the line under the
/// title), how far it has come (a status word, in the viewer's language), the genre-like tags (one chip set with no
/// label) and whatever else the source names (kept under its own name). A source names its groups in its own words
/// ("Authors", "作者", the app's own "Author" for a Tachiyomi extension), so they are told apart by common names in the
/// app's languages; a group nobody recognises stays as it came.
public struct MangaDetailFacts: Sendable {
    public struct Tag: Hashable, Sendable {
        /// The group the source put it in: what a tap on it hands back to the source (`comic.onClickTag`).
        public var namespace: String
        public var value: String
    }

    /// Authors, then artists who are not also authors.
    public var creators: [Tag] = []
    public var status: Tag?
    public var genres: [Tag] = []
    /// The rest, labelled with the source's own group names.
    public var groups: [(name: String, values: [String])] = []
    /// Numbers a source tells about a comic (followers, popularity, ratings, score), under its own names, in that order.
    public var stats: [(name: String, value: String)] = []

    public init(tags: [(name: String, values: [String])]) {
        var artists: [Tag] = []
        var ranked: [(rank: Int, name: String, value: String)] = []
        for group in tags {
            let values = group.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !values.isEmpty else { continue }
            switch MangaTagKind(group.name) {
            case .author: creators += values.map { Tag(namespace: group.name, value: $0) }
            case .artist: artists += values.map { Tag(namespace: group.name, value: $0) }
            case .status: if status == nil { status = Tag(namespace: group.name, value: values[0]) }
            case .genre: genres += values.map { Tag(namespace: group.name, value: $0) }
            case .other:
                // Only a number is a statistic; words under such a name stay a group.
                if let rank = Self.statRank(group.name), values.count == 1, values[0].count <= 14, values[0].contains(where: \.isNumber) {
                    ranked.append((rank, group.name, values[0]))
                } else { groups.append((name: group.name, values: values)) }
            }
        }
        for artist in artists where !creators.contains(where: { $0.value == artist.value }) { creators.append(artist) }
        var seen = Set<String>()
        genres = genres.filter { seen.insert($0.value.lowercased()).inserted }
        stats = ranked.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map { ($0.element.name, $0.element.value) }
    }

    private static func statRank(_ name: String) -> Int? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return statNames.firstIndex { $0.contains(key) }
    }
    private static let statNames: [Set<String>] = [
        ["followers", "follows", "favorites", "favourites", "bookmarks", "subscribers", "likes", "收藏", "收藏数", "追漫", "关注", "订阅", "點贊", "点赞", "フォロワー", "お気に入り", "즐겨찾기"],
        ["popularity", "views", "view", "reads", "hot", "人气", "人氣", "热度", "熱度", "浏览", "瀏覽", "观看", "觀看", "阅读", "点击", "閲覧数", "人気", "조회수", "인기"],
        ["ratings", "votes", "rating count", "评分人数", "評分人數", "评价人数", "評価数", "평가 수"],
        ["score", "rating", "stars", "评分", "評分", "得分", "評価", "평점"],
    ]
}

/// What a source's tag group holds, by its name.
public enum MangaTagKind: Sendable {
    case author, artist, status, genre, other

    public init(_ name: String) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func any(_ names: Set<String>, _ own: String) -> Bool { names.contains(key) || key == L10n.text(own).lowercased() }
        if any(Self.authors, "Author") { self = .author }
        else if any(Self.artists, "Artist") { self = .artist }
        else if any(Self.statuses, "Status") { self = .status }
        else if any(Self.genres, "Genre") { self = .genre }
        else { self = .other }
    }

    private static let authors: Set<String> = ["author", "authors", "writer", "writers", "story", "作者", "作家", "原作", "著者", "作者名", "작가", "저자", "글"]
    private static let artists: Set<String> = ["artist", "artists", "illustrator", "art", "画师", "畫師", "作画", "作畫", "漫画", "絵", "作画者", "그림", "일러스트"]
    private static let statuses: Set<String> = ["status", "state", "状态", "狀態", "连载状态", "連載狀態", "状態", "連載状況", "상태", "연재 상태"]
    private static let genres: Set<String> = ["tag", "tags", "genre", "genres", "category", "categories", "theme", "themes",
                                             "标签", "標籤", "类型", "類型", "分类", "分類", "题材", "題材", "类别", "類別",
                                             "ジャンル", "タグ", "カテゴリ", "장르", "태그", "분류"]
}

/// A comic's status as the viewer reads it: the words sources use for the common states, in the app's language, and
/// anything else as the source wrote it.
public enum MangaStatus: Sendable {
    case ongoing, completed, hiatus, discontinued, licensed, upcoming, unknown

    public init(_ raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ongoing", "publishing", "releasing", "serializing", "连载", "连载中", "連載", "連載中", "연재", "연재 중", "연재중": self = .ongoing
        case "completed", "complete", "finished", "publishing finished", "ended", "end", "已完结", "完结", "已完結", "完結", "完结了", "완결": self = .completed
        case "hiatus", "on hiatus", "paused", "休刊", "休刊中", "休載", "休載中", "暂停", "휴재": self = .hiatus
        case "cancelled", "canceled", "dropped", "discontinued", "abandoned", "停更", "已停更", "連載中止", "打ち切り", "연재 중단": self = .discontinued
        case "licensed": self = .licensed
        case "upcoming", "not yet released", "not yet published": self = .upcoming
        default: self = .unknown
        }
    }

    /// The status in the app's language, or `raw` (trimmed) when it is not one of the common states.
    public static func text(_ raw: String) -> String {
        switch MangaStatus(raw) {
        case .ongoing: L10n.text("Ongoing")
        case .completed: L10n.text("Completed")
        case .hiatus: L10n.text("On Hiatus")
        case .discontinued: L10n.text("Discontinued")
        case .licensed: L10n.text("Licensed")
        case .upcoming: L10n.text("Upcoming")
        case .unknown: raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

extension MangaDetails {
    /// The details' tag groups, sorted out for the page.
    public var facts: MangaDetailFacts { MangaDetailFacts(tags: tags) }

    /// An update time as the page shows it: a date, never the bookkeeping some sources pack around it. A source may hand
    /// over a marker such as "2026-12-17|<chapter id>|en" (to notice new chapters), a full ISO 8601 time or an epoch
    /// number; the page shows the day (`yyyy-MM-dd`). Words a source wrote itself ("昨天") pass through.
    public static func displayDate(_ raw: String) -> String {
        let pieces = raw.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let first = pieces.first else { return "" }
        for piece in pieces { if let day = day(piece) { return day } }
        return first
    }

    /// `piece` as a day, when it is an ISO 8601 date or time or an epoch number of seconds or milliseconds.
    private static func day(_ piece: String) -> String? {
        if piece.count >= 10, piece.prefix(10).range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
           piece.count == 10 || ["T", " "].contains(piece.dropFirst(10).prefix(1)) {
            return String(piece.prefix(10))
        }
        if piece.allSatisfy(\.isASCII), piece.allSatisfy(\.isNumber), piece.count == 10 || piece.count == 13, let number = Double(piece) {
            return dayText(Date(timeIntervalSince1970: piece.count == 13 ? number / 1000 : number))
        }
        return nil
    }

    /// A date as `yyyy-MM-dd` in the viewer's time zone.
    public static func dayText(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
