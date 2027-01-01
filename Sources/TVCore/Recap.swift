import Foundation

// MARK: Recaps
// A recap is a web page of what someone watched, played and read (the website's /y/<id>): one of a year, or a personal
// one they put together themselves. It is made here from the year's log (YearLog.swift), which stays on the device; the
// server (yingxia-accounts src/recap.ts) gets only what the person chose to show, when they share it, and says how the
// page looks. Nothing in it names a source, and a film or show is only in it once it is known on TMDB.

public enum Recap {
    public enum Kind: String, Codable, Hashable, Sendable { case year, profile }

    /// A shared recap, as the server knows it.
    public struct Page: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var kind: Kind
        /// 0 for a personal one.
        public var year: Int
        /// Unix seconds; it changes each time the recap does.
        public var updated: Int
        /// 1 once someone opened a year's page, which earned the person its points; nil from a server from before that.
        public var opened: Int?
        /// Whether sharing it still earns points.
        public var earns: Bool { kind == .year && opened == 0 }
        public var url: URL { Audience.website.appending(path: "y/\(id)") }
        /// Past the copies of the page before its last change.
        public var freshURL: URL { url.appending(queryItems: [URLQueryItem(name: "v", value: String(updated))]) }
        public init(id: String, kind: Kind, year: Int, updated: Int) { self.id = id; self.kind = kind; self.year = year; self.updated = updated }
    }

    // MARK: What there is to show

    public struct Title: Hashable, Sendable, Identifiable {
        /// `movie:<TMDB id>` or `tv:<TMDB show id>`.
        public var work: String
        public var name: String
        public var poster: URL?
        public var backdrop: URL?
        public var episodes = 0
        public var first: Date?
        public var last: Date?
        /// Less than half of it was watched, as far as the account knows: there to pick, never picked by itself.
        public var partly = false
        /// What the person wrote about it, when it is one they recommend.
        public var note: String?
        public var id: String { work }
        public init(work: String, name: String, poster: URL? = nil, backdrop: URL? = nil, note: String? = nil) {
            self.work = work; self.name = name; self.poster = poster; self.backdrop = backdrop; self.note = note
        }
    }
    public struct Song: Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var artists: String
        public var artwork: URL?
        public var plays: Int
    }
    public struct Book: Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var author: String?
        public var isNovel: Bool
        public var cover: URL?
        public var chapters: Int
    }

    /// Everything a recap can show, each list with the most of it first.
    public struct Material: Equatable, Sendable {
        public var year: Int
        public var titles: [Title] = []
        public var recommended: [Title] = []
        public var songs: [Song] = []
        public var books: [Book] = []
        public var movies = 0, shows = 0, episodes = 0, novels = 0, comics = 0
        /// Films and shows in each month of `year`, January first.
        public var months = Array(repeating: 0, count: 12)
        public init(year: Int) { self.year = year }
        /// The titles, newest first.
        public var recent: [Title] { titles.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) } }
        public var isEmpty: Bool { titles.isEmpty && recommended.isEmpty && songs.isEmpty && books.isEmpty }
    }

    /// The TMDB work a logged film or show is.
    public typealias Resolver = @Sendable (YearLog.Item) async -> Title?

    /// What the logs of `years` hold; the newest is the one shown month by month.
    public static func material(_ years: [YearLog], resolve: @escaping Resolver) async -> Material {
        let summary = YearLog.merged(years).summary
        var material = Material(year: years.map(\.year).max() ?? Calendar.current.component(.year, from: Date()))
        material.months = years.max { $0.year < $1.year }?.summary.months ?? material.months
        // A few at a time: each may ask the server.
        var found: [Int: Title] = [:]
        await withTaskGroup(of: (Int, Title?).self) { group in
            var waiting = summary.videos.enumerated().makeIterator()
            func next() { if let (index, item) = waiting.next() { group.addTask { (index, await resolve(item)) } } }
            for _ in 0..<6 { next() }
            for await (index, title) in group { found[index] = title; next() }
        }
        var places: [String: Int] = [:]
        for (index, item) in summary.videos.enumerated() {
            guard var title = found[index] else {
                if item.episodes > 0 { material.shows += 1 } else { material.movies += 1 }
                continue
            }
            title.episodes = title.work.hasPrefix("tv:") ? item.episodes : 0
            title.first = item.first; title.last = item.last
            // One work under two names, or a show's seasons, is one title.
            if let place = places[title.work] {
                material.titles[place].episodes += title.episodes
                material.titles[place].first = min(material.titles[place].first ?? item.first, item.first)
                material.titles[place].last = max(material.titles[place].last ?? item.last, item.last)
            } else {
                places[title.work] = material.titles.count
                material.titles.append(title)
                if title.work.hasPrefix("tv:") { material.shows += 1 } else { material.movies += 1 }
            }
        }
        material.titles.sort { ($0.episodes, $0.last ?? .distantPast) > ($1.episodes, $1.last ?? .distantPast) }
        material.episodes = summary.episodes
        material.songs = summary.songs.map { Song(id: "s|\($0.title)|\($0.detail ?? "")", title: $0.title, artists: $0.detail ?? "", artwork: $0.artwork, plays: $0.count) }
        material.books = (summary.novels + summary.comics).sorted { ($0.count, $0.last) > ($1.count, $1.last) }.map {
            Book(id: "\($0.kind.rawValue)|\($0.title)|\($0.detail ?? "")", title: $0.title, author: $0.detail, isNovel: $0.kind == .novel, cover: $0.artwork, chapters: $0.count)
        }
        material.novels = summary.novels.count; material.comics = summary.comics.count
        return material
    }

    /// Adds what the person's account knows they watched in `years` (nil: ever) and the device's log doesn't: titles from
    /// their other devices, from before the log, or that the log couldn't match on TMDB.
    public static func add(_ watched: [Audience.Profile.Watched], years: ClosedRange<Int>?, to material: inout Material, calendar: Calendar = .current,
                           limit: Int = 60, resolve: @escaping @Sendable (Audience.Profile.Watched) async -> Title?) async {
        let known = Set(material.titles.map(\.work))
        var seen = known
        let new = watched.filter { item in
            years?.contains(calendar.component(.year, from: Date(timeIntervalSince1970: item.last))) != false && seen.insert(item.work).inserted
        }.prefix(limit)
        guard !new.isEmpty else { return }
        var found: [Int: Title] = [:]
        await withTaskGroup(of: (Int, Title?).self) { group in
            var waiting = new.enumerated().makeIterator()
            func next() { if let (index, item) = waiting.next() { group.addTask { (index, await resolve(item)) } } }
            for _ in 0..<6 { next() }
            for await (index, title) in group { found[index] = title; next() }
        }
        for (index, item) in new.enumerated() {
            guard var title = found[index] else { continue }
            let last = Date(timeIntervalSince1970: item.last)
            title.first = last; title.last = last
            // Past a show's first episode, more than that was watched. How many episodes, the account doesn't know: none is said.
            title.partly = (item.progress ?? 0) < 50 && (item.episode ?? 1) <= 1
            material.titles.append(title)
            if !title.partly, calendar.component(.year, from: last) == material.year { material.months[calendar.component(.month, from: last) - 1] += 1 }
        }
        material.titles.sort { ($0.partly ? 0 : 1, $0.episodes, $0.last ?? .distantPast) > ($1.partly ? 0 : 1, $1.episodes, $1.last ?? .distantPast) }
        // The log also counts titles it couldn't match, which may be among these: never both.
        let whole = material.titles.filter { !$0.partly }
        material.shows = max(material.shows, whole.count { $0.work.hasPrefix("tv:") })
        material.movies = max(material.movies, whole.count { !$0.work.hasPrefix("tv:") })
    }

    // MARK: What the person chose

    public enum Section: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
        case numbers, top, wall, months, songs, books
        public var id: String { rawValue }
        /// The most the page shows of it; nil: nothing to pick.
        public var limit: Int? {
            switch self { case .top: 5; case .wall: 24; case .songs: 12; case .books: 10; case .numbers, .months: nil }
        }
    }

    /// How the person set their recap up; kept on the device between visits.
    public struct Draft: Codable, Equatable, Sendable {
        /// The big words it opens with, in place of the person's name.
        public var title = ""
        /// The words it closes with.
        public var message = ""
        /// Opens with what they recommend, with their notes, rather than what they watched most.
        public var opensWithRecommended = false
        public var hidden: Set<Section> = []
        /// The IDs picked for a section, in order; none: the app picks.
        public var picks: [String: [String]] = [:]
        public init() {}

        public static let titleLimit = 24, messageLimit = 60
        public subscript(picked section: Section) -> [String]? {
            get { picks[section.rawValue] }
            set { picks[section.rawValue] = newValue }
        }
    }

    // MARK: The recap itself

    /// What goes to the server: only this.
    public struct Body: Encodable, Equatable, Sendable {
        struct Work: Encodable, Equatable { var work: String; var episodes: Int?; var at: Int?; var note: String? }
        struct SongLine: Encodable, Equatable { var title: String; var artists: [String]; var artwork: URL?; var plays: Int }
        struct BookLine: Encodable, Equatable { var title: String; var author: String?; var kind: String; var cover: URL?; var chapters: Int? }
        let kind: Kind
        let year: Int?
        let until: Int
        let title: String?
        let message: String?
        public let totals: [String: Int]
        let months: [Int]?
        let monthsYear: Int?
        let topKind: String?
        let top: [Work]
        let watched: [String]
        let songs: [SongLine]
        let books: [BookLine]
        let first: Work?
        let last: Work?

        /// The server refuses a page with nothing on it.
        public var isEmpty: Bool { top.isEmpty && watched.isEmpty && songs.isEmpty && books.isEmpty }
    }

    /// What a section shows: the person's picks, else the app's.
    public static func titles(_ section: Section, of material: Material, draft: Draft) -> [Title] {
        let all = section == .wall ? material.recent.filter { $0.poster != nil } : draft.opensWithRecommended && !material.recommended.isEmpty ? material.recommended : material.titles
        return picked(all, section, draft) { !$0.partly }
    }
    public static func songs(of material: Material, draft: Draft) -> [Song] { picked(material.songs, .songs, draft) }
    public static func books(of material: Material, draft: Draft) -> [Book] { picked(material.books, .books, draft) }
    private static func picked<Item: Identifiable>(_ all: [Item], _ section: Section, _ draft: Draft,
                                                   offers: (Item) -> Bool = { _ in true }) -> [Item] where Item.ID == String {
        guard let ids = draft[picked: section] else { return Array(all.filter(offers).prefix(section.limit ?? 0)) }
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    public static func body(_ kind: Kind, _ material: Material, draft: Draft, now: Date = Date()) -> Body {
        let shows = { (section: Section) in !draft.hidden.contains(section) }
        let recommends = draft.opensWithRecommended && !material.recommended.isEmpty
        func trimmed(_ text: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || kind == .year ? nil : text
        }
        func work(_ title: Title, at: Date? = nil) -> Body.Work {
            Body.Work(work: title.work, episodes: title.episodes > 0 ? title.episodes : nil, at: at.map { Int($0.timeIntervalSince1970) }, note: title.note.map { String($0.prefix(140)) })
        }
        let top = shows(.top) ? titles(.top, of: material, draft: draft).map { work($0) } : []
        let wall = shows(.wall) ? titles(.wall, of: material, draft: draft).map(\.work) : []
        let songs = shows(.songs) ? songs(of: material, draft: draft) : [], books = shows(.books) ? books(of: material, draft: draft) : []
        // A number tells of what its section shows: with that off, it is left out too.
        var totals: [String: Int] = [:]
        if shows(.numbers) {
            if shows(.top) || shows(.wall) { totals = ["movies": material.movies, "shows": material.shows, "episodes": material.episodes] }
            if shows(.songs) { totals["songs"] = material.songs.count }
            if shows(.books) { totals["novels"] = material.novels; totals["comics"] = material.comics }
        }
        let months = shows(.months) && material.months.count(where: { $0 > 0 }) > 1 ? material.months : nil
        let bounds = kind == .year && shows(.months) ? material.titles.filter { $0.first != nil && !$0.partly } : []
        let first = bounds.min { $0.first! < $1.first! }, last = bounds.max { ($0.last ?? $0.first!) < ($1.last ?? $1.first!) }
        return Body(kind: kind, year: kind == .year ? material.year : nil, until: Int(now.timeIntervalSince1970), title: trimmed(draft.title), message: trimmed(draft.message),
                    totals: totals.filter { $0.value > 0 }, months: months, monthsYear: months == nil || kind == .year ? nil : material.year,
                    topKind: recommends && !top.isEmpty ? "recommended" : nil, top: top, watched: wall,
                    songs: songs.map { Body.SongLine(title: $0.title, artists: $0.artists.components(separatedBy: " / ").filter { !$0.isEmpty }, artwork: $0.artwork, plays: $0.plays) },
                    books: books.map { Body.BookLine(title: $0.title, author: $0.author, kind: $0.isNovel ? "novel" : "comic", cover: $0.cover, chapters: $0.chapters > 0 ? $0.chapters : nil) },
                    first: first?.work == last?.work ? nil : first.map { work($0, at: $0.first) }, last: first?.work == last?.work ? nil : last.map { work($0, at: $0.last) })
    }

    // MARK: The server

    private struct Answer: Decodable { let recap: Page }
    private struct Answers: Decodable { let recaps: [Page] }
    private struct Problem: Decodable { let error: String }

    /// Makes the page, or changes the one there is: its link stays.
    public static func share(_ body: Body, token: String, session: URLSession = .shared) async throws -> Page {
        try JSONDecoder().decode(Answer.self, from: try await call("v1/me/recaps", method: "POST", body: try JSONEncoder().encode(body), token: token, session: session)).recap
    }
    public static func mine(token: String, session: URLSession = .shared) async throws -> [Page] {
        try JSONDecoder().decode(Answers.self, from: try await call("v1/me/recaps", method: "GET", token: token, session: session)).recaps
    }
    /// Takes the page down; its link stops working.
    public static func remove(_ id: String, token: String, session: URLSession = .shared) async throws {
        _ = try await call("v1/me/recaps/\(id)", method: "DELETE", token: token, session: session)
    }

    private static func call(_ path: String, method: String, body: Data? = nil, token: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: AccountService.base.appending(path: path), timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = body }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: ServerPass.signed(request)) } catch { throw AccountService.Failure.failed }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return data
        case 400 where (try? JSONDecoder().decode(Problem.self, from: data))?.error == "note_link": throw AccountService.Failure.note("note_link")
        case 401: throw AccountService.Failure.signedOut
        // Already gone: nothing left to take down.
        case 404 where method == "DELETE": return data
        case 429: throw AccountService.Failure.tooMany
        case 503: throw AccountService.Failure.unavailable
        default: throw AccountService.Failure.failed
        }
    }
}

