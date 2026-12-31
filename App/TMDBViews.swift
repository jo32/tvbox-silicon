import ImageIO
import SwiftUI
import TVCore

extension DoubanRating.Score {
    var label: String {
        if let season { return L10n.text("Douban Season %@", String(season)) }
        return L10n.text("Douban")
    }

    var caption: String { "\(label) \(value.formatted(.number.precision(.fractionLength(1))))" }
}

struct DoubanSubjectEditor: View {
    @Environment(\.dismiss) private var dismiss
    let current: String?
    var accepts: (DoubanRating.Match) -> Bool = { _ in true }
    let save: (DoubanRating.Match) -> Void
    @State private var input = ""
    @State private var lookupID: String?
    @State private var match: DoubanRating.Match?
    @State private var failed = false

    @FocusState private var fieldFocused: Bool

    var body: some View {
        content
            .onAppear { input = current ?? ""; fieldFocused = input.isEmpty }
            .task(id: lookupID) {
                guard let id = lookupID else { return }
                let result = try? await DoubanRating.subject(id)
                guard !Task.isCancelled else { return }
                match = result.flatMap { accepts($0) ? $0 : nil }
                failed = match == nil
                lookupID = nil
            }
    }

    private var canSearch: Bool { DoubanRating.subjectID(input) != nil && lookupID == nil }
    private func search() { if canSearch { lookupID = DoubanRating.subjectID(input) } }

    #if os(iOS)
    /// A form sheet like the app's other editors: the bare dialog the Mac uses filled a whole iPhone sheet with an
    /// unboxed field and text-only buttons (12-02).
    private var content: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("Douban link or ID"), text: $input)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit(search)
                        .focused($fieldFocused)
                        .onChange(of: input) { _, _ in match = nil; failed = false; lookupID = nil }
                } footer: {
                    Text(L10n.text("Paste the link to the title's Douban page, or the number in it."))
                }
                if lookupID != nil {
                    Section { HStack(spacing: 10) { ProgressView(); Text(L10n.text("Searching…")).foregroundStyle(.secondary) } }
                } else if let match {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.title).font(.headline)
                            if let score = match.score { Text(score.caption).font(.subheadline).foregroundStyle(.secondary) }
                            else { Text(L10n.text("This title has no Douban score yet.")).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 2)
                    }
                } else if failed {
                    Section {
                        Label(L10n.text("Could not find a matching Douban title."), systemImage: "exclamationmark.magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(L10n.text("Match Douban Title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let match {
                        Button(L10n.text("Save")) { save(match); dismiss() }
                    } else {
                        Button(L10n.text("Search"), action: search).disabled(!canSearch)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
    #else
    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("Match Douban Title")).font(.headline)
            TextField(L10n.text("Douban link or ID"), text: $input)
                .onChange(of: input) { _, _ in match = nil; failed = false; lookupID = nil }
            if let match {
                Text(match.title).font(.headline)
                if let score = match.score { Text(score.caption).foregroundStyle(.secondary) }
                else { Text(L10n.text("This title has no Douban score yet.")).foregroundStyle(.secondary) }
            } else if failed {
                Text(L10n.text("Could not find a matching Douban title.")).foregroundStyle(.secondary)
            }
            HStack {
                Button(L10n.text("Cancel")) { dismiss() }
                if let match {
                    Button(L10n.text("Save")) { save(match); dismiss() }
                } else {
                    Button(L10n.text("Search"), action: search).disabled(!canSearch)
                    if lookupID != nil { ProgressView() }
                }
            }
        }
        .padding(24)
        .frame(idealWidth: 440)
    }
    #endif
}

struct CatalogRatingTitle: Hashable, Sendable {
    let id: Int
    let type: TMDBMatch.MediaType
    let name: String
    let originalName: String
    let year: Int?
    let season: Int?

    init(_ item: TMDBCatalog.Item, season: Int? = nil, seasonYear: Int? = nil) {
        (id, type, name, originalName) = (item.id, item.mediaType, item.name, item.originalName)
        self.season = season
        year = season == nil ? item.year : seasonYear
    }

    init(_ details: TMDBMatch.Details) {
        (id, type, name, originalName, year) = (details.id, details.mediaType, details.name, details.originalName, details.year)
        season = nil
    }

    func doubanScore() async -> DoubanRating.Score? {
        await CatalogRatingLookups.shared.score(for: self)
    }

    /// What a card shows: only a score already on the device, from a title page opened before (`doubanScore()`).
    func cachedDoubanScore() -> DoubanRating.Score? {
        DoubanRating.cachedScore(tmdbID: id, mediaType: type)
    }
}

/// Keep scrolling lists from starting a burst of network calls. Visible views can share the same request.
///
/// Waiting is cancellable, the way `CloudPosters` paces its searches: a view that goes away while its title
/// queues is taken out of the queue at once, instead of staying parked until a slot frees and then spending
/// that wake-up only to notice it was cancelled — with a long queue of scrolled-past titles, every finished
/// lookup woke one dead waiter, which woke the next, and live titles waited behind all of them. Waiters for
/// a title that starts are woken together so they join that one request; before, duplicates queued behind
/// the limit and the first of them to be woken after it finished started the same lookup again.
private actor CatalogRatingLookups {
    static let shared = CatalogRatingLookups()
    private struct Waiter {
        let id: UUID
        let title: CatalogRatingTitle
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var pending: [Waiter] = []
    private var active: [CatalogRatingTitle: Task<DoubanRating.Score?, Never>] = [:]
    private let limit = 3

    func score(for title: CatalogRatingTitle) async -> DoubanRating.Score? {
        while active[title] == nil && active.count >= limit {
            // False only when this caller was cancelled while queued; it is already out of `pending`.
            guard await waitTurn(for: title) else { return nil }
        }
        guard !Task.isCancelled else { wakeWaiters(); return nil }
        if let existing = active[title] { return await existing.value }
        let task = Task<DoubanRating.Score?, Never> {
            if let season = title.season {
                guard let year = title.year else { return nil }
                return await DoubanRating.seasonScore(tmdbID: title.id, name: title.name, originalName: title.originalName,
                                                      season: season, year: year)
            }
            return await DoubanRating.score(tmdbID: title.id, mediaType: title.type, name: title.name,
                                            originalName: title.originalName, year: title.year)
        }
        active[title] = task
        // Duplicates queued for this title join it now, rather than one wake-up at a time after it ends.
        wakeWaiters()
        let score = await task.value
        active[title] = nil
        wakeWaiters()
        return score
    }

    /// Parks the caller until its title starts, a slot frees for it, or it is cancelled.
    private func waitTurn(for title: CatalogRatingTitle) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await suspend(id: id, title: title)
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// The continuation lives in its own actor method on purpose, as in `CloudPosters`: written inline inside
    /// `withTaskCancellationHandler`, both resolve to `nonisolated(nonsending)` overloads, and optimized builds
    /// could resume a woken waiter off this actor.
    private func suspend(id: UUID, title: CatalogRatingTitle) async -> Bool {
        await withCheckedContinuation { continuation in
            enqueueWaiter(id: id, title: title, continuation: continuation)
        }
    }

    private func enqueueWaiter(id: UUID, title: CatalogRatingTitle, continuation: CheckedContinuation<Bool, Never>) {
        if Task.isCancelled {
            continuation.resume(returning: false)
            return
        }
        // The title started, or a slot is free and nobody is ahead: no need to park. A free slot with a
        // queue ahead is spoken for by `wakeWaiters`, so a new arrival does not jump it.
        if active[title] != nil || (active.count < limit && pending.isEmpty) {
            continuation.resume(returning: true)
            return
        }
        pending.append(Waiter(id: id, title: title, continuation: continuation))
        wakeWaiters()
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).continuation.resume(returning: false)
        wakeWaiters()
    }

    /// Wakes every waiter whose title is already running (they join it), plus the waiters of the first
    /// queued titles that fit in the free slots — all of a title's waiters together, so its duplicates
    /// join the one request instead of queueing behind the limit and repeating it.
    private func wakeWaiters() {
        var slots = limit - active.count
        var starting: Set<CatalogRatingTitle> = []
        var woken: [Waiter] = []
        var remaining: [Waiter] = []
        for waiter in pending {
            if active[waiter.title] != nil || starting.contains(waiter.title) {
                woken.append(waiter)
            } else if slots > 0 {
                slots -= 1
                starting.insert(waiter.title)
                woken.append(waiter)
            } else {
                remaining.append(waiter)
            }
        }
        pending = remaining
        for waiter in woken { waiter.continuation.resume(returning: true) }
    }
}

