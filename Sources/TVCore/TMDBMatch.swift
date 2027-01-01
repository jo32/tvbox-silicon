import Foundation

/// The TMDB movie or series behind a source's video, for its detail page: artwork, cast, facts and episode stills.
/// Our Worker (Services/tmdb-match) has an AI agent search TMDB and keeps each answer for every viewer, so a title
/// someone opened before comes back at once; a new one takes some seconds, and its steps stream in as it works.
/// Sent: the video's title, year, remarks, synopsis and episode names, and which source and video it is (the source's
/// key and name from the subscription, the video's ID there), so a TMDB title can list the sources others found it on
/// (`sources`). Never an account, a subscription address or a playback link.
public enum TMDBMatch {
    /// Settings › Look Up on TMDB.
    public static let key = "tmdbLookups"
    /// Settings › Keep the Source's Own Intro (#3381): the matched source's synopsis leads, TMDB's overview follows.
    public static let introKey = "tmdbKeepSourceIntro"
    public static var keepsSourceIntro: Bool { UserDefaults.standard.bool(forKey: introKey) }
    public static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Whether a line's episodes show as picture tiles (#6537): any episode TMDB lined up, with a picture to
    /// show. No share of the line has to line up: drive lines name episodes by file, so often only some parse,
    /// and requiring half took the pictures from the whole row while Discover's page showed them.
    public static func showsEpisodeTiles(itemCount: Int, mappedCount: Int, hasPicture: Bool) -> Bool {
        itemCount > 1 && mappedCount > 0 && hasPicture
    }
    static let endpoint = URL(string: "https://yingxia-tmdb.getmegaportal.com/v1/")!

