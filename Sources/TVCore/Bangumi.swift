import Foundation
import Security

/// Bangumi 番组计划 (bgm.tv) for comics and novels: a book's score, and, signed in, where the reader is with it. Anime watched is in
/// BangumiAnime.swift.
public enum Bangumi {
    public static let endpoint: URL = {
        #if DEBUG
        // `-qaBangumi http://127.0.0.1:<port>`: a local server, with a made-up account (`BangumiClient.shared`).
        if let url = UserDefaults.standard.string(forKey: "qaBangumi").flatMap(URL.init) { return url }
        #endif
        return URL(string: "https://api.bgm.tv")!
    }()
    /// Where someone makes the token the app signs in with.
    public static let tokenPage = URL(string: "https://next.bgm.tv/demo/access-token")!
    public static func page(_ id: Int) -> URL { URL(string: "https://bgm.tv/subject/\(id)")! }

    /// A comic or a novel on Bangumi.
    public struct Subject: Sendable, Equatable, Identifiable {
        public var id: Int
        public var names: [String]
        public var author: String?
        /// "漫画", "小说", "画集"…
        public var platform: String
        /// The work itself; false for one of its volumes (and for some one-shots).
        public var isSeries: Bool
        public var score: Double
        public var votes: Int
        /// 0 when Bangumi doesn't know.
        public var chapters: Int
        public var volumes: Int
        /// Its cover at full size, often larger than a source's.
        public var cover: URL?
        /// yyyy-MM-dd, when it came out or started airing.
        public var date: String?

        init?(_ object: [String: Any]) {
            guard let id = object["id"] as? Int else { return nil }
            self.id = id
            date = object["date"] as? String
            var names = [object["name"] as? String, object["name_cn"] as? String].compactMap { $0 }
            var author: String?
            for row in object["infobox"] as? [[String: Any]] ?? [] {
                let values = (row["value"] as? String).map { [$0] } ?? (row["value"] as? [[String: Any]] ?? []).compactMap { $0["v"] as? String }
                switch row["key"] as? String {
                case "别名": names += values
                case "作者", "原作": author = author ?? values.first
                default: break
                }
            }
            self.names = names.filter { !$0.isEmpty }
            self.author = author
            platform = object["platform"] as? String ?? ""
            isSeries = object["series"] as? Bool ?? false
            let rating = object["rating"] as? [String: Any]
            score = (rating?["score"] as? NSNumber)?.doubleValue ?? 0
            votes = rating?["total"] as? Int ?? 0
            chapters = object["eps"] as? Int ?? 0
            volumes = object["volumes"] as? Int ?? 0
            cover = ((object["images"] as? [String: Any])?["large"] as? String).flatMap(URL.init).flatMap { $0.scheme == "https" ? $0 : nil }
        }
    }

    /// The one of a search's answers that is this book: the same name (or one of its other names) and the same kind. A wrong
    /// score, or someone's progress written to another book, is worse than none, so nothing close is taken.
    static func match(title: String, author: String?, isNovel: Bool, in subjects: [Subject]) -> Subject? {
        let wanted = TitleMatch.normalize(title)
        guard !wanted.isEmpty else { return nil }
        let writer = author.map(TitleMatch.normalize) ?? ""
        func sameWriter(_ subject: Subject) -> Bool? {
            let own = subject.author.map(TitleMatch.normalize) ?? ""
            guard !writer.isEmpty, !own.isEmpty else { return nil }
            if own.contains(writer) || writer.contains(own) { return true }
            // A name in Chinese characters alone is spelled the same on both sides; one in kana or Latin may be translated.
            return own.isHan && writer.isHan ? false : nil
        }
        let kind = subjects.filter { $0.platform == (isNovel ? "小说" : "漫画") && !(isNovel && sameWriter($0) == false) }
        let same = kind.filter { $0.names.contains { TitleMatch.normalize($0) == wanted } }
        if same.isEmpty {
            // A light novel's long subtitle ("无职转生 ～到了异世界就拿出真本事～") is often left out, here or there. Its spin-offs share the
            // part before it, so it counts only when a single work has it.
            func head(_ name: String) -> String { TitleMatch.normalize(String(name.prefix { !"～~〜".contains($0) })) }
            let short = head(title)
            guard short.count >= 4 else { return nil }
            let alike = kind.filter { $0.isSeries && $0.names.contains { head($0) == short } }
            return alike.count == 1 ? alike[0] : nil
        }
        func rank(_ subject: Subject) -> (Int, Int, Int) { (sameWriter(subject) == true ? 1 : 0, subject.isSeries ? 1 : 0, subject.votes) }
        return same.max { rank($0) < rank($1) }
    }