/// A title's scores as logo badges on one line (`RatingBadgeRow`): TMDB's and the other sites' that came with the
/// catalog (`ExternalRatings`), and Douban's from the device.
struct CatalogRatings: View {
    let item: TMDBCatalog.Item
    /// The logos' height.
    var size: CGFloat = 13
    /// Poster cards: Douban, then IMDb (else TMDB), then Trakt, two at most.
    var compact = false
    var onPicture = false
    /// A card's facts (year, genres) on the same line before the badges (`CardFactsLine`), shown even without scores.
    var facts: [String]? = nil
    var firstFactOnly = false
    var factsColor = Color.primary.opacity(0.56)
    var badgeColor = Color.primary.opacity(0.8)
    /// The facts are cut short rather than given up for a badge (`CardFactsLine.keepsFacts`).
    var keepsFacts = false
    /// Bangumi's score, for the airing calendar's anime.
    var bangumi: Double? = nil

    var body: some View {
        // Cards read the device's scores only: a grid of them asking Douban gets the address limited (`cachedScore`).
        // Read here, not in a task: a task set it a frame after the card appeared, so every card of a rail scrolling
        // in was laid out twice.
        let douban = CatalogRatingTitle(item).cachedDoubanScore()
        let values = compact ? RatingValue.compact(tmdb: item.tmdbScore, douban: douban, external: item.ratings, bangumi: bangumi)
            : RatingValue.all(tmdb: item.tmdbScore, douban: douban, external: item.ratings, bangumi: bangumi)
        Group {
            if let facts {
                CardFactsLine(facts: facts, values: values, size: size, firstFactOnly: firstFactOnly,
                              factsColor: factsColor, badgeColor: badgeColor, keepsFacts: keepsFacts)
            } else {
                RatingBadgeRow(values: values, size: size, limit: compact ? 2 : .max, onPicture: onPicture)
            }
        }
        // A card on a title's page is another title: its badges must not open the page's own links (#8751).
        .environment(\.ratingLinkContext, nil)
        .accessibilityIdentifier("rating.\(item.key)")
    }
}

/// A video page's TMDB details (`TMDBMatch`): what this device already knows shows at once; otherwise the lookup runs
/// while the page is open and its steps show, since a title nobody opened before takes some seconds.
@MainActor @Observable final class TMDBLookup {
    enum Phase: Equatable {
        case idle, looking, matched, ambiguous, notFound, failed, off
    }
    private(set) var phase: Phase = .idle
    /// The latest step worth showing: "thinking" between steps keeps the one before.
    private(set) var step: TMDBMatch.Step = .starting
    private(set) var details: TMDBMatch.Details? { didSet { refreshDouban() } }
    /// Douban's score for the matched work.
    private(set) var douban: DoubanRating.Score?
    private var doubanFor: CatalogRatingTitle?
    @ObservationIgnored private var doubanTask: Task<Void, Never>?
    private(set) var answer: TMDBMatch.Answer?
    /// The viewer chose the work (or "none of these") for this video.
    private(set) var chosen = false
    private var key: String?
    private var request: TMDBMatch.Request?
    /// The season a drive's folder names (#6232): it goes before the one an earlier answer read from the title.
    @ObservationIgnored var namedSeason: Int?

    /// TMDB's facts line; the scores show as badges (`TMDBMatch.Details.ratingValues`).
    var facts: String { details?.facts ?? "" }

    private func refreshDouban() {
        let tag = details.map(CatalogRatingTitle.init)
        guard tag != doubanFor else { return }
        doubanTask?.cancel()
        doubanFor = tag; douban = nil
        guard let tag else { return }
        doubanTask = Task { [weak self] in
            let score = await tag.doubanScore()
            if !Task.isCancelled, let self, self.doubanFor == tag {
                withAnimation(.smooth(duration: 0.3)) { self.douban = score }
            }
        }
    }

    var numbering: TMDBMatch.Numbering { answer?.match?.numbering ?? answer?.numbering ?? .season }
    /// The agent's offset counts only for the work it matched, not one the viewer picked instead.
    var offset: Int { answer?.match.flatMap { $0.id == details?.id ? $0.offset : nil } ?? 0 }
    var candidates: [TMDBMatch.Candidate] { answer?.candidates ?? [] }

    /// Not for sources whose videos aren't on TMDB: short dramas, uploads, music, audiobooks and radio (#1240).
    static func applies(to site: Site) -> Bool {
        TMDBMatch.enabled && !TMDBMatch.skipsSource(key: site.key, api: site.api)
    }

    /// What this device knows for the video: the viewer's pick, else a recent answer. False when the Worker must be asked.
    func prepare(key: String) async -> Bool {
        guard self.key != key else { return phase != .idle }
        self.key = key
        if let choice = await TMDBMatchStore.shared.choice(for: key) {
            chosen = true
            switch choice {
            case .none: phase = .notFound
            case .work(let type, let id, let season): await load(type, id: id, season: season)
            }
            return true
        }
        if let answer = await TMDBMatchStore.shared.answer(for: key) {
            show(answer)
            // Details saved before "you may like" was added lack it; a movie fetches its details again just for that.
            if let match = answer.match, match.mediaType == .tv || answer.details?.recommendations == nil { refreshDetails(match, key: key) }
            return true
        }
        return false
    }

    /// A series gets new episodes, and so does the source: a kept answer shows at once, and the series' details are
    /// fetched again behind it, so the new episodes line up too. A movie's don't change; one is fetched again only when
    /// its saved details have no "you may like".
    private func refreshDetails(_ match: TMDBMatch.Match, key: String) {
        Task {
            guard let fresh = try? await TMDBMatch.details(match.mediaType, id: match.id, season: match.season),
                  self.key == key, !chosen, fresh != details else { return }
            let answer = await TMDBMatchStore.shared.update(fresh, for: key)
            withAnimation(.smooth(duration: 0.35)) {
                details = fresh
                if let answer { self.answer = answer }
            }
        }
    }

    /// Asks the Worker, unless `prepare` already had an answer. Cancelled with the page; the Worker finishes anyway and
    /// keeps the answer for the next visit.
    func run(key: String, request: TMDBMatch.Request) async {
        self.request = request
        guard !(await prepare(key: key)), phase == .idle || phase == .failed else { return }
        phase = .looking; step = .starting
        do {
            let answer = try await TMDBMatch.lookup(request) { step in
                Task { @MainActor [weak self] in
                    guard let self, step != .thinking || self.step == .starting else { return }
                    withAnimation(.smooth(duration: 0.25)) { self.step = step }
                }
            }
            await TMDBMatchStore.shared.save(answer, for: key)
            withAnimation(.smooth(duration: 0.35)) { show(answer) }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { phase = .idle; return }
            // Not a failure of the page: it just shows the source's own details.
            Diagnostics.shared.record(.warning, "tmdb", "lookup failed: \(error.localizedDescription)")
            withAnimation { phase = .failed }
        }
    }

    func choose(_ type: TMDBMatch.MediaType, id: Int, season: Int?) async {
        guard let key else { return }
        let season = type == .tv ? season ?? namedSeason ?? answer?.season ?? 1 : nil
        chosen = true
        await TMDBMatchStore.shared.choose(.work(type, id, season: season), for: key)
        if let request { Task.detached { await TMDBMatch.link(request, to: type, id: id, season: season) } }
        await load(type, id: id, season: season)
    }

    /// A video the page won't look up (AI-generated, a short drama): the page stops waiting for TMDB.
    func skip() { phase = .off }

    /// A work the page already knows (Discover's title page shows a source's episodes): its details for that season,
    /// without asking the Worker or keeping a choice for the video.
    func known(_ type: TMDBMatch.MediaType, id: Int, season: Int?) async {
        let tag = "known:\(type.rawValue):\(id):\(season ?? 0)"
        guard key != tag else { return }
        key = tag
        await load(type, id: id, season: season)
        // Cancelled with the page, or failed: the next visit asks again.
        if details == nil { key = nil }
    }

    /// "None of These": the page goes back to the source's own details, and stays so for this video.
    func reject() async {
        guard let key else { return }
        chosen = true
        await TMDBMatchStore.shared.choose(.none, for: key)
        withAnimation(.smooth(duration: 0.3)) { details = nil; phase = .notFound }
    }

    private func load(_ type: TMDBMatch.MediaType, id: Int, season: Int?) async {
        phase = .looking; step = .loading
        do {
            // A dropped connection or a busy server is tried again by itself before the page gives up on TMDB.
            let value = try await TransientRetry.retrying { try await TMDBMatch.details(type, id: id, season: season) }
            withAnimation(.smooth(duration: 0.35)) { details = value; phase = .matched }
        } catch {
            guard !Task.isCancelled else { return }
            Diagnostics.shared.record(.warning, "tmdb", "details failed: \(error.localizedDescription)")
            phase = .failed
        }
    }

    private func show(_ answer: TMDBMatch.Answer) {
        self.answer = answer
        details = answer.details
        phase = switch answer.status {
        case .matched: answer.details == nil ? .failed : .matched
        case .ambiguous: answer.candidates.isEmpty ? .notFound : .ambiguous
        case .notFound: .notFound
        }
    }