    /// Debug builds can point at a local Worker: `-qaTMDB http://127.0.0.1:8787/v1/`.
    static var base: URL {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "qaTMDB"), let url = URL(string: value) { return url }
        #endif
        return endpoint
    }

    /// TMDB's language for the app's: names, overviews and episode titles come in it where TMDB has them.
    public static var language: String {
        switch L10n.resolvedLanguage() {
        case "zh-Hans": "zh-CN"
        case "zh-Hant": "zh-TW"
        case "ja": "ja-JP"
        case "ko": "ko-KR"
        default: "en-US"
        }
    }

    public struct Request: Codable, Hashable, Sendable {
        public var title: String
        public var year: String?
        public var remarks: String
        public var synopsis: String
        public var episodes: [String]
        /// The source's category and genre tags.
        public var category: String?
        public var language: String
        public var source: SourceRef?
        public var item: String?

        /// From the details (`video`) and, for what details often leave out, the list's card.
        public init(video: Video, listVideo: Video? = nil, source: SourceRef? = nil, language: String = TMDBMatch.language) {
            title = TMDBMatch.lookupTitle(video.name)
            year = video.year ?? listVideo?.year
            remarks = video.remarks.isEmpty ? listVideo?.remarks ?? "" : video.remarks
            synopsis = String(video.synopsis.prefix(600))
            // One line's names: the others repeat them.
            let flag = video.episodes.first?.flag
            episodes = video.episodes.filter { $0.flag == flag }.prefix(400).map { String($0.name.prefix(60)) }
            category = [video.category, listVideo?.category].compactMap { $0 }.first { !$0.isEmpty }.map { String($0.prefix(80)) }
            self.language = language
            self.source = source
            item = source == nil ? nil : (listVideo ?? video).id
        }
    }

    /// The title a lookup is of: the source's name with its bracketed notes gone ("（臻彩）", "[国语]", "【4K】") — they say
    /// nothing about which TMDB work it is, and a name like "青春共体（臻彩）" read as a different title than "青春共体",
    /// so the poster wall and TMDB's artwork never came (#5397). The season a title names stays: the Worker matches
    /// the series, and its answer says which season this is.
    /// Only when a title is left without them: a name that is all notes ("【两京十五日】"), or a file name whose title is
    /// the bracketed part ("[4.8GB]E13.mp4【两京十五日】"), is looked up whole, as before.
    static func lookupTitle(_ name: String) -> String {
        let core = name.replacingOccurrences(of: #"[\[【(（][^\]】)）]*[\]】)）]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_·:：,，.。|/"))
        // What is left names a work when it has a letter outside ASCII (青春共体) or three ASCII ones (The Body), a
        // video file's extension aside: "E13.mp4", "4K" or "S01E01" alone name none.
        let stem = core.replacingOccurrences(of: #"\.(mp4|mkv|avi|ts|mov|flv|rmvb|m4v|wmv|webm|iso)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let letters = stem.unicodeScalars.filter(CharacterSet.letters.contains)
        let namesAWork = letters.contains { !$0.isASCII } || letters.count >= 3
        return namesAWork ? core : name
    }

    /// Sources whose videos aren't on TMDB: the recommended sources that say so (`yingxia.tmdb` false: short dramas,
    /// uploads), and music, audiobook and radio sources. Each subscription picks its own keys, so such a source is known by
    /// its spider (csp_MusicGuard, csp_Tingshu275Guard); never by its name, which would skip video sources that happen to
    /// use such a word. An audiobook's novel was matched to a same-named anime or drama (#1240).
    public static func skipsSource(key: String, api: String) -> Bool {
        skipsSource(recommended: CloudSources.site(where: { $0.key == key }), api: api)
    }
    static func skipsSource(recommended site: Site?, api: String) -> Bool {
        if let site, case .bool(false)? = site.yingxia["tmdb"] { return true }
        if api.localizedCaseInsensitiveContains("music") { return true }
        return AudioSources.audioClasses.contains { api.localizedCaseInsensitiveContains($0) }
    }

    /// Labels a source puts on AI-generated videos and short dramas, which aren't on TMDB: in the category
    /// (AI短剧, 漫剧, 爽文短剧, a tag "AI"), or as words in the title or remarks. Not "AI" alone in a title: AI创世者 is a film.
    private static let unlistedLabels = ["AI生成", "AI制作", "AIGC", "AI短剧", "AI漫剧", "AI电影", "AI动画", "AI动漫"]

    /// The source labels this video as AI-generated or a short drama: the app doesn't look it up at all.
    public static func labeledNotOnTMDB(_ request: Request) -> Bool {
        let category = request.category ?? ""
        if category.contains("漫剧") || category.contains("短剧") { return true }
        // "AI" as a word of its own ("AI短剧", "动作,AI"), not inside another ("Mountain").
        if category.split(whereSeparator: { !($0.isASCII && $0.isLetter) }).contains(where: { $0.uppercased() == "AI" }) { return true }
        let words = (request.title + " " + request.remarks).uppercased()
        return unlistedLabels.contains { words.contains($0) }
    }

    /// A source as subscriptions name it: its key, and its name for showing.
    public struct SourceRef: Codable, Hashable, Sendable {
        public let key: String
        public let name: String
        public init(key: String, name: String) { self.key = key; self.name = name }
    }

    /// A source video that viewers' lookups found for a TMDB work.
    public struct SourceLink: Codable, Hashable, Sendable, Identifiable {
        public let source: String
        public let sourceName: String
        public let item: String
        public let title: String
        public let year: String?
        public let season: Int?
        public let seen: Double
        public var id: String { "\(source)|\(item)" }
    }

    /// A TMDB search result, with how many source videos are known for it.
    public struct SearchResult: Codable, Hashable, Sendable, Identifiable {
        public let mediaType: MediaType
        public let id: Int
        public let name: String
        public let originalName: String?
        public let year: Int?
        public let poster: URL?
        public let backdrop: URL?
        public let overview: String?
        public let sources: Int
        public var key: String { "\(mediaType.rawValue):\(id)" }
    }

    public enum MediaType: String, Codable, Hashable, Sendable { case tv, movie }
    /// How the source counts its episodes: from 1 in each season, or on across seasons (long anime).
    public enum Numbering: String, Codable, Hashable, Sendable { case season, absolute }

    /// What the agent is doing, shown while it works.
    public enum Step: Equatable, Sendable {
        case starting, thinking, waiting, loading
        case searching(String)
        case checking(String?, Int?)
        case season(Int)
    }

    public struct Candidate: Codable, Hashable, Sendable, Identifiable {
        public let mediaType: MediaType
        public let id: Int
        public let name: String
        public let originalName: String?
        public let year: Int?
        public let poster: URL?
        public let overview: String?
        public var key: String { "\(mediaType.rawValue):\(id)" }
    }

    public struct Person: Codable, Hashable, Sendable {
        public let id: Int?
        public let name: String
        public let role: String?
        public let profile: URL?
    }

    public struct SeasonSummary: Codable, Hashable, Sendable {
        public let number: Int
        public let name: String
        public let episodeCount: Int
        public let year: Int?
        public let poster: URL?
    }

    public struct EpisodeInfo: Codable, Hashable, Sendable {
        public let number: Int
        public let name: String
        public let overview: String
        public let still: URL?
        public let airDate: String?
        public let runtime: Double?
        public let rating: Double?
    }

    public struct Season: Codable, Hashable, Sendable {
        public let number: Int
        public let name: String
        public let overview: String
        public let poster: URL?
        public let year: Int?
        public let episodes: [EpisodeInfo]
    }

    public struct Trailer: Codable, Hashable, Sendable {
        public let site: String
        public let key: String
    }

    public struct Studio: Codable, Hashable, Sendable {
        public let id: Int?
        public let kind: String?
        public let name: String
        public let logo: URL?
    }

    public struct Details: Codable, Hashable, Sendable {
        public let mediaType: MediaType
        public let id: Int
        /// IMDb's title ID, when TMDB knows it. Absent in older cached details.
        public var imdbID: String? = nil
        public let name: String
        public let originalName: String
        public let tagline: String
        public let overview: String
        public let year: Int?
        public let date: String?
        public let genres: [String]
        public let genreItems: [TMDBCatalog.Keyword]?
        public let runtime: Double?
        public let rating: Double?
        public let voteCount: Int
        public let countries: [String]
        public let status: String?
        public let poster: URL?
        public let backdrop: URL?
        public let logo: URL?
        /// Optional for details cached before Discover; prefers a text-free portrait behind the wordmark.
        public let heroPoster: URL?
        public let trailer: Trailer?
        public let stills: [URL]?
        public let studios: [Studio]?
        public let cast: [Person]
        public let crew: [Person]
        public let networks: [String]
        public let seasons: [SeasonSummary]
        public let season: Season?
        /// "You may like": TMDB's recommendations, then similar titles. Absent in details saved before it was added.
        public let recommendations: [Candidate]?
        public let link: URL
        /// Every other name TMDB lists for the work, for matching sources that list it under one of them (#2608).
        /// Absent in details saved before it was added. A `var`: a `let` with a default value is never decoded.
        public var otherNames: [String]? = nil
        /// Other sites' scores (IMDb, Trakt, Rotten Tomatoes…), when the Worker has them. Absent in older caches.
        public var ratings: ExternalRatings? = nil

        /// A series' episodes over all its numbered seasons (#9437), those still to air included when TMDB lists them.
        /// Specials (season 0) don't count; 0 when TMDB has no count.
        public var totalEpisodes: Int { seasons.reduce(0) { $0 + ($1.number > 0 ? max(0, $1.episodeCount) : 0) } }
    }

    public struct Match: Codable, Hashable, Sendable {
        public let mediaType: MediaType
        public let id: Int
        public let season: Int?
        public let numbering: Numbering
        /// TMDB episodes before the source's first one in `season`, when TMDB lists two broadcast seasons as one.
        public let offset: Int?
        public let confidence: Double
        public let unmatched: String
    }

    public enum Status: String, Codable, Sendable { case matched, ambiguous, notFound }

    public struct Answer: Codable, Hashable, Sendable {
        public let status: Status
        public let match: Match?
        public let season: Int?
        public let numbering: Numbering
        public let unmatched: String
        public let candidates: [Candidate]
        public let details: Details?
    }

    /// The lookup failed: unlike `notFound`, this says nothing about the title.
    public struct Failure: LocalizedError, Equatable {
        public let code: String
        public let message: String
        /// Today's requests are used up (the Worker's 429 "daily-limit"): when they start over. Asking again before then
        /// doesn't help.
        public let resetsAt: Date?
        public var errorDescription: String? { message }

        public init(code: String, message: String, resetsAt: Date? = nil) {
            self.code = code; self.message = message; self.resetsAt = resetsAt
        }

        /// A refused request, from its status and body.
        static func http(_ status: Int, body: Data, now: Date = Date()) -> Failure {
            struct Limit: Decodable { let error: String; let retryAfter: Double }
            let limit = status == 429 ? try? JSONDecoder().decode(Limit.self, from: body) : nil
            let resetsAt = limit.flatMap { $0.error == "daily-limit" ? now.addingTimeInterval($0.retryAfter) : nil }
            return Failure(code: "http", message: "HTTP \(status)", resetsAt: resetsAt)
        }
        /// The status of an `http` failure ("HTTP 503"), so a busy server can be told from a missing title.
        public var status: Int? { code == "http" ? Int(message.dropFirst("HTTP ".count)) : nil }
    }

    /// Asks the Worker, reporting each step; returns the final answer.
    public static func lookup(_ request: Request, session: URLSession = .shared, progress: @Sendable (Step) -> Void) async throws -> Answer {
        var urlRequest = URLRequest(url: base.appending(path: "match"), timeoutInterval: 120)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.httpBody = try JSONEncoder().encode(request)
        ServerPass.sign(&urlRequest)
        let (bytes, response) = try await session.httpBytes(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(code: "http", message: "HTTP \(status)") }
        progress(.starting)
        for try await line in bytes.lines {
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) else { continue }
            switch event.type {
            case "progress": if let step = event.step { progress(step) }
            case "result": return try JSONDecoder().decode(Answer.self, from: Data(line.utf8))
            case "error": throw Failure(code: event.code ?? "error", message: event.message ?? "")
            default: continue
            }
        }
        throw Failure(code: "incomplete", message: "The lookup ended without an answer.")
    }

    /// A work named by hand (#10882): its type, TMDB's ID for it, and the season a link named, if any.
    public struct Reference: Hashable, Sendable {
        public let mediaType: MediaType
        public let id: Int
        public let season: Int?
        public init(mediaType: MediaType, id: Int, season: Int? = nil) {
            self.mediaType = mediaType; self.id = id; self.season = season
        }
    }

    /// The work a pasted TMDB link names: themoviedb.org/movie/123-slug, …/tv/123/season/2, with a
    /// language in front (…/en/movie/123) or none, and the same without the host (movie/123,
    /// tmdb:tv:123). A bare number names nothing here: a movie, a series and a Douban subject can all
    /// carry it, so the caller asks which it is. Anything else — another site's link, a person's page,
    /// an ID of 0 — is nil, never a guess.
    public static func reference(_ input: String) -> Reference? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let parts: [String]
        if let url = URL(string: value), let scheme = url.scheme, scheme == "https" || scheme == "http" {
            guard let host = url.host(), host == "themoviedb.org" || host.hasSuffix(".themoviedb.org") else { return nil }
            parts = url.pathComponents.filter { $0 != "/" }
        } else {
            parts = value.split(whereSeparator: { "/:".contains($0) }).map(String.init)
        }
        guard let kind = parts.firstIndex(where: { $0 == "movie" || $0 == "tv" }),
              kind + 1 < parts.count else { return nil }
        let digits = parts[kind + 1].prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 10, let id = Int(digits), id > 0 else { return nil }
        // The slug after the ID is the title's; anything but a season after it is another page.
        var season: Int?
        let rest = Array(parts.dropFirst(kind + 2))
        if rest.count >= 2, rest[0] == "season" {
            guard let number = Int(rest[1]), (0...9999).contains(number) else { return nil }
            season = number
        }
        return Reference(mediaType: parts[kind] == "tv" ? .tv : .movie, id: id,
                         season: parts[kind] == "tv" ? season : nil)
    }

    /// One work's details: a candidate the viewer picked.
    public static func details(_ type: MediaType, id: Int, season: Int?, language: String = TMDBMatch.language, session: URLSession = .shared) async throws -> Details {
        var parts = URLComponents(url: base.appending(path: "details"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "type", value: type.rawValue), URLQueryItem(name: "id", value: String(id)),
                            URLQueryItem(name: "language", value: language), URLQueryItem(name: "v", value: "5")] + (season.map { [URLQueryItem(name: "season", value: String($0))] } ?? [])
        return try await get(Details.self, parts.url!, session: session)
    }

    /// TMDB's movies and series for a name, best first.
    public static func search(_ query: String, language: String = TMDBMatch.language, session: URLSession = .shared) async throws -> [SearchResult] {
        var parts = URLComponents(url: base.appending(path: "search"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "language", value: language)]
        return try await get([SearchResult].self, parts.url!, session: session)
    }

    /// The source videos viewers' lookups matched to this work, most recent first.
    public static func sources(_ type: MediaType, id: Int, session: URLSession = .shared) async throws -> [SourceLink] {
        var parts = URLComponents(url: base.appending(path: "sources"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "type", value: type.rawValue), URLQueryItem(name: "id", value: String(id))]
        return try await get([SourceLink].self, parts.url!, session: session)
    }

    /// The viewer chose this work for a source video ("Not this title?"), so others see that source for it too.
    public static func link(_ request: Request, to type: MediaType, id: Int, season: Int?, session: URLSession = .shared) async {
        struct Body: Encodable { let request: Request; let mediaType: MediaType; let id: Int; let season: Int? }
        var urlRequest = URLRequest(url: base.appending(path: "link"), timeoutInterval: 20)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.httpBody = try? JSONEncoder().encode(Body(request: request, mediaType: type, id: id, season: season))
        ServerPass.sign(&urlRequest)
        _ = try? await session.data(for: urlRequest)
    }

    private static func get<T: Decodable>(_ type: T.Type, _ url: URL, session: URLSession) async throws -> T {
        let (data, response) = try await session.data(for: ServerPass.signed(URLRequest(url: url)))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.http(status, body: data) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    struct Event: Decodable {
        let type: String
        let step: Step?
        let code: String?
        let message: String?

        enum Keys: String, CodingKey { case type, step, query, name, year, season, code, message }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            type = try container.decode(String.self, forKey: .type)
            code = try container.decodeIfPresent(String.self, forKey: .code)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            switch try container.decodeIfPresent(String.self, forKey: .step) {
            case "search": step = .searching(try container.decodeIfPresent(String.self, forKey: .query) ?? "")
            case "details": step = .checking(try container.decodeIfPresent(String.self, forKey: .name), try container.decodeIfPresent(Int.self, forKey: .year))
            case "season": step = .season(try container.decodeIfPresent(Int.self, forKey: .season) ?? 1)
            case "thinking": step = .thinking
            case "waiting": step = .waiting
            case "loading", "done": step = .loading
            default: step = nil
            }
        }
    }
}

