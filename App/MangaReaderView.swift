import SwiftUI
import TVCore

/// The reading state: loaded chapters (vertical mode reads on from one into the next), where the viewer is,
/// prefetching ahead, and the saved progress.
@MainActor @Observable final class MangaReaderModel {
    struct Chapter: Identifiable {
        let index: Int
        let pages: [String]
        /// Read a while ago: its rows stay in the column, as tall as they were, without their pictures.
        var released = false
        var id: Int { index }
    }
    struct Position: Hashable {
        var chapter: Int
        var page: Int
        /// Which half of a split spread is showing, so reopening lands on the same half.
        var part: MangaPiece.Part = .whole
    }

    let comic: MangaComic
    let chapters: [MangaChapter]
    let groupEnds: [Int]
    private(set) var loaded: [Chapter] = []
    var position: Position
    /// Where to scroll or page to; the views clear it once there.
    var target: Position?
    /// Where the slider points while held. Only letting go asks the reader to move (#10446).
    var scrub: Position?
    private(set) var failure: String?
    private(set) var loadingNext = false
    /// Why the next chapter would not load in vertical mode, shown at the chapter's end with a retry:
    /// it used to fail in silence, leaving only the "Next:" heading and a vanished spinner.
    private(set) var nextFailure: String?
    /// The bounded retry state for reading on into the next chapter (#10549). A request belongs to the model, not
    /// to the chapter-end view's `.task`, which a lazy stack cancels as pages come and go.
    @ObservationIgnored private var nextAttempt = 0
    @ObservationIgnored private var nextRetryAfter: TimeInterval = 0
    @ObservationIgnored private var nextRequest: Task<Void, Never>?
    private var refreshingPages: Set<Int> = []
    /// Whether the latest chapter is still opening. While one is on screen, a slow or failed open used to show nothing at all:
    /// Next Chapter seemed to do nothing while a site made requests wait, or after it refused (#1726).
    private(set) var opening = false
    /// Which `open` is current. Chapter fetches answer in whatever order the site pleases, so a slow
    /// open (or the next chapter loading on at a chapter's end) could land after the viewer had already
    /// jumped elsewhere and put its chapter over, or after, the one now being read. Only the latest
    /// generation may write `loaded`/`position` or report its failure.
    private var generation = 0
    /// The chapter and page the last failed `open` was for, which Try Again opens.
    private var failedOpen: (chapter: Int, page: Int)?
    var mode: MangaReaderMode { didSet { MangaStore.shared.setMode(mode, for: comic) } }
    var autoAdvance = false
    /// Translating the page on screen, on request (`MangaPageTranslation`).
    let translation = MangaPageTranslation()
    /// The page on screen in colour, on request.
    let coloring = MangaPageColoring()
    /// Page shapes (width / height) as shown once known, margins trimmed, so the column doesn't jump as pages load.
    var aspects: [String: CGFloat] = [:]
    /// The pages' own shapes, before trimming: what pairing and splitting spreads go by.
    var shapes: [String: CGFloat] = [:]
    /// The width the paged reader decodes pages for, in pixels; its next pages are decoded ahead at it.
    @ObservationIgnored var pagedWidth: CGFloat = 0
    /// The width the scrolled readers decode for.
    @ObservationIgnored var stripWidth: CGFloat = 0
    /// Two facing pages show at a time.
    @ObservationIgnored var showsTwo = false
    /// The paged reader shows spreads as two halves now (a portrait view, and the setting on): the halves are decoded ahead.
    @ObservationIgnored var pagedSplit = false
    /// The target was the chapter's last page, reached going back: a split last page opens on its second half.
    @ObservationIgnored var targetFromEnd = false
    /// Pages decoded for the paged reader, the latest last: a page turned to shows at once rather than its placeholder
    /// for a moment, which flashed on every turn (#1280). A few pages, and at most `decodedBytes`.
    typealias DecodedPage = (key: String, chapter: Int, page: Int, image: CGImage, stage: MangaEnhancementQueue.Stage)
    @ObservationIgnored private var decoded: [DecodedPage] = []
    private static let decodedBytes = 160 << 20, decodedCount = 10
    /// Prefetch tasks by the page and decode they are for: turning keeps the ones still around and cancels
    /// the rest, so pages left behind don't keep downloading and decoding ahead of the ones now around.
    @ObservationIgnored private var prefetchTasks: [String: Task<Void, Never>] = [:]
    /// Keys of those tasks that have finished, so one whose page was evicted since can be run again
    /// rather than kept for a decode that is no longer there.
    @ObservationIgnored private var prefetchDone: Set<String> = []
    /// Pages already rerun from a given page on screen, so a byte cap that cannot hold both
    /// neighbours cannot set them evicting and rerunning each other.
    @ObservationIgnored private var prefetchRerun: Set<String> = []
    private var saved = Date.distantPast
    private var released = Date.distantPast

    init(_ reading: MangaReading) {
        comic = reading.comic
        chapters = reading.chapters
        groupEnds = reading.groupEnds
        position = Position(chapter: reading.chapter, page: reading.page, part: reading.part.flatMap { MangaPiece.Part(rawValue: $0) } ?? .whole)
        mode = MangaStore.shared.mode(for: reading.comic)
        translation.reader = self
        coloring.reader = self
    }

    var single: Bool { chapters.isEmpty }
    func pages(_ chapter: Int) -> [String] { loaded.first { $0.index == chapter }?.pages ?? [] }
    var currentPages: [String] { pages(position.chapter) }
    func title(_ chapter: Int) -> String { chapters.indices.contains(chapter) ? chapters[chapter].title : "" }
    var hasNext: Bool { position.chapter + 1 < chapters.count }
    var hasPrevious: Bool { position.chapter > 0 }

    /// Chapter-transition diagnostics for #10683 (page jumps, a flash and a sound on entering a new
    /// chapter, after ten or twenty chapters): one line per transition, never per page, carrying the
    /// loaded window and how many released rows still lack a known shape (their placeholder height is
    /// then the 0.7 default, not the page's). No titles, addresses or source names.
    private func traceChapter(_ event: String, _ detail: String = "") {
        let released = loaded.filter(\.released)
        let unknown = released.reduce(0) { $0 + $1.pages.filter { aspects[$0] == nil }.count }
        Diagnostics.shared.record(.info, "manga.chapter",
            "chapter-state \(event) \(detail) pos=\(position.chapter)/\(position.page) pages=\(currentPages.count) " +
            "loaded=\(loaded.first?.index ?? -1)..\(loaded.last?.index ?? -1) count=\(loaded.count) " +
            "rows=\(loaded.reduce(0) { $0 + $1.pages.count }) released=\(released.count) placeUnknown=\(unknown) " +
            "gen=\(generation) mode=\(mode.rawValue) precache=\(MangaStore.shared.precacheNextChapter) " +
            "target=\(target.map { "\($0.chapter)/\($0.page)" } ?? "none") opening=\(opening) loadingNext=\(loadingNext)")
    }

    /// Opens `chapter` alone, at `page` (negative counts from the end).
    func open(_ chapter: Int, page: Int = 0, part: MangaPiece.Part = .whole) async {
        failure = nil
        failedOpen = nil
        generation += 1
        let mine = generation
        opening = true
        loadingNext = false
        nextFailure = nil
        nextRequest?.cancel()
        nextRequest = nil
        nextAttempt = 0
        nextRetryAfter = 0
        defer { if mine == generation { opening = false } }
        traceChapter("open-start", "chapter=\(chapter) page=\(page)")
        do {
            let pages = try await fetch(chapter)
            guard mine == generation else { traceChapter("open-superseded", "chapter=\(chapter)"); return }
            loaded = [Chapter(index: chapter, pages: pages)]
            let start = page < 0 ? max(0, pages.count + page) : min(page, max(0, pages.count - 1))
            position = Position(chapter: chapter, page: start, part: page < 0 || !mode.singlePage ? .whole : part)
            targetFromEnd = page < 0
            target = position
            traceChapter("open-landed", "chapter=\(chapter) start=\(start)")
            save(force: true)
            prefetch()
            precacheNextChapter(after: chapter)
        } catch is CancellationError { traceChapter("open-cancelled", "chapter=\(chapter)"); return }
        catch {
            guard mine == generation else { traceChapter("open-superseded", "chapter=\(chapter) failed=true"); return }
            traceChapter("open-failed", "chapter=\(chapter)")
            failure = error.mangaMessage
            failedOpen = (chapter, page)
        }
    }

    /// Opens again the chapter that failed to open.
    func retryOpen() async {
        let at = failedOpen ?? (position.chapter, position.page)
        await open(at.chapter, page: at.page, part: at.chapter == position.chapter && at.page == position.page ? position.part : .whole)
    }

    /// Back to the chapter on screen after a chapter failed to open.
    func dismissFailure() {
        failure = nil
        failedOpen = nil
    }

    /// Appends the next chapter, for reading on without a break.
    func loadNext() async {
        guard let last = loaded.last, last.index + 1 < chapters.count, !opening, !loadingNext else {
            traceChapter("loadNext-ignored"); return
        }
        let mine = generation
        loadingNext = true
        nextFailure = nil
        defer { if mine == generation { loadingNext = false } }
        traceChapter("loadNext-start", "from=\(last.index) to=\(last.index + 1)")
        do {
            let pages = try await fetch(last.index + 1)
            guard mine == generation, loaded.last?.index == last.index else {
                traceChapter("loadNext-superseded", "to=\(last.index + 1)"); return
            }
            nextAttempt = 0
            nextRetryAfter = 0
            loaded.append(Chapter(index: last.index + 1, pages: pages))
            traceChapter("loadNext-landed", "chapter=\(last.index + 1) pages=\(pages.count)")
            release()
            precacheNextChapter(after: last.index + 1)
        } catch is CancellationError {
            traceChapter("loadNext-cancelled", "to=\(last.index + 1)")
        } catch {
            guard mine == generation, loaded.last?.index == last.index else {
                traceChapter("loadNext-superseded", "to=\(last.index + 1) failed=true"); return
            }
            traceChapter("loadNext-failed", "to=\(last.index + 1)")
            nextFailure = error.mangaMessage
        }
    }

    /// The idempotent way the scrolling readers ask for the chapter after the last loaded one (#10549). A page
    /// coming into view, the chapter-end view, and prefetching all call this: a cancelled or refused fetch is
    /// retried with a bounded backoff instead of leaving the viewer at the end of the chapter with no way on.
    func requestNextChapter(atEnd: Bool = false) {
        guard nextRequest == nil else { return }
        // Tries used up a while ago: coming back to the chapter's end starts over.
        if atEnd, nextAttempt >= MangaChapterContinuation.maxAttempts,
           ProcessInfo.processInfo.systemUptime >= nextRetryAfter { nextAttempt = 0 }
        guard MangaChapterContinuation.shouldRequest(
            continuous: !mode.singlePage, positionChapter: position.chapter, positionPage: position.page,
            pagesInChapter: currentPages.count, lastLoaded: loaded.last?.index, chapterCount: chapters.count,
            opening: opening, loading: loadingNext, attempt: nextAttempt,
            now: ProcessInfo.processInfo.systemUptime, retryAfter: nextRetryAfter, atEnd: atEnd) else { return }
        nextRequest = Task { [weak self] in
            guard let self else { return }
            await self.performNextChapter()
        }
    }