    /// TMDB's episode for each of the line's episodes, when the season lines up. A line none of whose names line up takes
    /// them from the video's other lines (`all`, every line's episodes), by the number each name states (#8564).
    func episodes(_ items: [Episode], among all: [Episode] = []) -> [Episode.ID: TMDBMatch.EpisodeInfo] {
        guard let details, details.season != nil else { return [:] }
        let names = items.map(\.name)
        var mapped = details.episodes(for: names, numbering: numbering, offset: offset)
        if all.count > items.count, mapped.allSatisfy({ $0 == nil }) {
            mapped = details.episodes(for: names, sharing: sharedEpisodes(all, details: details))
        }
        var result: [Episode.ID: TMDBMatch.EpisodeInfo] = [:]
        for (episode, info) in zip(items, mapped) { result[episode.id] = info }
        return result
    }

    /// `numberedEpisodes` of the video's lines, worked out once: a page asks with every redraw, and a drive's lines can hold
    /// hundreds of names.
    @ObservationIgnored private var shared: (lines: [Episode.ID], details: TMDBMatch.Details, numbering: TMDBMatch.Numbering, offset: Int,
                                             episodes: [Int: TMDBMatch.EpisodeInfo])?

    private func sharedEpisodes(_ all: [Episode], details: TMDBMatch.Details) -> [Int: TMDBMatch.EpisodeInfo] {
        let lines = all.map(\.id)
        if let shared, shared.lines == lines, shared.details == details, shared.numbering == numbering, shared.offset == offset { return shared.episodes }
        let names = Dictionary(grouping: all, by: \.flag).sorted { $0.key < $1.key }.map { $0.value.map(\.name) }
        let episodes = details.numberedEpisodes(in: names, numbering: numbering, offset: offset)
        shared = (lines, details, numbering, offset, episodes)
        return episodes
    }

    /// TMDB's episodes for picture tiles: when TMDB lined up any of the line's episodes and has a picture to
    /// show (#6537). An episode without its own still (TMDB is often days behind on a show still airing, and many
    /// shows have none) shows the show's backdrop with its number, as other players do. Empty for the small chips.
    func episodeTiles(_ items: [Episode], among all: [Episode] = []) -> [Episode.ID: TMDBMatch.EpisodeInfo] {
        let mapped = episodes(items, among: all)
        guard TMDBMatch.showsEpisodeTiles(itemCount: items.count, mappedCount: mapped.count,
                                          hasPicture: mapped.values.contains(where: { $0.still != nil }) || !episodeBackdrops.isEmpty)
        else { return [:] }
        return mapped
    }

    /// The show's own pictures, for the episodes TMDB has no still for.
    var episodeBackdrops: [URL] {
        if let stills = details?.stills, !stills.isEmpty { return stills }
        return details?.backdrop.map { [$0] } ?? []
    }
}

extension TMDBMatch.Step {
    var text: String {
        switch self {
        case .starting, .thinking: L10n.text("Reading the title…")
        case .waiting: L10n.text("Someone is looking up this title right now…")
        case .loading: L10n.text("Loading details…")
        case .searching(let query): L10n.text("Searching for “%@”…", query)
        case .checking(let name, let year):
            if let name, let year { L10n.text("Checking %@ (%lld)…", name, year) }
            else if let name { L10n.text("Checking %@…", name) }
            else { L10n.text("Checking a result…") }
        case .season(let number): L10n.text("Lining up episodes of season %lld…", number)
        }
    }
}

extension TMDBMatch.Details {
    /// Year, genres and length (or seasons and episodes); the scores show as badges beside it (`ratingValues`).
    var facts: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: " / ")) }
        if mediaType == .tv {
            let count = seasons.filter { $0.number > 0 }.count
            if count > 1 { parts.append(L10n.text("%lld Seasons", count)) }
            // How long the series is, all seasons together (#9437).
            let episodes = totalEpisodes
            if episodes > 1 { parts.append(L10n.text("%lld episodes", episodes)) }
        } else if let runtime, runtime > 0 {
            let minutes = Int(runtime.rounded())
            parts.append(minutes >= 60 ? L10n.text("%lldh %lldm", minutes / 60, minutes % 60) : L10n.text("%lld min", minutes))
        }
        return parts.joined(separator: " · ")
    }

    /// The season's overview when it has one (a season's story), else the work's.
    var story: String { season.map(\.overview).flatMap { $0.isEmpty ? nil : $0 } ?? overview }
}

// MARK: Lookup state

/// While the lookup runs: what it is doing. When it found several works: which one it is. When it found
/// nothing, the way to name the work by hand (#10882) — before, that picker only hung off a matched
/// title's footer and the player's skip settings, so a title the lookup missed (a netdisk folder, say)
/// had no path to a match from its own page, and its intro/outro lookup stayed unmatched with it.
struct TMDBLookupStatus: View {
    let lookup: TMDBLookup
    /// The source's title, for the manual picker's search; empty leaves the entry out.
    var title: String = ""
    @State private var choosing = false
    var body: some View {
        switch lookup.phase {
        case .looking:
            HStack(spacing: 12) {
                ProgressView().appControlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Finding this title on TMDB")).font(.subheadline.weight(.semibold))
                    Text(lookup.step.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .contentTransition(.opacity)
                        .id(lookup.step.text)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                TMDBBadge()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        case .ambiguous:
            TMDBChoices(lookup: lookup)
        case .notFound, .failed:
            if !title.isEmpty {
                HStack(spacing: 12) {
                    Text(L10n.text("This title isn't matched to TMDB yet."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.text("Match This Title…")) { choosing = true }
                        .accessibilityIdentifier("detail.tmdb.match")
                    TMDBBadge()
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                #if os(tvOS)
                .fullScreenCover(isPresented: $choosing) { TMDBTVPicker(lookup: lookup, title: title) }
                #else
                .sheet(isPresented: $choosing) { TMDBPicker(lookup: lookup, title: title) }
                #endif
            }
        default:
            EmptyView()
        }
    }
}

/// "Which one is it?": the works TMDB has under this name, to choose from.
struct TMDBChoices: View {
    let lookup: TMDBLookup
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Which one is it?")).font(.headline)
                    Text(L10n.text("TMDB has more than one title like this. Choose one to see its cast, artwork and episodes."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                TMDBBadge()
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: TMDBMetrics.spacing) {
                    ForEach(lookup.candidates) { candidate in
                        Button { Task { await lookup.choose(candidate.mediaType, id: candidate.id, season: nil) } } label: {
                            TMDBCandidateTile(candidate: candidate)
                        }
                        .tmdbCardButton()
                    }
                    Button { Task { await lookup.reject() } } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "xmark").font(.title3.weight(.semibold))
                            Text(L10n.text("None of These")).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: TMDBMetrics.candidate, height: TMDBMetrics.candidate * 1.5)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .panelCardButton(cornerRadius: 10)
                }
                .padding(.vertical, TMDBMetrics.focusRoom)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
        .padding(14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct TMDBCandidateTile: View {
    let name: String
    let year: Int?
    let mediaType: TMDBMatch.MediaType
    let poster: URL?
    init(candidate: TMDBMatch.Candidate) {
        self.init(name: candidate.name, year: candidate.year, mediaType: candidate.mediaType, poster: candidate.poster)
    }
    init(name: String, year: Int?, mediaType: TMDBMatch.MediaType, poster: URL?) {
        self.name = name; self.year = year; self.mediaType = mediaType; self.poster = poster
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: poster)
                .frame(width: TMDBMetrics.candidate, height: TMDBMetrics.candidate * 1.5)
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(name).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading).cardCaption()
            Text([year.map(String.init), L10n.text(mediaType == .tv ? "TV Series" : "Movie")].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).cardCaption()
        }
        .frame(width: TMDBMetrics.candidate, alignment: .leading)
        .foregroundStyle(.primary)
    }
}

/// TMDB's name for what the details come from, in its colors.
struct TMDBBadge: View {
    var body: some View {
        Text("TMDB")
            .font(.system(size: TMDBMetrics.badge, weight: .heavy, design: .rounded))
            .foregroundStyle(LinearGradient(colors: [Color(red: 0.56, green: 0.81, blue: 0.63), Color(red: 0.00, green: 0.71, blue: 0.89)],
                                            startPoint: .leading, endPoint: .trailing))
            .accessibilityLabel("TMDB")
    }
}

enum TMDBMetrics {
    #if os(tvOS)
    static let candidate: CGFloat = 200, castPhoto: CGFloat = 110, spacing: CGFloat = 28, badge: CGFloat = 20, focusRoom: CGFloat = 24
    static let chipSpacing: CGFloat = 20
    static let episodeTile: CGFloat = 340
    #else
    static let candidate: CGFloat = 92, castPhoto: CGFloat = 64, spacing: CGFloat = 12, badge: CGFloat = 12, focusRoom: CGFloat = 0
    static let chipSpacing: CGFloat = 8
    static let episodeTile: CGFloat = 200
    #endif
}

extension View {
    @ViewBuilder func tmdbCardButton() -> some View {
        #if os(tvOS)
        // The cards' focus plate: borderless only grew the focused tile a little, too little to see which one it was.
        cardButton()
        #else
        buttonStyle(.plain)
        #endif
    }
}

// MARK: Matched

/// Who's in it, or who made it: round photos with the character or job under each name. A person TMDB knows opens
/// their credits, as on Discover's title page (#505).
struct TMDBPeopleRow: View {
    let title: String
    let people: [TMDBMatch.Person]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TMDBMetrics.spacing) {
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        if let id = person.id {
                            RouteLink { DiscoverPersonView(id: id, name: person.name, profile: person.profile) } label: { card(person) }
                                .castButton()
                                .accessibilityIdentifier("tmdb.person.\(id)")
                        } else {
                            card(person)
                        }
                    }
                }
                .padding(.vertical, TMDBMetrics.focusRoom)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }

    private func card(_ person: TMDBMatch.Person) -> some View {
        VStack(spacing: 6) {
            #if os(tvOS)
            // As Discover's cast on Apple TV: the photo lifts on focus and the names move down with it.
            PosterImage(url: person.profile, symbol: "person.fill")
                .frame(width: TMDBMetrics.castPhoto, height: TMDBMetrics.castPhoto)
                .posterClip(Circle())
            VStack(spacing: 6) { names(person) }.cardCaption()
            #else
            PosterImage(url: person.profile, symbol: "person.fill")
                .frame(width: TMDBMetrics.castPhoto, height: TMDBMetrics.castPhoto)
                .clipShape(Circle())
            names(person)
            #endif
        }
        .frame(width: TMDBMetrics.castPhoto + 16)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func names(_ person: TMDBMatch.Person) -> some View {
        Text(ContentText.display(person.name)).font(.caption.weight(.semibold)).lineLimit(1)
        if let role = person.role { Text(ContentText.display(role)).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
    }
}

private extension View {
    @ViewBuilder func castButton() -> some View {
        #if os(tvOS)
        cardButton(.circle)
        #else
        buttonStyle(.plain)
        #endif
    }
}

/// The work's genres; each opens Discover's list of that genre, as on Discover's title page.
struct TMDBGenreRow: View {
    let details: TMDBMatch.Details
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Genres")).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(spacing: TMDBMetrics.chipSpacing) {
                    if let genres = details.genreItems, !genres.isEmpty {
                        ForEach(genres) { genre in
                            RouteLink { DiscoverBrowseView(title: genre.name, filter: .genre(genre.id, type: details.mediaType)) } label: { chip(genre.name) }
                                #if os(tvOS)
                                .buttonStyle(DiscoverTVChipStyle(active: false))
                                #else
                                .buttonStyle(.plain)
                                #endif
                                .accessibilityIdentifier("tmdb.genre.\(genre.id)")
                        }
                    } else {
                        // Details saved before genres had ids: names only.
                        ForEach(details.genres, id: \.self) { name in
                            #if os(tvOS)
                            Text(ContentText.display(name)).font(.system(size: 26, weight: .medium)).padding(.horizontal, 30).frame(height: 62)
                                .background(.white.opacity(0.14), in: Capsule())
                            #else
                            chip(name)
                            #endif
                        }
                    }
                }
                .padding(.vertical, TMDBMetrics.focusRoom)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }

    @ViewBuilder private func chip(_ name: String) -> some View {
        #if os(tvOS)
        Text(ContentText.display(name))
        #else
        Text(ContentText.display(name)).font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 8)
            .background(.primary.opacity(0.08), in: Capsule())
        #endif
    }
}