// MARK: Episodes

public extension TMDBMatch.Details {
    /// TMDB's episode for each of the source's episodes (by position), where they line up. Sources number their episodes
    /// in their names (第05集, EP05, S01E05, 05) or just list them in order; names without a number (预告, 花絮) get none
    /// when the others have one.
    /// `offset`: TMDB episodes before the source's first one, when TMDB's season holds two of the source's.
    func episodes(for names: [String], numbering: TMDBMatch.Numbering, offset: Int = 0) -> [TMDBMatch.EpisodeInfo?] {
        guard let season, !season.episodes.isEmpty else { return names.map { _ in nil } }
        let byNumber = Dictionary(season.episodes.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let numbers = names.map(TMDBMatch.episodeNumber)
        // Most names carry a number, and different ones: go by them. Otherwise go by position.
        let useNumbers = Self.goesByNumber(numbers)
        // Unless two names say they are the same episode (2026-11-19 第6期上 and 第6期下): the list then holds parts or
        // cuts of episodes, not TMDB's episodes one by one, and its order lines up with none of them. Going by position
        // gave the parts other episodes' pictures, names and lengths (#1577).
        if !useNumbers {
            let stated = names.compactMap(TMDBMatch.statedEpisodeNumber)
            if Set(stated).count < stated.count { return names.map { _ in nil } }
        }
        // Seasons before this one, for numbers that run on across seasons.
        let before = seasons.filter { $0.number >= 1 && $0.number < season.number }.reduce(0) { $0 + $1.episodeCount }
        let count = season.episodes.count
        return names.indices.map { index in
            guard let number = useNumbers ? numbers[index] : index + 1 else { return nil }
            // The source counts from 1 where TMDB's season is already part-way through; a number past what's left is
            // the source using TMDB's own count.
            if offset > 0, numbering == .season, number + offset <= count { return byNumber[number + offset] }
            if numbering == .absolute || (number > count && before > 0 && number - before >= 1 && number - before <= count) {
                return byNumber[number - before] ?? (numbering == .absolute ? nil : byNumber[number])
            }
            return byNumber[number]
        }
    }

    private static func goesByNumber(_ numbers: [Int?]) -> Bool {
        let numbered = numbers.compactMap { $0 }
        return numbered.count * 10 >= numbers.count * 6 && Set(numbered).count * 10 >= numbered.count * 8
    }

    /// TMDB's episode for each number the source gives its episodes, from the lines whose names line up by number (#8564).
    /// Lines of one video hold the same episodes, so another line's 第3集 is that episode as well.
    func numberedEpisodes(in lines: [[String]], numbering: TMDBMatch.Numbering, offset: Int = 0) -> [Int: TMDBMatch.EpisodeInfo] {
        var result: [Int: TMDBMatch.EpisodeInfo] = [:]
        for names in lines {
            let numbers = names.map(TMDBMatch.episodeNumber)
            guard Self.goesByNumber(numbers) else { continue }
            for (number, info) in zip(numbers, episodes(for: names, numbering: numbering, offset: offset)) {
                if let number, let info, result[number] == nil { result[number] = info }
            }
        }
        return result
    }

    /// The episodes of a line none of whose names lined up, such as a drive's with each episode in two sizes, by the
    /// numbers another line gave (`numberedEpisodes`). Only a name that says which whole episode it is: a part (第6期上) or
    /// an extra (第1集 花絮) isn't that episode, and one marked with another season (S02E01) is another's.
    func episodes(for names: [String], sharing known: [Int: TMDBMatch.EpisodeInfo]) -> [TMDBMatch.EpisodeInfo?] {
        names.map { name in
            guard !known.isEmpty, let number = TMDBMatch.wholeEpisodeNumber(name, season: season?.number) else { return nil }
            return known[number]
        }
    }
}

extension TMDBMatch {
    /// The episode number in a source's episode name: after S01E, EP, E or 第, else the first number that isn't a year,
    /// a resolution (1080P, 4K), part of a word (mp4, H264, HDR10) or a frame rate (60FPS). nil when there is none.
    public static func episodeNumber(_ name: String) -> Int? {
        // The file's own name first: the 01 and 第一季 in "04.mkv【01 第一季】" are its folder's.
        let drive = SubtitleMatch.driveFile(name)
        if drive.note != nil { return episodeNumber(drive.file) ?? statedEpisodeNumber(name) }
        let text = withoutSizeTag(name)
        if let stated = stated(in: text) { return stated.value }
        if text.contains(writtenEpisode) { return nil }
        for match in text.matches(of: digitRun) {
            let digits = text[match.range]
            guard !digits.contains("."), let value = wholeNumber(digits) else { continue }
            let after = text[match.range.upperBound...].first.map { String($0).lowercased() } ?? ""
            if after == "p" || after == "k" { continue }
            // A size is no episode: a drive file's "[40G]" put a large 40 on its tile.
            if after == "g" || after == "m" || after == "t" { continue }
            // An extension, codec or frame rate is no episode: an episode tile showed "4K.mp4" as 04 and
            // "4KHQHDR60FPS" as 60 (#4096).
            if let before = text[..<match.range.lowerBound].last, before.isASCII, before.isLetter { continue }
            if text[match.range.upperBound...].prefix(3).lowercased() == "fps" { continue }
            // Nor is a codec written apart: a film's "H.265" was episode 265 (#9968).
            if (263...266).contains(value), text[..<match.range.lowerBound].contains(codecPrefix) { continue }
            if digits.count == 4, (1900...2100).contains(value) { continue }
            return value
        }
        return nil
    }