    private func performNextChapter() async {
        let before = loaded.last?.index
        await loadNext()
        // `open` cancelled this one and started over: its state is no longer this request's to write.
        guard !Task.isCancelled else { return }
        nextRequest = nil
        if (loaded.last?.index ?? -1) > (before ?? -1) { return }
        nextAttempt += 1
        let delay = MangaChapterContinuation.retryDelay(attempt: nextAttempt)
        traceChapter("next-retry", "attempt=\(nextAttempt) delay=\(delay)")
        nextRetryAfter = ProcessInfo.processInfo.systemUptime + delay
        guard nextAttempt < MangaChapterContinuation.maxAttempts else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            // Only while the viewer is still at that chapter: one who went elsewhere asks again on getting back.
            guard let self, self.loaded.last?.index == before, self.position.chapter == before else { return }
            self.requestNextChapter(atEnd: true)
        }
    }

    /// With Pre-cache Next Chapter on, opening a chapter queues the next one in the chapter cache (#6366),
    /// through the same queue as caching by hand, so its pages are already here when reading on. A next
    /// chapter already cached, queued, paused or failed is left as it is: reading on shouldn't silently
    /// undo a pause or retry a failure. Not in incognito, which leaves no trace of what was read, and not
    /// on Apple TV, which has no chapter cache.
    private func precacheNextChapter(after chapter: Int) {
        #if !os(tvOS)
        guard MangaStore.shared.precacheNextChapter, Incognito.remembers(.manga),
              chapters.indices.contains(chapter + 1), ComicDownloadSupport.allows(comic) else { return }
        let next = chapters[chapter + 1]
        guard ComicDownloadLibrary.shared.item(comic, chapter: next.id) == nil else { return }
        traceChapter("precache-queued", "chapter=\(chapter + 1)")
        ComicDownloadLibrary.shared.download([next], of: comic, in: chapters, automatic: true)
        #endif
    }

    /// Asks the source for a chapter's page list again, forgetting the kept one: a page whose signed
    /// address expired retries against fresh addresses instead of the same dead ones for 30 minutes.
    func refreshPages(chapter: Int) async {
        guard !refreshingPages.contains(chapter), chapters.indices.contains(chapter) else { return }
        refreshingPages.insert(chapter)
        defer { refreshingPages.remove(chapter) }
        await MangaRuntime.shared.forgetPages(comic.sourceKey, comic: comic.id, chapter: chapters[chapter].id)
        guard let pages = try? await fetch(chapter, fresh: true),
              let at = loaded.firstIndex(where: { $0.index == chapter }) else { return }
        let before = loaded[at].pages.count
        loaded[at] = Chapter(index: chapter, pages: pages, released: loaded[at].released)
        traceChapter("refresh-pages", "chapter=\(chapter) pages=\(before)->\(pages.count)")
    }

    /// Long reads keep the pictures of a few chapters, not of the whole comic: the chapter being read and the two
    /// before it. Older chapters keep their rows, each as tall as its page was, so nothing below them moves. Taking
    /// a chapter out of the column instead moved every later page up by its height, and the reader, near the end of
    /// a chapter, was suddenly a chapter or more ahead (#879).
    private func release() {
        var changed: [Int] = []
        for at in loaded.indices {
            let old = loaded[at].index < position.chapter - 2
            guard loaded[at].released != old else { continue }
            loaded[at].released = old
            changed.append(loaded[at].index)
            if old { released = Date() }
        }
        if !changed.isEmpty { traceChapter("release", "changed=\(changed)") }
    }

    /// A released chapter scrolled back into view takes its pictures back. Not right after a release: a row swapped
    /// for its placeholder out of sight may report appearing.
    func restore(_ chapter: Int) {
        guard Date().timeIntervalSince(released) > 1, let at = loaded.firstIndex(where: { $0.index == chapter && $0.released }) else { return }
        loaded[at].released = false
        traceChapter("restore", "chapter=\(chapter)")
    }

    private func fetch(_ chapter: Int, fresh: Bool = false) async throws -> [String] {
        #if DEBUG
        if comic.sourceKey == MangaQA.localSource {
            if MangaQA.failingChapter == chapter {
                try await Task.sleep(for: .seconds(3))
                throw URLError(.timedOut)
            }
            try await MangaQA.waitAsASite()
            return MangaQA.localPages().map { "\($0)#\(chapter)" }
        }
        #endif
        return try await MangaRuntime.shared.pages(comic.sourceKey, comic: comic.id, chapter: chapters.indices.contains(chapter) ? chapters[chapter].id : nil, fresh: fresh)
    }

    func seen(_ position: Position) {
        guard position != self.position else { return }
        let turned = position.chapter != self.position.chapter
        let from = self.position
        self.position = position
        if turned {
            traceChapter("seen-chapter", "from=\(from.chapter)/\(from.page) to=\(position.chapter)/\(position.page) delta=\(position.chapter - from.chapter)")
            release()
        }
        save(force: false)
        prefetch()
        translation.readerMoved()
    }

    /// Downloads the pages around the viewer before they get there.
    func prefetch() {
        let pages = currentPages, chapter = position.chapter
        // Nearest first, so the pages a turn either way lands on are fetched before the ones further off.
        let chosen = MangaStore.shared.prefetchAhead, ahead = chosen == 0 ? (mode.singlePage ? 4 : 6) : chosen
        let offsets = mode.singlePage ? [1, -1, 2, -2].filter { abs($0) <= ahead } + Array(stride(from: 3, through: ahead, by: 1)) : Array(1...ahead)
        let around: [(offset: Int, url: String)] = offsets.compactMap { offset in
            let index = position.page + offset
            return pages.indices.contains(index) ? (offset, pages[index]) : nil
        }
        // The paged reader's pages around it are decoded too, so turning to them shows them at once (#1280), both halves of a
        // spread it splits.
        let width = mode.singlePage ? pagedWidth : 0, split = mode.singlePage && pagedSplit, trim = MangaStore.shared.trimsMargins
        let tag = MangaPageUpscaling.cacheTag
        var next: [String: Task<Void, Never>] = [:]
        // Done marks only matter for tasks still in the table, rerun marks only for this page.
        prefetchDone = Set(prefetchDone.filter { prefetchTasks[$0] != nil })
        prefetchRerun = Set(prefetchRerun.filter { $0.hasPrefix("\(chapter)\n\(position.page)\n") })
        for (offset, url) in around {
            // Three pages ahead and two behind are decoded; the fourth ahead is only downloaded and
            // measured. Split halves can take the window past keepDecoded's ten images, whose caps
            // then evict the farthest pages first.
            let decodes = mode.singlePage && offset <= 3
            let pageIndex = position.page + offset
            // The offset only matters as whether this page is decoded ahead, not merely downloaded.
            let taskKey = "\(chapter)\n\(url)\n\(width)\n\(split)\n\(trim)\n\(decodes)\n\(tag)"
            if let existing = prefetchTasks[taskKey] {
                // A finished task is only worth keeping while its page is still decoded: evicted since,
                // a neighbour is run again once, so turning to it does not flash. A task that has not
                // finished is still on its way to decoding it, so it is always kept, and a page further
                // off that the byte cap evicted is left to decode when turned to.
                let parts: [MangaPiece.Part] = split && MangaSpreads.isSpread(aspect: shapes[url].map(Double.init)) ? [.left, .right] : [.whole]
                let rerunKey = "\(chapter)\n\(position.page)\n\(taskKey)"
                if !prefetchDone.contains(taskKey) || !decodes || width == 0 || abs(offset) != 1
                    || shapes[url] == nil || prefetchRerun.contains(rerunKey)
                    || parts.allSatisfy({ decodedPage(url, width: width, part: $0, trim: trim) != nil }) {
                    next[taskKey] = existing
                    continue
                }
                prefetchRerun.insert(rerunKey)
                existing.cancel()
            }
            prefetchDone.remove(taskKey)
            next[taskKey] = Task(priority: mode.singlePage ? .medium : .utility) {
                defer { if !Task.isCancelled { prefetchDone.insert(taskKey) } }
                guard let data = try? await pageData(url, chapter: chapter), !Task.isCancelled else {
                    // A failed prefetch leaves the table, so the next turn can try it again.
                    if !Task.isCancelled { prefetchTasks[taskKey] = nil }
                    return
                }
                let shape = await Task.detached(priority: width > 0 ? .medium : .utility) { MangaPageRender.aspect(data) }.value
                if let shape, shapes[url] == nil { shapes[url] = CGFloat(shape) }
                guard width > 0, decodes, !Task.isCancelled else { return }
                let parts: [MangaPiece.Part] = split && MangaSpreads.isSpread(aspect: shape) ? [.left, .right] : [.whole]
                for part in parts where decodedPage(url, width: width, part: part, trim: trim) == nil {
                    guard !Task.isCancelled else { return }
                    let key = renderKey(url)
                    guard let page = await MangaDecodeGate.shared.decode(foreground: false, operation: {
                        MangaPageRender.page(data, width: width, part: part, trim: trim, key: key)
                    }), !Task.isCancelled, tag == MangaPageUpscaling.cacheTag else { return }
                    shown(page, url: url, part: part)
                    keepDecoded(page.image, url: url, chapter: chapter, page: pageIndex, width: width, part: part, trim: trim)
                    guard !Task.isCancelled else { return }
                    // Upscaled ahead too (Upscale Pages), so a page turned to is already sharp.
                    if let better = await MangaPageEnhancer.shared.enhance(page.image, width: width, tag: tag),
                       !Task.isCancelled, tag == MangaPageUpscaling.cacheTag {
                        keepDecoded(better.image, stage: better.stage, url: url, chapter: chapter, page: pageIndex, width: width, part: part, trim: trim)
                    }
                }
            }
        }
        for (key, task) in prefetchTasks where next[key] == nil { task.cancel() }
        prefetchTasks = next
        coloring.ahead()
        // Reading near a chapter's end asks for the next one through the shared, retrying request (#10549).
        requestNextChapter()
    }

    /// Stops prefetching when the reader goes away. A decode already running can't be stopped, but it keeps
    /// its gate slot until it finishes and its result is dropped.
    func cancelPrefetch() {
        prefetchTasks.values.forEach { $0.cancel() }
        prefetchTasks = [:]
    }

    func save(force: Bool) {
        guard force || Date().timeIntervalSince(saved) > 1.5 else { return }
        saved = Date()
        MangaStore.shared.record(MangaLibrary.Progress(comic: comic, chapterID: chapters.indices.contains(position.chapter) ? chapters[position.chapter].id : nil,
                                                       chapterTitle: title(position.chapter), chapterIndex: position.chapter,
                                                       chapterCount: chapters.count, page: position.page, pageCount: currentPages.count,
                                                       part: position.part == .whole ? nil : position.part.rawValue,
                                                       chaptersLeft: MangaLibrary.Progress.chaptersLeft(after: position.chapter, groupEnds: groupEnds)))
    }

    /// The chapter is finished: the reader reached its end, in the vertical reader's end break or past the paged
    /// reader's last page.
    func markChapterRead(_ chapter: Int) {
        // Reading in incognito marks nothing (#3021); a chapter marked by hand on the comic's page still is.
        guard Incognito.remembers(.manga), let id = chapterID(chapter) else { return }
        MangaStore.shared.markChapterRead(id: id, of: comic)
    }

    func chapterID(_ chapter: Int) -> String? { chapters.indices.contains(chapter) ? chapters[chapter].id : nil }

    /// A page's bytes, as its source asks for them.
    func pageData(_ url: String, chapter: Int, delayIfUncached: Duration? = nil) async throws -> Data {
        #if DEBUG
        if comic.sourceKey == MangaQA.localSource {
            try await MangaQA.waitAsASite()
            return try Data(contentsOf: URL(fileURLWithPath: String(url.prefix { $0 != "#" })))
        }
        #endif
        return try await MangaImages.shared.data(source: comic.sourceKey, url: url, kind: .page, comic: comic.id, chapter: chapterID(chapter),
                                                 delayIfUncached: delayIfUncached)
    }

    /// What a page's margins are kept under (see `MangaPageRender`).
    func renderKey(_ url: String) -> String { comic.sourceKey + "\n" + url }

    /// The address of the page at `spot`, while its chapter is loaded.
    func translationURL(_ spot: MangaTranslationPlan.Spot) -> String? {
        let pages = pages(spot.chapter)
        return pages.indices.contains(spot.page) ? pages[spot.page] : nil
    }

    /// The page at `spot` as the reader shows it, for page translation to read ahead (`MangaPageTranslation`): each part
    /// it shows (both halves of a spread the paged reader splits), at most 1440 pixels wide, decoded in prefetching's
    /// place so pages on screen go first. Nil when it can't be fetched.
    func translationPieces(_ spot: MangaTranslationPlan.Spot) async -> [(part: MangaPiece.Part, image: CGImage)]? {
        guard let url = translationURL(spot), let data = try? await pageData(url, chapter: spot.chapter) else { return nil }
        let trim = MangaStore.shared.trimsMargins, key = renderKey(url)
        let split = mode.singlePage && pagedSplit && MangaSpreads.isSpread(aspect: MangaPageRender.aspect(data))
        var pieces: [(part: MangaPiece.Part, image: CGImage)] = []
        for part in split ? [MangaPiece.Part.left, .right] : [.whole] {
            guard let page = await MangaDecodeGate.shared.decode(foreground: false, operation: {
                MangaPageRender.page(data, width: 1440, part: part, trim: trim, key: key)
            }) else { return nil }
            pieces.append((part, page.image))
        }
        return pieces
    }

    /// Notes the shapes a rendered page tells: the page's own, and as shown when it shows whole.
    func shown(_ page: MangaPageRender.Page, url: String, part: MangaPiece.Part) {
        let shape = CGFloat(page.pageAspect)
        if shapes[url] != shape { shapes[url] = shape }
        guard part == .whole else { return }
        let aspect = CGFloat(page.image.width) / CGFloat(max(page.image.height, 1))
        if aspects[url] != aspect { aspects[url] = aspect }
    }

    func decodedPage(_ url: String, width: CGFloat, part: MangaPiece.Part, trim: Bool) -> DecodedPage? {
        let key = Self.decodedKey(url, width, part, trim)
        return decoded.last { $0.key == key }
    }

    /// How many pages `page` is from the one being read, through the chapters a scrolled reader has one after another.
    func pagesAway(chapter: Int, page: Int) -> Int? {
        if chapter == position.chapter { return page - position.page }
        guard !mode.singlePage, loaded.contains(where: { $0.index == chapter }) else { return nil }
        if chapter == position.chapter + 1 { return currentPages.count - position.page + page }
        return chapter == position.chapter - 1 ? page - pages(chapter).count - position.page : nil
    }

    /// The pages so many away from the one being read, in that order, each as the parts it shows as: for AI Coloring.
    func pieces(_ away: [Int]) -> [(url: String, part: MangaPiece.Part, chapter: Int, page: Int, away: Int)] {
        let split = mode.singlePage && pagedSplit, count = currentPages.count
        return away.flatMap { away -> [(url: String, part: MangaPiece.Part, chapter: Int, page: Int, away: Int)] in
            var chapter = position.chapter, page = position.page + away
            if !mode.singlePage, count > 0 {
                if page >= count { page -= count; chapter += 1 } else if page < 0 { chapter -= 1; page += pages(chapter).count }
            }
            let pages = pages(chapter)
            guard pages.indices.contains(page) else { return [] }
            let url = pages[page]
            // Halves or whole isn't known until its shape is.
            if split, shapes[url] == nil { return [] }
            guard split, MangaSpreads.isSpread(aspect: shapes[url].map(Double.init)) else { return [(url, .whole, chapter, page, away)] }
            return (mode == .rightToLeft ? [MangaPiece.Part.right, .left] : [.left, .right]).map { (url, $0, chapter, page, away) }
        }
    }

    /// The width pages are decoded for now; 0 until the reader is laid out.
    var pictureWidth: CGFloat { mode.singlePage ? pagedWidth : stripWidth }

    /// A page's picture at the size the reader shows it: decoded already, or decoded now after the pages on screen, and not kept.
    func picture(_ url: String, part: MangaPiece.Part, chapter: Int) async -> CGImage? {
        let width = pictureWidth, trim = MangaStore.shared.trimsMargins, key = renderKey(url)
        guard width > 0 else { return nil }
        if mode.singlePage, let kept = decodedPage(url, width: width, part: part, trim: trim) { return kept.image }
        guard let data = try? await pageData(url, chapter: chapter) else { return nil }
        return await MangaDecodeGate.shared.decode(foreground: false) { MangaPageRender.page(data, width: width, part: part, trim: trim, key: key)?.image }
    }

    func keepDecoded(_ image: CGImage, stage: MangaEnhancementQueue.Stage = .original, url: String, chapter: Int, page: Int, width: CGFloat, part: MangaPiece.Part, trim: Bool) {
        let key = Self.decodedKey(url, width, part, trim)
        decoded.removeAll { $0.key == key }
        decoded.append((key, chapter, page, image, stage))
        var bytes = decoded.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        while decoded.count > 1, decoded.count > Self.decodedCount || bytes > Self.decodedBytes {
            // Farthest from the page on screen goes first, the oldest of those: prefetching both ways,
            // the nearest pages were decoded first and would otherwise be evicted first. A page that
            // can't be shown again (another chapter, width, trim or upscaling, or whole before it
            // turned out to be a spread the reader splits) is farthest of all.
            func distance(_ entry: DecodedPage) -> Int {
                let fields = entry.key.split(separator: "|", maxSplits: 4)
                guard entry.chapter == position.chapter, fields.count == 5,
                      String(fields[0]) == "\(Int(mode.singlePage ? pagedWidth : 0))",
                      String(fields[2]) == "\(MangaStore.shared.trimsMargins)",
                      String(fields[3]) == MangaPageUpscaling.cacheTag,
                      !(mode.singlePage && pagedSplit && String(fields[1]) == MangaPiece.Part.whole.rawValue
                        && MangaSpreads.isSpread(aspect: shapes[String(fields[4])].map(Double.init)))
                else { return .max }
                return abs(entry.page - position.page)
            }
            var victim = decoded.startIndex
            for index in decoded.indices.dropFirst() where distance(decoded[index]) > distance(decoded[victim]) {
                victim = index
            }
            bytes -= decoded[victim].image.bytesPerRow * decoded[victim].image.height
            decoded.remove(at: victim)
        }
    }

    /// Pages upscaled with one choice aren't the ones another wants (Upscale Pages).
    private static func decodedKey(_ url: String, _ width: CGFloat, _ part: MangaPiece.Part, _ trim: Bool) -> String {
        "\(Int(width))|\(part.rawValue)|\(trim)|\(MangaPageUpscaling.cacheTag)|\(url)"
    }
}