// MARK: Which film or show it was

/// Finds the TMDB work of a logged title: the viewer's own choice or the match the app kept from its page, else a search
/// for exactly that name. Searches are few (the server limits them) and remembered while the app runs.
public actor RecapTitles {
    public static let shared = RecapTitles()
    private static let searchLimit = 40
    private var searched: [String: Recap.Title?] = [:]

    public func resolve(_ item: YearLog.Item) async -> Recap.Title? {
        if let key = item.match {
            let answer = await TMDBMatchStore.shared.kept(for: key)
            if let choice = await TMDBMatchStore.shared.choice(for: key) {
                guard case .work(let type, let id, _) = choice else { return nil }
                if let details = answer?.details, details.id == id, details.mediaType == type { return Self.title(details) }
                return await details(type, id)
            }
            if let answer, answer.status == .matched, let details = answer.details {
                return Self.title(details)
            }
            // A kept answer that matched nothing (ambiguous, or not found from the source's own
            // listing) used to end it here, so a title the exact-name search below would have
            // found never reached Most Watched (#11646). It falls through to that search, as a
            // title with no kept answer always did.
            // Short dramas, uploads and audio aren't on TMDB; one there may only share the name.
            if TMDBMatch.skipsSource(key: String(key.prefix { $0 != "|" }), api: "") { return nil }
        }
        return await search(item)
    }

    /// What a recommendation is of.
    public func details(_ type: TMDBMatch.MediaType, _ id: Int) async -> Recap.Title? {
        let key = "\(type.rawValue):\(id)"
        if let known = searched[key] { return known }
        guard let details = try? await TMDBMatch.details(type, id: id, season: nil) else { return nil }
        let title = Self.title(details)
        searched[key] = title
        return title
    }

    /// The name a logged title is searched by: its own, without the season a source listed it
    /// under ("X 第五季" is the work X on TMDB, which the exact-name match below never found).
    /// Later seasons say so: a source dates "X 第五季" by that season, years after the work TMDB lists.
    static func searchName(_ title: String) -> (name: String, later: Bool) {
        let parsed = SeasonTitles.parse(title)
        guard let season = parsed.season, !parsed.core.isEmpty else { return (title, false) }
        return (parsed.core, season > 1)
    }

    private func search(_ item: YearLog.Item) async -> Recap.Title? {
        let (name, later) = Self.searchName(item.title)
        let year = item.detail.flatMap { Int($0.prefix(4)) }, key = "q|\(name)|\(year ?? 0)\(later ? "+" : "")"
        if let known = searched[key] { return known }
        guard searched.count(where: { $0.key.hasPrefix("q|") }) < Self.searchLimit else { return nil }
        searched[key] = .some(nil)
        guard let results = try? await TMDBMatch.search(name) else { searched[key] = nil; return nil }
        let title = Self.only(results, named: name, year: year, later: later).map { Recap.Title(work: $0.key, name: $0.name, poster: $0.poster, backdrop: $0.backdrop) }
        searched[key] = title
        return title
    }

    /// The one result with this very name, from that year if it is known (or, for a `later` season, a show that began by
    /// then). Two such, and it isn't clear which was watched.
    static func only(_ results: [TMDBMatch.SearchResult], named name: String, year: Int?, later: Bool = false) -> TMDBMatch.SearchResult? {
        let wanted = TitleMatch.normalize(name)
        let same = results.filter { result in
            guard TitleMatch.normalize(result.name) == wanted || result.originalName.map(TitleMatch.normalize) == wanted else { return false }
            guard let year, let its = result.year else { return year == nil }
            return later ? result.mediaType == .tv && its <= year : abs(year - its) <= 1
        }
        return same.count == 1 ? same[0] : nil
    }

    private static func title(_ details: TMDBMatch.Details) -> Recap.Title {
        Recap.Title(work: "\(details.mediaType.rawValue):\(details.id)", name: details.name, poster: details.poster, backdrop: details.backdrop)
    }
}