    public enum Status: Int, Sendable, CaseIterable, Identifiable {
        case planned = 1, finished = 2, reading = 3, onHold = 4, dropped = 5
        public var id: Int { rawValue }
    }

    /// A book in someone's collection.
    public struct Collection: Sendable, Equatable {
        public var status: Status
        /// 1–10; 0 without one.
        public var rating: Int
        public var chapter: Int
        public var volume: Int
        public init(status: Status, rating: Int = 0, chapter: Int = 0, volume: Int = 0) {
            self.status = status; self.rating = rating; self.chapter = chapter; self.volume = volume
        }
        init?(_ object: [String: Any]) {
            guard let status = (object["type"] as? Int).flatMap(Status.init) else { return nil }
            self.init(status: status, rating: object["rate"] as? Int ?? 0, chapter: object["ep_status"] as? Int ?? 0, volume: object["vol_status"] as? Int ?? 0)
        }
    }

    /// How far someone read: whole chapters or volumes, by the numbers in their titles. A source's own order says nothing: it
    /// lists extras and volumes among the chapters.
    public struct Place: Codable, Sendable, Equatable {
        public var chapter: Int?
        public var volume: Int?
        public init(chapter: Int? = nil, volume: Int? = nil) { self.chapter = chapter; self.volume = volume }

        /// The chapter in hand counts once its end was reached; until then the one before it is the last one read.
        public init(title: String, finished: Bool) {
            let text = NovelScript.simplified.convert(title).trimmingCharacters(in: .whitespacesAndNewlines)
            // "卷8", as some sources name a volume.
            if let found = text.firstMatch(of: /^卷\s*([0-9]{1,4})(?![0-9])/), let number = Int(found.1) {
                let read = finished ? number : number - 1
                if read > 0 { volume = read }
                return
            }
            // "9.1", "9.2": a chapter in parts, whole only with the next one. "9.5" is an extra after it.
            if let found = text.firstMatch(of: /^第?([0-9]{1,5})\.([0-9])(?![0-9])/), let number = Int(found.1) {
                let read = found.2 == "5" ? number : number - 1
                if read > 0 { chapter = read }
                return
            }
            guard let number = NovelChapterMatch.chapterNumber(text) else { return }
            let read = finished ? number : number - 1
            guard read > 0 else { return }
            if text.wholeMatch(of: /第[^章节回集话]{1,8}卷.*/) != nil { volume = read } else { chapter = read }
        }

        /// A novel's chapters often have names alone. Then their order is the number, headings aside; not in a book that
        /// numbers them, where one without a number is a notice or an extra.
        public init(_ chapter: NovelChapter, in chapters: [NovelChapter]?, finished: Bool) {
            self.init(title: chapter.title, finished: finished)
            guard self == Place(), NovelChapterMatch.chapterNumber(chapter.title) == nil, let chapters, chapters.count > 1 else { return }
            let readable = chapters.filter { !$0.isVolume }
            guard readable.count(where: { NovelChapterMatch.chapterNumber($0.title) != nil }) * 4 < readable.count,
                  let at = readable.firstIndex(where: { $0.index == chapter.index }) else { return }
            let read = finished ? at + 1 : at
            if read > 0 { self.chapter = read }
        }
    }

    /// What to send so that Bangumi says what was read here; nil when it has it already. It only ever moves forward, and a
    /// book its reader finished or gave up there stays so.
    static func change(from old: Collection?, to place: Place, subject: Subject) -> [String: Int]? {
        if let old, old.status == .finished || old.status == .dropped { return nil }
        var change: [String: Int] = old?.status == .reading ? [:] : ["type": Status.reading.rawValue]
        func furthest(_ read: Int?, of all: Int, past: Int) -> Int? {
            guard let read else { return nil }
            let place = all > 0 ? min(read, all) : read
            return place > past ? place : nil
        }
        if let chapter = furthest(place.chapter, of: subject.chapters, past: old?.chapter ?? 0) { change["ep_status"] = chapter }
        if let volume = furthest(place.volume, of: subject.volumes, past: old?.volume ?? 0) { change["vol_status"] = volume }
        return change.isEmpty ? nil : change
    }
}

private extension String {
    var isHan: Bool { !isEmpty && unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) } }
}