/// Bitmap decodes for manga pages and the detail hero, at most two at once (#5086). Prefetching takes only
/// one of the two places, so a page on screen never waits behind two pages nobody has reached; foreground
/// decodes also go before queued prefetches. Cancelling while queued removes the decode before it starts.
/// A decode already running is synchronous ImageIO work and can't be stopped, so it keeps its place until
/// it finishes even if its waiter has gone.
actor MangaDecodeGate {
    static let shared = MangaDecodeGate()

    private struct Waiter {
        let id: UUID
        let foreground: Bool
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var running = 0
    private var runningPrefetch = 0
    private var waiters: [Waiter] = []

    nonisolated func decode<T: Sendable>(foreground: Bool, operation: @escaping @Sendable () -> T?) async -> T? {
        guard await acquire(foreground: foreground) else { return nil }
        guard !Task.isCancelled else {
            await release(foreground: foreground)
            return nil
        }
        let result = await Task.detached(priority: foreground ? .userInitiated : .medium) { operation() }.value
        await release(foreground: foreground)
        return result
    }

    private func acquire(foreground: Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if canRun(foreground: foreground) {
                    running += 1
                    if !foreground { runningPrefetch += 1 }
                    continuation.resume(returning: true)
                } else {
                    waiters.append(Waiter(id: id, foreground: foreground, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func canRun(foreground: Bool) -> Bool {
        running < 2 && (foreground || (runningPrefetch == 0 && !waiters.contains { $0.foreground }))
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
        promote()
    }

    private func release(foreground: Bool) {
        running -= 1
        if !foreground { runningPrefetch -= 1 }
        promote()
    }

    private func promote() {
        while running < 2 {
            let index = waiters.firstIndex { $0.foreground }
                ?? (runningPrefetch == 0 ? waiters.firstIndex { !$0.foreground } : nil)
            guard let index else { return }
            let waiter = waiters.remove(at: index)
            running += 1
            if !waiter.foreground { runningPrefetch += 1 }
            waiter.continuation.resume(returning: true)
        }
    }
}

/// Brightness and warmth of the page pictures (Page Adjustments): a colour multiply to dim and warm or cool, a lift to
/// brighten. Only the picture is tinted, never the reader's controls, and nothing is added at the defaults.
struct MangaPageTint: ViewModifier {
    @State private var store = MangaStore.shared
    func body(content: Content) -> some View {
        let brightness = store.pageBrightness, warmth = min(1, max(-1, store.pageWarmth))
        // Always the same modifiers, even at the defaults (white multiply, no lift): swapping the branch as a
        // slider crosses the default rebuilds every page image and flashes for a frame.
        let dim = min(1, brightness), lift = max(0, brightness - 1) * 0.3
        let red = dim * (1 - 0.18 * max(0, -warmth)), green = dim * (1 - 0.05 * abs(warmth)), blue = dim * (1 - 0.25 * max(0, warmth))
        content.colorMultiply(Color(red: red, green: green, blue: blue)).brightness(lift)
    }
}

/// The sheets over the reader, one at a time.
private enum MangaReaderSheet: Identifiable {
    case chapters
    #if !os(tvOS)
    case adjustments, upscaling
    #endif
    var id: Self { self }
}

/// Reads a comic full screen: vertical scroll (webtoons) or one page at a time in either direction.
struct MangaReaderView: View {
    @State private var model: MangaReaderModel
    @State private var chrome = true
    @State private var sheet: MangaReaderSheet?
    /// A chapter has been opening for over a second while another is on screen.
    @State private var slowOpen = false
    @State private var opened = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(Store.self) private var store
    #elseif os(iOS)
    @Environment(Store.self) private var musicStore: Store?
    #endif
    private let start: MangaReading

    init(reading: MangaReading) {
        start = reading
        _model = State(initialValue: MangaReaderModel(reading))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !model.loaded.isEmpty {
                // Covered while a chapter that didn't open says so; on Apple TV the remote reaches its buttons.
                pages.disabled(model.failure != nil)
                // Opening another chapter while one is on screen: a slow open shows it's on its way (with the wait a site
                // asked for), and a failed one says why, rather than the reader doing nothing (#1726).
                if let failure = model.failure {
                    Color.black.ignoresSafeArea()
                    ErrorState(title: L10n.text("Unable to Load"), message: failure, details: "",
                               retry: { Task { await model.retryOpen() } },
                               goBack: { model.dismissFailure() }, backTitle: L10n.text("Cancel"))
                        .padding().environment(\.colorScheme, .dark)
                } else if slowOpen, model.opening {
                    // It covers the pages, whose tap shows the controls, so it takes that tap itself: Close stays in reach
                    // while a site keeps the chapter waiting (a rate-limited source answers a minute a request, and an open
                    // may take up to three), where the reader could not be left at all (#6365).
                    ZStack {
                        Color.black.ignoresSafeArea()
                        VStack(spacing: 16) {
                            ProgressView().tint(.white).appControlSize(.large)
                            MangaWaitNote().padding(.horizontal, 32)
                        }
                    }
                    .contentShape(.rect)
                    .onTapGesture { withAnimation(.smooth(duration: 0.2)) { chrome.toggle() } }
                }
            } else if let failure = model.failure {
                ErrorState(title: L10n.text("Unable to Load"), message: failure, details: "",
                           retry: { Task { await model.open(model.position.chapter, page: model.position.page, part: model.position.part) } },
                           goBack: { close() }, backTitle: L10n.text("Close"))
                    .padding().environment(\.colorScheme, .dark)
            } else {
                VStack(spacing: 16) {
                    ProgressView().tint(.white).appControlSize(.large)
                    MangaWaitNote().padding(.horizontal, 32)
                }
            }
            // The models' download, a failure with Try Again, and a moment's word once they're here.
            MangaUpscaleModelBanner(colors: model.coloring.on, translates: model.translation.showing)
                #if os(tvOS)
                .padding(.bottom, chrome ? 190 : 48)
                .allowsHitTesting(false)
                #else
                .padding(.bottom, chrome ? 160 + musicRoom : 24)
                #endif
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(.smooth(duration: 0.2), value: chrome)
                .animation(ContinuousMotion.settle, value: musicRoom)
            if let message = model.coloring.message {
                Text(message).font(.footnote.weight(.medium)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(4)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassSurface(MangaReaderChrome.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 24).padding(.bottom, chrome ? 124 + musicRoom : 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .task(id: message) { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { withAnimation { model.coloring.dismissMessage() } } }
            }
            if let status = model.translation.status {
                MangaTranslationStatusView(status: status, engine: model.translation.engineName)
                    .font(.footnote.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassSurface(MangaReaderChrome.glass, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, chrome ? 124 + musicRoom : 28)
                    .animation(ContinuousMotion.settle, value: musicRoom)
                    .allowsHitTesting(false)
            }
            MangaReaderChrome(model: model, visible: chrome, showsChapters: chaptersBinding, adjustingPage: adjustmentsBinding, adjustingUpscaling: upscalingBinding, close: close)
        }
        .subtitleTranslation(active: model.translation.needsSession)
        .modifier(MangaColoringPrompts(coloring: model.coloring))
        .environment(\.colorScheme, .dark)
        #if DEBUG && os(iOS)
        .modifier(MangaQASideways())
        #endif
        #if os(iOS)
        .statusBarHidden(!chrome)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
        #if os(macOS)
        // Now Playing 的音量與關閉是掛在視窗標題列的附件上，toolbar 被藏掉時附件也跟著看不到。
        // 音樂蓋住視窗時保留 toolbar，不必先按 esc 關掉閱讀器才看得到那組控制項。
        .toolbar(store.music.presentsPlayer ? .automatic : .hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden()
        .onAppear { store.hidesSidebar = true }
        .onDisappear { store.hidesSidebar = false; store.readerChromeVisible = true }
        .onChange(of: chrome, initial: true) { _, shown in store.readerChromeVisible = shown }
        .modifier(ReaderBarsAtPointer(shown: $chrome, inUse: model.scrub != nil))
        #endif
        #if os(tvOS)
        // Back puts the bar away first, as in the player, then leaves. With no pages to read there is only leaving.
        .onExitCommand {
            if chrome, !model.loaded.isEmpty, model.failure == nil { withAnimation(.smooth(duration: 0.2)) { chrome = false } } else { close() }
        }
        .modifier(TVReaderBarTimer(shown: chrome && !model.loaded.isEmpty && model.failure == nil && !model.opening && !model.coloring.asks && !model.coloring.needsKey,
                                   soon: model.autoAdvance) { withAnimation(.smooth) { chrome = false } })
        .modifier(MangaReaderFocus(chrome: chrome, ready: !model.loaded.isEmpty))
        // From a scrolled page or one of the bar's own buttons; the paged readers answer it themselves.
        .onPlayPauseCommand { withAnimation(.smooth(duration: 0.2)) { chrome.toggle() } }
        #endif
        // One sheet at a time, on the reader itself rather than the chrome's menu: a sheet anchored in the
        // fading chrome ghosted while the menu closed and the bars auto-hid under it, and two sheets would
        // compete when Chapters is tapped behind Page Adjustments.
        .sheet(item: $sheet) { sheet in
            switch sheet {
            #if !os(tvOS)
            case .adjustments: MangaPageAdjustments().preferredColorScheme(.dark)
            case .upscaling: MangaPageUpscalingPanel().preferredColorScheme(.dark)
            #endif
            case .chapters: MangaChapterPicker(model: model) { index in self.sheet = nil; Task { await model.open(index) } }
            }
        }
        .task { await model.open(start.chapter, page: start.page, part: model.position.part); opened = true }
        // The bars hide two seconds in. Closing a page panel or letting go of the slider restarts the count.
        .task(id: "\(opened)-\(hideTimer)") {
            try? await Task.sleep(for: .seconds(2))
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaMangaChrome") { return }
            #endif
            guard !Task.isCancelled, opened, !hideTimer else { return }
            withAnimation(.smooth) { chrome = false }
        }
        .task(id: model.opening) {
            guard model.opening else { slowOpen = false; return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { slowOpen = model.opening }
        }
        .onDisappear { model.cancelPrefetch(); model.coloring.stop(); model.save(force: true) }
        // Progress saves are throttled and a throttled save is dropped, not deferred: going to the
        // background is the last chance to keep the pages just turned, as the novel reader does.
        .onChange(of: scenePhase) { _, phase in if phase == .background, !model.loaded.isEmpty { model.save(force: true) } }
        #if DEBUG
        // `-qaMangaColorDevice 1`: AI Coloring on from the start.
        .task { if UserDefaults.standard.bool(forKey: "qaMangaColorDevice"), !model.coloring.on { model.coloring.toggle() } }
        #if canImport(UIKit)
        // `-qaMemoryWarning <n>`: the system's low-memory warning after n seconds.
        .task {
            let wait = UserDefaults.standard.integer(forKey: "qaMemoryWarning")
            guard wait > 0, (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        }
        #endif
        #endif
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.coloring.memoryLow()
            Task { await MangaTextModel.shared.close() }
        }
        #endif
        #if DEBUG
        .task { await MangaQA.translate(model) }
        #endif
        .environment(\.mangaToggleChrome, MangaChromeToggle { withAnimation(.smooth(duration: 0.2)) { chrome.toggle() } })
        .environment(\.mangaChromeShown, chrome)
    }

    private var pages: some View {
        Group {
            switch model.mode {
            case .vertical: MangaVerticalReader(model: model, close: close)
            case .horizontal: MangaHorizontalReader(model: model)
            case .leftToRight, .rightToLeft: MangaPagedReader(model: model)
            case .panels: MangaPanelReader(model: model)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.coloring.viewport = $0 }
    }

    /// What the music's strip takes above the bottom bar: the notes over the bar stand above it.
    private var musicRoom: CGFloat {
        #if os(iOS)
        ReaderMusicStrip.shows(musicStore) ? ReaderMusicStrip.height : 0
        #else
        0
        #endif
    }

    private var hideTimer: Bool {
        #if !os(tvOS)
        sheet == .adjustments || sheet == .upscaling || model.scrub != nil
        #else
        false
        #endif
    }

    private var chaptersBinding: Binding<Bool> {
        Binding(get: { sheet == .chapters }, set: { sheet = $0 ? .chapters : nil })
    }
    private var adjustmentsBinding: Binding<Bool> {
        #if !os(tvOS)
        Binding(get: { sheet == .adjustments }, set: { sheet = $0 ? .adjustments : nil })
        #else
        .constant(false)
        #endif
    }

    private var upscalingBinding: Binding<Bool> {
        #if !os(tvOS)
        Binding(get: { sheet == .upscaling }, set: { sheet = $0 ? .upscaling : nil })
        #else
        .constant(false)
        #endif
    }

    private func close() {
        model.save(force: true)
        dismiss()
    }
}

#if os(tvOS)
/// Puts a reader's bar away when the remote rests: 5 seconds after its last move, or 1.5 after `soon` changed (automatic
/// reading started or paused, which is what the bar was opened for). While the bar is up Left and Right move along it, so
/// one that stayed left no way to turn a page. Not with VoiceOver, whose listener may still be hearing what a button does.
struct TVReaderBarTimer: ViewModifier {
    let shown: Bool, soon: Bool
    let hide: () -> Void
    @State private var moves = 0
    @State private var quick = false
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in if shown { quick = false; moves += 1 } }
            .onChange(of: soon) { quick = true; moves += 1 }
            .onChange(of: shown) { quick = false }
            .task(id: "\(shown)-\(moves)") {
                guard shown, !UIAccessibility.isVoiceOverRunning else { return }
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "qaMangaChrome") { return }
                #endif
                do { try await Task.sleep(for: .seconds(quick ? 1.5 : 5)) } catch { return }
                hide()
            }
    }
}

/// Has tvOS look again for what the remote can reach. The reader opens with nothing to focus while its pages load, and
/// tvOS then never noticed the pages, nor the bar's buttons as it came up: the paged readers kept turning pages under
/// the bar and the scrolled one didn't move at all.
private struct MangaReaderFocus: ViewModifier {
    let chrome: Bool, ready: Bool
    func body(content: Content) -> some View {
        content.task(id: [chrome, ready]) {
            // Once what changed has been laid out, and again after the bar's fade.
            for wait in [60, 300] {
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
                      var page = window.rootViewController else { return }
                while let next = page.presentedViewController { page = next }
                guard let system = UIFocusSystem.focusSystem(for: window) else { return }
                system.requestFocusUpdate(to: page)
                system.updateFocusIfNeeded()
            }
        }
    }
}
#endif

struct MangaChromeToggle { let toggle: () -> Void; func callAsFunction() { toggle() } }
extension EnvironmentValues {
    @Entry var mangaToggleChrome: MangaChromeToggle? = nil
    /// The controls are up: on Apple TV the remote moves among them rather than turning pages.
    @Entry var mangaChromeShown = false
}

// MARK: - One page

/// A page image, fetched the way its source asks and scaled for the screen; a placeholder keeps its place.
struct MangaPageImage: View {
    let model: MangaReaderModel
    let chapter: Int
    let index: Int
    let url: String
    /// The width to decode for, in pixels.
    let pixelWidth: CGFloat
    /// A page of the paged reader: it fills the screen, and is kept decoded for turning back to it.
    var fitsScreen = false
    /// The half of a spread split for a portrait screen, or the whole page.
    var part: MangaPiece.Part = .whole
    /// Where in its frame the page sits: facing pages meet in the middle.
    var alignment: Alignment = .center
    @State private var image: CGImage?
    /// Upscale Pages: a change shows the page again with the new choice.
    @StoredSetting(MangaPageUpscaling.key) private var upscaling = MangaPageUpscaling.off.rawValue
    @StoredSetting(Waifu2xDenoise.key) private var denoise = Waifu2xDenoise.low.rawValue
    @StoredSetting(MangaMosaicSmoothing.key) private var smooth = false

    init(model: MangaReaderModel, chapter: Int, index: Int, url: String, pixelWidth: CGFloat, part: MangaPiece.Part = .whole,
         fitsScreen: Bool = false, alignment: Alignment = .center) {
        self.model = model; self.chapter = chapter; self.index = index; self.url = url; self.pixelWidth = pixelWidth
        self.part = part; self.fitsScreen = fitsScreen; self.alignment = alignment
        // A page decoded ahead shows at once: a new page used to flash its placeholder first (#1280).
        _image = State(initialValue: fitsScreen ? model.decodedPage(url, width: pixelWidth, part: part, trim: MangaStore.shared.trimsMargins)?.image : nil)
    }
    private var trim: Bool { MangaStore.shared.trimsMargins }
    /// The placeholder's shape: the page's as last shown, or half of it for half a spread.
    private var placeholderAspect: CGFloat {
        part == .whole ? model.aspects[url] ?? 0.7 : model.shapes[url].map { $0 / 2 } ?? 0.7
    }
    @State private var failure: String?
    @State private var attempt = 0
    private var upscaleModelsReady: Bool {
        guard let upscaler = MangaPageUpscaling(rawValue: upscaling)?.upscaler else { return false }
        return AIUpscaleModels.shared.state(of: upscaler.chosenModels(for: .pages)) == .ready
    }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .aspectRatio(CGFloat(image.width) / CGFloat(max(image.height, 1)), contentMode: .fit)
                    .modifier(MangaPageTint())
                    .overlay { MangaColorLayer(model: model, image: image, url: url, part: part, chapter: chapter, index: index) }
                    .overlay {
                        MangaPageTranslationOverlay(
                            blocks: model.translation.blocks(url: url, part: part, trim: trim),
                            aspect: CGFloat(image.width) / CGFloat(max(image.height, 1)), alignment: alignment)
                    }
                    .task(id: model.translation.showing) {
                        model.translation.pageShown(url: url, part: part, trim: trim, chapter: chapter, page: index, image: image)
                    }
                    .onDisappear { model.translation.pageGone(url: url, part: part, trim: trim) }
            } else {
                Color.white.opacity(0.04)
                    .aspectRatio(placeholderAspect, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 12) {
                            Text("\(index + 1)").font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.25))
                            if let message = failure {
                                Text(message).font(.caption).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center).lineLimit(3).padding(.horizontal)
                                Button(L10n.text("Try Again")) {
                                self.failure = nil
                                Task { await model.refreshPages(chapter: chapter); attempt += 1 }
                            }.controlButton()
                            } else { ProgressView().tint(.white.opacity(0.6)) }
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: fitsScreen ? .infinity : nil, alignment: alignment)
        // Once Upscale Pages' model is here (after a Try Again, say), the page goes through it.
        .task(id: "\(url)#\(attempt)#\(Int(pixelWidth))#\(part.rawValue)#\(trim)#\(upscaling)#\(denoise)#\(smooth)#\(upscaleModelsReady)") { await load() }
    }

    /// A page smaller than it shows, upscaled with the reader's choice (Upscale Pages): shown as it is first, then sharp.
    private func upscale(_ shown: CGImage, stage: MangaEnhancementQueue.Stage = .original, tag: String, width: CGFloat, part: MangaPiece.Part, trim: Bool) async {
        guard let better = await MangaPageEnhancer.shared.enhance(shown, width: width, tag: tag, stage: stage, foreground: true),
              !Task.isCancelled, tag == MangaPageUpscaling.cacheTag else { return }
        if fitsScreen { model.keepDecoded(better.image, stage: better.stage, url: url, chapter: chapter, page: index, width: width, part: part, trim: trim) }
        image = better.image
    }

    private func load() async {
        guard pixelWidth > 0 else { return }
        let tag = MangaPageUpscaling.cacheTag
        let width = pixelWidth, part = part, trim = trim, key = model.renderKey(url)
        if !fitsScreen, model.stripWidth != width { model.stripWidth = width; model.coloring.ahead() }
        if fitsScreen, let decoded = model.decodedPage(url, width: width, part: part, trim: trim) {
            image = decoded.image
            // Turned to while it was still being upscaled ahead: it waits for that run (`enhance` shares it).
            await upscale(decoded.image, stage: decoded.stage, tag: tag, width: width, part: part, trim: trim)
            return
        }
        do {
            let data = try await model.pageData(url, chapter: chapter)
            let page = await MangaDecodeGate.shared.decode(foreground: true) {
                MangaPageRender.page(data, width: width, part: part, trim: trim, key: key)
            }
            guard !Task.isCancelled, tag == MangaPageUpscaling.cacheTag else { return }
            if let page {
                model.shown(page, url: url, part: part)
                if fitsScreen { model.keepDecoded(page.image, url: url, chapter: chapter, page: index, width: width, part: part, trim: trim) }
                image = page.image
                await upscale(page.image, tag: tag, width: width, part: part, trim: trim)
            } else {
                failure = L10n.text("This page could not be shown.")
                MangaImageFailures.shared.decodeFailed(source: model.comic.sourceKey, url: url)
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error.mangaMessage }
        }
    }
}

/// Where a page was, as tall as the page, without its picture.
private struct MangaPagePlace: View {
    let model: MangaReaderModel
    let url: String
    var body: some View {
        Color.clear.aspectRatio(model.aspects[url] ?? 0.7, contentMode: .fit).frame(maxWidth: .infinity)
    }
}

// MARK: - Vertical

/// Pages one under another, read on into the next chapter; pinch or double-tap to zoom.
struct MangaVerticalReader: View {
    let model: MangaReaderModel
    let close: () -> Void
    @State private var store = MangaStore.shared
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    #if os(iOS)
    /// The scroll view behind the column, for the side scrubber (#8586).
    @State private var scrubber = MangaScrollController()
    #endif
    @State private var turns = MangaTapTurns()
    #if os(iOS)
    @State private var zoomer = MangaZoomController()
    #endif
    @Environment(\.displayScale) private var scale
    @Environment(\.mangaToggleChrome) private var toggleChrome
    @Environment(\.mangaChromeShown) private var chromeShown
    #if os(tvOS)
    @FocusState private var focused: Bool
    @State private var remote = MangaRemoteScroll()
    #endif

    var body: some View {
        // The pages run edge to edge, under the Dynamic Island; the outer reader keeps the safe area so the
        // Previous Chapter button at the top can sit below it.
        GeometryReader { outer in
        let top = outer.safeAreaInsets.top
        GeometryReader { proxy in
            #if os(iOS)
            // UIKit zooms the whole column, so the spot between the fingers stays under them (see MangaZoomView).
            MangaPinchZoom(controller: zoomer, close: close) {
                column(proxy.size, top: top)
                    .onTapGesture(count: 2, coordinateSpace: .global) { zoomer.toggle(atWindow: $0) }
                    .onTapGesture(coordinateSpace: .global) { tapped($0, in: proxy) }
                    .environment(\.colorScheme, .dark)
            }
            #else
            column(proxy.size, top: top)
                #if os(tvOS)
                // The column takes the remote as one: a page is taller than the screen, so moving from page to page never
                // scrolled it.
                .focusable(!chromeShown).focused($focused).focusEffectDisabled()
                .onAppear { focused = !chromeShown }
                .onChange(of: chromeShown) { _, shown in if !shown { focused = true } }
                .onMoveCommand { direction in
                    switch direction {
                    case .down: remote.move(1)
                    case .up: if !remote.move(-1), model.hasPrevious { Task { await model.open(model.position.chapter - 1) } }
                    default: break
                    }
                }
                .onTapGesture { toggleChrome?() }
                #endif
                #if os(macOS)
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in pinch = value.magnification }
                    .onEnded { value in zoom = min(4, max(1, zoom * value.magnification)); pinch = 1 })
                .onTapGesture(count: 2) { withAnimation(.smooth) { zoom = zoom > 1 ? 1 : MangaStore.shared.doubleTapZoom(builtIn: 2) } }
                .onTapGesture(coordinateSpace: .global) { tapped($0, in: proxy) }
                #endif
            #endif
        }
        .ignoresSafeArea()
        #if os(iOS)
        // The scrubber sits outside the pages' pinch zoom, in the quiet right margin (#8586).
        .overlay(alignment: .trailing) {
            if MangaStore.shared.showsScrollScrubber {
                MangaScrollScrubber(controller: scrubber)
            }
        }
        #endif
        }
    }

    /// A tap in the vertical reader's top third goes up a page, the bottom third down a page, and the middle
    /// shows the controls (#4097). The paged reader already turns on side taps; the vertical one only scrolled.
    private func tapped(_ point: CGPoint, in proxy: GeometryProxy) {
        // Judged in global coordinates: .local on the scrolling column reports where in the content the tap
        // fell, so once the reader had scrolled a screen every tap landed in the bottom third and turned
        // down a page wherever it fell (#4886).
        let down = (point.y - proxy.frame(in: .global).minY) / max(proxy.size.height, 1)
        if down < 1 / 3 { turns.turn(-1, model) }
        else if down > 2 / 3 { turns.turn(1, model) }
        else { toggleChrome?() }
    }

    private func column(_ size: CGSize, top: CGFloat) -> some View {
        let width = size.width * zoom * pinch
        return ScrollViewReader { reader in
            ScrollView(zoom > 1 ? [.vertical, .horizontal] : .vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    if model.hasPrevious, model.loaded.first?.index == model.position.chapter, let first = model.loaded.first {
                        Button { Task { await model.open(first.index - 1, page: -1) } } label: {
                            Label(L10n.text("Previous Chapter"), systemImage: "chevron.up").padding(.vertical, 24).frame(maxWidth: .infinity)
                                .padding(.top, top)
                        }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                        .id("previous")
                    }
                    ForEach(model.loaded) { chapter in
                        ForEach(Array(chapter.pages.enumerated()), id: \.offset) { index, url in
                            if chapter.released {
                                // The page's place, exactly as tall as the page was (see `MangaReaderModel.release`).
                                MangaPagePlace(model: model, url: url)
                                    .id(MangaReaderModel.Position(chapter: chapter.index, page: index))
                                    .onAppear { model.restore(chapter.index); turns.appeared(.init(chapter: chapter.index, page: index)) }
                                    .onDisappear { turns.disappeared(.init(chapter: chapter.index, page: index)) }
                            } else {
                                MangaPageImage(model: model, chapter: chapter.index, index: index, url: url, pixelWidth: min(size.width * scale * 1.5, 2400))
                                    .id(MangaReaderModel.Position(chapter: chapter.index, page: index))
                                    .onAppear {
                                        model.seen(.init(chapter: chapter.index, page: index))
                                        turns.appeared(.init(chapter: chapter.index, page: index))
                                    }
                                    .onDisappear { turns.disappeared(.init(chapter: chapter.index, page: index)) }
                            }
                        }
                        MangaChapterEnd(model: model, chapter: chapter.index)
                    }
                }
                .frame(width: width)
                #if os(iOS)
                .background { MangaScrollViewFinder(controller: scrubber) }
                #elseif os(tvOS)
                .background { MangaRemoteScroll.Finder(scroll: remote) }
                #endif
            }
            .onChange(of: model.target) { _, target in
                guard let target else { return }
                // A target a tap didn't ask for (the slider, a chapter jump) spends the tap's.
                turns.jumped(to: target)
                reader.scrollTo(target, anchor: .top)
                model.target = nil
            }
            .onAppear {
                if let target = model.target { reader.scrollTo(target, anchor: .top); model.target = nil }
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "qaMangaScrollTop") {
                    Task { try? await Task.sleep(for: .seconds(4)); reader.scrollTo("previous", anchor: .top) }
                }
                #endif
            }
            .task(id: advanceInterval) {
                guard let duration = advanceInterval else { return }
                while !Task.isCancelled, advanceInterval == duration {
                    var next = nextPage(after: model.position)
                    if next == nil {
                        await model.loadNext()
                        guard !Task.isCancelled, advanceInterval == duration else { return }
                        next = nextPage(after: model.position)
                    }
                    if let next {
                        withAnimation(.linear(duration: duration)) { reader.scrollTo(next, anchor: .top) }
                        do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    } else if !model.loadingNext {
                        model.autoAdvance = false
                        return
                    } else {
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                }
            }
        }
    }

    private var advanceInterval: TimeInterval? {
        MangaAutoAdvance.interval(enabled: model.autoAdvance, opening: model.opening, pagesPerMinute: store.autoAdvancePagesPerMinute)
    }

    private func nextPage(after position: MangaReaderModel.Position) -> MangaReaderModel.Position? {
        guard let chapter = model.loaded.first(where: { $0.index == position.chapter }) else { return nil }
        if position.page + 1 < chapter.pages.count {
            return .init(chapter: position.chapter, page: position.page + 1)
        }
        return model.loaded.first(where: { $0.index > position.chapter && !$0.pages.isEmpty })
            .map { .init(chapter: $0.index, page: 0) }
    }
}

