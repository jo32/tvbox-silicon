import Foundation

/// The layouts to pick from on Yingxia's server (yingxia-accounts src/layouts.ts): Yingxia's own themes, and what people publish.
/// What arrives is a project like any other, run in the same sandbox after the same checks.
public enum LayoutStore {
    public struct Shot: Codable, Hashable, Sendable {
        public let page: String, url: URL
        public init(page: String, url: URL) { self.page = page; self.url = url }
    }
    public struct Origin: Codable, Hashable, Sendable { public let id: String, title: String }
    public struct Change: Codable, Hashable, Sendable { public let version: Int, notes: String, at: Double }
    public struct Layout: Codable, Hashable, Sendable, Identifiable {
        struct Words: Codable, Hashable, Sendable { let title: String?, summary: String? }
        public let id: String
        let title: String, summary: String
        /// By language, for Yingxia's own.
        let words: [String: Words]
        public let pages: [String], tags: [String], colors: [String]
        /// The SHA-256 of its source, and where its files are.
        public let source: String
        let files: URL
        public let size: Int
        public let shots: [Shot]
        public let version: Int
        /// Whether its maker lets others make their own from it.
        public let copies: Bool
        public let copyOf: Origin?
        /// Nil for Yingxia's own.
        public let person: Audience.Person?
        public let featured: Bool
        public var uses: Int, likes: Int
        /// In points; nil or 0: free.
        public let price: Int?
        /// Only for who has Pro.
        public let pro: Bool?
        public let created: Double, updated: Double
        public let history: [Change]?
        /// Of the person's own: which layout on their device it is, and that nobody else sees it now.
        public let local: String?, hidden: Bool?
        /// Of the person's own: how many bought it, and the points that brought.
        public let sold: Int?, income: Int?
        public var cost: Int { price ?? 0 }
        public var proOnly: Bool { pro == true }

        private var said: Words? { words[LayoutStore.language] ?? (LayoutStore.language.hasPrefix("zh") ? words["zh-Hans"] : nil) }
        public var name: String { said?.title.flatMap { $0.isEmpty ? nil : $0 } ?? title }
        public var about: String { said?.summary.flatMap { $0.isEmpty ? nil : $0 } ?? summary }
        /// Its web page, for others: it shows the pictures and opens the layout in the app.
        public var link: URL { LayoutStore.link(id) }
        public var drawn: [LayoutProject.Page] { pages.compactMap(LayoutProject.Page.init) }
    }
    public struct List: Codable, Sendable { public let layouts: [Layout]; public let next: Int? }
    /// `bought`: also those their makers took back since.
    public struct Mine: Codable, Sendable { public let layouts: [Layout], liked: [String], bought: [Layout]? }
    /// What a layout may cost, in points (PRICES on the server).
    public static let prices = 1...1000
    public enum Kind: String, Sendable { case themes, store }
    public enum Sort: String, CaseIterable, Sendable { case popular, new, featured }

    public enum Failure: LocalizedError, Equatable {
        /// What the server or its review has against it.
        case refused(String)
        /// Buying: the points there are, and that the price isn't what was shown.
        case tooFewPoints(balance: Int), priceChanged(Int)
        public var errorDescription: String? {
            switch self {
            case .tooFewPoints: L10n.text("You don't have enough points for this layout.")
            case .priceChanged(let price): price == 1 ? L10n.text("The price is now 1 point.") : L10n.text("The price is now %lld points.", price)
            case .refused(let reason):
                switch reason {
                case "suspended": L10n.text("This account can't publish layouts.")
                case "removed": L10n.text("This layout was taken down, so it can't be published again.")
                case "too_many_layouts": L10n.text("You have 50 layouts in the store. Take one down first.")
                case "too_large": L10n.text("The layout project is too large: 2 MB of scripts and 10 MB of pictures at most.")
                case "review_unavailable": L10n.text("Layouts are checked before others see them, and that can't be done right now. Try again later.")
                case "connection": L10n.text("The connection dropped. What was sent is kept: tap Publish to go on.")
                case "not_yours_to_sell": L10n.text("This layout has someone else's work in it, so it can't be published like this. Yours can be sold when all of it is your own.")
                case "bad_price": L10n.text("A layout can cost %lld to %lld points.", LayoutStore.prices.lowerBound, LayoutStore.prices.upperBound)
                case "not_bought": L10n.text("Buy this layout first.")
                case "pro_only": L10n.text("This layout is only for Pro members.")
                case "not_found": L10n.text("This layout isn't in the store any more.")
                case "bad_source", "bad_pages", "bad_files", "bad_shots", "bad_layout": L10n.text("The store can't take this layout.")
                default: L10n.text("This layout can't be in the store: %@", reason)
                }
            }
        }
    }

