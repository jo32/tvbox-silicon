import SwiftUI
import TVCore
#if canImport(Vision) && !os(tvOS)
import Vision
#endif

/// Translating manga pages on request: each page is read on the device (`MangaTextModel`,
/// or Vision for alphabets and Korean), and its bubbles are translated
/// into the app's language by the engine subtitles use (`AssistantSubtitles`: the device's own translation, or the
/// assistant's model), then drawn over the page where the words were. Nothing is read or sent until Translate Page is
/// tapped; while it is on, the page being read goes first and the next few are read and translated ahead
/// (`MangaTranslationPlan`), so a page turned to is already done. What a page said is kept in memory for the sitting,
/// so turning back to it shows the translation at once.
@MainActor @Observable final class MangaPageTranslation {
    typealias Spot = MangaTranslationPlan.Spot

    /// One recognised line and where it sits on the page, in fractions of the page as shown, from its top left.
    struct Block: Identifiable, Sendable {
        let id: Int
        let box: CGRect
        let original: String
        /// Lines of the page put together in it; its label is then laid out as a paragraph.
        var lines = 1
        var translated: String?
    }

    /// What the reader says under the page: what is being translated, or why a page on screen couldn't be.
    enum Status: Equatable {
        case working(MangaTranslationPlan.Progress)
        case failed(String)
    }

    private(set) var status: Status?
    /// The translation is on the page (the button then hides it).
    private(set) var showing = false
    /// What each page part read, by `key(url:part:trim:)`.
    private var pages: [String: [Block]] = [:]
    /// Pages that failed, by key, with why: shown while they are on screen, and retried when translation is turned on
    /// again instead of spinning on "Translating…" for good.
    @ObservationIgnored private var failures: [String: String] = [:]
    /// Pages whose every line has been through the engine.
    @ObservationIgnored private var complete: Set<String> = []
    /// Where each page part is in the comic, by key.
    @ObservationIgnored private var spots: [String: Spot] = [:]
    /// Page parts on screen now, and their pictures until they have been read.
    @ObservationIgnored private var onScreen: [String: Spot] = [:]
    @ObservationIgnored private var pictures: [String: CGImage] = [:]
    /// Pages fetched to be read ahead, by `preparedKey`: the parts each turned out to have (both halves of a spread the
    /// paged reader splits, or the whole page); empty when it couldn't be fetched.
    @ObservationIgnored private var prepared: [String: [String]] = [:]
    /// The page being read now (one at a time: Vision takes the memory of a page, and the next is read while this one
    /// is translated).
    @ObservationIgnored private var reading: (spot: Spot, task: Task<Void, Never>)?
    /// Page parts whose picture is being read now, so turning translation off and on again does not read the same
    /// page twice side by side while the cancelled read is still stopping.
    @ObservationIgnored private var readingKeys: Set<String> = []
    /// Lines waiting for a request, by key: ranges of the page's blocks.
    @ObservationIgnored private var waiting: [String: [Range<Int>]] = [:]
    @ObservationIgnored private var jobs: [Job] = []
    /// When each page was read, for the log's waiting times.
    @ObservationIgnored private var readAt: [String: Date] = [:]
    /// The assistant's client and model, made once for the sitting: each page used to list the models again first.
    @ObservationIgnored private var connection: Task<LiveSubtitleTranslator.Connection, Error>?
    @ObservationIgnored weak var reader: MangaReaderModel?

    /// One request: some of a page's lines, through a translator of their own.
    private final class Job {
        let key: String
        let range: Range<Int>
        let translator: LiveSubtitleTranslator
        let started = Date()
        var timeout: Task<Void, Never>?
        /// When its page stopped being wanted, while that may yet pass.
        var unwanted: Date?
        init(key: String, range: Range<Int>, translator: LiveSubtitleTranslator) {
            self.key = key; self.range = range; self.translator = translator
        }
    }

    /// Offered where a translation engine runs and Vision reads text: not on Apple TV.
    static var isAvailable: Bool {
        #if canImport(Vision) && !os(tvOS)
        return AssistantSubtitles.isAvailable
        #else
        return false
        #endif
    }