#if os(tvOS)
/// Up and Down on the remote scroll the vertical reader most of a screen, keeping a strip of what was just read.
@MainActor final class MangaRemoteScroll {
    private weak var view: UIScrollView?
    /// Where the last press is still on its way to: a quick second press goes on from there.
    private var goal: (y: CGFloat, at: Date)?

    /// Whether there was anywhere to go.
    @discardableResult func move(_ step: CGFloat) -> Bool {
        guard let view else { return false }
        let from = goal.flatMap { Date().timeIntervalSince($0.at) < 0.4 ? $0.y : nil } ?? view.contentOffset.y
        let end = max(0, view.contentSize.height - view.bounds.height)
        let y = min(end, max(0, from + step * view.bounds.height * 0.8))
        guard abs(y - from) > 1 else { return false }
        goal = (y, Date())
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: true)
        return true
    }

    struct Finder: UIViewRepresentable {
        let scroll: MangaRemoteScroll
        func makeUIView(context: Context) -> Probe { let view = Probe(); view.scroll = scroll; view.isUserInteractionEnabled = false; return view }
        func updateUIView(_ view: Probe, context: Context) {}
        final class Probe: UIView {
            var scroll: MangaRemoteScroll?
            override func didMoveToWindow() {
                super.didMoveToWindow()
                scroll?.view = sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first
            }
        }
    }
}
#endif

/// Where a tap turns from in the two scrolling readers.
@MainActor final class MangaTapTurns {
    typealias Position = MangaReaderModel.Position
    /// Pages on screen now, as their views appear and disappear: a tap turns from the first of them.
    /// `model.position` is whichever page appeared last — scrolling on, the last one — so turning from
    /// it skipped or repeated pages (#4458).
    private var visible: Set<Position> = []
    /// The page the last tap asked for, while the pages are still on their way there: a quick second tap
    /// turns from it, not from a first page that hasn't moved yet. Cleared once the first page catches up,
    /// when the viewer scrolls the other way by hand, and when a jump (slider, chapter list) sets its
    /// own target — the three ways it used to go stale (#4490).
    private var target: Position?
    private var direction = 1
    private var lastFirst: Position?

    /// The first page on screen, or nil before any has appeared.
    private var first: Position? { visible.min { ($0.chapter, $0.page) < ($1.chapter, $1.page) } }

    func appeared(_ position: Position) { visible.insert(position); settle() }
    func disappeared(_ position: Position) { visible.remove(position); settle() }
    /// A target a tap didn't ask for spends the tap's.
    func jumped(to position: Position) { if position != target { target = nil } }

    /// The tap's target is spent once the first page reaches it, or once the first page moves the other
    /// way — a hand scroll, which the next tap must turn from, not from where the last tap aimed.
    private func settle() {
        defer { lastFirst = first }
        guard let target, let first else { return }
        let reached = direction > 0
            ? (first.chapter, first.page) >= (target.chapter, target.page)
            : (first.chapter, first.page) <= (target.chapter, target.page)
        let reversed = lastFirst.map { last in
            direction > 0 ? (first.chapter, first.page) < (last.chapter, last.page)
                          : (first.chapter, first.page) > (last.chapter, last.page)
        } ?? false
        if reached || reversed { self.target = nil }
    }

    /// Scrolls one page back (`-1`) or on (`1`) from the first page on screen — or from the last tap's
    /// target while it still leads, so quick taps advance one page each — using the same target the
    /// slider and chapter jumps use so the position is saved and prefetching follows. At a chapter's
    /// edge, the loaded chapter beside it, else opens that chapter.
    func turn(_ step: Int, _ model: MangaReaderModel) {
        let base = target ?? first ?? model.position
        let pages = model.pages(base.chapter)
        guard !pages.isEmpty else { return }
        func go(_ chapter: Int, _ page: Int) {
            let next = Position(chapter: chapter, page: page)
            target = next
            direction = step
            model.target = next
        }
        let next = base.page + step
        if next < 0 {
            guard base.chapter > 0 else { return }
            let previous = model.pages(base.chapter - 1)
            if !previous.isEmpty { go(base.chapter - 1, previous.count - 1) }
            else { target = nil; Task { await model.open(base.chapter - 1, page: -1) } }
        } else if next >= pages.count {
            guard base.chapter + 1 < model.chapters.count else { return }
            if !model.pages(base.chapter + 1).isEmpty { go(base.chapter + 1, 0) }
            else { target = nil; Task { await model.open(base.chapter + 1) } }
        } else {
            go(base.chapter, next)
        }
    }
}