    /// The episode number a picture tile should say beside the episode's title (#5087): TMDB's, where the source's own
    /// name says none, or where TMDB's title leads (`titled`) and the name under it is a long file name, whose number
    /// is lost in it or cut off. Nil where a short name (第1集, 01) already reads as the number. On one line
    /// (`oneLine`, the Apple TV player's Episodes tab) that short name trails TMDB's title on the same line and is
    /// cut off with it (#11262), so the number leads there too.
    public static func tileNumber(_ number: Int?, name: String, titled: Bool, oneLine: Bool = false) -> Int? {
        guard let number, number > 0 else { return nil }
        let says = episodeNumber(name) != nil || name.contains(writtenEpisode)
        return says && (!titled || (name.count <= 8 && !oneLine)) ? nil : number
    }

    /// The episode number a name gives after S01E, EP, E or 第 (第6期上, E06), not one that only happens to be in it.
    static func statedEpisodeNumber(_ name: String) -> Int? {
        stated(in: withoutSizeTag(name))?.value
    }

    /// `statedEpisodeNumber` for a name that is that episode, whole, of `season`; nil for a part, an extra or another season's.
    static func wholeEpisodeNumber(_ name: String, season: Int?) -> Int? {
        guard let number = statedEpisodeNumber(name), !name.contains(episodePart), !name.contains(episodeExtra) else { return nil }
        if let season, let mark = name.firstMatch(of: seasonMark), Int(mark.1) != season { return nil }
        return number
    }