    /// The device's translation session is wanted while it translates (`subtitleTranslation(active:)`).
    var needsSession: Bool { showing && SubtitleTranslationEngine.current == .onDevice }

    /// The engine's name, beside the progress.
    var engineName: String? {
        switch SubtitleTranslationEngine.current {
        case .onDevice: L10n.text("Apple Translation")
        case .assistant: L10n.text("AI")
        case nil: nil
        }
    }

    func key(url: String, part: MangaPiece.Part, trim: Bool) -> String { "\(url)|\(part.rawValue)|\(trim)" }

    /// The blocks to draw on this page part, while the translation shows.
    func blocks(url: String, part: MangaPiece.Part, trim: Bool) -> [Block] {
        showing ? pages[key(url: url, part: part, trim: trim)] ?? [] : []
    }

    /// Translate tapped: the pages on screen and the next few are read and translated while it is on, so turning a
    /// page needs no second tap; tapped again, it hides and the work stops. Pages already done stay cached for the
    /// sitting, and a page that failed is retried on the next turn-on.
    func toggle(url: String) {
        if showing {
            showing = false
            status = nil
            // The slot stays taken until the cancelled read has actually stopped (it clears itself and pumps):
            // clearing it here let a quick turn back on start the same page's OCR a second time beside the first.
            reading?.task.cancel()
            for job in jobs { end(job) }
            jobs = []
            waiting = [:]
            onScreen = [:]
            pictures = [:]
            return
        }
        failures = [:]
        // Also after a download that failed: the tap asks for it again.
        Task { try? await AIUpscaleModels.shared.prepare(MangaTextModel.modelID, retry: true) }
        prepared = prepared.filter { entry in
            MangaTranslationPlan.prepared(entry.value) { pages[$0] != nil }
        }
        showing = true
        // The pages on screen report themselves as the button redraws them: the first one read is then the one being
        // read, not the one the reader last scrolled to.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.pump()
        }
    }

    /// A page image is on screen. `image` is the picture as shown, so the blocks line up with what the reader sees.
    func pageShown(url: String, part: MangaPiece.Part, trim: Bool, chapter: Int, page: Int, image: CGImage) {
        guard showing else { return }
        let key = key(url: url, part: part, trim: trim), spot = Spot(chapter: chapter, page: page)
        spots[key] = spot
        onScreen[key] = spot
        if pages[key] == nil, failures[key] == nil { pictures[key] = image }
        pump()
    }

    /// The page image left the screen.
    func pageGone(url: String, part: MangaPiece.Part, trim: Bool) {
        let key = key(url: url, part: part, trim: trim)
        guard onScreen.removeValue(forKey: key) != nil else { return }
        pictures[key] = nil
        pump()
    }

    /// The reader moved on (or back): pages left behind stop, the ones now near start.
    func readerMoved() { if showing { pump() } }

    // MARK: - Scheduling

    /// Where the reader is, and the pages worth working on, most urgent first.
    private func wanted() -> [Spot] {
        guard let reader else { return Array(Set(onScreen.values)).sorted() }
        let position = Spot(chapter: reader.position.chapter, page: reader.position.page)
        let reading = MangaTranslationPlan.reading(position: position, onScreen: Set(onScreen.values), paged: reader.mode.paged)
        return MangaTranslationPlan.wanted(reading: reading, onScreen: Set(onScreen.values),
                                           chapters: reader.loaded.map { (index: $0.index, count: $0.pages.count) })
    }

    /// The page parts known for a page: those on screen, else those it was fetched as.
    private func keys(at spot: Spot) -> [String]? {
        let shown = onScreen.filter { $0.value == spot }.map(\.key).sorted()
        if !shown.isEmpty { return shown }
        return preparedKey(spot).flatMap { prepared[$0] }
    }

    private func preparedKey(_ spot: Spot) -> String? {
        guard let reader, let url = reader.translationURL(spot) else { return nil }
        return "\(url)|\(MangaStore.shared.trimsMargins)|\(reader.mode.paged && reader.pagedSplit)"
    }

    private func settled(_ key: String) -> Bool { complete.contains(key) || failures[key] != nil }

    /// How long a request goes on for a page no longer wanted, in case it comes back.
    private static let dropDelay = 0.8

    /// Everything that should happen now: requests for pages left behind stop, the next page is read, and requests
    /// start for the most urgent lines, as many at once as the engine takes.
    private func pump() {
        guard showing else { return }
        let wanted = wanted(), wantedSet = Set(wanted)
        for job in jobs {
            guard !(spots[job.key].map(wantedSet.contains) ?? false) else { job.unwanted = nil; continue }
            // Scrolled past: what already arrived stays (the memory keeps it), the rest goes back to wait. Not at
            // once: while the column jumps, rows come and go for a moment and the page may be back on screen.
            guard let since = job.unwanted else {
                job.unwanted = Date()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.dropDelay))
                    self?.pump()
                }
                continue
            }
            guard Date().timeIntervalSince(since) >= Self.dropDelay - 0.05 else { continue }
            Diagnostics.shared.record(.info, "translate", "manga page dropped at=\(spots[job.key]?.description ?? "-")")
            end(job)
            jobs.removeAll { $0 === job }
            waiting[job.key, default: []].insert(job.range, at: 0)
        }
        // Pages read before but not finished (translation turned off midway, or scrolled past) go back in line.
        for spot in wanted {
            for key in keys(at: spot) ?? [] where pages[key] != nil && !settled(key) && waiting[key] == nil
                && !jobs.contains(where: { $0.key == key }) {
                queue(key)
            }
        }
        if reading == nil { readNext(wanted) }
        let limit = SubtitleTranslationEngine.current == .onDevice ? 1 : MangaTranslationPlan.modelRequests
        while jobs.count < limit,
              let key = MangaTranslationPlan.first(waiting.keys.sorted(), in: wanted, spot: { self.spots[$0] }),
              var ranges = waiting[key], !ranges.isEmpty {
            let range = ranges.removeFirst()
            waiting[key] = ranges.isEmpty ? nil : ranges
            start(key: key, range: range)
        }
        updateStatus(wanted)
    }

    /// Reads the first wanted page not read yet: from its picture when it is on screen, else fetched as the reader would
    /// show it.
    private func readNext(_ wanted: [Spot]) {
        for spot in wanted {
            let shown = onScreen.filter { $0.value == spot }.map(\.key).sorted()
            if let key = shown.first(where: { pages[$0] == nil && failures[$0] == nil && pictures[$0] != nil && !readingKeys.contains($0) }),
               let picture = pictures[key] {
                read([(key, picture)], at: spot)
                return
            }
            guard shown.isEmpty, let reader, let id = preparedKey(spot), prepared[id] == nil else { continue }
            reading = (spot, Task { [weak self] in
                let pieces = await reader.translationPieces(spot)
                guard let self else { return }
                if Task.isCancelled || !self.showing {
                    if self.reading?.spot == spot { self.reading = nil }
                    self.pump()
                    return
                }
                let trim = MangaStore.shared.trimsMargins
                let keyed = (pieces ?? []).compactMap { piece -> (key: String, image: CGImage)? in
                    guard let url = reader.translationURL(spot) else { return nil }
                    return (key: self.key(url: url, part: piece.part, trim: trim), image: piece.image)
                }
                self.prepared[id] = keyed.map(\.key)
                for piece in keyed { self.spots[piece.key] = spot }
                if self.reading?.spot == spot { self.reading = nil }
                self.read(keyed.filter { self.pages[$0.key] == nil && self.failures[$0.key] == nil }, at: spot)
            })
            return
        }
    }

    /// Reads the words on page parts, one after another, then queues their lines.
    private func read(_ pieces: [(key: String, image: CGImage)], at spot: Spot) {
        guard !pieces.isEmpty else { reading = nil; pump(); return }
        for piece in pieces { pictures[piece.key] = nil; readingKeys.insert(piece.key) }
        reading = (spot, Task { [weak self] in
            for piece in pieces {
                if Task.isCancelled { break }
                let started = Date()
                let blocks = await Self.read(piece.image)
                guard let self else { return }
                if Task.isCancelled || !self.showing { break }
                self.didRead(piece.key, blocks: blocks, seconds: Date().timeIntervalSince(started))
            }
            guard let self else { return }
            for piece in pieces { self.readingKeys.remove(piece.key) }
            if self.reading?.spot == spot { self.reading = nil }
            // Also after a cancel: if translation was turned back on meanwhile, the page is wanted again and
            // only now may its read start (once, not beside the cancelled one).
            self.pump()
        })
    }

    private func didRead(_ key: String, blocks: [Block], seconds: Double) {
        Diagnostics.shared.record(.info, "translate", "manga page read at=\(spots[key]?.description ?? "-") lines=\(blocks.count) \(String(format: "%.2fs", seconds))")
        guard !blocks.isEmpty else {
            failures[key] = L10n.text("No text found on this page.")
            return
        }
        pages[key] = blocks
        pictures[key] = nil
        readAt[key] = Date()
        // The device translates from a language it is told, and needs words enough to tell it by; the assistant's
        // model needs neither.
        if SubtitleTranslationEngine.current == .onDevice, SubtitleAITranslation.language(ofTexts: blocks.map(\.original)) == nil {
            failures[key] = L10n.text("Not enough text on this page to translate.")
            return
        }
        queue(key)
    }

    /// The page's lines, waiting for requests: the whole page for the device, which batches them itself; for the
    /// model, batches sent side by side.
    private func queue(_ key: String) {
        guard let blocks = pages[key] else { return }
        // Only lines still without an answer: a page put back in line (turned off midway, scrolled past) used to
        // re-send every line, including the ones already translated and on screen.
        let pending = blocks.indices.filter { blocks[$0].translated == nil }
        guard !pending.isEmpty else { complete.insert(key); return }
        var runs: [Range<Int>] = []
        for index in pending {
            if let last = runs.last, last.upperBound == index { runs[runs.count - 1] = last.lowerBound..<(index + 1) }
            else { runs.append(index..<(index + 1)) }
        }
        if SubtitleTranslationEngine.current == .onDevice {
            waiting[key] = runs
        } else {
            let lines = blocks.map(\.original)
            waiting[key] = runs.flatMap { run in
                MangaTranslationPlan.chunks(Array(lines[run])).map {
                    ($0.lowerBound + run.lowerBound)..<($0.upperBound + run.lowerBound)
                }
            }
        }
    }

    // MARK: - Requests

    /// The page's lines through the subtitle engines, as a video page's title and synopsis go (`DetailTranslation`):
    /// the lines are cues at time zero, and each shows translated as its answer lands.
    private func start(key: String, range: Range<Int>) {
        guard let blocks = pages[key], blocks.indices.contains(range.lowerBound), range.upperBound <= blocks.count else { return }
        let cues = SubtitleAITranslation.cues(blocks[range].map(\.original))
        // One connection for the sitting, shared by the requests side by side.
        let connect: () async throws -> LiveSubtitleTranslator.Connection = { [weak self] in
            if let self { return try await self.connected() }
            return try await AssistantSubtitles.connect()
        }
        guard let translator = AssistantSubtitles.translator(title: reader?.comic.title, cues: { _, _ in cues }, connect: connect) else {
            failures[key] = L10n.text("No text found on this page.")
            waiting[key] = nil
            return
        }
        let job = Job(key: key, range: range, translator: translator)
        jobs.append(job)
        translator.linesChanged = { [weak self, weak job] in if let job { self?.update(job) } }
        translator.stateChanged = { [weak self, weak job] in if let job { self?.update(job) } }
        let waited = readAt[key].map { String(format: "%.1fs", Date().timeIntervalSince($0)) } ?? "-"
        Diagnostics.shared.record(.info, "translate", "manga page at=\(spots[key]?.description ?? "-") lines=\(cues.count) of=\(blocks.count) waited=\(waited) target=\(translator.target)")
        translator.advance(to: 0)
        // An engine that never answers (a model that hangs, a language download that never starts) must not leave
        // the page on "Translating…" for good.
        job.timeout = Task { [weak self, weak job] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self, let job, self.jobs.contains(where: { $0 === job }) else { return }
            self.fail(job.key, L10n.text("Translation timed out. Turn translation off and on to retry."))
        }
        update(job)
    }

    /// The assistant's connection, made once and shared by the requests side by side.
    private func connected() async throws -> LiveSubtitleTranslator.Connection {
        let task = connection ?? Task { try await AssistantSubtitles.connect() }
        connection = task
        do { return try await task.value } catch {
            connection = nil
            throw error
        }
    }

    private func update(_ job: Job) {
        guard jobs.contains(where: { $0 === job }), var blocks = pages[job.key] else { return }
        let range = job.range.clamped(to: blocks.indices)
        let lines = job.translator.lines(blocks[range].map(\.original))
        for (index, line) in zip(range, lines) where line != blocks[index].original {
            blocks[index].translated = line
        }
        pages[job.key] = blocks
        switch job.translator.state {
        case .translating: break
        case .failed(let message): fail(job.key, message)
        case .sameLanguage:
            // A page in the app's language already; part of a page, its lines simply stay as they are.
            if range.count == blocks.count {
                fail(job.key, AssistantSubtitles.status(.sameLanguage) ?? "")
            } else {
                finish(job)
            }
        // Ready right after a batch, the translator may yet start another (lines the model left out get a second
        // try): finished only if it is still ready once that has had its turn. A line the engine copied as it was
        // (a name, a number) simply has no label.
        case .ready:
            Task { [weak self, weak job] in
                guard let self, let job, job.translator.state == .ready else { return }
                self.finish(job)
            }
        }
        updateStatus(wanted())
    }

    private func finish(_ job: Job) {
        guard jobs.contains(where: { $0 === job }) else { return }
        end(job)
        jobs.removeAll { $0 === job }
        let key = job.key
        if waiting[key] == nil, !jobs.contains(where: { $0.key == key }), failures[key] == nil {
            complete.insert(key)
            let waited = readAt[key].map { String(format: "%.1fs", Date().timeIntervalSince($0)) } ?? "-"
            Diagnostics.shared.record(.info, "translate", "manga page done at=\(spots[key]?.description ?? "-") since read=\(waited)")
        }
        pump()
    }

    /// A page couldn't be translated: its other requests stop, and it says why while it is on screen.
    private func fail(_ key: String, _ message: String) {
        failures[key] = message
        waiting[key] = nil
        for job in jobs where job.key == key { end(job) }
        jobs.removeAll { $0.key == key }
        pump()
    }

    private func end(_ job: Job) {
        job.timeout?.cancel()
        job.translator.linesChanged = {}
        job.translator.stateChanged = {}
        job.translator.stop()
    }

    // MARK: - What the reader says

    private func updateStatus(_ wanted: [Spot]) {
        guard showing else { status = nil; return }
        var working = Set(jobs.compactMap { spots[$0.key] })
        for key in waiting.keys { if let spot = spots[key] { working.insert(spot) } }
        if let spot = reading?.spot { working.insert(spot) }
        var settledSpots = Set<Spot>()
        for spot in wanted where !working.contains(spot) {
            if let keys = keys(at: spot), keys.allSatisfy(settled) { settledSpots.insert(spot) }
        }
        let progress = MangaTranslationPlan.progress(wanted: wanted, working: working, settled: settledSpots) { spot in
            var done = 0, total = 0
            for key in self.keys(at: spot) ?? [] {
                guard let blocks = self.pages[key] else { continue }
                total += blocks.count
                done += self.complete.contains(key) ? blocks.count : self.done(key, blocks)
            }
            return (done, total)
        }
        let screen = Set(onScreen.values)
        let next: Status?
        if let progress, working.contains(where: screen.contains) {
            next = .working(progress)
        } else if let failed = onScreen.sorted(by: { $0.value < $1.value }).lazy.compactMap({ self.failures[$0.key] }).first {
            next = .failed(failed)
        } else {
            next = progress.map(Status.working)
        }
        if next != status { status = next }
    }

    /// Lines of a page being translated that have their answer: translated, or in requests already finished.
    private func done(_ key: String, _ blocks: [Block]) -> Int {
        var pending = Set<Int>()
        for range in waiting[key] ?? [] { pending.formUnion(range) }
        for job in jobs where job.key == key { pending.formUnion(job.range) }
        return blocks.indices.filter { !pending.contains($0) || blocks[$0].translated != nil }.count
    }

    // MARK: - Reading

    /// Pictures are read at most this wide: wider only costs time and memory, and pages are rarely drawn wider.
    private nonisolated static let readingWidth = 1440

    /// The words on a page picture, line by line, with where each sits. Vision reads the languages manga is printed
    /// in; a line it is unsure of is left out rather than translated into nonsense. Vision shrinks what it is given to
    /// a size of its own, so a tall webtoon strip is read in squares, top to bottom, overlapping so no line is cut
    /// (whole, most of a strip's lines came out too small to read: 1 to 5 of 12 in a test strip, against 9 to 12).
    private nonisolated static func read(_ image: CGImage) async -> [Block] {
        #if canImport(Vision) && !os(tvOS)
        // Not detached: a detached task ignores cancellation, so turning translation off left Vision reading every
        // remaining tile of a tall strip, and turning it back on started the same page again beside it. This
        // nonisolated function already runs off the main actor, and the tile loop stops between tiles.
        do {
            guard !Task.isCancelled, let gray = grayscale(image, width: min(image.width, readingWidth)) else { return [] }
            let width = gray.width, height = gray.height
            // A page of ordinary shape is read whole, as before; a strip in squares.
            let side = height <= width * 8 / 5 ? height : width, overlap = width / 6
            // Without the model (no connection, a failed download) Vision reads what it can, as before.
            let model = try? await AIUpscaleModels.shared.prepare(MangaTextModel.modelID)
            var seen: [(box: CGRect, text: String)] = [], lines: [MangaTextLine] = []
            var top = 0
            while top < height, !Task.isCancelled {
                let bottom = min(height, top + side)
                guard let tile = gray.cropping(to: CGRect(x: 0, y: top, width: width, height: bottom - top)) else { break }
                // Each square keeps the lines centred in its own part; the overlap belongs half to each neighbour.
                let own = (top == 0 ? 0 : top + overlap / 2)..<(bottom == height ? height : bottom - overlap / 2)
                func placed(_ box: CGRect) -> CGRect? {
                    let box = CGRect(x: box.minX, y: (CGFloat(top) + box.minY * CGFloat(bottom - top)) / CGFloat(height),
                                     width: box.width, height: box.height * CGFloat(bottom - top) / CGFloat(height))
                    return own.contains(Int(box.midY * CGFloat(height))) ? box : nil
                }
                for line in recognize(tile) { if let box = placed(line.box) { seen.append((box, line.text)) } }
                if let model, !MangaTextBubbles.isKorean(seen.map(\.text)), let found = try? await MangaTextModel.shared.lines(tile, model: model) {
                    for line in found { if let box = placed(line.box) { lines.append(MangaTextLine(box: box, text: line.text, vertical: line.vertical)) } }
                }
                if bottom == height { break }
                top = bottom - overlap
            }
            if lines.isEmpty || MangaTextBubbles.visionReads(seen.map(\.text), model: lines.map(\.text)) {
                lines = seen.map { MangaTextLine(box: $0.box, text: $0.text, vertical: false) }
            }
            return MangaTextBubbles.bubbles(lines, aspect: Double(width) / Double(height)).prefix(60).enumerated().map {
                Block(id: $0.offset, box: $0.element.box, original: $0.element.text, lines: $0.element.lines)
            }
        }
        #else
        return []
        #endif
    }

    #if canImport(Vision) && !os(tvOS)
    /// The lines Vision finds in a picture, boxes from its top left.
    private nonisolated static func recognize(_ image: CGImage) -> [(box: CGRect, text: String)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Vision's floor is 1/32 of the picture's height, and a bubble's glyphs in a square tile (or a whole page)
        // sit under it: small text is dropped without a word. A hundredth keeps them and still skips the artwork's
        // specks.
        request.minimumTextHeight = 0.01
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = false
        let wanted = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
        if let supported = try? request.supportedRecognitionLanguages() {
            let languages = wanted.filter { language in supported.contains { $0.hasPrefix(String(language.prefix(2))) } }
            if !languages.isEmpty { request.recognitionLanguages = languages }
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let observations = request.results else { return [] }
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.2 else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // Vision's boxes count from the bottom left; the reader draws from the top.
            let box = observation.boundingBox
            return (CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height), text)
        }
    }
    #endif

    /// A one-byte-a-pixel copy at `width`: a quarter of the memory of the colour page, and all text recognition looks at.
    private nonisolated static func grayscale(_ image: CGImage, width: Int) -> CGImage? {
        guard image.width > 0, image.height > 0, width > 0 else { return nil }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// What the reader says while pages are translated: the page being worked on, how many more are waiting, and a ring
/// filling as its lines come back; or why a page on screen couldn't be translated.
struct MangaTranslationStatusView: View {
    let status: MangaPageTranslation.Status
    let engine: String?

    var body: some View {
        switch status {
        case .working(let progress):
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 2)
                    Circle().trim(from: 0, to: progress.fraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 12, height: 12)
                .animation(.smooth(duration: 0.25), value: progress.fraction)
                Text(progress.waiting > 0
                     ? L10n.text("Translating page %d · %d waiting", progress.page, progress.waiting)
                     : L10n.text("Translating page %d", progress.page))
                    .monospacedDigit()
                if let engine { Text(engine).foregroundStyle(.white.opacity(0.55)) }
            }
            .accessibilityElement(children: .combine)
        case .failed(let message):
            Text(message)
        }
    }
}