/// Pages side by side, scrolled continuously and on into the next chapter (#5322): the vertical reader turned on its
/// side, running left to right or right to left as the pages last turned. A tap on the outer thirds turns a page,
/// the middle shows the controls; pinch or double-tap to zoom.
struct MangaHorizontalReader: View {
    let model: MangaReaderModel
    @State private var store = MangaStore.shared
    @State private var turns = MangaTapTurns()
    #if os(iOS)
    @State private var zoomer = MangaZoomController()
    #elseif os(macOS)
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    #endif
    @Environment(\.displayScale) private var scale
    @Environment(\.mangaToggleChrome) private var toggleChrome
    @Environment(\.mangaChromeShown) private var chromeShown

    private var rtl: Bool { store.scrollsRightToLeft }

    var body: some View {
        GeometryReader { proxy in
            #if os(iOS)
            MangaPinchZoom(controller: zoomer) {
                row(proxy.size, zoom: 1)
                    .onTapGesture(count: 2, coordinateSpace: .global) { zoomer.toggle(atWindow: $0) }
                    .onTapGesture(coordinateSpace: .global) { tapped($0, in: proxy) }
                    .environment(\.colorScheme, .dark)
            }
            #elseif os(macOS)
            row(proxy.size, zoom: zoom * pinch)
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in pinch = value.magnification }
                    .onEnded { value in zoom = min(4, max(1, zoom * value.magnification)); pinch = 1 })
                .onTapGesture(count: 2) { withAnimation(.smooth) { zoom = zoom > 1 ? 1 : store.doubleTapZoom(builtIn: 2) } }
                .onTapGesture(coordinateSpace: .global) { tapped($0, in: proxy) }
            #else
            row(proxy.size, zoom: 1)
            #endif
        }
        .ignoresSafeArea()
    }

    #if !os(tvOS)
    private func tapped(_ point: CGPoint, in proxy: GeometryProxy) {
        let across = (point.x - proxy.frame(in: .global).minX) / max(proxy.size.width, 1)
        if across < 1 / 3 { turns.turn(rtl ? 1 : -1, model) }
        else if across > 2 / 3 { turns.turn(rtl ? -1 : 1, model) }
        else { toggleChrome?() }
    }
    #endif

    private func row(_ size: CGSize, zoom: CGFloat) -> some View {
        ScrollViewReader { reader in
            ScrollView(zoom > 1 ? [.horizontal, .vertical] : .horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    if model.hasPrevious, model.loaded.first?.index == model.position.chapter, let first = model.loaded.first {
                        Button { Task { await model.open(first.index - 1, page: -1) } } label: {
                            Label(L10n.text("Previous Chapter"), systemImage: rtl ? "chevron.right" : "chevron.left")
                                .padding(.horizontal, 24).frame(maxHeight: .infinity)
                        }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                        .id("previous")
                    }
                    ForEach(model.loaded) { chapter in
                        ForEach(Array(chapter.pages.enumerated()), id: \.offset) { index, url in
                            let aspect = model.aspects[url] ?? 0.7
                            let width = min(size.height * aspect, size.width) * zoom
                            let position = MangaReaderModel.Position(chapter: chapter.index, page: index)
                            Group {
                                if chapter.released {
                                    Color.clear
                                        .onAppear { model.restore(chapter.index); turns.appeared(position) }
                                        .onDisappear { turns.disappeared(position) }
                                } else {
                                    MangaPageImage(model: model, chapter: chapter.index, index: index, url: url,
                                                   pixelWidth: min(width / zoom * scale * 1.5, 2400))
                                        .onAppear { model.seen(position); turns.appeared(position) }
                                        .onDisappear { turns.disappeared(position) }
                                        #if os(tvOS)
                                        .focusable(!chromeShown)
                                        .onTapGesture { toggleChrome?() }
                                        #endif
                                }
                            }
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(width: width, height: size.height * zoom)
                            .id(position)
                        }
                        MangaChapterEnd(model: model, chapter: chapter.index)
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(width: size.width * 0.7, height: size.height * zoom)
                    }
                }
            }
            .onChange(of: model.target) { _, target in
                guard let target else { return }
                turns.jumped(to: target)
                reader.scrollTo(target, anchor: .leading)
                model.target = nil
            }
            .onAppear {
                if let target = model.target { reader.scrollTo(target, anchor: .leading); model.target = nil }
            }
            .task(id: advanceInterval) {
                guard let duration = advanceInterval else { return }
                while !Task.isCancelled, advanceInterval == duration {
                    var next = nextPage(after: model.position)
                    if next == nil {
                        await model.loadNext()
                        guard !Task.isCancelled, advanceInterval == duration else { return }
                        next = nextPage(after: model.position)
                    }
                    if let next {
                        withAnimation(.linear(duration: duration)) { reader.scrollTo(next, anchor: .leading) }
                        do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    } else if !model.loadingNext {
                        model.autoAdvance = false
                        return
                    } else {
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                }
            }
        }
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }

    private var advanceInterval: TimeInterval? {
        MangaAutoAdvance.interval(enabled: model.autoAdvance, opening: model.opening, pagesPerMinute: store.autoAdvancePagesPerMinute)
    }

    private func nextPage(after position: MangaReaderModel.Position) -> MangaReaderModel.Position? {
        guard let chapter = model.loaded.first(where: { $0.index == position.chapter }) else { return nil }
        if position.page + 1 < chapter.pages.count {
            return .init(chapter: position.chapter, page: position.page + 1)
        }
        return model.loaded.first(where: { $0.index > position.chapter && !$0.pages.isEmpty })
            .map { .init(chapter: $0.index, page: 0) }
    }
}

/// The break between two chapters in vertical mode: what comes next, or the end of the comic.
private struct MangaChapterEnd: View {
    let model: MangaReaderModel
    let chapter: Int
    var body: some View {
        VStack(spacing: 10) {
            if chapter + 1 < model.chapters.count {
                Text(L10n.text("End of %@", model.title(chapter))).font(.footnote).foregroundStyle(.white.opacity(0.5))
                Text(L10n.text("Next: %@", model.title(chapter + 1))).font(.headline).foregroundStyle(.white.opacity(0.85))
                // As tall while loading, after a failure and once loaded, so the foot of the column doesn't move under the
                // finger while the next chapter arrives (#10549).
                VStack(spacing: 10) {
                    if model.loadingNext { ProgressView().tint(.white) }
                    else if let nextFailure = model.nextFailure {
                        Text(nextFailure).font(.caption).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center).padding(.horizontal)
                        Button(L10n.text("Try Again")) { Task { await model.loadNext() } }.controlButton()
                    }
                }
                .frame(minHeight: 76, alignment: .top)
            } else {
                Image(systemName: "checkmark.circle").font(.title).foregroundStyle(.white.opacity(0.6))
                Text(model.single ? L10n.text("The End") : L10n.text("You're all caught up")).font(.headline).foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.vertical, 48).frame(maxWidth: .infinity)
        .onAppear {
            model.markChapterRead(chapter)
            if model.loaded.last?.index == chapter { model.requestNextChapter(atEnd: true) }
        }
        .task(id: model.opening) {
            if !model.opening, model.loaded.last?.index == chapter { model.requestNextChapter(atEnd: true) }
        }
    }
}

// MARK: - Paged

/// One page at a time, or two side by side in a landscape view (#1437, #1216); on a portrait screen a double-page spread
/// shows as its two halves in turn. Taps on the sides turn pages (the leading side goes back, mirrored for right-to-left),
/// the middle shows the controls; the remote's arrows and the keyboard's turn them too.
struct MangaPagedReader: View {
    let model: MangaReaderModel
    @State private var store = MangaStore.shared
    @Environment(\.displayScale) private var scale
    @Environment(\.mangaToggleChrome) private var toggleChrome
    /// The piece turned to, a piece past the last page for the chapter's end; the screen showing it is on screen. Kept as
    /// it is when the layout changes (the device turns, a page turns out to be a spread), so the screen that shows it
    /// then is the one with that page: the page opened stays on screen, rather than the first of a pair it was put in
    /// before the pages' shapes were known.
    @State private var spot: Spot
    /// A piece and the chapter it is in. The next chapter's pages come in with the piece still past the last page of the one
    /// before: taken as a page of the new chapter, it opened in its middle, or past its end and so went on to the chapter
    /// after it (#10683).
    private struct Spot: Equatable { var chapter: Int, piece: MangaPiece }
    private struct Pages: Hashable { let chapter: Int, screens: [[MangaPiece]] }
    // The remembered paged turn style (#8408) is read from `store` above, so changing it in the reader's
    // settings menu takes effect on the open page at once. The vertical reader never reads it.
    #if os(iOS)
    @State private var curlRequest = MangaCurlRequest()
    /// A zoomed page pans inside its own scroll view; the curl stands down until it is back at 1×.
    @State private var zoomed = false
    #endif
    #if os(tvOS)
    @FocusState private var focused: Bool
    @Environment(\.mangaChromeShown) private var chromeShown
    #endif

    init(model: MangaReaderModel) {
        self.model = model
        _spot = State(initialValue: Spot(chapter: model.position.chapter, piece: MangaPiece(model.position.page, model.position.part)))
    }

    private var rtl: Bool { model.mode == .rightToLeft }
    private var count: Int { model.currentPages.count }
    private var end: MangaPiece { MangaPiece(count) }
    private var splits: Bool { MangaStore.shared.splitsSpreads }
    private var coverAlone: Bool { MangaStore.shared.coverAlone }

    /// What shows at a time, in reading order: facing pages in a landscape view, else each page alone, a spread as its
    /// two halves when splitting.
    private func screens(twoUp: Bool, split: Bool) -> [[MangaPiece]] {
        let pages = model.currentPages
        return MangaSpreads.screens(count: pages.count, twoUp: twoUp, split: split, rightToLeft: rtl, coverAlone: coverAlone) {
            model.shapes[pages[$0]].map(Double.init)
        }
    }

    /// The piece turned to; the page a chapter opens at until `spot` is in that chapter.
    private func piece(_ screens: [[MangaPiece]]) -> MangaPiece {
        guard spot.chapter != model.position.chapter else { return spot.piece }
        return start(MangaPiece(model.position.page), screens, last: model.targetFromEnd)
    }

    /// A swipe reached `piece` of `chapter`. The pages of the chapter before can still report one as they go away.
    private func swiped(to piece: MangaPiece, in chapter: Int, _ screens: [[MangaPiece]]) {
        guard chapter == model.position.chapter, piece != start(self.piece(screens), screens) else { return }
        spot = Spot(chapter: chapter, piece: piece)
    }

    /// The first piece of the screen showing `piece`; the end stays the end.
    private func start(_ piece: MangaPiece, _ screens: [[MangaPiece]], last: Bool = false) -> MangaPiece {
        guard piece.page < count else { return end }
        return MangaSpreads.screen(showing: piece, in: screens, last: last).map { screens[$0][0] } ?? piece
    }

    /// Where `piece`'s screen is in `screens`; `screens.count` at the end.
    private func index(_ piece: MangaPiece, _ screens: [[MangaPiece]]) -> Int {
        piece.page < count ? MangaSpreads.screen(showing: piece, in: screens) ?? 0 : screens.count
    }