    /// A leading size tag dropped: "[1.18GB] S01E41.mkv".
    private static func withoutSizeTag(_ name: String) -> Substring {
        var text = Substring(name)
        if text.hasPrefix("["), let end = text.firstIndex(of: "]") { text = text[text.index(after: end)...] }
        return text
    }

    /// The number after S01E, EP, E or 第, when the name has that mark; `value` is nil when what follows is no
    /// episode (第20251220期).
    private static func stated(in text: Substring) -> Stated? {
        if let match = text.firstMatch(of: seasonEpisode) { return Stated(value: wholeNumber(match.1)) }
        if let match = text.firstMatch(of: episodeMark) { return Stated(value: wholeNumber(match.1)) }
        return nil
    }
    private struct Stated { let value: Int? }

    // Built once: a regex literal is parsed and compiled again each time it runs, and a title page numbers every one of
    // its episodes as it draws (3 s on the main thread for an iPad 6th gen on 1.7.7 (92), hang bc2947d7b767).
    // [0-9], not \d: Swift's \d takes 一 and 十 too, so 第一季 read as an episode mark without a number.
    nonisolated(unsafe) private static let seasonEpisode = /[Ss][0-9]{1,2}\s*[Ee][Pp]?\s*([0-9]+)/
    nonisolated(unsafe) private static let episodeMark = /(?:第|[Ee][Pp]?\s*)([0-9]+)/
    /// The H of "H.265", right before its number.
    nonisolated(unsafe) private static let codecPrefix = /(?:^|[^A-Za-z0-9])[HhXx][ ._-]$/
    nonisolated(unsafe) private static let digitRun = /[0-9]+(?:\.[0-9]+)?/
    nonisolated(unsafe) private static let seasonMark = /[Ss]([0-9]{1,2})\s*[Ee]/
    /// 第6期上, 第5期（上）, 第3集下集; not 第3集中字, whose 中 starts a word.
    nonisolated(unsafe) private static let episodePart = /[集话話回期]\s*[（(【\[]?\s*[上中下](?:[集部篇]|(?!\p{L}))/
    nonisolated(unsafe) private static let episodeExtra = /预告|預告|花絮|彩蛋|片花|加更|纯享|純享|抢先|搶先|抢鲜|[Tt]railer|[Pp]review/
    /// 第三集: another number in the name isn't the episode.
    nonisolated(unsafe) private static let writtenEpisode = /第[零〇一二两三四五六七八九十百]+[集话話回期]/

    /// Only whole runs of one to four digits: a date (20251220期) or a size (1.18) is not an episode.
    private static func wholeNumber(_ digits: Substring) -> Int? { digits.count <= 4 ? Int(digits) : nil }
}

// MARK: Cache

/// Answers on this device by source and video, so a page opened again shows its details at once (a few days, then the
/// Worker is asked again), and the work the viewer chose for a video, kept until they change it.
///
/// The answers are rows of the lookups database in Caches (`LookupDatabase`), read one at a time: opening a title page
/// no longer decodes every kept answer with its details (up to 600) and writes them all back. The viewer's choices are
/// their own data: rows of the main profile's `UserDatabase`, copied once from `tmdb-choices.json`.
public actor TMDBMatchStore {
    public static let shared = TMDBMatchStore()

    public enum Choice: Codable, Hashable, Sendable {
        case work(TMDBMatch.MediaType, Int, season: Int?)
        /// "None of these": no TMDB details for this video.
        case none
    }

    struct Entry {
        let answer: TMDBMatch.Answer
        let saved: Date
    }

    private let opener: @Sendable () -> Database?
    /// Opened on first use, off the caller's thread.
    private lazy var database: Database? = opener()
    private let choicesURL: URL
    private var choices: [String: Choice]?
    private let choicesOpener: @Sendable () -> Database?
    /// Where the choices are kept once they are read from it; nil keeps them in `choicesURL`.
    private var choicesDatabase: Database?
    static let limit = 600

    /// `database`: where answers are kept (nil keeps none). `choicesURL`: the JSON file the viewer's choices were kept in
    /// (build 82 and earlier), copied once into `choicesDatabase` and left as it is; they are saved there again when
    /// that can't be opened. Without `choicesURL` the app's own file and the main profile's `UserDatabase`; with one
    /// and no `choicesDatabase`, only the file.
    init(database: @escaping @autoclosure @Sendable () -> Database? = LookupDatabase.shared, choicesURL: URL? = nil,
         choicesDatabase: (@Sendable () -> Database?)? = nil) {
        opener = database
        self.choicesURL = choicesURL ?? URL.keptFiles.appending(path: "tmdb-choices.json")
        if let choicesDatabase {
            choicesOpener = choicesDatabase
        } else if choicesURL == nil {
            choicesOpener = { UserDatabase.open(UserDatabase.mainURL) }
        } else {
            choicesOpener = { nil }
        }
    }

    public static func key(source: String, video: String) -> String { "\(source)|\(video)" }

    /// The hero's own answer keeps its original key, separate from the title page's match.
    public static func watchNowKey(for key: String) -> String { "watchnow|" + key }

    /// A display-only snapshot for the hero and history cards (#8995). The user's explicit choice always wins;
    /// so does the title page's kept match, or its recent answer that found no single work. Only then may a
    /// card reuse the hero's already kept match, with the same expiry policy as the hero. Never performs a lookup.
    public func watchNowMatch(for key: String, allowsHeroFallback: Bool, now: Date = Date()) -> (choice: Choice?, details: TMDBMatch.Details?) {
        if let choice = choice(for: key) { return (choice, nil) }
        if let details = kept(for: key)?.details { return (nil, details) }
        guard allowsHeroFallback, answer(for: key, now: now) == nil,
              let hero = kept(for: Self.watchNowKey(for: key)), hero.status == .matched else { return (nil, nil) }
        return (nil, hero.details)
    }

    public func answer(for key: String, now: Date = Date()) -> TMDBMatch.Answer? {
        guard let entry = entry(key) else { return nil }
        // A match stands a week; "not found" and an open choice are asked again the next day.
        let keep: TimeInterval = entry.answer.status == .matched ? 7 * 86400 : 86400
        return now.timeIntervalSince(entry.saved) < keep ? entry.answer : nil
    }

    /// The last answer kept for the video, however old: a downloaded video shows its match offline too (#653).
    public func kept(for key: String) -> TMDBMatch.Answer? { entry(key)?.answer }

    /// Keeps the answer; past `limit` answers, the oldest saved go.
    public func save(_ answer: TMDBMatch.Answer, for key: String, now: Date = Date()) {
        database?.writeLater { db in
            try db.execute("INSERT OR REPLACE INTO tmdb_matches(key, saved, answer) VALUES (?, ?, ?)",
                           [.text(key), .real(now.timeIntervalSince1970), .blob(try JSONEncoder().encode(answer))])
            try LookupDatabase.cap("tmdb_matches", by: "saved", to: Self.limit, db)
        }
    }

    /// A kept match with newer details (a series' new episodes). It keeps when it was saved: the match still expires.
    public func update(_ details: TMDBMatch.Details, for key: String) -> TMDBMatch.Answer? {
        guard let entry = entry(key), entry.answer.status == .matched else { return nil }
        let old = entry.answer
        let answer = TMDBMatch.Answer(status: old.status, match: old.match, season: old.season, numbering: old.numbering,
                                      unmatched: old.unmatched, candidates: old.candidates, details: details)
        database?.writeLater { db in
            try db.execute("UPDATE tmdb_matches SET answer = ? WHERE key = ?", [.blob(try JSONEncoder().encode(answer)), .text(key)])
        }
        return answer
    }

    public func choice(for key: String) -> Choice? { loadChoices()[key] }

    public func choose(_ choice: Choice?, for key: String) {
        var choices = loadChoices()
        choices[key] = choice
        self.choices = choices
        if let held = choicesDatabase {
            // When the file went and was made again (by this store or another), the connection
            // held writes to the file that is gone: every choice held goes into the new file
            // whole, and the JSON file is not copied over it at the next launch. When no file
            // can be opened, the JSON file keeps them again, whole, from here on.
            guard let current = UserDatabase.current(held) else {
                choicesDatabase = nil
                try? FileManager.default.createDirectory(at: choicesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(choices).write(to: choicesURL, options: .atomic)
                return
            }
            choicesDatabase = current
            if current !== held {
                let snapshot = choices
                current.writeLater { db in
                    try UserDatabase.importOnce("tmdbChoices", db) {}
                    try db.execute("DELETE FROM tmdb_choices")
                    for (key, choice) in snapshot {
                        try db.execute("INSERT OR REPLACE INTO tmdb_choices(key, choice) VALUES (?, ?)",
                                       [.text(key), .blob(try JSONEncoder().encode(choice))])
                    }
                }
                return
            }
            let data = choice.flatMap { try? JSONEncoder().encode($0) }
            current.writeLater { db in
                if let data {
                    try db.execute("INSERT OR REPLACE INTO tmdb_choices(key, choice) VALUES (?, ?)", [.text(key), .blob(data)])
                } else {
                    try db.execute("DELETE FROM tmdb_choices WHERE key = ?", [.text(key)])
                }
            }
            return
        }
        try? FileManager.default.createDirectory(at: choicesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(choices).write(to: choicesURL, options: .atomic)
    }

    private func entry(_ key: String) -> Entry? {
        guard let row = try? database?.read({ db in
            try db.query("SELECT saved, answer FROM tmdb_matches WHERE key = ?", [.text(key)]) { ($0.double(0), $0.data(1)) }.first
        }), let data = row.1, let answer = try? JSONDecoder().decode(TMDBMatch.Answer.self, from: data) else { return nil }
        return Entry(answer: answer, saved: Date(timeIntervalSince1970: row.0))
    }

    private func loadChoices() -> [String: Choice] {
        if let choices { return choices }
        let file = (try? Data(contentsOf: choicesURL)).flatMap { try? JSONDecoder().decode([String: Choice].self, from: $0) }
        if let database = choicesOpener(), let rows = try? database.write({ db in
            try UserDatabase.importOnce("tmdbChoices", db) {
                for (key, choice) in file ?? [:] {
                    try db.execute("INSERT OR REPLACE INTO tmdb_choices(key, choice) VALUES (?, ?)", [.text(key), .blob(try JSONEncoder().encode(choice))])
                }
            }
            return try db.query("SELECT key, choice FROM tmdb_choices") { ($0.string(0), $0.data(1)) }
        }) {
            choicesDatabase = database
            var value: [String: Choice] = [:]
            for (key, data) in rows {
                if let key, let data, let choice = try? JSONDecoder().decode(Choice.self, from: data) { value[key] = choice }
            }
            choices = value
            return value
        }
        let value = file ?? [:]
        choices = value
        return value
    }

    /// How many answers are kept, for tests.
    func count() -> Int { (try? database?.read { try $0.scalar("SELECT count(*) FROM tmdb_matches") ?? 0 }) ?? 0 }
}