/// A page's translation drawn over it: each line in a dark label where its words were, sized to the line it
/// covers. The labels take no touches, so taps still turn pages and show the controls.
struct MangaPageTranslationOverlay: View {
    let blocks: [MangaPageTranslation.Block]
    /// The page picture's shape (width over height), for the letterbox inside the frame.
    let aspect: CGFloat
    var alignment: Alignment = .center

    var body: some View {
        GeometryReader { proxy in
            let drawn = Self.drawn(in: proxy.size, aspect: aspect, alignment: alignment)
            ZStack(alignment: .topLeading) {
                ForEach(blocks) { block in
                    if let translated = block.translated {
                        let paragraph = block.lines > 1 || block.box.height * drawn.height > block.box.width * drawn.width * 1.5
                        let box = CGRect(x: drawn.minX + block.box.minX * drawn.width,
                                         y: drawn.minY + block.box.minY * drawn.height,
                                         width: block.box.width * drawn.width,
                                         height: block.box.height * drawn.height)
                        Text(translated)
                            .font(.system(size: Self.size(translated, block, in: box), weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.45)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            // A bubble's label covers all of its words: they showed around a translation shorter than they are.
                            .frame(width: paragraph ? max(box.width, 44) : nil, height: paragraph ? max(box.height, 14) : nil)
                            .background(.black.opacity(paragraph ? 0.8 : 0.68), in: RoundedRectangle(cornerRadius: 4))
                            .frame(width: max(box.width, paragraph ? 44 : 24), height: max(box.height, 14))
                            .position(x: box.midX, y: box.midY)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// A line's letters as tall as the line; a bubble's as large as lets the translation fill it.
    private static func size(_ text: String, _ block: MangaPageTranslation.Block, in box: CGRect) -> CGFloat {
        guard block.lines > 1 || box.height > box.width * 1.5 else { return min(max(box.height * 0.85, 9), 30) }
        // An alphabet's letters are about half as wide as they are tall.
        let squares = text.unicodeScalars.reduce(0.0) { $0 + ($1.value > 0x2E7F ? 1 : 0.5) }
        return min(max((box.width * box.height / (max(1, squares) * 1.45)).squareRoot(), 9), 30)
    }

    /// Where the page picture sits inside its frame, fitted and aligned as the reader aligns it.
    static func drawn(in size: CGSize, aspect: CGFloat, alignment: Alignment) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        var width = size.width, height = width / aspect
        if height > size.height { height = size.height; width = height * aspect }
        let x: CGFloat = switch alignment.horizontal {
        case .leading: 0
        case .trailing: size.width - width
        default: (size.width - width) / 2
        }
        return CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
    }
}