    static var language: String { L10n.locale.identifier(.bcp47).hasPrefix("zh") ? (L10n.locale.language.script == .hanTraditional ? "zh-Hant" : "zh-Hans") : L10n.locale.language.languageCode?.identifier ?? "en" }

    // MARK: Finding

    /// `pro`: also those only for who has Pro.
    public static func list(_ kind: Kind? = nil, sort: Sort = .popular, page: LayoutProject.Page? = nil, by person: String? = nil, query: String = "", offset: Int = 0, pro: Bool) async throws -> List {
        var items = [URLQueryItem(name: "sort", value: sort.rawValue), URLQueryItem(name: "paid", value: "1")]
        if pro { items.append(.init(name: "pro", value: "1")) }
        if let kind { items.append(.init(name: "kind", value: kind.rawValue)) }
        if let page { items.append(.init(name: "page", value: page.rawValue)) }
        if let person { items.append(.init(name: "by", value: person)) }
        if !query.isEmpty { items.append(.init(name: "q", value: query)) }
        if offset > 0 { items.append(.init(name: "offset", value: String(offset))) }
        // A server that has no store yet knows no such address.
        do { return try await answer("v1/layouts", items: items) } catch Failure.refused { throw AccountService.Failure.unavailable }
    }
    public static func link(_ id: String) -> URL { Audience.website.appending(path: "l/" + (id.hasPrefix("l-") ? String(id.dropFirst(2)) : id)) }
    public static func layout(_ id: String) async throws -> Layout { try await answer("v1/layouts/\(id)") }
    static func versions(_ ids: [String]) async throws -> [String: Int] {
        struct Body: Decodable { let versions: [String: Int] }
        return try await (answer("v1/layouts/versions", items: [.init(name: "ids", value: ids.joined(separator: ","))]) as Body).versions
    }
    public static func mine(token: String) async throws -> Mine { try await answer("v1/me/layouts", token: token) }