#if !os(tvOS)
/// Who made or aired it; each opens Discover's list of that studio's or network's titles, as on Discover's title page.
struct TMDBStudioRow: View {
    let studios: [TMDBMatch.Studio]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Studios & Networks")).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TMDBMetrics.spacing) {
                    ForEach(Array(studios.enumerated()), id: \.offset) { _, studio in
                        if let id = studio.id {
                            RouteLink {
                                DiscoverBrowseView(title: studio.name, filter: .studio(id, type: studio.kind == "network" ? .tv : .movie), logo: studio.logo)
                            } label: { card(studio) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("tmdb.studio.\(id)")
                        } else {
                            card(studio)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func card(_ studio: TMDBMatch.Studio) -> some View {
        VStack(spacing: 8) {
            LogoImage(url: MetadataProxy.route(studio.logo), pixels: 256) {
                Image(systemName: "film.stack").foregroundStyle(.secondary)
            }.frame(width: 88, height: 36)
            Text(studio.name).font(.caption2).lineLimit(1)
        }
        .padding(12).frame(width: 124)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
#endif

/// TMDB's "you may like". A title here isn't from any source, so choosing one opens its Discover page, which looks for
/// it on the viewer's sources, as Discover's own "You May Like" does. It used to search them in Global Search, which
/// on a page already pushed onto Global Search changed nothing on screen: the cards seemed dead (#3507).
struct TMDBRelatedRow: View {
    let titles: [TMDBMatch.Candidate]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("You May Like")).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TMDBMetrics.spacing) {
                    ForEach(titles, id: \.key) { title in
                        RouteLink { DiscoverDetailView(item: title.catalogItem) } label: { TMDBCandidateTile(candidate: title) }
                            .tmdbCardButton()
                            .accessibilityIdentifier("tmdb.related.\(title.key)")
                    }
                }
                .padding(.vertical, TMDBMetrics.focusRoom)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }
}

#if os(iOS)
/// The same titles in the column beside an iPad's player: posters across it, row after row.
struct TMDBRelatedGrid: View {
    let titles: [TMDBMatch.Candidate]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("You May Like")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: TMDBMetrics.spacing, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                ForEach(titles, id: \.key) { title in
                    RouteLink { DiscoverDetailView(item: title.catalogItem) } label: { DiscoverTile(item: title.catalogItem) }
                        .tmdbCardButton()
                        .accessibilityIdentifier("tmdb.related.\(title.key)")
                }
            }
        }
    }
}
#endif

/// The facts that don't fit in a line: who made it, where, when, its original name.
struct TMDBInfoGrid: View {
    let details: TMDBMatch.Details
    /// The studios row above already names them.
    var studiosShown = false
    private var rows: [(String, String)] {
        var rows: [(String, String)] = []
        if !details.originalName.isEmpty, details.originalName != details.name { rows.append((L10n.text("Original Title"), details.originalName)) }
        let makers = details.crew.map { ContentText.display($0.name) }.joined(separator: "、")
        if !makers.isEmpty { rows.append((L10n.text(details.mediaType == .tv ? "Created By" : "Directed By"), makers)) }
        if !studiosShown, !details.networks.isEmpty { rows.append((L10n.text(details.mediaType == .tv ? "Network" : "Studio"), details.networks.joined(separator: "、"))) }
        if let date = details.date { rows.append((L10n.text(details.mediaType == .tv ? "First Aired" : "Released"), date)) }
        let countries = details.countries.compactMap { L10n.locale.localizedString(forRegionCode: $0) }
        if !countries.isEmpty { rows.append((L10n.text("Country or Region"), countries.joined(separator: "、"))) }
        return rows
    }
    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.text("Information")).font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 12) {
                    ForEach(rows, id: \.0) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.0).font(.caption).foregroundStyle(.secondary)
                            Text(row.1).font(.subheadline).fixedSize(horizontal: false, vertical: true).selectable()
                        }
                    }
                }
            }
        }
    }
}

/// Where the details come from, TMDB's notice, and a way to correct the match.
struct TMDBFooter: View {
    let lookup: TMDBLookup
    let title: String
    @State private var choosing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TMDBBadge()
                Text(L10n.text("Details from TMDB")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(L10n.text("Not This Title?")) { choosing = true }
                    #if os(tvOS)
                    .controlButton()
                    #else
                    .buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    #endif
            }
            Text(L10n.text("This product uses the TMDB API but is not endorsed or certified by TMDB."))
                .font(.caption2).foregroundStyle(.tertiary)
        }
        #if DEBUG
        // `-qaTMDBPicker 1` opens the picker, for screenshots.
        .task { if UserDefaults.standard.bool(forKey: "qaTMDBPicker") { choosing = true } }
        #endif
        #if os(tvOS)
        // A page of posters: a sheet with a list was a small box in the middle of the screen.
        .fullScreenCover(isPresented: $choosing) { TMDBTVPicker(lookup: lookup, title: title) }
        #else
        .sheet(isPresented: $choosing) { TMDBPicker(lookup: lookup, title: title) }
        #endif
    }
}

/// Choose the work by hand: the other candidates, a search of TMDB, or none.
struct TMDBPicker: View {
    let lookup: TMDBLookup
    /// Called for a deliberate choice, including None of These, but never for Cancel.
    let didChoose: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [TMDBMatch.SearchResult] = []
    @State private var searching = false
    @State private var selecting = false
    /// Naming the work by link or ID (#10882), for a title no search finds under the source's name.
    @State private var link = ""
    /// What a bare ID is; a link says so itself and ignores this.
    @State private var bareID: BareID = .tv
    @State private var found: TMDBMatch.Details?
    @State private var foundSeason: Int?
    /// The Douban title a pasted subject resolved to, while its TMDB results are on the page.
    @State private var doubanTitle: String?
    @State private var linkFailed = false
    @State private var resolving = false