    var body: some View {
        GeometryReader { proxy in
            // Two pages in a landscape view unless the viewer turned them off (#3844); one at a time there, a spread fits
            // whole, so only a portrait view splits it.
            let landscape = MangaSpreads.fitsTwo(width: proxy.size.width, height: proxy.size.height)
            let twoUp = MangaStore.shared.pagesSideBySide && landscape, split = splits && !landscape
            let screens = screens(twoUp: twoUp, split: split)
            // Decoded for zooming in: as wide as the screen's longer side, or half of it for each of two pages.
            let pixelWidth = min(max(proxy.size.width / (twoUp ? 2 : 1), proxy.size.height) * scale, 3000)
            let at = index(piece(screens), screens), chapter = model.position.chapter
            Group {
                #if os(iOS)
                // #8408: the paged reader keeps its slide, and gains a paper curl. Both
                // turn between the same screens, so the chapter, the spread layout and the reading position are shared.
                if store.turnStyle == .curl {
                    MangaCurlPager(place: at,
                                   key: "\(model.position.chapter)-\(screens.count)-\(pixelWidth)-\(rtl)",
                                   request: curlRequest, rightToLeft: rtl, paper: .black, count: screens.count,
                                   zoomed: $zoomed,
                                   step: { current, forward in
                                       let next = current + (forward ? 1 : -1)
                                       return (0...screens.count).contains(next) ? next : nil
                                   },
                                   page: { screen in
                                       AnyView(page(at: screen, screens: screens, pixelWidth: pixelWidth, size: proxy.size))
                                   },
                                   moved: { screen in swiped(to: screen < screens.count ? screens[screen][0] : end, in: chapter, screens) },
                                   blocked: { _, forward in
                                       // A finger reached a chapter that isn't open yet: fetch it, as the slide turn
                                       // does at the ends, but never let the leaf travel past the last screen.
                                       if forward, model.hasNext { Task { await model.open(model.position.chapter + 1) } }
                                       else if !forward, model.hasPrevious { Task { await model.open(model.position.chapter - 1, page: -1) } }
                                   })
                    .id(rtl)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                // Only a turn changes `spot`: the TabView sets its selection again as it is built.
                TabView(selection: Binding(get: { start(piece(screens), screens) }, set: { swiped(to: $0, in: chapter, screens) })) {
                    ForEach(screens, id: \.self) { screen in
                        // The page takes its own taps: a SwiftUI overlay over it would swallow the pinch.
                        MangaZoomablePage(tapped: { tapped($0, screens) }, zoomed: $zoomed) { screenView(screen, pixelWidth: pixelWidth) }
                            .tag(screen[0])
                    }
                    MangaPagedEnd(model: model)
                        .overlay { tapZones(proxy.size, screens).environment(\.layoutDirection, .leftToRight) }
                        .tag(end)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                // A paged TabView whose pages change under it goes back to its first page. Built again for the new
                // pages instead, it opens on the one it is given: as pages turn out to be spreads, the reader stays put.
                // Kept instead (#6420 tried), it reloads the page on screen with a half-second crossfade that dims it.
                // The rebuild costs no blank frame now that a page lays out with its cell (MangaPageScrollView).
                // Each chapter gets its own, so a finger still on the last one can't turn the next.
                .id(Pages(chapter: chapter, screens: screens))
                }
                #else
                ZStack {
                    if at < screens.count {
                        screenView(screens[at], pixelWidth: pixelWidth)
                            .id("\(model.position.chapter)-\(screens[at].map { "\($0.page)\($0.part)" })")
                            .transition(.opacity)
                    } else { MangaPagedEnd(model: model) }
                    // The next pages decode out of sight, so turning shows them at once.
                    if at + 1 < screens.count {
                        screenView(screens[at + 1], pixelWidth: pixelWidth)
                            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                #if os(macOS)
                .overlay { tapZones(proxy.size, screens) }
                .focusable().focusEffectDisabled()
                .onKeyPress(.leftArrow) { turn(rtl ? 1 : -1, screens); return .handled }
                .onKeyPress(.rightArrow) { turn(rtl ? -1 : 1, screens); return .handled }
                .onKeyPress(.space) { turn(1, screens); return .handled }
                #else
                // Only while the controls are hidden: with them up the remote moves among their buttons, as in the novel
                // reader. The page kept focus before, so every press turned a page and the buttons could never be reached.
                .focusable(!chromeShown).focused($focused)
                .onAppear { focused = !chromeShown }
                .onChange(of: chromeShown) { _, shown in if !shown { focused = true } }
                .onMoveCommand { direction in
                    // Left is the previous page and Right the next in every reading mode, as on any TV list: pages fade
                    // here rather than slide, and a remote's Left going forward in right-to-left comics read as backwards.
                    switch direction {
                    case .left: turn(-1, screens)
                    case .right: turn(1, screens)
                    case .down: Task { if model.hasNext { await model.open(model.position.chapter + 1) } }
                    case .up: Task { if model.hasPrevious { await model.open(model.position.chapter - 1) } }
                    default: break
                    }
                }
                .onPlayPauseCommand { toggleChrome?() }
                .onTapGesture { toggleChrome?() }
                #endif
                #endif
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onChange(of: pixelWidth, initial: true) { _, width in model.pagedWidth = width; model.coloring.ahead() }
            .onChange(of: split, initial: true) { _, split in model.pagedSplit = split }
            .onChange(of: twoUp, initial: true) { _, twoUp in model.showsTwo = twoUp }
            .task(id: "\(model.autoAdvance)-\(store.autoAdvancePagesPerMinute)-\(model.position.chapter)-\(screens.count)") {
                guard model.autoAdvance else { return }
                while !Task.isCancelled, model.autoAdvance {
                    let duration = 60 / store.autoAdvancePagesPerMinute
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    guard model.autoAdvance else { return }
                    if piece(screens).page >= count, !model.hasNext {
                        model.autoAdvance = false
                        return
                    }
                    let atLastPage = index(piece(screens), screens) + 1 == screens.count
                    turn(1, screens)
                    if atLastPage, !model.hasNext {
                        model.autoAdvance = false
                        return
                    }
                }
            }
            #if DEBUG
            // `-qaMangaTurn <n>`: turns n screens on once the pages are in, `back<n>` back, for screenshots.
            .task {
                let value = UserDefaults.standard.string(forKey: "qaMangaTurn") ?? ""
                let back = value.hasPrefix("back"), turns = Int(value.dropFirst(back ? 4 : 0)) ?? 0
                guard turns > 0 else { return }
                try? await Task.sleep(for: .seconds(4))
                for _ in 0..<turns {
                    turn(back ? -1 : 1, self.screens(twoUp: twoUp, split: split))
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            #endif
            // initial: the target a chapter opened at was set before this reader existed, so
            // without it the target is never spent and a slider jump back to that page is a no-op.
            .onChange(of: model.target, initial: true) { _, target in
                guard let target else { return }
                // Back from the next chapter, a split last page opens on its second half.
                spot = Spot(chapter: target.chapter, piece: model.targetFromEnd ? start(MangaPiece(target.page), screens, last: true) : MangaPiece(target.page, target.part))
                model.targetFromEnd = false
                model.target = nil
            }
        }
        .ignoresSafeArea()
        .onChange(of: spot) { _, spot in
            guard spot.chapter == model.position.chapter else { return }
            let value = spot.piece
            // Both halves of a split page are that page, and the half is kept with it: reopening a
            // split spread used to land back on its first half.
            if value.page < count { model.seen(.init(chapter: model.position.chapter, page: value.page, part: value.part)) }
            else { model.markChapterRead(model.position.chapter); if model.hasNext { Task { await model.open(model.position.chapter + 1) } } }
        }
    }

    /// One page or half a spread filling the screen, or two facing pages meeting in the middle: in a right-to-left comic
    /// the first is on the right. Laid out left to right whatever the reading direction, which the pages' order already says.
    @ViewBuilder private func screenView(_ screen: [MangaPiece], pixelWidth: CGFloat) -> some View {
        let pages = model.currentPages, chapter = model.position.chapter
        if screen.count == 2, screen.allSatisfy({ $0.page < pages.count }) {
            let shown = rtl ? [screen[1].page, screen[0].page] : screen.map(\.page)
            HStack(spacing: 0) {
                MangaPageImage(model: model, chapter: chapter, index: shown[0], url: pages[shown[0]], pixelWidth: pixelWidth, fitsScreen: true, alignment: .trailing)
                MangaPageImage(model: model, chapter: chapter, index: shown[1], url: pages[shown[1]], pixelWidth: pixelWidth, fitsScreen: true, alignment: .leading)
            }
            .environment(\.layoutDirection, .leftToRight)
        } else if let first = screen.first, first.page < pages.count {
            MangaPageImage(model: model, chapter: chapter, index: first.page, url: pages[first.page], pixelWidth: pixelWidth, part: first.part, fitsScreen: true)
        }
    }

    /// One screen by index, for the curl; the end screen keeps its tap zones. The zoom binding is
    /// shared with the pager so a magnified page pans instead of turning (#8408).
    #if os(iOS)
    @ViewBuilder private func page(at screen: Int, screens: [[MangaPiece]], pixelWidth: CGFloat, size: CGSize) -> some View {
        if screen >= screens.count {
            MangaPagedEnd(model: model)
                .overlay { tapZones(size, screens).environment(\.layoutDirection, .leftToRight) }
        } else {
            MangaZoomablePage(tapped: { tapped($0, screens) }, zoomed: $zoomed) {
                screenView(screens[screen], pixelWidth: pixelWidth)
            }
        }
    }
    #endif

    private func turn(_ step: Int, _ screens: [[MangaPiece]]) {
        let next = index(piece(screens), screens) + step
        if next < 0 {
            if model.hasPrevious { Task { await model.open(model.position.chapter - 1, page: -1) } }
            return
        }
        guard next <= screens.count else { return }
        let target = next < screens.count ? screens[next][0] : end
        #if os(iOS)
        switch store.turnStyle {
        case .slide:
            withAnimation(.smooth(duration: 0.18)) { spot = Spot(chapter: model.position.chapter, piece: target) }
        case .curl:
            curlRequest = MangaCurlRequest(id: curlRequest.id + 1, forward: step > 0)
        }
        #else
        withAnimation(.smooth(duration: 0.18)) { spot = Spot(chapter: model.position.chapter, piece: target) }
        #endif
    }

    #if !os(tvOS)
    /// A tap `across` the screen (0 left, 1 right): a third on each side turns the page; the middle shows the controls.
    private func tapped(_ across: CGFloat, _ screens: [[MangaPiece]]) {
        if across < 0.3 { turn(rtl ? 1 : -1, screens) } else if across > 0.7 { turn(rtl ? -1 : 1, screens) } else { toggleChrome?() }
    }

    private func tapZones(_ size: CGSize, _ screens: [[MangaPiece]]) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in tapped(point.x / max(size.width, 1), screens) }
    }
    #endif
}

/// After a chapter's last page: the next chapter, or the end.
struct MangaPagedEnd: View {
    let model: MangaReaderModel
    var body: some View {
        VStack(spacing: 14) {
            if model.hasNext {
                Text(L10n.text("End of %@", model.title(model.position.chapter))).font(.footnote).foregroundStyle(.white.opacity(0.5))
                Text(L10n.text("Next: %@", model.title(model.position.chapter + 1))).font(.title3.weight(.semibold))
                if model.opening { ProgressView().tint(.white) }
            } else {
                Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                Text(model.single ? L10n.text("The End") : L10n.text("You're all caught up")).font(.title3.weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if os(iOS)
/// A page that zooms with a pinch or a double tap, then pans; at 1× drags fall through to the page turner.
struct MangaZoomablePage<Content: View>: UIViewRepresentable {
    /// A single tap, with where it landed across the page: 0 at the left edge, 1 at the right.
    let tapped: (CGFloat) -> Void
    /// Set while the page is magnified, so the reader's pager can leave that drag to the scroll view (#8408).
    var zoomed: Binding<Bool>? = nil
    @ViewBuilder let content: Content

    func makeCoordinator() -> Coordinator { Coordinator(UIHostingController(rootView: content)) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = MangaPageScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.bouncesZoom = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        scroll.delegate = context.coordinator
        let host = context.coordinator.host
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = true
        scroll.addSubview(host.view)
        scroll.page = host.view
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTapped(_:)))
        tap.require(toFail: doubleTap)
        // A failed page's Try Again button still gets its tap.
        tap.cancelsTouchesInView = false
        scroll.addGestureRecognizer(tap)
        context.coordinator.tapped = tapped
        context.coordinator.zoomed = zoomed
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.host.rootView = content
        context.coordinator.tapped = tapped
        context.coordinator.zoomed = zoomed
        scroll.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let host: UIHostingController<Content>
        var tapped: (CGFloat) -> Void = { _ in }
        var zoomed: Binding<Bool>?
        init(_ host: UIHostingController<Content>) { self.host = host }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { zoomed?.wrappedValue = scrollView.zoomScale > 1.01 }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            zoomed?.wrappedValue = scale > 1.01
        }
        @objc func singleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, scroll.bounds.width > 0 else { return }
            tapped((gesture.location(in: scroll).x - scroll.bounds.minX) / scroll.bounds.width)
        }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            if scroll.zoomScale > 1 { scroll.setZoomScale(1, animated: true); return }
            let point = gesture.location(in: host.view)
            let factor = MangaStore.shared.doubleTapZoom(builtIn: 2.5)
            let size = CGSize(width: scroll.bounds.width / factor, height: scroll.bounds.height / factor)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

/// A paged reader page's scroll view: unzoomed, the page fills it in the same layout pass the cell gets its size in, so
/// a page turned to is drawn in its first frame rather than one run loop later (a blank frame on every turn, #6367).
final class MangaPageScrollView: UIScrollView {
    weak var page: UIView?
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let page, zoomScale == 1, !isZooming, page.frame != bounds.size.rect else { return }
        page.frame = bounds.size.rect
        contentSize = bounds.size
    }
}

private extension CGSize {
    var rect: CGRect { CGRect(origin: .zero, size: self) }
}

/// Lets SwiftUI taps reach the vertical reader's zoom.
@MainActor final class MangaZoomController {
    fileprivate weak var view: MangaZoomView?
    /// Double tap, for a point in the window: a column or row scrolled along reports its own points
    /// where they are in the content, offset by how far it has scrolled (#4886).
    func toggle(atWindow point: CGPoint) {
        guard let view else { return }
        view.toggleZoom(at: view.convert(point, from: nil))
    }
}

/// Zooms the vertical reader's whole scrolling column, the way Mihon's webtoon reader does, so its pages stay lazy.
struct MangaPinchZoom<Content: View>: UIViewRepresentable {
    let controller: MangaZoomController
    var close: (() -> Void)? = nil
    @ViewBuilder let content: Content

    func makeCoordinator() -> UIHostingController<Content> { UIHostingController(rootView: content) }

    func makeUIView(context: Context) -> MangaZoomView {
        let host = context.coordinator
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        let view = MangaZoomView(content: host.view, close: close)
        controller.view = view
        return view
    }

    func updateUIView(_ view: MangaZoomView, context: Context) {
        context.coordinator.rootView = content
        view.close = close
        controller.view = view
    }
}

/// Scales and moves `content` with a transform, like a photo: the spot between the fingers stays under them while
/// they pinch and move; one finger pans sideways when zoomed (the column's own scroll view keeps scrolling it down),
/// and past its top or bottom moves the zoomed view up or down. Zoom past the limits gives a little, then springs back.
final class MangaZoomView: UIView, UIGestureRecognizerDelegate {
    let content: UIView
    let maxScale: CGFloat = 4
    private(set) var scale: CGFloat = 1
    /// The content's centre, from the view's centre.
    private var offset = CGPoint.zero
    /// The last pinch centre, from the view's centre.
    private var focal = CGPoint.zero
    private var touches = 0
    private let pinch = UIPinchGestureRecognizer()
    private let pan = UIPanGestureRecognizer()
    private weak var back: UIScreenEdgePanGestureRecognizer?
    var close: (() -> Void)?
    private weak var foundScroll: UIScrollView?

    init(content: UIView, close: (() -> Void)?) {
        self.content = content
        self.close = close
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(content)
        pinch.addTarget(self, action: #selector(pinched(_:)))
        pan.addTarget(self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        for recognizer in [pinch, pan] as [UIGestureRecognizer] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        // Only the vertical reader gives the left edge to Back. In a row it scrolls the pages (#6860).
        if close != nil {
            let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swipedBack(_:)))
            back.edges = .left
            back.maximumNumberOfTouches = 1
            back.cancelsTouchesInView = false
            back.delegate = self
            addGestureRecognizer(back)
            self.back = back
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.bounds = CGRect(origin: .zero, size: bounds.size)
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        offset = clamped(offset, scale: scale)
        apply()
    }

    /// The column's own scroll view (SwiftUI's ScrollView is a UIScrollView underneath).
    private var scroll: UIScrollView? {
        if let foundScroll, foundScroll.isDescendant(of: content) { return foundScroll }
        var queue = [content]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scroll = view as? UIScrollView { foundScroll = scroll; return scroll }
            queue += view.subviews
        }
        return nil
    }

    private func apply() {
        content.transform = CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: scale, y: scale)
        // Zoomed, the edges move the view instead of stretching the column.
        scroll?.bounces = scale <= 1.01
    }

    private func centred(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY) }

    /// Keeps the zoomed content covering the view.
    private func clamped(_ offset: CGPoint, scale: CGFloat) -> CGPoint {
        let x = max(0, (scale - 1) * bounds.width / 2), y = max(0, (scale - 1) * bounds.height / 2)
        return CGPoint(x: min(x, max(-x, offset.x)), y: min(y, max(-y, offset.y)))
    }

    /// The offset that puts the content point now under `from` under `to` at `newScale`.
    private func anchored(_ from: CGPoint, at to: CGPoint, scale newScale: CGFloat) -> CGPoint {
        let point = CGPoint(x: (from.x - offset.x) / scale, y: (from.y - offset.y) / scale)
        return CGPoint(x: to.x - point.x * newScale, y: to.y - point.y * newScale)
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let location = centred(gesture.location(in: self))
        switch gesture.state {
        case .began:
            focal = location
            touches = gesture.numberOfTouches
            // A pinch can start with one finger on the edge and finish back at 1×.
            back?.isEnabled = false
            // Two fingers both pinch and move; the column must not scroll with them as well.
            scroll?.panGestureRecognizer.isEnabled = false
            fallthrough
        case .changed:
            // A finger lifted or landed moves the centre point; start from there without a jump.
            if gesture.numberOfTouches != touches { touches = gesture.numberOfTouches; focal = location; gesture.scale = 1; return }
            // Past the limits the zoom gives less and less.
            let step = scale > maxScale || scale < 1 ? pow(gesture.scale, 0.35) : gesture.scale
            let newScale = min(maxScale * 1.6, max(0.6, scale * step))
            gesture.scale = 1
            offset = clamped(anchored(focal, at: location, scale: newScale), scale: newScale)
            scale = newScale
            focal = location
            apply()
        case .ended, .cancelled, .failed:
            back?.isEnabled = true
            scroll?.panGestureRecognizer.isEnabled = true
            let settled = min(maxScale, max(1, scale))
            zoom(to: settled, offset: anchored(focal, at: focal, scale: settled))
        default: break
        }
    }

    @objc private func swipedBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard gesture.state == .ended, scale == 1 else { return }
        let move = gesture.translation(in: self)
        if NovelBackGesture.isSwipeBack(CGSize(width: move.x, height: move.y)) { close?() }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let move = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        guard pinch.state != .began, pinch.state != .changed else { return }
        var next = offset
        // The column scrolls itself; only at its top or bottom does the zoomed view move up or down. A row of pages
        // (Horizontal Scroll) is the same on its side.
        let sideways = scroll.map { $0.contentSize.width > $0.bounds.width + 1 } ?? false
        if sideways { next.y += move.y } else { next.x += move.x }
        if sideways, let scroll {
            let left = -scroll.adjustedContentInset.left
            let right = max(left, scroll.contentSize.width + scroll.adjustedContentInset.right - scroll.bounds.width)
            if (move.x > 0 && scroll.contentOffset.x <= left + 1) || (move.x < 0 && scroll.contentOffset.x >= right - 1) { next.x += move.x }
        } else if let scroll {
            let top = -scroll.adjustedContentInset.top
            let bottom = max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            if (move.y > 0 && scroll.contentOffset.y <= top + 1) || (move.y < 0 && scroll.contentOffset.y >= bottom - 1) { next.y += move.y }
        }
        offset = clamped(next, scale: scale)
        apply()
        if gesture.state == .ended {
            // Glide on across the scrolling, as a scroll view would.
            let velocity = gesture.velocity(in: self)
            let target = clamped(CGPoint(x: offset.x + (sideways ? 0 : velocity.x * 0.25), y: offset.y + (sideways ? velocity.y * 0.25 : 0)), scale: scale)
            guard target != offset else { return }
            offset = target
            UIView.animate(withDuration: 0.5, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) { self.apply() }
        }
    }

    func toggleZoom(at point: CGPoint) {
        if scale > 1.01 { zoom(to: 1, offset: .zero); return }
        let location = centred(point)
        let factor = MangaStore.shared.doubleTapZoom(builtIn: 2.5)
        zoom(to: factor, offset: anchored(location, at: location, scale: factor))
    }

    private func zoom(to newScale: CGFloat, offset newOffset: CGPoint) {
        scale = newScale <= 1.01 ? 1 : newScale
        offset = clamped(newOffset, scale: scale)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) { self.apply() }
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if let back, gesture === back {
            let velocity = back.velocity(in: self)
            return velocity.x > abs(velocity.y) * NovelBackGesture.axisRatio
        }
        return gesture === pan ? scale > 1.01 : super.gestureRecognizerShouldBegin(gesture)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        gesture !== back || (scale == 1 && NovelBackGesture.inLeadingEdge(touch.location(in: self)))
    }

    // Scrolling even partway through a swipe back can bring the chapter end on screen and mark it read.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === back && other === scroll?.panGestureRecognizer
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture !== back || other !== scroll?.panGestureRecognizer
    }
}
#endif

// MARK: - Controls

private struct MangaReaderChrome: View {
    /// Dark glass: the chrome sits on white pages as often as dark ones, and its labels are white.
    static let glass = GlassStyle.regular.tint(.black.opacity(0.45)).interactive()
    #if os(tvOS)
    private static let titleFont = Font.system(size: 29, weight: .semibold), chapterFont = Font.system(size: 23)
    private static let pillInset: CGFloat = 26, pillHeight: CGFloat = 76
    #else
    private static let titleFont = Font.subheadline.weight(.semibold), chapterFont = Font.caption
    private static let pillInset: CGFloat = 14, pillHeight: CGFloat = 40
    #endif
    let model: MangaReaderModel
    let visible: Bool
    @Binding var showsChapters: Bool
    @Binding var adjustingPage: Bool
    @Binding var adjustingUpscaling: Bool
    let close: () -> Void
    @State private var store = MangaStore.shared
    /// How the comic was read before Panel by Panel.
    @State private var before: MangaReaderMode?
    #if os(tvOS)
    @FocusState private var playFocused: Bool
    @State private var asking: Task<Void, Never>?
    #endif