    /// Its files, whole and as they were published: each is checked against its name.
    public static func project(_ layout: Layout) async throws -> LayoutProject {
        let source = try await file(layout, layout.source + ".json", most: LayoutProject.mostCode + (256 << 10))
        guard let written = try? JSONDecoder().decode(Source.self, from: source) else { throw PlayerLayoutError.unreadable }
        let assets = try await withThrowingTaskGroup(of: (String, Data).self) { group in
            for (path, name) in written.assets ?? [:] { group.addTask { (path, try await file(layout, name, most: LayoutProject.mostPictures)) } }
            return try await group.reduce(into: [String: Data]()) { $0[$1.0] = $1.1 }
        }
        return try LayoutProject(files: written.files, assets: assets)
    }
    private static func file(_ layout: Layout, _ name: String, most: Int) async throws -> Data {
        guard !name.contains("/") else { throw PlayerLayoutError.unreadable }
        var request = URLRequest(url: layout.files.appending(path: name), timeoutInterval: 60)
        // What is sold opens for who bought it. The session goes to Yingxia's server only, whatever address the layout names.
        if let url = request.url, url.host() == AccountService.base.host(), url.scheme == AccountService.base.scheme, url.port == AccountService.base.port, let token = AccountKeychain.token() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, status) = try await send(request)
        if status == 403, (try? JSONDecoder().decode(Problem.self, from: data))?.error == "pro_only" { throw Failure.refused("pro_only") }
        if status == 402 { throw Failure.refused("not_bought") }
        guard status == 200 else { throw Failure.refused("not_found") }
        guard data.count <= most, PluginChecksum.sha256(data) == name.prefix(64) else { throw PlayerLayoutError.unreadable }
        return data
    }

    // MARK: Publishing

    struct Source: Codable { let files: [String: String]; let assets: [String: String]? }
    /// What a person says about a layout they publish. `shots` are pictures of its pages, the first of them its cover.
    public struct Listing: Sendable {
        public var title = "", summary = "", notes = "", tags: [String] = [], colors: [String] = [], copies = true, copyOf: String?
        /// In points; 0: free.
        public var price = 0
        /// Only for who has Pro.
        public var pro = false
        public var shots: [(page: LayoutProject.Page, jpeg: Data)] = []
        public init() {}
    }
    /// Everything the server is sent: the body, and the files it may ask for.
    static func parcel(_ project: LayoutProject, local: String, _ listing: Listing) throws -> (body: Data, files: [String: Data]) {
        struct File: Encodable { let name: String, size: Int }
        struct Taken: Encodable { let page: String, name: String }
        struct Body: Encodable { let local, title, summary, notes: String, tags, colors: [String], source: String, files: [File], shots: [Taken], copies: Bool, copyOf: String?, price: Int, pro: Bool }
        var files: [String: Data] = [:], texts = project.files
        // A player layout of one file is a project of one page to others.
        if !project.isFolder { texts = [LayoutProject.manifest: #"{"pages":{"player":"player.js"}}"#, "player.js": project.files["player.js"] ?? ""] }
        func add(_ data: Data, _ kind: String) -> String { let name = PluginChecksum.sha256(data) + "." + kind; files[name] = data; return name }
        let assets = project.assets.reduce(into: [String: String]()) { $0[$1.key] = add($1.value, ($1.key as NSString).pathExtension.lowercased()) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let source = String(decoding: try encoder.encode(Source(files: texts, assets: assets)), as: UTF8.self)
        let shots = listing.shots.map { Taken(page: $0.page.rawValue, name: add($0.jpeg, "jpg")) }
        let body = Body(local: local, title: listing.title, summary: listing.summary, notes: listing.notes, tags: listing.tags, colors: listing.colors, source: source,
                        files: files.map { File(name: $0.key, size: $0.value.count) }.sorted { $0.name < $1.name }, shots: shots, copies: listing.copies && listing.price == 0 && !listing.pro, copyOf: listing.copyOf, price: listing.price, pro: listing.pro)
        return (try encoder.encode(body), files)
    }
    /// Where publishing is: pictures sent of how many, then the review.
    public enum Step: Equatable, Sendable { case sending(Int, of: Int), checking }
    public static func publish(_ project: LayoutProject, local: String, _ listing: Listing, token: String, pause: Duration = .seconds(1), step: @escaping @Sendable (Step) -> Void = { _ in }) async throws -> Layout {
        struct Said: Decodable { let id: String, missing: [String]?, layout: Layout? }
        let (body, files) = try parcel(project, local: local, listing)
        for round in 0..<2 {
            if round > 0 { step(.checking) }
            // The review reads the code and looks at the pictures, which takes a while.
            let said: Said = try await again(pause) { try await answer("v1/me/layouts", method: "POST", json: body, token: token, seconds: 120) }
            if let layout = said.layout { return layout }
            var waiting = (said.missing ?? [])[...], sent = files.count - waiting.count
            step(.sending(sent, of: files.count))
            // The server keeps each picture it got, so publishing again goes on from there.
            try await withThrowingTaskGroup(of: Void.self) { group in
                func send() throws {
                    guard let name = waiting.popFirst() else { return }
                    guard let data = files[name] else { throw AccountService.Failure.failed }
                    group.addTask { try await again(pause) { try await upload(data, name, to: said.id, token: token) } }
                }
                for _ in 0..<3 { try send() }
                while try await group.next() != nil { sent += 1; step(.sending(sent, of: files.count)); try send() }
            }
        }
        throw AccountService.Failure.failed
    }
    private static func upload(_ data: Data, _ name: String, to id: String, token: String) async throws {
        var request = URLRequest(url: AccountService.base.appending(path: "v1/me/layouts/\(id)/files/\(name)"), timeoutInterval: 30)
        request.httpMethod = "PUT"; request.httpBody = data
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (answer, status) = try await send(request)
        try check(answer, status)
    }
    /// Three tries when the connection or the server fails; what the server refuses is refused.
    private static func again<T: Sendable>(_ pause: Duration, _ work: @Sendable () async throws -> T) async throws -> T {
        for n in 1...2 {
            do { return try await work() } catch AccountService.Failure.failed { try await Task.sleep(for: pause * n * n) }
        }
        do { return try await work() } catch AccountService.Failure.failed { throw Failure.refused("connection") }
    }
    public static func remove(_ id: String, token: String) async throws { let _: Done = try await answer("v1/me/layouts/\(id)", method: "DELETE", token: token) }
    /// What one of the person's own costs and who it is for, changed at once and without publishing it again.
    public static func edit(_ id: String, price: Int, pro: Bool, copies: Bool, token: String) async throws {
        struct Terms: Encodable { let price: Int, pro, copies: Bool }
        let _: Done = try await answer("v1/me/layouts/\(id)", method: "POST", json: JSONEncoder().encode(Terms(price: price, pro: pro, copies: copies)), token: token)
    }
    public static func like(_ id: String, _ on: Bool, token: String) async throws { let _: Done = try await answer("v1/me/layouts/\(id)/like", method: "POST", json: JSONEncoder().encode(["on": on]), token: token) }
    /// Pays `price`, which is what the person was shown, and answers what they have left. Once bought it costs nothing again.
    public static func buy(_ id: String, price: Int, token: String) async throws -> Int {
        struct Paid: Decodable { let balance: Int }
        return try await (answer("v1/me/layouts/\(id)/buy", method: "POST", json: JSONEncoder().encode(["price": price]), token: token) as Paid).balance
    }
    /// Counts someone who uses it.
    public static func used(_ id: String, token: String) async throws { let _: Done = try await answer("v1/me/layouts/\(id)/use", method: "POST", json: Data("{}".utf8), token: token) }
    public static func report(_ id: String, _ reason: String, token: String) async throws { let _: Done = try await answer("v1/layouts/\(id)/report", method: "POST", json: JSONEncoder().encode(["reason": reason]), token: token) }

    // MARK: The server

    private struct Done: Decodable {}
    private struct Problem: Decodable { let error: String, reason: String?, balance: Int?, price: Int? }
    private static func answer<T: Decodable>(_ path: String, items: [URLQueryItem] = [], method: String = "GET", json: Data? = nil, token: String? = nil, seconds: TimeInterval = 20) async throws -> T {
        var request = URLRequest(url: AccountService.base.appending(path: path).appending(queryItems: items), timeoutInterval: seconds)
        request.httpMethod = method; request.httpBody = json
        if json != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, status) = try await send(request)
        try check(data, status)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw AccountService.Failure.failed }
        return value
    }
    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request))
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() } catch { throw AccountService.Failure.failed }
    }
    private static func check(_ data: Data, _ status: Int) throws {
        guard !(200..<300).contains(status) else { return }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        switch status {
        case 401: throw AccountService.Failure.signedOut
        case 429: throw AccountService.Failure.tooMany
        case 403 where problem?.error == "not_allowed": throw Failure.refused(problem?.reason ?? "")
        case 402 where problem?.error == "not_enough_points": throw Failure.tooFewPoints(balance: problem?.balance ?? 0)
        case 409 where problem?.error == "price_changed": throw Failure.priceChanged(problem?.price ?? 0)
        case 400, 402, 403, 404, 409, 413: throw Failure.refused(problem?.error ?? "")
        case 503 where problem?.error == "review_unavailable": throw Failure.refused("review_unavailable")
        case 503: throw AccountService.Failure.unavailable
        default: throw AccountService.Failure.failed
        }
    }
}