    private enum BareID: String, CaseIterable, Identifiable {
        case tv, movie, douban
        var id: String { rawValue }
        var label: String {
            switch self {
            case .tv: L10n.text("TV Series")
            case .movie: L10n.text("Movie")
            case .douban: L10n.text("Douban")
            }
        }
    }

    init(lookup: TMDBLookup, title: String, didChoose: @escaping () -> Void = {}) {
        self.lookup = lookup
        self.didChoose = didChoose
        _query = State(initialValue: title)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(L10n.text("TMDB or Douban link or ID"), text: $link)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                        .onChange(of: link) { _, _ in found = nil; doubanTitle = nil; linkFailed = false }
                        .accessibilityIdentifier("tmdb.picker.link")
                    Picker(L10n.text("A bare ID is"), selection: $bareID) {
                        ForEach(BareID.allCases) { kind in Text(kind.label).tag(kind) }
                    }
                    .pickerStyle(.segmented)
                    Button(L10n.text("Search")) { Task { await resolveLink() } }
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || resolving)
                        .accessibilityIdentifier("tmdb.picker.link.search")
                    if resolving {
                        HStack(spacing: 10) { ProgressView(); Text(L10n.text("Searching…")).foregroundStyle(.secondary) }
                    } else if let found {
                        // What the link named, to confirm before it becomes this video's match.
                        row(name: found.name, year: found.year, type: found.mediaType, poster: found.poster) {
                            await lookup.choose(found.mediaType, id: found.id, season: foundSeason)
                        }
                    } else if linkFailed {
                        Label(L10n.text("Could not find that title. Check the link or ID."),
                              systemImage: "exclamationmark.magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L10n.text("Match by Link or ID"))
                } footer: {
                    Text(L10n.text("Paste a TMDB or Douban link, or an ID. A Douban title is looked up on TMDB for you to confirm."))
                }
                if !lookup.candidates.isEmpty && results.isEmpty {
                    Section(L10n.text("Suggestions")) {
                        ForEach(lookup.candidates) { candidate in
                            row(name: candidate.name, year: candidate.year, type: candidate.mediaType, poster: candidate.poster) {
                                await lookup.choose(candidate.mediaType, id: candidate.id, season: nil)
                            }
                        }
                    }
                }
                if !results.isEmpty {
                    Section(doubanTitle.map { L10n.text("TMDB — %@ on Douban", $0) } ?? L10n.text("TMDB")) {
                        ForEach(results) { result in
                            row(name: result.name, year: result.year, type: result.mediaType, poster: result.poster) {
                                await lookup.choose(result.mediaType, id: result.id, season: foundSeason)
                            }
                        }
                    }
                }
                Section {
                    Button(L10n.text("None of These"), role: .destructive) { select { await lookup.reject() } }
                }
            }
            #if !os(tvOS)
            .pageSearchable(text: $query, prompt: L10n.text("Search TMDB"))
            #endif
            .onSearchSubmit { Task { await search() } }
            .disabled(selecting)
            .overlay { if searching || selecting { ProgressView() } }
            .navigationTitle(L10n.text("Not This Title?"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(selecting) } }
            .task { if lookup.candidates.isEmpty { await search() } }
        }
        .interactiveDismissDisabled(selecting)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searching = true
        defer { searching = false }
        doubanTitle = nil; foundSeason = nil
        results = (try? await TMDBMatch.search(text)) ?? []
    }

    /// A pasted link or ID (#10882). A TMDB link (or a bare TMDB ID, as the picker above says) names the
    /// work itself: its details are shown to confirm, and choosing saves the same choice a candidate
    /// would, season included, so the detail page and the intro/outro lookup both take it. A Douban
    /// subject names the work on Douban only, so its title is searched on TMDB and the viewer confirms
    /// which result it is — never matched unseen, as two works can share a name. Nothing is saved until
    /// a row is tapped.
    private func resolveLink() async {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !resolving else { return }
        resolving = true
        defer { resolving = false }
        found = nil; foundSeason = nil; doubanTitle = nil; linkFailed = false
        if let reference = TMDBMatch.reference(text) {
            found = try? await TMDBMatch.details(reference.mediaType, id: reference.id, season: reference.season)
            foundSeason = reference.season
            linkFailed = found == nil
            return
        }
        let doubanID = DoubanRating.subjectID(text)
        if let doubanID, text.contains("douban") || bareID == .douban {
            guard let subject = try? await DoubanRating.subject(doubanID) else { linkFailed = true; return }
            let matches = (try? await TMDBMatch.search(subject.title)) ?? []
            results = matches.filter { $0.mediaType == subject.mediaType }
            doubanTitle = subject.title
            foundSeason = subject.season
            linkFailed = results.isEmpty
            return
        }
        if let id = Int(text), id > 0, bareID != .douban {
            let type: TMDBMatch.MediaType = bareID == .tv ? .tv : .movie
            found = try? await TMDBMatch.details(type, id: id, season: nil)
            linkFailed = found == nil
            return
        }
        linkFailed = true
    }

    /// Keep the picker open until the choice is saved: dismissing sooner can miss the recovery callback.
    private func select(_ choose: @escaping () async -> Void) {
        guard !selecting else { return }
        selecting = true
        Task { await choose(); didChoose(); dismiss() }
    }

    private func row(name: String, year: Int?, type: TMDBMatch.MediaType, poster: URL?, choose: @escaping () async -> Void) -> some View {
        Button { select(choose) } label: {
            HStack(spacing: 12) {
                PosterImage(url: poster).frame(width: 44, height: 66).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    Text([year.map(String.init), L10n.text(type == .tv ? "TV Series" : "Movie")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

#if os(tvOS)
/// Apple TV's "Not This Title?": TMDB's results for the title as posters (the lookup's suggestions first), searched again
/// as the viewer types, and None of These.
struct TMDBTVPicker: View {
    let lookup: TMDBLookup
    /// Called for a deliberate choice, including None of These, but never for Cancel, as `TMDBPicker`'s is.
    let didChoose: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [TMDBMatch.SearchResult] = []
    @State private var searching = false

    init(lookup: TMDBLookup, title: String, didChoose: @escaping () -> Void = {}) {
        self.lookup = lookup
        self.didChoose = didChoose
        _query = State(initialValue: title)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    Text(L10n.text("Not This Title?")).font(.title2.weight(.bold))
                    if !lookup.candidates.isEmpty {
                        shelf(L10n.text("Suggestions"), lookup.candidates.map { ($0.key, TMDBCandidateTile(candidate: $0), $0.mediaType, $0.id) })
                    }
                    let suggested = Set(lookup.candidates.map(\.key))
                    let others = results.filter { !suggested.contains($0.key) }
                    if !others.isEmpty {
                        shelf(L10n.text("TMDB"), others.map {
                            ($0.key, TMDBCandidateTile(name: $0.name, year: $0.year, mediaType: $0.mediaType, poster: $0.poster), $0.mediaType, $0.id)
                        })
                    } else if searching {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    HStack(spacing: 20) {
                        Button(L10n.text("None of These")) { Task { await lookup.reject(); didChoose(); dismiss() } }.controlButton()
                        Button(L10n.text("Cancel")) { dismiss() }.controlButton()
                    }
                    .tvFocusSection()
                }
                .pageContainer()
            }
            .catalogSearchable(text: $query, prompt: L10n.text("Search TMDB"))
            .screenBackdrop()
        }
        // Searches as the viewer types: the inline keyboard has no reliable submit.
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private func shelf(_ title: String, _ tiles: [(String, TMDBCandidateTile, TMDBMatch.MediaType, Int)]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: TMDBMetrics.candidate), spacing: TMDBMetrics.spacing, alignment: .top)],
                      alignment: .leading, spacing: TMDBMetrics.spacing) {
                ForEach(tiles, id: \.0) { tile in
                    Button { Task { await lookup.choose(tile.2, id: tile.3, season: nil); didChoose(); dismiss() } } label: { tile.1 }
                        .tmdbCardButton()
                }
            }
            .tvFocusSection()
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { results = []; return }
        searching = true
        defer { searching = false }
        results = (try? await TMDBMatch.search(text)) ?? []
    }
}
#endif