/// The signed-in account: a token the reader made on Bangumi, and the name it belongs to.
public struct BangumiUser: Codable, Sendable, Equatable {
    public var token: String
    public var username: String
    public var nickname: String
    public init(token: String, username: String, nickname: String) { self.token = token; self.username = username; self.nickname = nickname }
}

/// The account's picture, totals and the first page of each shelf.
public struct BangumiOverview: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public var id: Int
        public var title: String
        public var cover: URL?
        public var collection: Bangumi.Collection
    }
    public var avatar: URL?
    public var counts: [Bangumi.Status: Int] = [:]
    public var animeCounts: [Bangumi.Status: Int] = [:]
    public var reading: [Entry] = []
    /// Anime they are watching or plan to watch.
    public var watching: [Entry] = []
    public var toWatch: [Entry] = []
}

public protocol BangumiUserStore: Sendable {
    func load() -> BangumiUser?
    /// Nil removes it.
    func save(_ user: BangumiUser?)
}

/// The Keychain, on this device only, as Trakt's.
public struct KeychainBangumiUserStore: BangumiUserStore {
    public init() {}
    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.jo32.yingxia.bangumi", kSecAttrAccount as String: "user",
         kSecAttrSynchronizable as String: false]
    }
    public func load() -> BangumiUser? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard Keychain.copyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(BangumiUser.self, from: data)
    }
    public func save(_ user: BangumiUser?) {
        Keychain.delete(base as CFDictionary)
        guard let user, let data = try? JSONEncoder().encode(user) else { return }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = Keychain.add(item as CFDictionary, nil)
        if status != errSecSuccess { Diagnostics.shared.record(.warning, "bangumi", "keychain save failed status=\(status)") }
    }
}

public final class MemoryBangumiUserStore: BangumiUserStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: BangumiUser?
    public init(_ user: BangumiUser? = nil) { stored = user }
    public func load() -> BangumiUser? { lock.withLock { stored } }
    public func save(_ user: BangumiUser?) { lock.withLock { stored = user } }
}