    var body: some View {
        VStack(spacing: 0) {
            top
            Spacer(minLength: 0)
            #if os(iOS)
            // The music playing (#3465).
            ReaderMusicStrip(glass: MangaReaderChrome.glass)
            #endif
            #if !os(tvOS)
            HStack(spacing: 10) {
                extra(L10n.text("Panel by Panel"), "rectangle.split.2x2", on: model.mode == .panels, id: "manga.panels") { togglePanels() }
                extra(L10n.text("AI Coloring"), "sparkles", on: model.coloring.on, id: "manga.coloring") { model.coloring.toggle() }
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            #endif
            bottom
        }
        .opacity(visible ? 1 : 0)
        #if os(tvOS)
        // Hidden controls take no focus, so a press while reading turns the page; shown, they start at Play.
        .disabled(!visible)
        .onChange(of: visible, initial: true) { _, shown in
            asking?.cancel()
            guard shown else { return }
            // Asked until it takes: the page under the bar gives focus up in its own time, and one early ask was lost,
            // leaving no button in focus and none within the remote's reach.
            asking = Task {
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(80))
                    if Task.isCancelled || playFocused { return }
                    playFocused = true
                }
            }
        }
        #endif
        // 淡出時不關 hit testing：opacity 0 本來就不接收觸控，但在 iOS 17 上把整塊視圖設為不接收觸控
        // 會關掉從其中按鈕開啟的選單，所以首次點右上方 icon 看似沒反應（播放器 #1449 的同一個問題）。
        .animation(.smooth(duration: 0.2), value: visible)
        #if os(macOS)
        .modifier(ReaderBarsInTitleBar())
        #endif
    }

    /// Panel by Panel on, or back to the way this comic was read before.
    private func togglePanels() {
        let position = model.position
        if model.mode == .panels { model.mode = before ?? (store.scrollsRightToLeft ? .rightToLeft : .leftToRight) } else { before = model.mode; model.mode = .panels }
        model.target = position
    }