/// Mac and iPad, and Apple TV: TMDB's backdrop across the page, with the title (its logo when TMDB has one), the facts and
/// the page's actions over its lower edge, as in the TV app.
struct TMDBBanner<Actions: View>: View {
    let details: TMDBMatch.Details
    let backdrop: URL
    /// The words of the source's title outside TMDB's name, such as 第二季.
    let unmatched: String
    var suppliedDouban: DoubanRating.Score? = nil
    var fetchesDouban = true
    @ViewBuilder let actions: Actions
    @State private var logoAspect: CGFloat?
    @State private var rating: (CatalogRatingTitle, DoubanRating.Score)?
    var body: some View {
        let work = CatalogRatingTitle(details)
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .bottomLeading) {
                Color(white: 0.12)
                TMDBArtwork(url: backdrop, maxPixels: TMDBBannerMetrics.backdropPixels).frame(width: width, height: proxy.size.height).clipped()
                LinearGradient(stops: [.init(color: .black.opacity(0.0), location: 0.35), .init(color: .black.opacity(0.82), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.6)],
                               startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: TMDBBannerMetrics.spacing) {
                    title(width: width)
                    let score = fetchesDouban && rating?.0 == work ? rating?.1 : suppliedDouban
                    let facts = [details.facts, unmatched]
                        .filter { !$0.isEmpty }.joined(separator: " · ")
                    if !facts.isEmpty { Text(ContentText.display(facts)).font(TMDBBannerMetrics.factsFont).foregroundStyle(.white.opacity(0.85)).lineLimit(2) }
                    RatingBadgeRow(values: details.ratingValues(douban: score), size: TMDBBannerMetrics.badge)
                    if !details.tagline.isEmpty {
                        Text(ContentText.display(details.tagline)).font(TMDBBannerMetrics.factsFont.italic()).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    actions.padding(.top, 6)
                }
                .padding(TMDBBannerMetrics.inset)
                // A narrow banner (an iPad's side-by-side window) gives the title its whole width.
                .frame(maxWidth: width < 600 ? width : min(width * 0.62, TMDBBannerMetrics.textWidth), alignment: .leading)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: TMDBBannerMetrics.corner, style: .continuous))
        .task(id: work) {
            guard fetchesDouban else { return }
            let score = await work.doubanScore()
            if !Task.isCancelled { rating = score.map { (work, $0) } }
        }
    }

    @ViewBuilder private func title(width: CGFloat) -> some View {
        if let logo = details.logo {
            // The name until the logo is in, and instead of one that fails.
            let size = logoSize(width)
            TMDBArtwork(url: logo, maxPixels: 1000, fill: false, aspect: $logoAspect)
                .frame(width: logoAspect == nil ? nil : size.width, height: logoAspect == nil ? nil : size.height, alignment: .leading)
                .overlay(alignment: .leading) { if logoAspect == nil { nameText } }
                .shadow(color: .black.opacity(0.35), radius: 10)
                .accessibilityLabel(details.name)
        } else {
            nameText
        }
    }

    /// Wide logos get a width limit, tall ones a height limit.
    private func logoSize(_ width: CGFloat) -> CGSize {
        let aspect = max(logoAspect ?? 3, 0.5)
        let logoWidth = min(width * 0.36, TMDBBannerMetrics.logoHeight * aspect)
        return CGSize(width: logoWidth, height: logoWidth / aspect)
    }

    private var nameText: some View {
        Text(ContentText.display(details.name)).font(.system(size: TMDBBannerMetrics.title, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
            .shadow(color: .black.opacity(0.4), radius: 8)
    }
}

enum TMDBBannerMetrics {
    #if os(tvOS)
    static let inset: CGFloat = 48, spacing: CGFloat = 14, title: CGFloat = 60, logoHeight: CGFloat = 150, corner: CGFloat = 24
    /// The facts line fits on one line at the TV's type size.
    static let textWidth: CGFloat = 1100
    static let factsFont = Font.title3
    static let badge: CGFloat = 30
    #else
    static let inset: CGFloat = 24, spacing: CGFloat = 8, title: CGFloat = 34, logoHeight: CGFloat = 90, corner: CGFloat = 20
    static let textWidth: CGFloat = 760
    static let factsFont = Font.subheadline
    static let badge: CGFloat = 16
    #endif
    static let backdropPixels = 2400
}

/// TMDB's banner made from the source's own cover, until TMDB's backdrop is in and for titles TMDB doesn't
/// have. The same shape and type as TMDBBanner, so the page doesn't change its layout when that one fades in: a blur of
/// the cover across it, the cover itself at the trailing edge, the title and actions over the lower leading corner.
struct PosterBanner<Actions: View>: View {
    let poster: URL?
    var headers: [String: String] = [:]
    let title: String
    let subtitle: String
    /// The cover's width over height once it loads; landscape covers are common (Bilibili, short dramas).
    @Binding var aspect: CGFloat?
    @ViewBuilder let actions: Actions
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size, inset = TMDBBannerMetrics.inset
            let ratio = min(max(aspect ?? 2.0 / 3.0, 0.6), 1.8)
            // A landscape cover may take at most ~40% of the banner, so the title keeps its room.
            let artWidth = min(max(size.height - inset * 2, 60) * ratio, size.width * 0.4)
            ZStack(alignment: .bottomLeading) {
                Color(white: 0.12)
                PosterImage(url: poster, headers: headers, symbol: nil)
                    .frame(width: size.width, height: size.height).clipped()
                    .blur(radius: 40).scaleEffect(1.35)
                    .overlay(Color.black.opacity(0.35))
                LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.6)],
                               startPoint: .leading, endPoint: .trailing)
                PosterImage(url: poster, headers: headers, aspect: $aspect)
                    .frame(width: artWidth, height: artWidth / ratio)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    .padding(inset)
                    .frame(width: size.width, height: size.height, alignment: .trailing)
                VStack(alignment: .leading, spacing: TMDBBannerMetrics.spacing) {
                    Text(title).font(.system(size: TMDBBannerMetrics.title, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.4), radius: 8)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(TMDBBannerMetrics.factsFont).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    }
                    actions.padding(.top, 6)
                }
                .padding(inset)
                .frame(maxWidth: min(max(size.width - artWidth - inset * 2, 240), TMDBBannerMetrics.textWidth), alignment: .leading)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: TMDBBannerMetrics.corner, style: .continuous))
    }
}

/// An episode without a still: its number set large in italics on a soft plate (a short name, 正片, when it has no
/// number), so the tile keeps its shape and the row still reads at a glance. A long name without a number (a drive's
/// file name) is left off: the tile prints it under the picture, and set again on the plate it read as a broken image.
struct EpisodeNumberArt: View {
    let name: String
    /// Over the show's backdrop: white, on a shade that keeps it readable, at the leading edge clear of the runtime.
    var onImage = false
    @Environment(\.tileCoverSize) private var tileSize
    var body: some View {
        Group {
            if let tileSize { art(height: tileSize.height) } else { GeometryReader { proxy in art(height: proxy.size.height) } }
        }
        .accessibilityHidden(true)
    }

    private func art(height: CGFloat) -> some View {
        let number = TMDBMatch.episodeNumber(name)
        let label = number.map { String(format: "%02d", $0) } ?? (name.count <= 6 ? name : nil)
        return ZStack(alignment: onImage ? .bottomLeading : .bottomTrailing) {
            if onImage {
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.6)], startPoint: .topTrailing, endPoint: .bottomLeading)
            } else {
                LinearGradient(colors: [Color.primary.opacity(0.05), Color.primary.opacity(0.13)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if let label {
                Text(label)
                    .font(.system(size: height * (number == nil ? 0.3 : 0.62), weight: .heavy).italic())
                    .foregroundStyle(onImage ? Color.white.opacity(0.92) : Color.primary.opacity(0.78))
                    .shadow(color: .black.opacity(onImage ? 0.3 : 0), radius: 6)
                    .lineLimit(1).minimumScaleFactor(0.3)
                    .padding(.horizontal, height * 0.12).padding(.bottom, height * (number == nil ? 0.12 : 0.02))
            }
        }
    }
}