/// Every call to Bangumi: finding books (no account needed), and the signed-in reader's collection.
public actor BangumiClient {
    public static let shared: BangumiClient = {
        #if DEBUG
        // Never the real account's Keychain item: signed in as `-qaBangumiUser <name>`, or signed out.
        if UserDefaults.standard.string(forKey: "qaBangumi") != nil {
            let name = UserDefaults.standard.string(forKey: "qaBangumiUser")
            return BangumiClient(store: MemoryBangumiUserStore(name.map { BangumiUser(token: "qa", username: $0, nickname: $0) }))
        }
        #endif
        return BangumiClient(scores: URL.cachesDirectory.appending(path: "bangumi-scores.json"))
    }()
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public enum Failure: LocalizedError, Equatable {
        case signedOut
        /// Bangumi doesn't take this token.
        case refused
        case server(Int)
        public var errorDescription: String? {
            switch self {
            case .signedOut: L10n.text("Not signed in to Bangumi.")
            case .refused: L10n.text("Bangumi didn't accept this token. It may be mistyped or expired.")
            case .server(let status): L10n.text("Bangumi didn't answer (%lld). Try again later.", status)
            }
        }
    }

    private let store: BangumiUserStore
    private let transport: Transport
    private var cached: BangumiUser??
    /// What each book turned out to be since launch; nil inside for one Bangumi doesn't have.
    private var found: [String: Bangumi.Subject?] = [:]
    private var finding: [String: Task<Bangumi.Subject?, Error>] = [:]

    /// `scores`: the file the covers' scores are remembered in; nil keeps them for this launch only.
    public init(store: BangumiUserStore = KeychainBangumiUserStore(), scores: URL? = nil, transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.store = store; scoreFile = scores; self.transport = transport
    }

    // MARK: Covers' scores

    struct Rated: Codable { var score: Double; var at: Date }
    private let scoreFile: URL?
    private var rated: [String: Rated]?
    private var asking = 0, failed = 0, ticket = 0
    private var line: [Int] = []
    private var restUntil = Date.distantPast
    private var saving: Task<Void, Never>?
    static let scoreAge: TimeInterval = 7 * 24 * 3600, scoreLimit = 4000, asksAtOnce = 4

    /// A cover's score; 0 when Bangumi has none. Remembered for a week, four asked for at a time in the order they came, and
    /// after three failures in a row none for half a minute: a page of covers must not flood Bangumi. Cancelled with the cover that wanted it, while it still waits.
    public func score(_ book: ReadingCommunity.Book) async throws -> Double {
        let key = book.key
        if let known = known(key) { return known }
        ticket += 1
        let mine = ticket
        line.append(mine)
        do {
            defer { line.removeAll { $0 == mine } }
            while asking >= Self.asksAtOnce || line.first != mine { try await Task.sleep(for: .milliseconds(60)) }
        }
        if let known = known(key) { return known }
        guard Date() >= restUntil else { throw Failure.server(0) }
        asking += 1
        defer { asking -= 1 }
        do {
            let score = try await subject(book)?.score ?? 0
            rated?[key] = Rated(score: score, at: Date())
            saveScores()
            failed = 0
            return score
        } catch {
            failed += 1
            if failed >= 3 { failed = 0; restUntil = Date().addingTimeInterval(30) }
            throw error
        }
    }
    private func known(_ key: String) -> Double? {
        if rated == nil {
            let kept = scoreFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Rated].self, from: $0) } ?? [:]
            rated = kept.filter { Date().timeIntervalSince($0.value.at) < Self.scoreAge }
        }
        if let subject = found[key] { return subject?.score ?? 0 }
        return rated?[key]?.score
    }
    private func saveScores() {
        guard let scoreFile, saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .seconds(3))
            saving = nil
            var all = rated ?? [:]
            if all.count > Self.scoreLimit { all = Dictionary(uniqueKeysWithValues: all.sorted { $0.value.at > $1.value.at }.prefix(Self.scoreLimit).map { ($0.key, $0.value) }) }
            try? JSONEncoder().encode(all).write(to: scoreFile, options: .atomic)
        }
    }

    // MARK: The account

    public var user: BangumiUser? {
        if let cached { return cached }
        let loaded = store.load()
        cached = .some(loaded)
        return loaded
    }
    private func keep(_ user: BangumiUser?) { cached = .some(user); store.save(user) }

    /// Signs in with a token from `Bangumi.tokenPage`, once Bangumi says whose it is.
    @discardableResult
    public func signIn(token: String) async throws -> BangumiUser {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw Failure.refused }
        let (data, status) = try await call("v0/me", token: token)
        guard status == 200, let me = Self.object(data), let username = me["username"] as? String, !username.isEmpty else {
            throw (400...403).contains(status) ? Failure.refused : Failure.server(status)
        }
        let nickname = me["nickname"] as? String ?? ""
        let user = BangumiUser(token: token, username: username, nickname: nickname.isEmpty ? username : nickname)
        keep(user)
        Diagnostics.shared.record(.info, "bangumi", "signed in")
        return user
    }
    public func signOut() { keep(nil); Diagnostics.shared.record(.info, "bangumi", "signed out") }

    /// The book on Bangumi, or nil when it isn't there. Each is looked up once a launch.
    public func subject(_ book: ReadingCommunity.Book) async throws -> Bangumi.Subject? {
        let key = book.key
        if let known = found[key] { return known }
        if let running = finding[key] { return try await running.value }
        let task = Task { try await self.search(book) }
        finding[key] = task
        defer { finding[key] = nil }
        let subject = try await task.value
        found[key] = .some(subject)
        return subject
    }

    private func search(_ book: ReadingCommunity.Book) async throws -> Bangumi.Subject? {
        let body = try JSONSerialization.data(withJSONObject: ["keyword": book.title, "filter": ["type": [1]]] as [String: Any])
        let (data, status) = try await call("v0/search/subjects", query: "limit=10", method: "POST", json: body, token: nil)
        guard status == 200, let rows = Self.object(data)?["data"] as? [[String: Any]] else { throw Failure.server(status) }
        return Bangumi.match(title: book.title, author: book.author, isNovel: book.isNovel, in: rows.compactMap(Bangumi.Subject.init))
    }

    /// Where the signed-in reader is with it; nil when it isn't in their collection.
    public func collection(_ id: Int) async throws -> Bangumi.Collection? {
        guard let user else { throw Failure.signedOut }
        let name = user.username.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? user.username
        let (data, status) = try await call("v0/users/\(name)/collections/\(id)", token: user.token)
        if status == 404 { return nil }
        try check(status)
        return Self.object(data).flatMap(Bangumi.Collection.init)
    }

    /// The signed-in reader's page. A part Bangumi doesn't answer is left out.
    public func overview() async throws -> BangumiOverview {
        guard let user else { throw Failure.signedOut }
        let home = "v0/users/" + (user.username.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? user.username)
        async let person = call(home, token: user.token)
        async let reading = shelf(home, .reading, limit: 20, token: user.token)
        async let watching = shelf(home, .reading, limit: 20, anime: true, token: user.token)
        async let finished = shelf(home, .finished, limit: 1, token: user.token)
        async let planned = shelf(home, .planned, limit: 1, token: user.token)
        async let watched = shelf(home, .finished, limit: 1, anime: true, token: user.token)
        async let toWatch = shelf(home, .planned, limit: 20, anime: true, token: user.token)
        var overview = BangumiOverview()
        if let (data, status) = try? await person, status == 200, let images = Self.object(data)?["avatar"] as? [String: Any] {
            overview.avatar = (images["large"] as? String).flatMap(URL.init)
        }
        let now = try await reading
        overview.reading = now.entries
        overview.counts[.reading] = now.total
        if let watching = try? await watching { overview.watching = watching.entries; overview.animeCounts[.reading] = watching.total }
        overview.animeCounts[.finished] = try? await watched.total
        if let toWatch = try? await toWatch { overview.toWatch = toWatch.entries; overview.animeCounts[.planned] = toWatch.total }
        overview.counts[.finished] = try? await finished.total
        overview.counts[.planned] = try? await planned.total
        guard self.user == user else { throw Failure.signedOut }
        return overview
    }
    private func shelf(_ home: String, _ status: Bangumi.Status, limit: Int, anime: Bool = false, token: String) async throws -> (total: Int, entries: [BangumiOverview.Entry]) {
        let (data, answer) = try await call(home + "/collections", query: "subject_type=\(anime ? 2 : 1)&type=\(status.rawValue)&limit=\(limit)", token: token)
        // A late 401 for the previous account mustn't sign the new one out.
        guard user?.token == token else { throw Failure.signedOut }
        try check(answer)
        guard let object = Self.object(data) else { throw Failure.server(answer) }
        let entries = (object["data"] as? [[String: Any]] ?? []).compactMap { row -> BangumiOverview.Entry? in
            guard let subject = row["subject"] as? [String: Any], let id = subject["id"] as? Int, let collection = Bangumi.Collection(row) else { return nil }
            let name = subject["name_cn"] as? String ?? ""
            return .init(id: id, title: name.isEmpty ? subject["name"] as? String ?? "" : name,
                         cover: ((subject["images"] as? [String: Any])?["common"] as? String).flatMap(URL.init), collection: collection)
        }
        return (object["total"] as? Int ?? entries.count, entries)
    }

    /// Adds it to the collection, or changes only what is named in `fields`.
    func write(_ id: Int, _ fields: [String: Int], isNew: Bool) async throws {
        guard let user else { throw Failure.signedOut }
        let body = try JSONSerialization.data(withJSONObject: fields)
        let (_, status) = try await call("v0/users/-/collections/\(id)", method: isNew ? "POST" : "PATCH", json: body, token: user.token)
        try check(status)
    }

    public func set(_ id: Int, status: Bangumi.Status) async throws { try await write(id, ["type": status.rawValue], isNew: try await collection(id) == nil) }
    /// 0 takes the rating away. A book rated before it was collected counts as being read.
    public func rate(_ id: Int, _ rating: Int) async throws {
        let isNew = try await collection(id) == nil
        try await write(id, isNew ? ["type": Bangumi.Status.reading.rawValue, "rate": rating] : ["rate": rating], isNew: isNew)
    }

    /// Tells Bangumi how far a book was read. True when there is nothing left to tell: sent, there already, or not on Bangumi.
    public func read(_ book: ReadingCommunity.Book, place: Bangumi.Place) async throws -> Bool {
        guard user != nil else { throw Failure.signedOut }
        guard let subject = try await subject(book) else { return true }
        let old = try await collection(subject.id)
        guard let change = Bangumi.change(from: old, to: place, subject: subject) else { return true }
        try await write(subject.id, change, isNew: old == nil)
        return true
    }

    func check(_ status: Int) throws {
        if status == 401 {
            // Revoked on Bangumi, or a year old.
            keep(nil)
            Diagnostics.shared.record(.warning, "bangumi", "token refused, signed out")
            throw Failure.refused
        }
        guard (200..<300).contains(status) else { throw Failure.server(status) }
    }

    func call(_ path: String, query: String? = nil, method: String = "GET", json: Data? = nil, token: String?) async throws -> (Data, Int) {
        var parts = URLComponents(url: Bangumi.endpoint.appending(path: path), resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = query
        var request = URLRequest(url: parts.url!, timeoutInterval: 15)
        request.httpMethod = method
        // Bangumi asks every app to say which it is.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        request.setValue("Yingxia/\(version)", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json { request.httpBody = json; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await transport(request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    static func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
}
