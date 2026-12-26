import Foundation

/// Posters for a drive's folders and videos (#880, #1465): the TMDB work a folder's or file's name finds, for Cloud
/// Files' poster layout and a drive source's cards. Kept on disk by name, so a library's wall comes back at once; asked
/// one at a time and well under the Worker's per-address limit, only for the cards on screen. Each name is a row of the
/// lookups database in Caches (`LookupDatabase`), read when a card asks: the 3,000 kept are not held in memory, and a
/// find writes its own row instead of the whole file.
public actor CloudPosters {
    public static let shared = CloudPosters()

    /// The work a name found.
    public struct Work: Codable, Hashable, Sendable {
        public let mediaType: TMDBMatch.MediaType
        public let id: Int
        public let name: String
        public let year: Int?
        public let poster: URL?
        public init(mediaType: TMDBMatch.MediaType, id: Int, name: String, year: Int?, poster: URL?) {
            self.mediaType = mediaType; self.id = id; self.name = name; self.year = year; self.poster = poster
        }
        public init(_ details: TMDBMatch.Details) {
            self.init(mediaType: details.mediaType, id: details.id, name: details.name, year: details.year, poster: details.poster)
        }
    }

    private struct Waiter {
        let id: UUID
        let key: String
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let opener: @Sendable () -> Database?
    /// Opened on first use, off the caller's thread.
    private lazy var database: Database? = opener()
    private let search: @Sendable (String) async throws -> [TMDBMatch.SearchResult]
    private let spacing: Duration
    private var running: [String: Task<Work?, Never>] = [:]
    private var pacing = false
    private var waiters: [Waiter] = []
    private var nextStart = ContinuousClock.now
    /// Entries kept; the oldest go first.
    static let limit = 3000

    /// `spacing` is the least time between two searches: about 24 a minute, under the Worker's 60, which the title pages
    /// share. `database`: where finds are kept (nil keeps none).
    init(database: @escaping @autoclosure @Sendable () -> Database? = LookupDatabase.shared, spacing: Duration = .milliseconds(2500),
         search: @escaping @Sendable (String) async throws -> [TMDBMatch.SearchResult] = { try await TMDBMatch.search($0) }) {
        opener = database
        self.spacing = spacing
        self.search = search
    }

    /// What is kept for the name, without asking: nil when it hasn't been asked (or should be asked again), `.some(nil)`
    /// when it found nothing.
    public func kept(_ name: MediaName) -> Work?? { name.isTitle ? kept(key: Self.key(name)) : nil }

    /// The work the viewer chose for a folder or video by hand (#6232), kept by the work: asked for once, by its id, never
    /// searched for by name. Nil when its details can't be had now; nothing is kept then.
    public func work(chosen type: TMDBMatch.MediaType, id: Int, season: Int?,
                     details: @Sendable (TMDBMatch.MediaType, Int, Int?) async throws -> Work = CloudPosters.details) async -> Work? {
        let key = "chosen|\(type.rawValue)|\(id)"
        if case .some(.some(let work)) = kept(key: key) { return work }
        guard TMDBMatch.enabled, let work = try? await details(type, id, season) else { return nil }
        keep(work, for: key)
        return work
    }

    @Sendable public static func details(_ type: TMDBMatch.MediaType, _ id: Int, _ season: Int?) async throws -> Work {
        Work(try await TMDBMatch.details(type, id: id, season: season))
    }

    private func kept(key: String) -> Work?? {
        guard let row = try? database?.read({ db in
            try db.query("SELECT saved, work FROM cloud_posters WHERE key = ?", [.text(key)]) { ($0.double(0), $0.data(1)) }.first
        }) else { return nil }
        let work = row.1.flatMap { try? JSONDecoder().decode(Work.self, from: $0) }
        // A find stands two months; "nothing" is asked again after a week.
        let keep: TimeInterval = work == nil ? 7 * 86400 : 60 * 86400
        return Date().timeIntervalSince1970 - row.0 < keep ? .some(work) : nil
    }

    /// The work for the name, asking TMDB when nothing is kept. Nil when nothing fits, the name isn't a title, or the
    /// caller went away (its card scrolled off) before its turn.
    public func work(for name: MediaName) async -> Work? {
        guard name.isTitle, TMDBMatch.enabled else { return nil }
        let key = Self.key(name)
        while true {
            if let kept = kept(name) { return kept }
            if let task = running[key] { return await task.value }
            guard await waitTurn(for: key, name: name) else {
                if let kept = kept(name) { return kept }
                if let task = running[key] { return await task.value }
                return nil
            }
            if let kept = kept(name) { wakeNextWaiter(); return kept }
            if let task = running[key] { wakeNextWaiter(); return await task.value }
            if Task.isCancelled { wakeNextWaiter(); return nil }
            nextStart = ContinuousClock.now + spacing
            let search = self.search
            let task = Task<Work?, Never> { [weak self] in
                do {
                    let found = Self.best(try await search(Self.query(name)), for: name)
                    await self?.keep(found, for: key)
                    return found
                } catch {
                    // Too many requests or no network: nothing is kept, and the next search waits.
                    await self?.pause(error)
                    return nil
                }
            }
            running[key] = task
            // Same-key waiters join `running[key]` at once; the next distinct title takes the pacing gate.
            wakeWaiters(for: key)
            wakeNextWaiter()
            let found = await task.value
            running[key] = nil
            return found
        }
    }

    /// Waits for this caller's turn at the pacing gate without advancing `nextStart`, so scrolled-away cards and
    /// duplicate names never leave dead slots behind.
    private func waitTurn(for key: String, name: MediaName) async -> Bool {
        while true {
            if Task.isCancelled || kept(name) != nil || running[key] != nil {
                wakeNextWaiter()
                return false
            }
            if !pacing {
                pacing = true
                while ContinuousClock.now < nextStart {
                    try? await Task.sleep(until: nextStart, clock: .continuous)
                    if Task.isCancelled || kept(name) != nil || running[key] != nil {
                        pacing = false
                        wakeNextWaiter()
                        return false
                    }
                }
                pacing = false
                return true
            }
            let id = UUID()
            let resumed = await withTaskCancellationHandler {
                await suspend(id: id, key: key)
            } onCancel: {
                Task { await self.cancelWaiter(id) }
            }
            if !resumed {
                wakeNextWaiter()
                return false
            }
        }
    }

    /// Parks the caller in `waiters`. The continuation lives in its own actor method on purpose: written inline
    /// inside `withTaskCancellationHandler`, both resolve to `nonisolated(nonsending)` overloads, and optimized builds
    /// could resume a woken waiter off this actor, which aborted ("Incorrect actor executor assumption") or raced
    /// `waiters`.
    private func suspend(id: UUID, key: String) async -> Bool {
        await withCheckedContinuation { continuation in
            enqueueWaiter(id: id, key: key, continuation: continuation)
        }
    }

    private func enqueueWaiter(id: UUID, key: String, continuation: CheckedContinuation<Bool, Never>) {
        if Task.isCancelled {
            continuation.resume(returning: false)
            return
        }
        if !pacing || running[key] != nil {
            continuation.resume(returning: true)
            return
        }
        waiters.append(Waiter(id: id, key: key, continuation: continuation))
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    private func wakeWaiters(for key: String) {
        var remaining: [Waiter] = []
        var woken: [Waiter] = []
        for waiter in waiters {
            if waiter.key == key { woken.append(waiter) } else { remaining.append(waiter) }
        }
        waiters = remaining
        for waiter in woken { waiter.continuation.resume(returning: true) }
    }

    private func wakeNextWaiter() {
        guard !pacing, !waiters.isEmpty else { return }
        waiters.removeFirst().continuation.resume(returning: true)
    }

    private func pause(_ error: Error) {
        let wait: Duration = (error as? TMDBMatch.Failure)?.message == "HTTP 429" ? .seconds(60) : .seconds(5)
        nextStart = max(nextStart, ContinuousClock.now + wait)
        Diagnostics.shared.record(.info, "files", "poster search paused: \(error.localizedDescription)")
    }

    /// Queues the row; past `limit` names, the oldest go.
    private func keep(_ work: Work?, for key: String) {
        let saved = Date().timeIntervalSince1970
        database?.writeLater { db in
            let found: Database.Value = try work.map { .blob(try JSONEncoder().encode($0)) } ?? .null
            try db.execute("INSERT OR REPLACE INTO cloud_posters(key, saved, work) VALUES (?, ?, ?)", [.text(key), .real(saved), found])
            try LookupDatabase.cap("cloud_posters", by: "saved", to: Self.limit, db)
        }
    }

    /// How many names are kept, for tests.
    func count() -> Int { (try? database?.read { try $0.scalar("SELECT count(*) FROM cloud_posters") ?? 0 }) ?? 0 }

    // MARK: Matching

    static func key(_ name: MediaName) -> String {
        [normalized(name.title), name.year.map(String.init) ?? "", name.isSeries ? "tv" : ""].joined(separator: "|")
    }

    /// The title alone: TMDB's search goes by words, and a year in the query hides works listed under another.
    static func query(_ name: MediaName) -> String { name.title }

    /// The result the name means, or nil when none is close enough to show as its poster: one whose name (or original
    /// name) is the title, in a year that fits; else, for a title that is only in Latin letters ("Sousou no Frieren",
    /// searched in Chinese), TMDB's first result when the year agrees or it is the only one.
    static func best(_ results: [TMDBMatch.SearchResult], for name: MediaName) -> Work? {
        let title = normalized(name.title)
        guard !title.isEmpty else { return nil }
        func yearScore(_ year: Int?) -> Int? {
            guard let wanted = name.year, let year else { return 0 }
            let gap = abs(wanted - year)
            return gap == 0 ? 2 : gap == 1 ? 1 : nil
        }
        var best: (score: Double, result: TMDBMatch.SearchResult)?
        for (index, result) in results.enumerated() {
            guard let years = yearScore(result.year) else { continue }
            let names = [result.name, result.originalName ?? ""].map(normalized).filter { !$0.isEmpty }
            let nameScore: Double
            if names.contains(title) { nameScore = 3 }
            else if title.count >= 2, names.contains(where: { $0.count >= 2 && ($0.hasPrefix(title) || title.hasPrefix($0)) }) { nameScore = 1 }
            else { continue }
            var score = nameScore + Double(years) - Double(index) * 0.1
            if name.isSeries { score += result.mediaType == .tv ? 1 : -1 }
            // A partial name needs a year that agrees, or it is any work that starts the same way.
            guard nameScore >= 3 || years > 0 else { continue }
            if best == nil || score > best!.score { best = (score, result) }
        }
        // A year in the name must agree; without one, only a lone result is taken.
        if best == nil, !name.title.contains(where: \.isCJK), let first = results.first,
           name.year.map { first.year == $0 } ?? (results.count == 1), !(name.isSeries && first.mediaType == .movie) {
            best = (0, first)
        }
        return best.map { Work(mediaType: $0.result.mediaType, id: $0.result.id, name: $0.result.name, year: $0.result.year, poster: $0.result.poster) }
    }

    /// Compared without case, spaces, punctuation or the difference between traditional and simplified characters.
    static func normalized(_ text: String) -> String {
        var value = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        value = value.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? value
        return String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}