/// An episode's file under its name, 4K · 5.2G (#620): small and dimmed, in the name's colour (the accent's text on the
/// episode playing).
/// An episode with TMDB's still: the picture, TMDB's title for it and the source's name. An episode without a still
/// keeps the tile's shape, with its number over the show's backdrop, or alone when there is none.
struct TMDBEpisodeTile: View {
    let name: String
    let info: TMDBMatch.EpisodeInfo?
    /// The file's resolution and size (4K · 5.2G), after the source's name on the second line; its media badges, when
    /// on, sit on the picture instead and the line keeps the size.
    var detail: EpisodeFileInfo.Detail? = nil
    var current = false
    var loading = false
    /// nil fills the grid cell.
    var width: CGFloat? = TMDBMetrics.episodeTile
    /// The show's pictures (`TMDBLookup.episodeBackdrops`), for an episode without a still: taken in turn by episode
    /// number, so a show with several doesn't repeat one picture down the row.
    var backdrops: [URL] = []
    /// The headers `backdrops` want, when they are the source's own cover rather than TMDB's pictures.
    var backdropHeaders: [String: String] = [:]
    /// One line under the picture, TMDB's title then the name: the player's compact Episodes tab.
    var oneLine = false
    /// Two lines of TMDB's synopsis, their room kept on an episode without one: a row takes its height from its first
    /// tiles, and one with more under its picture had the picture squeezed.
    var showsOverview = false
    /// Watched, or how far it got (#7263): a checkmark before the name, or a line along the picture's foot.
    var watch: EpisodeWatchState = .unwatched
    /// The source's own name for the episode, its file name, which leads the tile when the viewer picked file names
    /// over TMDB's titles (#1981). nil keeps `name`.
    var source: String? = nil
    /// Read as the tile is drawn, so the episode list's button turns every tile at once.
    @AppStorage(EpisodeTitleStyle.key) private var titleStyle = EpisodeTitleStyle.summary.rawValue
    private var backdrop: URL? {
        guard !backdrops.isEmpty else { return nil }
        let number = max(info?.number ?? TMDBMatch.episodeNumber(name) ?? 1, 1)
        return backdrops[(number - 1) % backdrops.count]
    }
    var body: some View {
        let shownName = EpisodeLabels.displayLabel(name)
        let style = EpisodeTitleStyle.normalized(titleStyle)
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    if let still = info?.still {
                        PosterImage(url: still, symbol: "play.rectangle")
                    } else if let backdrop {
                        // Written first, so on Apple TV it's painted under the other overlays, into the lifted cover.
                        // Fitted to the tile: a backdrop fills it as before, and a portrait cover standing in for one
                        // (the player's, for a video TMDB doesn't know) shows whole over a blur of itself, not cut
                        // to its middle band.
                        PosterImage(url: backdrop, headers: backdropHeaders, symbol: "play.rectangle", shape: 16.0 / 9.0).coverOverlay { EpisodeNumberArt(name: shownName, onImage: true) }
                    } else {
                        EpisodeNumberArt(name: shownName).overlay { CoverOverlayStack() }
                    }
                }
                .coverOverlay(animated: true) { if loading { ProgressView().padding(8).background(.black.opacity(0.45), in: Circle()) } }
                // The badges bottom left, clear of the favorite's heart and the cache's mark at the top; the length
                // bottom right. One row, so badges that would run into the length give way (`MediaBadgeRow`).
                .coverOverlay(alignment: .bottom) {
                    let badges = detail?.badges ?? []
                    let runtime = info?.runtime ?? 0
                    if !badges.isEmpty || runtime > 0 {
                        HStack(alignment: .bottom, spacing: 6) {
                            // Ahead of the spacer, which would otherwise take half the free width from the badges.
                            MediaBadgeRow(badges: badges, size: MediaBadgeMetrics.poster, onPicture: true, limit: 3).layoutPriority(1)
                            Spacer(minLength: 0)
                            if runtime > 0 {
                                Text(L10n.text("%lld min", Int(runtime))).font(.caption2.weight(.semibold)).monospacedDigit()
                                    .lineLimit(1).fixedSize()
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
                            }
                        }
                        .padding(6).padding(.bottom, watch.progress == nil ? 0 : 6)
                    }
                }
                .coverOverlay(alignment: .bottom) {
                    if let progress = watch.progress { EpisodeProgressLine(progress: progress, onPicture: true).padding(.horizontal, 8).padding(.bottom, 5) }
                }
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                // The accent ring alone vanishes against a dark still in light mode, where the classic accent is
                // near-black (#2743): a white hairline under it keeps the current episode readable in both modes.
                .coverOverlay { if current {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white, lineWidth: 3)
                        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.accent, lineWidth: 2) }
                } }
            let episodeTitle = info.map { EpisodeLabels.displayLabel($0.name) }
                .flatMap { $0.isEmpty || $0 == shownName || Self.isPlaceholder($0) ? nil : $0 }
            // TMDB's scraped title is the primary line when there is one; the resource's name moves to the caption,
            // so the episode is still found by its file name. With file names picked (#1981) the two swap places.
            let lines = EpisodeTitleStyle.lines(tmdbTitle: episodeTitle, label: shownName, source: source, style: style)
            // The number leads the line where nothing else on the tile says it (#5087); a file name stands as it is.
            let number = lines.primary == (episodeTitle ?? shownName)
                ? TMDBMatch.tileNumber(oneLine ? TMDBMatch.episodeNumber(shownName) ?? info?.number : info?.number, name: shownName,
                                       titled: episodeTitle != nil, oneLine: oneLine) : nil
            let primary = [number.map { L10n.text("Episode %1$@", String($0)) }, lines.primary].compactMap { $0 }.joined(separator: " · ")
            // Not a title the first line already holds ("3. Name" over "Name"): it pushed the file's size off (#10948).
            let resourceName = lines.secondary.flatMap { lines.primary.contains($0) ? nil : $0 }
            if oneLine {
                // The number leads the line (#11262); a short label after the title only repeats it, at the end
                // where the line is cut off anyway.
                let trailing = resourceName.flatMap { name in
                    number != nil && name.count <= 8 && TMDBMatch.episodeNumber(name) == number ? nil : name
                }
                HStack(spacing: 4) {
                    if watch.isWatched { WatchedCheck(font: .caption2.weight(.bold)) }
                    Text(([primary] + [trailing].compactMap { $0 }).joined(separator: " · "))
                        .font(.caption.weight(current ? .bold : .medium)).lineLimit(1)
                        .truncationMode(style == .fileName ? .middle : .tail)
                }
                .foregroundStyle(current ? Brand.accent : watch.isWatched ? .secondary : .primary).cardCaption()
            } else {
                HStack(alignment: style == .fileName ? .firstTextBaseline : .center, spacing: 4) {
                    if watch.isWatched { WatchedCheck() }
                    if style == .fileName {
                        // Two lines on every tile, cut in the middle: a file name's tail (2160p, DV, 60fps) is what
                        // tells the copies apart, and the room kept on short names keeps a row of tiles one height.
                        Text(primary).font(.subheadline.weight(current ? .bold : .semibold))
                            .lineLimit(2, reservesSpace: true).truncationMode(.middle)
                    } else {
                        Text(primary).font(.subheadline.weight(current ? .bold : .semibold)).lineLimit(1)
                    }
                }
                .foregroundStyle(current ? Brand.accent : watch.isWatched ? .secondary : .primary).cardCaption()
                // Always a second line, so tiles in a row stay one height.
                // The source's name first: with a still there is no number on the picture, and a long detail
                // ("4K · 5.2G") mustn't push it off the line.
                let file = detail.flatMap { $0.badges.isEmpty ? $0.text : $0.size }
                let caption = [resourceName, file].compactMap { $0 }
                Text(caption.isEmpty ? " " : caption.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
                if showsOverview {
                    Text(info?.overview ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).cardCaption()
                }
            }
        }
        // What is on the picture knows its size from here, not from the layout (`tileCoverSize`).
        .environment(\.tileCoverSize, width.map { CGSize(width: $0, height: $0 * 9 / 16) })
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        // The picture is always 16:9 of the width, whatever height a row offers.
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }

    /// Whether any of a row's episodes has a synopsis, for `showsOverview`: one answer for the row keeps it even.
    static func hasOverviews(_ stills: some Collection<TMDBMatch.EpisodeInfo>) -> Bool {
        stills.contains { !$0.overview.isEmpty }
    }

    /// TMDB's stand-in for an episode it has no title for yet (第08集, Episode 8), which only repeats the number.
    static func isPlaceholder(_ name: String) -> Bool {
        TMDBMatch.isPlaceholderTitle(name)
    }
}

#if !os(tvOS)
/// An episode in the expanded picker on iPhone and iPad (#6279): every card one shape, a 16:9 cover over two lines of
/// name and one of file details, so a grid of long variety-show names keeps even rows. The cover is TMDB's still, else
/// the show's backdrop or the video's own poster with the episode's number on it, else the number on a plain plate.
/// What tells the episode from the next (第5期下, E12, an air date, `EpisodeLabels.key`) stands on the cover, so the name
/// below can be cut without hiding it.
struct EpisodePickerCard: View {
    /// The name as the picker shows it (its short label, or the source's name without the size tag).
    let name: String
    /// The source's own name, which the key is read from when the line has no short labels.
    var source: String? = nil
    /// The line's short label for the episode (第1集), when its names are file names (`EpisodeLabels.labels`).
    var label: String? = nil
    var info: TMDBMatch.EpisodeInfo? = nil
    var detail: EpisodeFileInfo.Detail? = nil
    var current = false
    var loading = false
    var downloaded = false
    /// Watched, or how far it got (#7263), as on `TMDBEpisodeTile`.
    var watch: EpisodeWatchState = .unwatched
    /// The show's pictures (`TMDBLookup.episodeBackdrops`), taken in turn by episode number as on `TMDBEpisodeTile`.
    var backdrops: [URL] = []
    /// The video's own cover, for a show TMDB doesn't know: drawn whole over a blurred fill of itself.
    var poster: URL? = nil
    var posterHeaders: [String: String] = [:]
    /// TMDB's titles or the file names first, as on `TMDBEpisodeTile` (#1981).
    @AppStorage(EpisodeTitleStyle.key) private var titleStyle = EpisodeTitleStyle.summary.rawValue