    #if !os(tvOS)
    /// The reader's two special ways with a page, by name over the bar; lit while on.
    private func extra(_ title: String, _ symbol: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.footnote.weight(.semibold)).lineLimit(1)
                .foregroundStyle(on ? Color.black : .white)
                .padding(.horizontal, 14).frame(height: 36)
                .glassSurface(on ? GlassStyle.regular.tint(.white.opacity(0.9)).interactive() : MangaReaderChrome.glass, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
    #endif

    private var top: some View {
        HStack(spacing: 14) {
            #if !os(tvOS)
            Button(action: close) { Image(systemName: "xmark").font(.headline).frame(width: 36, height: 36) }
                .buttonStyle(.plain).glassSurface(MangaReaderChrome.glass, in: Circle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("Close"))
            #endif
            VStack(alignment: .leading, spacing: 1) {
                Text(model.comic.title).font(Self.titleFont).lineLimit(1)
                if !model.single { Text(model.title(model.position.chapter)).font(Self.chapterFont).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, Self.pillInset).frame(minHeight: Self.pillHeight)
            .glassSurface(MangaReaderChrome.glass, in: Capsule())
            .layoutPriority(-1)
            Spacer(minLength: 0)
            #if !os(tvOS)
            if Incognito.shared.covers(.manga) {
                IncognitoMenu(iconOnly: true)
                    .frame(width: 36, height: 36)
                    .glassSurface(MangaReaderChrome.glass, in: Circle())
                    .foregroundStyle(.white)
            }
            MangaReaderSpeedControl()
                .buttonStyle(.plain).glassSurface(MangaReaderChrome.glass, in: Circle())
            Menu {
                Picker(L10n.text("Reading Mode"), selection: Binding(get: { model.mode }, set: { mode in
                    let position = model.position
                    model.mode = mode
                    model.target = position
                })) {
                    ForEach(MangaReaderMode.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
                }
                if model.mode == .panels || model.mode == .horizontal {
                    // A paged mode says which way it runs; these two follow this.
                    Toggle(L10n.text("Right to Left"), menuIcon: "arrow.left", isOn: Binding(get: { store.scrollsRightToLeft }, set: { on in
                        let position = model.position
                        store.scrollsRightToLeft = on
                        model.target = position
                    }))
                }
                #if os(iOS)
                // #8408: how a paged screen turns. The vertical reader has no leaf to curl, and the TV remote and
                // Mac trackpad have no drag to follow, so the choice is hidden there.
                if model.mode.paged {
                    Picker(L10n.text("Page Turn"), selection: Binding(get: { store.turnStyle }, set: { style in
                        let position = model.position
                        store.turnStyle = style
                        model.target = position
                    })) {
                        ForEach(MangaTurnStyle.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
                    }
                }
                #endif
                Section {
                    Toggle(L10n.text(model.mode.singlePage ? "Auto Turn Pages" : "Auto Scroll"),
                           menuIcon: model.autoAdvance ? "pause.fill" : "play.fill",
                           isOn: Binding(get: { model.autoAdvance }, set: { model.autoAdvance = $0 }))
                }
                Section { MangaPageOptions(model: model) { adjustingPage = true } }
                Section {
                    let saved = store.isFavorite(model.comic)
                    Button(L10n.text(saved ? "Remove from Favorites" : "Favorite"), menuIcon: saved ? "heart.slash" : "heart") { store.toggleFavorite(model.comic) }
                        .accessibilityIdentifier("manga.reader.favorite")
                    if !model.single { MangaBookmarkToggle(model: model) }
                    MangaReaderCacheMenu(comic: model.comic, chapter: model.chapters.indices.contains(model.position.chapter) ? model.chapters[model.position.chapter] : nil,
                                         chapters: model.chapters)
                }
                Button(L10n.text("Upscale Pages"), menuIcon: "wand.and.sparkles") { adjustingUpscaling = true }
                Menu { MangaColoringEnginePicker(coloring: model.coloring).pickerStyle(.inline) } label: { Label(L10n.text("AI Coloring"), menuIcon: "paintpalette") }
            // A fixed glyph opens the menu, not the mode's own arrow: the compact arrows read as download or eject, so viewers
            // never found the switch (#3844). The menu holds the page layout switches too, and rectangle.split.2x1 and
            // book.pages are two of them, so it wears the settings sliders. The current mode is the menu's checkmark;
            // VoiceOver reads it as the button's value.
            } label: { Image(systemName: "slider.horizontal.3").font(.headline).frame(width: 36, height: 36) }
            .menuStyle(.button).buttonStyle(.plain).glassSurface(MangaReaderChrome.glass, in: Circle())
            .accessibilityLabel(L10n.text("Reading Mode"))
            .accessibilityValue(Text(model.mode.title))
            #if DEBUG
            // QA: -qaMangaAdjust 1 opens Page Adjustments once the reader is up.
            .task {
                guard UserDefaults.standard.bool(forKey: "qaMangaAdjust") else { return }
                try? await Task.sleep(for: .seconds(1.5))
                adjustingPage = true
            }
            #endif
            if store.showsTranslateButton, MangaPageTranslation.isAvailable, model.currentPages.indices.contains(model.position.page) {
                Button { model.translation.toggle(url: model.currentPages[model.position.page]) } label: {
                    Image(systemName: "translate").font(.headline).frame(width: 36, height: 36)
                        .opacity(model.translation.showing ? 1 : 0.75)
                }
                .buttonStyle(.plain).glassSurface(MangaReaderChrome.glass, in: Circle())
                .accessibilityLabel(L10n.text(model.translation.showing ? "Show Original" : "Translate Page"))
                .accessibilityIdentifier("manga.translatePage")
            }
            if !model.single {
                Button { showsChapters = true } label: { Image(systemName: "list.bullet").font(.headline).frame(width: 36, height: 36) }
                    .buttonStyle(.plain).glassSurface(MangaReaderChrome.glass, in: Circle())
                    .accessibilityLabel(L10n.text("Chapters"))
            }
            #endif
        }
        #if os(macOS)
        // Up in the title bar, lined up with the bottom bar. Under the 52 pt title bar the top bar sat much further
        // from the top edge than the bottom bar sits from the bottom. In full screen it stays below (`ReaderBarsInTitleBar`).
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
        #else
        .padding(.horizontal, 16).padding(.vertical, 10)
        #endif
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    #if os(tvOS)
    /// The remote turns pages; the bar also has compact controls for automatic reading and its speed.
    private var bottom: some View {
        let count = max(model.currentPages.count, 1)
        let page = min(model.position.page + 1, count)
        let track: CGFloat = 420
        return HStack(spacing: 24) {
            Button { model.autoAdvance.toggle() } label: { Image(systemName: model.autoAdvance ? "pause.fill" : "play.fill") }
            .buttonStyle(NovelRoundButtonStyle())
            .focused($playFocused)
            .accessibilityLabel(L10n.text(model.autoAdvance ? "Pause Automatic Reading" : "Start Automatic Reading"))
            MangaReaderSpeedControl()
            Button { togglePanels() } label: { Image(systemName: model.mode == .panels ? "rectangle.split.2x2.fill" : "rectangle.split.2x2") }
                .buttonStyle(NovelRoundButtonStyle())
                .accessibilityLabel(L10n.text("Panel by Panel")).accessibilityAddTraits(model.mode == .panels ? .isSelected : [])
            Button { model.coloring.toggle() } label: { Image(systemName: "sparkles").opacity(model.coloring.on ? 1 : 0.6) }
                .buttonStyle(NovelRoundButtonStyle())
                .accessibilityLabel(L10n.text("AI Coloring")).accessibilityAddTraits(model.coloring.on ? .isSelected : [])
            // Fills from the left in every reading mode, as progress bars do on the TV: filled from the right for
            // right-to-left comics, page 1 was a tick at the far end and read as the last page. The empty track stays dark
            // so it doesn't pass for filled over a white page.
            Capsule().fill(.black.opacity(0.35)).frame(width: track, height: 8)
                .overlay(alignment: .leading) {
                    Capsule().fill(.white).frame(width: max(track * CGFloat(page) / CGFloat(count), 8), height: 8)
                }
            // A fixed slot as wide as the longest count, so the bar doesn't move as the pages go by.
            Text("\(page) / \(count)").font(.system(size: 29, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .frame(minWidth: CGFloat(String(count).count * 2 + 3) * 17, alignment: .trailing)
        }
        .padding(.horizontal, 32).padding(.vertical, 18)
        .glassSurface(MangaReaderChrome.glass, in: Capsule())
        .frame(maxWidth: .infinity)
        .padding(.bottom, 40)
        .accessibilityElement(children: .contain)
    }
    #else
    private var bottom: some View {
        let count = model.currentPages.count
        return HStack(spacing: 12) {
            #if !os(tvOS)
            Button { Task { await model.open(model.position.chapter - 1) } } label: { Image(systemName: "backward.end.fill").frame(width: 32, height: 32) }
                .buttonStyle(.plain).disabled(!model.hasPrevious).opacity(model.hasPrevious ? 1 : 0.35)
                .accessibilityLabel(L10n.text("Previous Chapter"))
            if count > 1 {
                MangaPageSlider(model: model, chapter: model.position.chapter, pages: model.currentPages,
                                rtl: model.mode == .rightToLeft || (model.mode == .horizontal || model.mode == .panels) && store.scrollsRightToLeft)
                    .id(model.position.chapter)
                    .onChange(of: visible) { _, shown in if !shown { model.scrub = nil } }
            } else { Spacer() }
            #else
            Spacer()
            #endif
            Text("\(min(model.position.page + 1, max(count, 1))) / \(max(count, 1))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            #if !os(tvOS)
            Button { Task { await model.open(model.position.chapter + 1) } } label: { Image(systemName: "forward.end.fill").frame(width: 32, height: 32) }
                .buttonStyle(.plain).disabled(!model.hasNext).opacity(model.hasNext ? 1 : 0.35)
                .accessibilityLabel(L10n.text("Next Chapter"))
            #endif
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassSurface(MangaReaderChrome.glass, in: Capsule())
        .padding(.horizontal, 16).padding(.bottom, 12)
    }
    #endif
}

#if !os(tvOS)
private struct MangaPageSlider: View {
    let model: MangaReaderModel
    let chapter: Int
    let pages: [String]
    let rtl: Bool
    /// The end screen keeps the last page's number, so dragging away and back still asks for that page.
    @State private var moved = false

    var body: some View {
        let last = pages.count - 1
        let page = min(max(model.scrub?.page ?? model.position.page, 0), last)
        Slider(value: Binding(get: { Double(page) }, set: { value in
            guard chapter == model.position.chapter else { return }
            let spot = MangaReaderModel.Position(chapter: chapter, page: min(max(Int(value.rounded()), 0), last))
            // Keyboard and VoiceOver adjustments can arrive without a drag.
            guard let scrub = model.scrub else { model.target = spot; return }
            if spot.page != scrub.page { moved = true }
            model.scrub = spot
        }), in: 0...Double(last), step: 1, onEditingChanged: { editing in
            guard chapter == model.position.chapter else { return }
            if editing {
                moved = false
                model.scrub = model.position
            } else {
                defer { model.scrub = nil }
                guard moved, let scrub = model.scrub, scrub.chapter == model.position.chapter,
                      model.currentPages.indices.contains(scrub.page) else { return }
                model.target = scrub
            }
        })
        .tint(.white)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .accessibilityLabel(L10n.text("Pages"))
        .accessibilityValue(L10n.text("%lld of %lld pages", Int64(page + 1), Int64(pages.count)))
        .overlay {
            if model.scrub?.chapter == chapter {
                GeometryReader { proxy in
                    let fraction = CGFloat(rtl ? last - page : page) / CGFloat(last)
                    MangaPagePreview(model: model, chapter: chapter, page: page, url: pages[page])
                        .id(pages[page])
                        .fixedSize()
                        .frame(width: proxy.size.width, height: 0, alignment: .bottom)
                        .offset(x: (fraction - 0.5) * max(0, proxy.size.width - 32), y: -16)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onDisappear { if model.scrub?.chapter == chapter { model.scrub = nil } }
    }
}

/// One picture for the slider. Changing pages drops the old picture and cancels its task, including
/// the wait before a cache miss reaches the source. A page on screen still gets the first decode.
private struct MangaPagePreview: View {
    let model: MangaReaderModel
    let chapter: Int
    let page: Int
    let url: String
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 4) {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: 92, height: 112)
            }
            Text(L10n.text("Page %lld", Int64(page + 1))).font(.caption.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 92)
        }
        .padding(8)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
        .task(priority: .utility) {
            if let kept = model.decodedPage(url, width: model.pagedWidth, part: .whole, trim: MangaStore.shared.trimsMargins) {
                image = kept.image
                return
            }
            guard let data = try? await model.pageData(url, chapter: chapter, delayIfUncached: .milliseconds(300)), !Task.isCancelled else { return }
            let picture = await MangaDecodeGate.shared.decode(foreground: false) {
                MangaImages.bitmap(data, width: 276, maxPixels: 336)
            }
            if !Task.isCancelled { image = picture }
        }
    }
}

/// The readers' auto-advance speed, under the speedometer button: a small popover on an iPhone too, where a plain
/// popover became a whole-screen sheet around one slider.
struct ReadingSpeedPanel: View {
    @Binding var pagesPerMinute: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("Reading Speed")).font(.subheadline.weight(.semibold))
                Spacer(minLength: 12)
                Text(L10n.text("%lld pages per minute", Int64(pagesPerMinute)))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            HStack(spacing: 12) {
                Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                Slider(value: $pagesPerMinute, in: range, step: 1)
                    .accessibilityLabel(L10n.text("Reading Speed"))
                Image(systemName: "hare.fill").foregroundStyle(.secondary)
            }
            .font(.footnote)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(width: 300)
        .animation(.snappy(duration: 0.2), value: pagesPerMinute)
        .presentationCompactAdaptation(.popover)
    }
}
#endif

private struct MangaReaderSpeedControl: View {
    @State private var store = MangaStore.shared
    @State private var showsSpeed = false

    var body: some View {
        #if os(tvOS)
        HStack(spacing: 16) {
            Button { store.autoAdvancePagesPerMinute = max(2, store.autoAdvancePagesPerMinute - 1) } label: { Image(systemName: "minus") }
                .buttonStyle(NovelRoundButtonStyle())
                .accessibilityLabel(L10n.text("Decrease Reading Speed"))
            Text(L10n.text("%lld pages per minute", Int64(store.autoAdvancePagesPerMinute)))
                .font(.system(size: 26, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .fixedSize()
            Button { store.autoAdvancePagesPerMinute = min(20, store.autoAdvancePagesPerMinute + 1) } label: { Image(systemName: "plus") }
                .buttonStyle(NovelRoundButtonStyle())
                .accessibilityLabel(L10n.text("Increase Reading Speed"))
        }
        #else
        Button { showsSpeed = true } label: {
            Image(systemName: "speedometer").font(.headline).frame(width: 36, height: 36)
        }
        .popover(isPresented: $showsSpeed, arrowEdge: .top) {
            ReadingSpeedPanel(pagesPerMinute: $store.autoAdvancePagesPerMinute, range: 2...20)
        }
        .accessibilityLabel(L10n.text("Reading Speed"))
        .accessibilityValue(L10n.text("%lld pages per minute", Int64(store.autoAdvancePagesPerMinute)))
        #endif
    }
}

/// How the reader lays pages out: the reading mode menu's switches.
private struct MangaPageOptions: View {
    let model: MangaReaderModel
    /// Opens Page Adjustments.
    let adjust: () -> Void
    @State private var store = MangaStore.shared
    var body: some View {
        // Paged reading only: the vertical column keeps a spread whole across its width.
        Toggle(L10n.text("Split Wide Pages"), menuIcon: "rectangle.split.2x1", isOn: $store.splitsSpreads)
            .disabled(!model.mode.paged)
        // Facing pages in a landscape view (#3844), and whether the first page stands alone so the printed spreads pair.
        Toggle(L10n.text("Two Pages in Landscape"), menuIcon: "book.pages", isOn: $store.pagesSideBySide)
            .disabled(!model.mode.paged)
        Toggle(L10n.text("First Page Alone"), menuIcon: "rectangle.portrait", isOn: $store.coverAlone)
            .disabled(!model.mode.paged || !store.pagesSideBySide)
        Toggle(L10n.text("Trim Margins"), menuIcon: "crop", isOn: Binding(get: { store.trimsMargins }, set: { trim in
            // Trimmed pages are shorter in the vertical column: stay on the same page.
            let position = model.position
            store.trimsMargins = trim
            if !model.mode.paged { model.target = position }
        }))
        #if !os(tvOS)
        if MangaPageTranslation.isAvailable {
            Toggle(L10n.text("Translate Button"), menuIcon: "character", isOn: Binding(
                get: { store.showsTranslateButton },
                set: { show in
                    store.showsTranslateButton = show
                    if !show, model.translation.showing { model.translation.toggle(url: "") }
                }
            ))
        }
        #endif
        // The vertical reader's right-edge scrubber (#10192): only that mode has one to hide.
        Toggle(L10n.text("Scroll Scrubber"), menuIcon: "arrow.up.and.down", isOn: $store.showsScrollScrubber)
            .disabled(model.mode != .vertical)
        Button(L10n.text("Page Adjustments"), menuIcon: "sun.max") { adjust() }
    }
}

#if !os(tvOS)
/// Page Adjustments: the pictures' brightness and warmth, the double-tap zoom and how many pages load ahead. A half
/// sheet, so the page shows the change above it; Reset puts back what the reader does by default.
private struct MangaPageAdjustments: View {
    @State private var store = MangaStore.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.text("Page Color")) {
                    LabeledContent(L10n.text("Brightness")) {
                        HStack(spacing: 8) {
                            Image(systemName: "sun.min").foregroundStyle(.secondary)
                            Slider(value: $store.pageBrightness, in: 0.5...2, step: 0.05)
                            Image(systemName: "sun.max").foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent(L10n.text("Warmth")) {
                        HStack(spacing: 8) {
                            Image(systemName: "snowflake").foregroundStyle(.secondary)
                            Slider(value: $store.pageWarmth, in: -1...1, step: 0.05)
                            Image(systemName: "flame").foregroundStyle(.secondary)
                        }
                    }
                }
                Section(L10n.text("Page Performance")) {
                    LabeledContent(L10n.text("Double-Tap Zoom")) {
                        HStack(spacing: 8) {
                            Slider(value: $store.pageZoomFactor, in: 1.5...4, step: 0.1)
                            Text(String(format: "%.1f\u{00D7}", store.pageZoomFactor)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    Stepper(value: $store.prefetchAhead, in: 0...12) {
                        LabeledContent(L10n.text("Preload Pages"),
                                       value: store.prefetchAhead == 0 ? L10n.text("Automatic") : "\(store.prefetchAhead)")
                    }
                    Toggle(L10n.text("Pre-cache Next Chapter"), isOn: $store.precacheNextChapter).settingsSwitch()
                }
                Section {
                    Button(L10n.text("Reset")) { store.resetPageAdjustments() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Page Adjustments"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        #else
        .frame(minWidth: 380, minHeight: 380)
        #endif
    }
}
#endif

/// Bookmark Chapter (#3721): keeps the chapter being read on the comic's page, to come back to.
private struct MangaBookmarkToggle: View {
    let model: MangaReaderModel
    @State private var store = MangaStore.shared
    var body: some View {
        let chapter = model.position.chapter
        Toggle(L10n.text("Bookmark Chapter"), menuIcon: "bookmark", isOn: Binding(
            get: { store.isBookmarked(model.chapterID(chapter), of: model.comic) },
            set: { _ in if model.chapters.indices.contains(chapter) { store.toggleBookmark(model.chapters[chapter], at: chapter, of: model.comic) } }))
    }
}

/// The comic's chapters, the one being read marked and finished ones dimmed with a checkmark; picking one opens it.
private struct MangaChapterPicker: View {
    let model: MangaReaderModel
    let pick: (Int) -> Void
    @State private var store = MangaStore.shared
    /// The reader has taken the list over; the opening scroll stops asking.
    @State private var scrolledByHand = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                List(Array(model.chapters.enumerated()), id: \.offset) { index, chapter in
                    let read = store.isChapterRead(chapter, of: model.comic)
                    Button { pick(index) } label: {
                        HStack {
                            Text(chapter.title)
                                .foregroundStyle(index == model.position.chapter ? .primary : Color.primary.opacity(read ? 0.55 : 1))
                            Spacer()
                            if index == model.position.chapter { Image(systemName: "book.fill").foregroundStyle(Brand.cyan) }
                            else if read { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    // The same long-press menu as on the comic's page (#3917).
                    .contextMenu { menu(chapter, at: index, read: read) }
                    .id(index)
                }
                // One scrollTo from onAppear was dropped before a long list had laid out, so the picker
                // opened at the first chapter instead of the one being read (#10683). Ask again as the
                // sheet settles, as the episode sheet's OpensAtEpisode does, until the reader scrolls.
                .task {
                    let chapter = model.position.chapter
                    guard model.chapters.indices.contains(chapter) else { return }
                    for delay in [0, 80, 250, 600] {
                        if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                        guard !Task.isCancelled, !scrolledByHand else { return }
                        reader.scrollTo(chapter, anchor: .center)
                    }
                }
                .onScrollByHand { scrolledByHand = true }
            }
            .navigationTitle(L10n.text("Chapters"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 480)
        #endif
        .presentationDetents([.medium, .large])
    }

    /// Mark as Read or Unread, Mark as Read Up to Here and Bookmark Chapter, as the comic page's chapter menu has them.
    @ViewBuilder private func menu(_ chapter: MangaChapter, at index: Int, read: Bool) -> some View {
        Button(read ? L10n.text("Mark as Unread") : L10n.text("Mark as Read"),
               systemImage: read ? "xmark.circle" : "checkmark.circle") {
            store.toggleChapterRead(chapter, of: model.comic)
        }
        if index > 0 {
            Button(L10n.text("Mark as Read Up to Here"), menuIcon: "text.badge.checkmark") {
                withAnimation(.smooth) { store.markChaptersRead(upTo: chapter, in: model.chapters, chapters: model.chapters, groupEnds: model.groupEnds, of: model.comic) }
            }
        }
        let bookmarked = store.isBookmarked(chapter.id, of: model.comic)
        Button(bookmarked ? L10n.text("Remove Bookmark") : L10n.text("Bookmark Chapter"), systemImage: bookmarked ? "bookmark.slash" : "bookmark") {
            store.toggleBookmark(chapter, at: index, of: model.comic)
        }
    }
}

#if os(macOS)
/// Brings a reader's controls up as the pointer reaches the top or the foot of the page, and puts them away once it has
/// left. Only a click in the middle of the page did, which nothing says: after a page or two the window had no button left,
/// not even its own, and quitting the app looked like the only way out (#10227).
struct ReaderBarsAtPointer: ViewModifier {
    @Binding var shown: Bool
    /// A panel of the reader's own is open, which goes with the controls.
    var inUse = false
    @State private var height: CGFloat = 0
    /// Shown by the pointer, not by a click: only then do they go by themselves.
    @State private var byPointer = false
    @State private var atEdge = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onContinuousHover { phase in
                let edge = if case .active(let point) = phase { point.y < 90 || point.y > height - 130 } else { false }
                if edge != atEdge { atEdge = edge }
                if edge, !shown {
                    byPointer = true
                    withAnimation(.smooth(duration: 0.2)) { shown = true }
                }
            }
            .onChange(of: shown) { _, shown in if !shown { byPointer = false } }
            .task(id: [atEdge, inUse]) {
                guard !atEdge, !inUse, byPointer else { return }
                // A menu, a popover or a sheet opened from the controls would close with them.
                repeat { guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return } } while Self.opened
                guard byPointer else { return }
                withAnimation(.smooth(duration: 0.2)) { shown = false }
            }
    }

    private static var opened: Bool {
        RunLoop.main.currentMode == .eventTracking || NSApp.windows.contains { $0.isVisible && ($0.isSheet || $0.className.contains("Popover")) }
    }
}

/// Puts a reader's controls up in the window's title bar, lined up with the bottom bar, and hides the window's close,
/// minimise and zoom buttons while they are up: with the toolbar hidden, macOS fades those in when the pointer comes near,
/// over the bar's close button. The reader's own close button, Esc and Command-W still close it; the buttons come back
/// with it. Not in full screen: there the strip at the top of the screen belongs to the menu bar and the title bar that
/// drop down, a click on it never reaches the reader, and its close button did nothing (#5530). So in full screen the
/// controls keep to the safe area, below that strip. Used by the manga and novel readers.
struct ReaderBarsInTitleBar: ViewModifier {
    @State private var fullScreen = false

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.container, edges: fullScreen ? [] : .top)
            .background { ReaderWindowProbe(fullScreen: $fullScreen) }
    }
}

private struct ReaderWindowProbe: NSViewRepresentable {
    @Binding var fullScreen: Bool

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) {
        probe.changed = { [binding = $fullScreen] value in if binding.wrappedValue != value { binding.wrappedValue = value } }
    }

    final class Probe: NSView {
        private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        var changed: ((Bool) -> Void)?
        private var watchers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            show(true, in: window)
            show(false, in: newWindow)
            watchers.forEach(NotificationCenter.default.removeObserver)
            watchers = []
            guard let newWindow else { return }
            // As the change starts, so the bar moves with the window and is never left under the strip.
            for (name, value) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)] {
                watchers.append(NotificationCenter.default.addObserver(forName: name, object: newWindow, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changed?(value) }
                })
            }
            let now = newWindow.styleMask.contains(.fullScreen)
            // After this pass: the view is being put in its window while SwiftUI updates.
            DispatchQueue.main.async { [weak self] in self?.changed?(now) }
        }

        private func show(_ shown: Bool, in window: NSWindow?) {
            for kind in Self.kinds { window?.standardWindowButton(kind)?.isHidden = !shown }
        }
    }
}
#endif