    var body: some View {
        let title = EpisodeLabels.cardName(name)
        // A short label is the key (第1集 · 4K); a line keeps a long name as its label when the name has no number.
        let key = label.flatMap { $0.count <= 16 ? EpisodeLabels.displayLabel($0) : nil } ?? EpisodeLabels.key(source ?? name)
        let tmdbTitle = info.map { EpisodeLabels.displayLabel($0.name) }
            .flatMap { $0.isEmpty || $0 == title || TMDBEpisodeTile.isPlaceholder($0) ? nil : $0 }
        let style = EpisodeTitleStyle.normalized(titleStyle)
        let lines = EpisodeTitleStyle.lines(tmdbTitle: tmdbTitle, label: title, source: source, style: style)
        // Under TMDB's title the source's name, unless it is only the key the cover already shows; under a file name,
        // TMDB's title.
        let resource = style == .fileName ? lines.secondary : tmdbTitle == nil || title == key ? nil : title
        VStack(alignment: .leading, spacing: 6) {
            cover(title: tmdbTitle ?? title, key: key)
            // Room for two lines of name and the caption whatever the name needs, so every card in the grid is one
            // height; a short name leaves the room under its caption rather than between them.
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\n").font(titleFont).lineLimit(2, reservesSpace: true)
                    Text(verbatim: " ").font(.caption)
                }
                .hidden()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if watch.isWatched { WatchedCheck() }
                        Text(lines.primary)
                            .font(titleFont)
                            .lineLimit(2)
                            // With the number on the cover the end can go; without one, the end may tell episodes apart.
                            // A file name's end (2160p, DV) always tells its copies apart.
                            .truncationMode(key == nil || style == .fileName ? .middle : .tail)
                            .multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(current ? Brand.accent : watch.isWatched ? Color.secondary : Color.primary)
                    // Under a file name, which already carries its size and quality, TMDB's title beats the details.
                    caption(resource: resource, first: style == .fileName && resource != nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private var titleFont: Font { .subheadline.weight(current ? .bold : .semibold) }

    private var backdrop: URL? {
        guard !backdrops.isEmpty else { return nil }
        let number = max(info?.number ?? TMDBMatch.episodeNumber(name) ?? 1, 1)
        return backdrops[(number - 1) % backdrops.count]
    }

    /// The big label on a cover without the episode's own picture: its key, else its number, else a short name.
    private func coverLabel(title: String, key: String?) -> String? {
        if let key { return key }
        if let number = info?.number ?? TMDBMatch.episodeNumber(title) { return String(format: "%02d", number) }
        return title.count <= 6 ? title : nil
    }

    private func cover(title: String, key: String?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let still = info?.still
        return Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let still {
                    PosterImage(url: still, symbol: "play.rectangle")
                } else if let backdrop {
                    PosterImage(url: backdrop, symbol: "play.rectangle")
                        .overlay { EpisodeCoverLabel(text: coverLabel(title: title, key: key), onImage: true) }
                } else if let poster {
                    PosterImage(url: poster, headers: posterHeaders, symbol: "play.rectangle", shape: 16.0 / 9.0)
                        .overlay { EpisodeCoverLabel(text: coverLabel(title: title, key: key), onImage: true) }
                } else {
                    EpisodeCoverLabel(text: coverLabel(title: title, key: key), onImage: false)
                }
            }
            .overlay(alignment: .bottom) {
                let runtime = info?.runtime ?? 0
                // The key on TMDB's still, which has no number of its own, unless the name under it is the key; the
                // length on the right.
                let shownKey = still != nil && key != title ? key : nil
                if shownKey != nil || runtime > 0 {
                    HStack(spacing: 6) {
                        if let shownKey { coverTag(shownKey).layoutPriority(1) }
                        Spacer(minLength: 0)
                        if runtime > 0 { coverTag(L10n.text("%lld min", Int(runtime))) }
                    }
                    .padding(6).padding(.bottom, watch.progress == nil ? 0 : 6)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = watch.progress { EpisodeProgressLine(progress: progress, onPicture: true).padding(.horizontal, 8).padding(.bottom, 5) }
            }
            .overlay { if loading { ProgressView().padding(8).background(.black.opacity(0.45), in: Circle()) } }
            .clipShape(shape)
            .overlay {
                // As on `TMDBEpisodeTile`: a white hairline under the accent ring keeps it seen on a dark picture (#2743).
                if current {
                    shape.strokeBorder(.white, lineWidth: 3).overlay { shape.strokeBorder(Brand.accent, lineWidth: 2) }
                }
            }
            .overlay(alignment: .topTrailing) { if downloaded { DownloadedBadge().padding(4) } }
    }

    private func coverTag(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
    }

    /// One line: the file's badges and size, else the source's name when TMDB's title is above it. `first` puts
    /// `resource` ahead of the details.
    @ViewBuilder private func caption(resource: String?, first: Bool = false) -> some View {
        if first, let resource {
            Text(resource).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else if let detail {
            EpisodeFileDetail(detail: detail).foregroundStyle(.secondary)
        } else if let resource {
            Text(resource).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// The episode's key or number, large on its cover: white on a shade over a picture, else on a soft plate.
private struct EpisodeCoverLabel: View {
    let text: String?
    let onImage: Bool
    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack(alignment: .bottomLeading) {
                if onImage {
                    LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                } else {
                    LinearGradient(colors: [Color.primary.opacity(0.05), Color.primary.opacity(0.13)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                if let text {
                    Text(text)
                        .font(.system(size: height * (text.count <= 3 ? 0.5 : 0.27), weight: .heavy).italic())
                        .foregroundStyle(onImage ? Color.white.opacity(0.95) : Color.primary.opacity(0.78))
                        .shadow(color: .black.opacity(onImage ? 0.3 : 0), radius: 6)
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .padding(.horizontal, height * 0.1).padding(.bottom, height * 0.05)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
#endif

/// Large TMDB artwork: backdrops at the banner's size (posters stop at 720 pixels) and logos, which are transparent.
struct TMDBArtwork: View {
    let url: URL
    var maxPixels = 1600
    /// Fills its frame (a backdrop) or fits in it (a logo).
    var fill = true
    var aspect: Binding<CGFloat?>? = nil
    /// Request headers for hosts that want them (Bilibili's covers, shown large on Apple TV's video page).
    var headers: [String: String] = [:]
    /// Called when the image cannot be loaded, so callers can fall back to text (#4564).
    var onFailure: (() -> Void)? = nil
    @State private var loaded: (url: URL, image: CGImage)?
    private static let cache: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 96
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    /// A decoded image and the size it was decoded at: a small decode must not answer a large request, or a
    /// backdrop first cached at a brand card's 100 pixels stayed blurry on the detail page that asks for 2400.
    final class Box {
        let image: CGImage
        let maxPixels: Int
        init(_ image: CGImage, maxPixels: Int) { self.image = image; self.maxPixels = maxPixels }
    }

    /// The decoded image if it is already in memory, so a lazy view reappearing draws it on its first frame.
    static func cached(_ url: URL) -> CGImage? { cache.object(forKey: url as NSURL)?.image }

    /// The cached image when it was decoded at least as large as `maxPixels`, so it can answer that request.
    private static func cached(_ url: URL, atLeast maxPixels: Int) -> CGImage? {
        guard let box = cache.object(forKey: url as NSURL), box.maxPixels >= maxPixels else { return nil }
        return box.image
    }

    private var shown: CGImage? {
        if let loaded, loaded.url == url { return loaded.image }
        return Self.cached(url)
    }

    var body: some View {
        ZStack {
            if let shown {
                Image(decorative: shown, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(url.absoluteString)|\(maxPixels)") {
            if let cached = Self.cached(url, atLeast: maxPixels) { show(cached); return }
            let decoded = await Self.load(url, maxPixels: maxPixels, headers: headers)
            guard !Task.isCancelled else { return }
            guard let decoded else { onFailure?(); return }
            withAnimation(.easeOut(duration: 0.3)) { show(decoded) }
        }
    }

    /// Drops a picture from the shared cache, so it is downloaded again.
    static func forget(_ url: URL) { cache.removeObject(forKey: url as NSURL) }

    /// Downloads and decodes `url` into the shared cache off the main thread; nil when it doesn't load.
    static func load(_ url: URL, maxPixels: Int, headers: [String: String] = [:]) async -> CGImage? {
        if let cached = cached(url, atLeast: maxPixels) { return cached }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        // A backdrop is a few megabytes; an answer far past that is not artwork to decode whole.
        guard let (data, _) = try? await MetadataProxy.data(for: request), data.count <= 32 * 1024 * 1024,
              !Task.isCancelled else { return nil }
        guard let decoded = await Task.detached(priority: .utility) { Self.decode(data, maxPixels: maxPixels) }.value else { return nil }
        // A larger decode of the same picture may have landed while this one ran: it stays, and answers here too.
        if let larger = cached(url, atLeast: maxPixels) { return larger }
        // Decoded below the size asked for, the source itself is that small: it answers every larger request too,
        // rather than downloading again on each appearance.
        let decodedAt = max(decoded.width, decoded.height) < maxPixels ? Int.max : maxPixels
        cache.setObject(Box(decoded, maxPixels: decodedAt), forKey: url as NSURL, cost: decoded.bytesPerRow * decoded.height)
        return decoded
    }

    private nonisolated static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private func show(_ decoded: CGImage) {
        loaded = (url, decoded)
        aspect?.wrappedValue = CGFloat(decoded.width) / CGFloat(max(decoded.height, 1))
    }
}
