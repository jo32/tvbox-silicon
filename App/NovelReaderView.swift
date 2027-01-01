import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import CoreGraphics
import TVCore
#if os(iOS)
import PhotosUI
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// One illustration in the scroll reader. The chapter's pictures are decoded off the main thread before
/// it shows (`NovelIllustrations.prepare`); one let go since is decoded again off the main thread. A missing or
/// broken picture leaves a small caption instead of failing the chapter.
struct NovelChapterImage: View {
    let image: NovelContentImage
    let book: NovelBook
    @State private var cgImage: CGImage?

    init(image: NovelContentImage, book: NovelBook) {
        self.image = image; self.book = book
        _cgImage = State(initialValue: NovelIllustrations.cached(book, file: image.file))
    }

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else if let size = NovelIllustrations.size(book, file: image.file) {
                // Being decoded again: its room is kept, so the lines below don't jump.
                Color.clear.aspectRatio(size, contentMode: .fit).frame(maxWidth: .infinity)
            } else if !image.alt.isEmpty {
                Text(image.alt).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .task(id: image.file) {
            guard cgImage == nil else { return }
            cgImage = await NovelIllustrations.fetch(book, image)
        }
    }
}

// The reader follows Readest's page (github.com/readest/readest): pages that fit the screen exactly, justified text
// with indented paragraphs, the chapter's title small in the top margin and how far the chapter goes at the foot,
// named page colours, and one panel at the bottom with progress, contents, type and colour.

/// One line of the scroll layout: a chapter's heading or a run of its text.
struct NovelLine: Identifiable, Hashable {
    let id: String
    let chapter: Int
    /// The line's place in its chapter, for saving how far reading got.
    let offset: Int
    let text: String
    let heading: Bool
    /// The rest of a long paragraph cut into pieces: no indent, no gap above.
    let continued: Bool
    /// An EPUB illustration this line stands for; `text` is the one-character marker. Nil for ordinary text.
    var image: NovelContentImage? = nil
}

#if os(iOS)
/// SwiftUI's full-screen presentation can retain an old status-bar preference until its hosting controllers refresh.
private struct NovelStatusBarRefresh: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard context.coordinator.hidden != hidden else { return }
        context.coordinator.hidden = hidden
        DispatchQueue.main.async { [weak controller] in
            var current = controller
            while let viewController = current {
                viewController.setNeedsStatusBarAppearanceUpdate()
                current = viewController.parent
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var hidden: Bool? }
}

private struct NovelScrollRequest: Equatable {
    let id = UUID()
    let line: String
    let duration: Double?
    let linear: Bool
}
#endif

/// Where reading is in the page layout: a chapter and the first character on screen.
struct NovelPlace: Hashable {
    var chapter: Int
    var location: Int
}

/// What a set of pages was laid out for; a change sets the chapters again.
struct NovelPageKey: Equatable {
    var style: NovelTypeStyle
    var width: Double
    var height: Double
    var columns: Int
}

/// The reader's state: the chapters fetched, where reading is, and the neighbours fetched ahead.
@MainActor @Observable final class NovelReaderModel {
    let book: NovelBook
    let chapters: [NovelChapter]
    /// Chapter texts fetched so far, the ones near the reader kept, in the script the reader picked.
    private(set) var contents: [Int: NovelContent] = [:]
    /// The same chapters as the source sent them, to convert again when the script changes (#1007).
    @ObservationIgnored private var fetched: [Int: NovelContent] = [:]
    /// Chapter titles in the picked script, made on first use; the chapters themselves keep the source's titles,
    /// which finding a chapter in another source matches on.
    @ObservationIgnored private var displayTitles: (script: NovelScript, titles: [String])?
    private(set) var failure: String?
    /// The chapter and place `failure` is about, for trying again.
    @ObservationIgnored private var failed: (chapter: Int, position: Double, location: Int?)?
    private(set) var nextFailure: String?
    /// A neighbouring chapter being fetched for a page turn.
    private(set) var fetching: Int?
    /// Why a chapter's text couldn't be fetched. The reader still goes to it and past it (#9423).
    private(set) var missing: [Int: String] = [:]

    // Page layout.
    private(set) var place: NovelPlace?
    @ObservationIgnored private var paged: [Int: NovelPages] = [:]
    @ObservationIgnored private var pagedKey: NovelPageKey?
    /// Goes up when pages set without some of their pictures are set again with them.
    private var pictureRound = 0

    // Scroll layout: the chapters shown one after another; reading on appends the next one.
    private(set) var lines: [NovelLine] = []
    private(set) var loaded: [Int] = []
    private var counts: [Int: Int] = [:]
    private(set) var loadingNext = false
    var autoAdvance = false
    /// The line at the top of the screen.
    var anchor: String?
    #if os(iOS)
    fileprivate private(set) var scrollRequest: NovelScrollRequest?
    @ObservationIgnored fileprivate var isManuallyScrolling = false
    #endif
    /// Index of each line in `lines` by its id, so anchor lookups stay O(1) as chapters accumulate; not observed.
    @ObservationIgnored private var lineIndex: [String: Int] = [:]
    /// Heights measured as lines draw, for turning a screen at a time; not observed.
    @ObservationIgnored var heights: [String: CGFloat] = [:]
    /// The longest displacement in the active touch. Tracking the touch must not invalidate the scroll layout.
    @ObservationIgnored var scrollTouchDistance: CGFloat = 0
    @ObservationIgnored private var progress = NovelLibrary.ReaderProgress()
    /// The shelf this book was opened from (#7599): a reader torn down by a profile switch saves nowhere else.
    @ObservationIgnored private let shelfGeneration = NovelStore.shared.shelfGeneration
    @ObservationIgnored private var saved = Date.distantPast
    /// Goes up with every chapter opened, so one that fails late doesn't replace the one opened after it.
    @ObservationIgnored private var openings = 0

    init(_ reading: NovelReading) {
        book = reading.book
        chapters = reading.chapters
    }

    private func setLines(_ newLines: [NovelLine]) {
        lines = newLines
        lineIndex = Dictionary(newLines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func appendLines(_ added: [NovelLine]) {
        let base = lines.count
        for (offset, line) in added.enumerated() { lineIndex[line.id] = base + offset }
        lines += added
    }

    private var pagesLayout: Bool { NovelStore.shared.pageTurn == .pages }
    var currentChapter: Int { pagesLayout ? (place?.chapter ?? 0) : scrollChapter }
    private var scrollChapter: Int {
        guard let anchor, let at = lineIndex[anchor], lines.indices.contains(at) else { return loaded.first ?? place?.chapter ?? 0 }
        return lines[at].chapter
    }
    var currentTitle: String { title(of: currentChapter) }
    /// A chapter's title as the reader shows it, in the picked script.
    func title(of index: Int) -> String {
        guard chapters.indices.contains(index) else { return "" }
        let script = NovelStore.shared.script
        guard script != .original else { return chapters[index].title }
        if displayTitles?.script != script { displayTitles = (script, script.convert(chapters.map(\.title))) }
        return displayTitles?.titles[index] ?? chapters[index].title
    }
    /// The chapters with their titles in the picked script, for the table of contents.
    var displayChapters: [NovelChapter] {
        guard NovelStore.shared.script != .original else { return chapters }
        return chapters.map { chapter in
            var shown = chapter
            shown.title = title(of: chapter.index)
            return shown
        }
    }
    var readable: [NovelChapter] { chapters.filter { !$0.isVolume } }
    func previous(_ index: Int) -> Int? { chapters[..<min(index, chapters.count)].last { !$0.isVolume }?.index }
    func next(_ index: Int) -> Int? { index + 1 < chapters.count ? chapters[(index + 1)...].first { !$0.isVolume }?.index : nil }
    /// Readable chapters after `index`, skipping volume dividers (#8902).
    func remainingChapters(after index: Int) -> Int {
        guard index + 1 < chapters.count else { return 0 }
        return chapters[(index + 1)...].reduce(0) { $0 + ($1.isVolume ? 0 : 1) }
    }
    /// The current chapter's place among the readable ones, from 0.
    var readableIndex: Int { readable.firstIndex { $0.index == currentChapter } ?? 0 }
    /// "12 / 340 · 4%", counting chapters only.
    var progressText: String {
        guard !readable.isEmpty else { return "" }
        let percent = Int((Double(readableIndex + 1) / Double(readable.count) * 100).rounded())
        return "\(readableIndex + 1) / \(readable.count) · \(percent)%"
    }

    // MARK: Fetching

    /// A fetched chapter as shown: the picked script, then the reader's purification rules
    /// (#3221, #8868). The fetched copy stays whole, so removing a rule restores the text.
    private static func display(_ source: NovelContent) -> NovelContent {
        NovelPurify(rules: NovelStore.shared.purifyRules).apply(NovelStore.shared.script.convert(source))
    }

    func load(_ index: Int, refresh: Bool = false) async throws -> NovelContent {
        if !refresh, let content = contents[index] { return content }
        let source = try await NovelBooks.shared.content(book, chapters: chapters, index: index, refresh: refresh)
        // Its pictures are downloaded (a source's, #3584) and decoded off the main thread before the chapter is laid
        // out (#6931); pages laid out before a slow site's arrived are laid out again with them.
        if let late = await NovelIllustrations.prepare(book, source) {
            Task { [weak self] in
                await late.value
                guard let self, contents[index] != nil else { return }
                paged[index] = nil
                pictureRound += 1
            }
        }
        if refresh { paged[index] = nil }
        lineStarts[index] = nil
        fetched[index] = source
        let content = Self.display(source)
        contents[index] = content
        missing[index] = nil
        // Keep the chapters around the reader and around the one just loaded; drop the far ones. (Measuring from the
        // reader alone dropped a chapter opened far away, e.g. from the slider, the moment it arrived: the reader then
        // waited for it forever.)
        let anchors = [currentChapter, index]
        func distance(_ chapter: Int) -> Int { anchors.map { abs($0 - chapter) }.min() ?? 0 }
        while contents.count > 8, let far = contents.keys.filter({ distance($0) > 1 }).max(by: { distance($0) < distance($1) }) {
            contents[far] = nil; paged[far] = nil; fetched[far] = nil
        }
        return content
    }

    /// Shows the chapters already fetched in the newly picked script (#1007): pages are set again and the scroll
    /// layout's lines made again, keeping the line at the top. Called as the choice changes, before the next frame.
    func reconvert() {
        for (index, source) in fetched { contents[index] = Self.display(source) }
        paged = [:]; pagedKey = nil; lineStarts = [:]
        guard !loaded.isEmpty else { return }
        var existing: [Int: [NovelLine]] = [:]
        for line in lines { existing[line.chapter, default: []].append(line) }
        var rebuilt: [NovelLine] = []
        for chapter in loaded {
            if let content = contents[chapter] {
                let made = Self.lines(content, chapter: chapter)
                rebuilt += made; counts[chapter] = made.count
            } else if let kept = existing[chapter] {
                // Chapters evicted from the in-memory cache stay in the column so nothing above the viewport shifts.
                rebuilt += kept
            }
        }
        setLines(rebuilt)
        if let anchor, lineIndex[anchor] == nil { scroll(to: rebuilt.first?.id) }
    }

    /// Fetches the chapter the reader stands on when its text is gone, so a page never waits on nothing.
    func refetch(_ chapter: Int) async {
        guard contents[chapter] == nil else { return }
        missing[chapter] = nil
        do { _ = try await load(chapter) }
        catch is CancellationError {}
        catch { missing[chapter] = error.novelMessage }
    }

    /// Opens a chapter on its own, at `position` (0–1) of it, or at the character `location` when switching from the
    /// page layout.
    func open(_ index: Int, position: Double = 0, location exact: Int? = nil, refresh: Bool = false) async {
        guard !chapters.isEmpty else { return }
        var index = min(max(0, index), chapters.count - 1)
        if chapters[index].isVolume, let next = next(index) { index = next }
        failure = nil; nextFailure = nil
        openings += 1
        let opening = openings
        do {
            let content = try await load(index, refresh: refresh)
            guard !refresh || currentChapter == index else { return }
            let length = NovelTypeStyle.length(content)
            let location = min(length, exact ?? (position > 0 ? Int(Double(length) * min(1, position)) : 0))
            place = NovelPlace(chapter: index, location: location)
            let made = Self.lines(content, chapter: index)
            setLines(made); loaded = [index]; counts = [index: made.count]; heights = [:]
            if exact != nil {
                // From the page layout: the line holding that very character, found with the positions both layouts
                // share rather than a share of the line count, which drifted a few lines on every switch (#4737).
                scroll(to: made[min(Self.line(at: location, in: Self.lineCharStarts(content)), made.count - 1)].id)
            } else {
                // Places saved and bookmarked in the scroll layout are a share of its lines.
                let target = min(made.count - 1, max(0, Int((Double(made.count) * position).rounded(.down))))
                scroll(to: position > 0 ? made[target].id : made.first?.id)
            }
            save(force: true, opening: position, relayout: exact != nil || refresh)
            fetchNeighbours(of: index)
        } catch is CancellationError {
        } catch {
            guard !refresh || currentChapter == index, opening == openings else { return }
            // The first chapter opened has the whole screen for its error; one whose text is still here keeps it.
            guard place != nil || !lines.isEmpty, contents[index] == nil else {
                failure = error.novelMessage
                failed = (index, position, exact)
                return
            }
            showMissing(index, error.novelMessage)
        }
    }

    /// Opens the chapter that failed again, at the same place. With nothing on screen the current chapter is the book's
    /// first, which lost the reader's place.
    func retry() async {
        await open(failed?.chapter ?? currentChapter, position: failed?.position ?? 0, location: failed?.location)
    }

    /// Goes to a chapter whose text couldn't be fetched and says why there. Staying on the old one made the contents and
    /// the chapter buttons look dead, and left no way past that chapter (#9423).
    private func showMissing(_ index: Int, _ message: String) {
        missing[index] = message
        place = NovelPlace(chapter: index, location: 0)
        let made = Self.lines(NovelContent(title: title(of: index), paragraphs: [message]), chapter: index)
        setLines(made); loaded = [index]; counts = [index: made.count]; heights = [:]
        scroll(to: made.first?.id)
        fetchNeighbours(of: index)
    }

    private func fetchNeighbours(of index: Int) {
        for neighbour in [next(index), previous(index)].compactMap({ $0 }) where contents[neighbour] == nil {
            Task { _ = try? await load(neighbour) }
        }
        Task { await NovelBooks.shared.prefetch(book, chapters: chapters, after: index) }
    }

    // MARK: Pages

    /// A chapter laid out for `key`, set on first use and kept while the key holds.
    func pages(_ chapter: Int, _ key: NovelPageKey) -> NovelPages? {
        _ = pictureRound
        if key != pagedKey { paged = [:]; pagedKey = key }
        if let pages = paged[chapter] { return pages }
        guard let content = contents[chapter] else { return nil }
        // Pictures were decoded as the chapter arrived; each is fitted inside one page (#6931).
        var pictures: [String: CGImage] = [:], gone: [String] = []
        for image in content.images ?? [] {
            if let picture = NovelIllustrations.cached(book, file: image.file) { pictures[image.file] = picture }
            else if NovelIllustrations.size(book, file: image.file) != nil { gone.append(image.file) }
        }
        let pages = set(content, chapter: chapter, pictures: pictures, key)
        paged[chapter] = pages
        if !gone.isEmpty {
            // Some were let go since, e.g. in the background: their room is kept, and they are decoded again (#7439).
            Task { [pictures] in
                let back = await NovelIllustrations.pictures(book, files: gone)
                guard paged[chapter] === pages else { return }
                paged[chapter] = set(content, chapter: chapter, pictures: pictures.merging(back) { $1 }, key)
                pictureRound += 1
            }
        }
        return pages
    }

    private func set(_ content: NovelContent, chapter: Int, pictures: [String: CGImage], _ key: NovelPageKey) -> NovelPages {
        let column = CGSize(width: key.width, height: key.height)
        let text = key.style.text(content, decoded: { pictures[$0] }, size: { [book] in NovelIllustrations.size(book, file: $0) }, fit: column)
        return NovelPages(chapter: chapter, text: text, column: column, columns: key.columns)
    }

    /// The place one screen on or back; nil at the book's ends, or while the neighbouring chapter isn't fetched. A chapter
    /// whose text couldn't be fetched is one page, which says why.
    func step(from place: NovelPlace, forward: Bool, key: NovelPageKey) -> NovelPlace? {
        let pages = pages(place.chapter, key)
        guard pages != nil || missing[place.chapter] != nil else { return nil }
        let spread = pages?.spread(containing: place.location) ?? 0
        if forward {
            if let pages, spread + 1 < pages.spreadCount { return NovelPlace(chapter: place.chapter, location: pages.location(ofSpread: spread + 1)) }
            guard let next = next(place.chapter), contents[next] != nil || missing[next] != nil else { return nil }
            return NovelPlace(chapter: next, location: 0)
        } else {
            if let pages, spread > 0 { return NovelPlace(chapter: place.chapter, location: pages.location(ofSpread: spread - 1)) }
            guard let previous = previous(place.chapter) else { return nil }
            guard let before = self.pages(previous, key) else {
                return missing[previous] == nil ? nil : NovelPlace(chapter: previous, location: 0)
            }
            return NovelPlace(chapter: previous, location: before.location(ofSpread: before.spreadCount - 1))
        }
    }

    /// Fetches the chapter a page turn needs; true once it is there.
    func fetchNeighbour(of place: NovelPlace, forward: Bool) async -> Bool {
        guard fetching == nil, let index = forward ? next(place.chapter) : previous(place.chapter) else { return false }
        fetching = index; nextFailure = nil
        defer { fetching = nil }
        do { _ = try await load(index); return true } catch is CancellationError { return false } catch {
            nextFailure = error.novelMessage
            missing[index] = error.novelMessage
            return false
        }
    }

    func move(to place: NovelPlace) {
        let chapterChanged = place.chapter != self.place?.chapter
        self.place = place
        if chapterChanged { nextFailure = nil }
        // Saving touches the shelf, which redraws the book page under the reader: at most every 2 s while turning.
        save(force: chapterChanged)
        if chapterChanged { fetchNeighbours(of: place.chapter) }
    }

    /// Moves between the page and scroll layouts, keeping the place.
    func switchLayout(from previous: NovelPageTurn, to turn: NovelPageTurn) {
        // Flush a turn inside the save interval before establishing the new layout's baseline.
        save(force: true, layout: previous)
        switch turn {
        case .pages:
            let chapter = scrollChapter
            defer { save(force: true, relayout: true) }
            guard let content = contents[chapter] else {
                // Chapter text not cached yet: fall back to opening it at the current scroll fraction.
                var fraction = 0.0
                if let anchor, let at = lineIndex[anchor], lines.indices.contains(at) {
                    fraction = Double(lines[at].offset) / Double(max(1, counts[chapter] ?? 1))
                }
                Task { await open(chapter, position: fraction) }
                return
            }
            // Map the current scroll line to the exact character position the page layout uses. The old code
            // treated the line number as a fraction of the text; the two are not proportional, so every switch
            // drifted a few lines (#4737).
            let starts = Self.lineCharStarts(content)
            var row = 0
            if let anchor, let at = lineIndex[anchor], lines.indices.contains(at) {
                row = min(max(0, lines[at].offset), starts.count - 1)
            }
            // Still on the line the column opened at: keep the page's own place. A page often starts inside a
            // paragraph, and the paragraph's start can be on the page before, so switching there and back lost a page.
            let end = row + 1 < starts.count ? starts[row + 1] : Int.max
            if let place, place.chapter == chapter, (starts[row]..<end).contains(place.location) { return }
            place = NovelPlace(chapter: chapter, location: starts[row])
        case .scroll:
            guard let place, contents[place.chapter] != nil else { return }
            Task { await open(place.chapter, location: place.location) }
        }
    }

    // MARK: Scroll layout

    /// Appends the chapter after the last one shown.
    func loadNext() async {
        guard !loadingNext, let last = loaded.last, let index = next(last) else { return }
        loadingNext = true; nextFailure = nil
        defer { loadingNext = false }
        do {
            let content = try await load(index)
            guard loaded.last == last else { return }
            let made = Self.lines(content, chapter: index)
            // Keep older chapters in the column: removing a chapter above the viewport shifts every later line up by
            // its height without correcting the scroll offset, jumping the reader ahead a chapter or more (#2437, cf. #879).
            appendLines(made); loaded.append(index); counts[index] = made.count
            fetchNeighbours(of: index)
        } catch is CancellationError {
        } catch {
            nextFailure = error.novelMessage
        }
    }

    var hasNext: Bool { loaded.last.flatMap(next) != nil }

    func scroll(to line: String?, duration: Double? = nil, linear: Bool = false) {
        #if os(iOS)
        anchor = line
        scrollRequest = line.map { NovelScrollRequest(line: $0, duration: duration, linear: linear) }
        #else
        if let duration {
            withAnimation(linear ? .linear(duration: duration) : .easeInOut(duration: duration)) { anchor = line }
        } else {
            anchor = line
        }
        #endif
    }

    #if os(iOS)
    fileprivate func followedScroll(to line: String) {
        guard anchor != line else { return }
        anchor = line
        moved()
    }
    #endif

    /// Called as the top line changes: saves the place now and then, and reads on near a chapter's end.
    func moved() {
        guard let anchor, let at = lineIndex[anchor] else { return }
        if lines.count - at < 40, !loadingNext, nextFailure == nil, hasNext { Task { await loadNext() } }
        save()
    }

    func save(force: Bool = false, opening: Double? = nil, relayout: Bool = false, layout: NovelPageTurn? = nil) {
        let pagesLayout = (layout ?? NovelStore.shared.pageTurn) == .pages
        guard force || Date().timeIntervalSince(saved) > 2 else { return }
        if pagesLayout {
            guard let place, chapters.indices.contains(place.chapter), let content = contents[place.chapter] else { return }
            saved = Date()
            let length = max(1, NovelTypeStyle.length(content))
            record(place.chapter, Double(place.location) / Double(length))
        } else {
            guard let anchor, let at = lineIndex[anchor], lines.indices.contains(at) else { return }
            let line = lines[at]
            guard chapters.indices.contains(line.chapter), missing[line.chapter] == nil else { return }
            saved = Date()
            let count = max(1, counts[line.chapter] ?? 1)
            record(line.chapter, Double(line.offset) / Double(count))
        }

        func record(_ chapter: Int, _ displayed: Double) {
            guard shelfGeneration == NovelStore.shared.shelfGeneration else { return }
            guard progress.moved(to: chapter, position: displayed, relayout: relayout) else { return }
            // Keep the requested fraction on open. The nearest line or character can round it down.
            NovelStore.shared.record(book, chapter: chapters[chapter], count: chapters.count, position: opening ?? displayed,
                                     chapters: chapters, deferDiskWrite: !pagesLayout && !force)
        }
    }

    // MARK: Read Aloud

    /// Moves the place to the sentence being read while no reader shows the book (#10124), so the shelf and Continue
    /// open it there.
    func followAloud(_ utterance: NovelUtterance) {
        if pagesLayout { return move(to: NovelPlace(chapter: utterance.chapter, location: utterance.range.location)) }
        if loaded.contains(utterance.chapter) {
            guard let line = lineID(containing: utterance.range.location, chapter: utterance.chapter), lineIndex[line] != nil else { return }
            anchor = line
            save()
        } else {
            Task { await open(utterance.chapter, location: utterance.range.location) }
        }
    }

    /// Where each scroll line of a chapter starts in its set text, made once per chapter text.
    @ObservationIgnored private var lineStarts: [Int: [Int]] = [:]

    private func starts(_ chapter: Int) -> [Int]? {
        if let starts = lineStarts[chapter] { return starts }
        guard let content = contents[chapter] else { return nil }
        let starts = Self.lineCharStarts(content)
        lineStarts[chapter] = starts
        return starts
    }

    /// The scroll line holding character `location` of `chapter`'s set text.
    func lineID(containing location: Int, chapter: Int) -> String? {
        guard let starts = starts(chapter) else { return nil }
        let row = Self.line(at: location, in: starts)
        return row == 0 ? "\(chapter)-h" : "\(chapter)-\(row)"
    }

    /// Where a scroll line starts in its chapter's set text.
    func typesetStart(ofLine id: String) -> (chapter: Int, location: Int)? {
        guard let at = lineIndex[id], lines.indices.contains(at) else { return nil }
        let line = lines[at]
        guard let starts = starts(line.chapter), starts.indices.contains(line.offset) else { return nil }
        return (line.chapter, line.heading ? 0 : starts[line.offset])
    }

    /// The word at a typeset location, for the dictionary (#7562); empty on the chapter's opening.
    func lookUpTerm(chapter: Int, location: Int) -> String { pressed(chapter, location, NovelLookUp.term) }

    /// The sentence at a typeset location, for Remove Text (#8868); empty on the chapter's opening.
    func sentence(chapter: Int, location: Int) -> String { pressed(chapter, location, NovelLookUp.sentence) }

    private func pressed(_ chapter: Int, _ location: Int, _ find: (String, Int) -> String) -> String {
        guard let content = contents[chapter] else { return "" }
        let body = NovelTypeStyle.paragraphs(content).joined(separator: "\n")
        let start = NovelTypeStyle.length(content) - (body as NSString).length
        return location < start ? "" : find(body, location - start)
    }

    /// How far below the top line on screen line `id` starts, in points (negative above it); nil when not known.
    func offset(ofLine id: String) -> CGFloat? {
        guard let anchor, let from = lineIndex[anchor], let to = lineIndex[id] else { return nil }
        func height(_ index: Int) -> CGFloat { heights[lines[index].id] ?? 0 }
        return to >= from ? (from..<to).reduce(0) { $0 + height($1) } : -(to..<from).reduce(0) { $0 + height($1) }
    }

    /// The part of a scroll line's text (UTF-16, without its indent) that `utterance` covers.
    func highlight(in line: NovelLine, utterance: NovelUtterance?) -> NSRange? {
        guard let utterance, utterance.chapter == line.chapter else { return nil }
        let length = (line.text as NSString).length
        if line.heading { return utterance.heading ? NSRange(location: 0, length: length) : nil }
        guard let starts = starts(line.chapter), starts.indices.contains(line.offset) else { return nil }
        let start = starts[line.offset]
        let hit = NSIntersectionRange(NSRange(location: start, length: length), utterance.range)
        return hit.length > 0 ? NSRange(location: hit.location - start, length: hit.length) : nil
    }

    // MARK: Bookmarks (#1452)

    /// Where reading is: the chapter, how far into it (0–1) and the words there. Nil before a chapter is shown.
    var here: (chapter: Int, position: Double, excerpt: String)? {
        if pagesLayout {
            guard let place, chapters.indices.contains(place.chapter), let content = contents[place.chapter] else { return nil }
            let body = NovelTypeStyle.paragraphs(content).joined(separator: "\n") as NSString
            let start = min(body.length, max(0, place.location - (NovelTypeStyle.length(content) - body.length)))
            let words = body.substring(with: NSRange(location: start, length: min(120, body.length - start)))
            return (place.chapter, Double(place.location) / Double(max(1, NovelTypeStyle.length(content))), Self.excerpt(words))
        }
        guard let anchor, let at = lineIndex[anchor], lines.indices.contains(at), chapters.indices.contains(lines[at].chapter) else { return nil }
        let line = lines[at]
        // A heading says nothing of the place: the first words under it.
        let words = line.heading ? lines[(at + 1)...].first { !$0.heading && $0.chapter == line.chapter }?.text ?? line.text : line.text
        return (line.chapter, Double(line.offset) / Double(max(1, counts[line.chapter] ?? 1)), Self.excerpt(words))
    }

    static func excerpt(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
    }

    /// A bookmark on the screen being read, if any: inside the page shown, or on the top line or two of the column.
    func bookmark(among bookmarks: [NovelBookmark], key: NovelPageKey?) -> NovelBookmark? {
        guard let here else { return nil }
        let candidates = bookmarks.filter { $0.chapterIndex == here.chapter }
        guard !candidates.isEmpty else { return nil }
        if pagesLayout {
            guard let place, let key, let pages = pages(place.chapter, key), let content = contents[place.chapter] else { return nil }
            let spread = pages.spread(containing: place.location), length = Double(max(1, NovelTypeStyle.length(content)))
            let start = pages.location(ofSpread: spread), end = spread + 1 < pages.spreadCount ? pages.location(ofSpread: spread + 1) : Int.max
            return candidates.first { (start..<end).contains(Int(($0.position * length).rounded())) }
        }
        let count = Double(max(1, counts[here.chapter] ?? 1))
        let top = Int((here.position * count).rounded())
        return candidates.first { abs(Int(($0.position * count).rounded()) - top) <= 1 }
    }

    /// The line one screen further on (`forward`) or back from the top line, from the heights measured so far.
    func turn(forward: Bool, viewport: CGFloat, lineHeight: CGFloat) -> String? {
        guard let anchor, let at = lineIndex[anchor], lines.indices.contains(at) else { return lines.first?.id }
        let room = max(lineHeight * 2, viewport - lineHeight * 1.5)
        if forward {
            var used: CGFloat = 0, index = at
            while index < lines.count {
                let height = heights[lines[index].id] ?? lineHeight * 2
                if used + height > room { break }
                used += height; index += 1
            }
            // The line cut by the screen's foot starts the next screen; a line taller than a screen is passed whole.
            return lines[min(lines.count - 1, max(at + 1, index))].id
        } else {
            var used: CGFloat = 0, index = at
            while index > 0 {
                let height = heights[lines[index - 1].id] ?? lineHeight * 2
                if used + height > room { break }
                used += height; index -= 1
            }
            return lines[max(0, min(at - 1, index))].id
        }
    }

    /// The line after the top one, and its height as a share of the screen `turn` moves by: Auto Scroll's next step.
    func scrollStep(viewport: CGFloat, lineHeight: CGFloat) -> (line: String, share: Double)? {
        guard let anchor, let at = lineIndex[anchor], lines.indices.contains(at + 1) else { return nil }
        let room = max(lineHeight * 2, viewport - lineHeight * 1.5)
        let height = heights[lines[at].id] ?? lineHeight * 2
        return (lines[at + 1].id, Double(max(1, height) / room))
    }

    /// A chapter as lines: its heading, then its paragraphs, long ones cut at sentence ends so a screen turn never skips
    /// text inside one.
    static func lines(_ content: NovelContent, chapter: Int) -> [NovelLine] {
        var lines = [NovelLine(id: "\(chapter)-h", chapter: chapter, offset: 0, text: content.title, heading: true, continued: false)]
        var imageIndex = 0
        for paragraph in NovelTypeStyle.paragraphs(content) {
            if NovelContent.isImageMarker(paragraph) {
                let image = content.images.flatMap { imageIndex < $0.count ? $0[imageIndex] : nil }
                imageIndex += 1
                lines.append(NovelLine(id: "\(chapter)-\(lines.count)", chapter: chapter, offset: lines.count,
                                       text: paragraph, heading: false, continued: false, image: image))
                continue
            }
            for (piece, text) in pieces(paragraph).enumerated() {
                lines.append(NovelLine(id: "\(chapter)-\(lines.count)", chapter: chapter, offset: lines.count, text: text, heading: false, continued: piece > 0))
            }
        }
        return lines
    }

    static func pieces(_ paragraph: String, limit: Int = 160) -> [String] {
        guard paragraph.count > limit * 2 else { return [paragraph] }
        var pieces: [String] = [], current = ""
        for character in paragraph {
            current.append(character)
            if current.count >= limit, "。！？!?…”」.;；".contains(character) { pieces.append(current); current = "" }
        }
        if !current.isEmpty {
            if current.count < limit / 3, !pieces.isEmpty { pieces[pieces.count - 1] += current } else { pieces.append(current) }
        }
        return pieces
    }

    /// The scroll line that holds character `location`: the last one starting at or before it.
    static func line(at location: Int, in starts: [Int]) -> Int {
        var row = 0
        for (index, start) in starts.enumerated() where start <= location { row = index }
        return row
    }

    /// The character position, in `text(content)`, where each scroll line starts. Line 0 (the heading) maps to the
    /// chapter opening; the rest map to the first character of each paragraph piece. Both layouts index into this
    /// same text, so these positions give an exact round trip when switching between them (#4737).
    static func lineCharStarts(_ content: NovelContent) -> [Int] {
        let paragraphs = NovelTypeStyle.paragraphs(content)
        let body = paragraphs.joined(separator: "\n")
        let decoration = NovelTypeStyle.length(content) - (body as NSString).length
        var starts = [0]
        var cursor = decoration
        for paragraph in paragraphs {
            for piece in pieces(paragraph) {
                starts.append(cursor)
                cursor += (piece as NSString).length
            }
            cursor += 1  // the "\n" between paragraphs in text(content)
        }
        return starts
    }
}

/// The page's measurements: the text columns inside the margins and the bands above and below them.
private struct NovelPageFrame {
    var size: CGSize
    var top: CGFloat
    var bottom: CGFloat
    /// From the left and right edges to the text: the margin plus that side's own inset (#6206). The iPhone Duo's
    /// outer screen has its camera on one side only; adding it to both squeezed the text into the middle.
    var leading: CGFloat
    var trailing: CGFloat
    var chromeLeading: CGFloat
    var chromeTrailing: CGFloat
    var columns: Int
    var columnWidth: CGFloat
    var gap: CGFloat
    var height: CGFloat
    var band: CGFloat
    /// Where the running head and the page count sit: in the bands at the screen's edges, whatever the margins.
    var headY: CGFloat
    var footY: CGFloat

    init(size: CGSize, insets: EdgeInsets, margin: CGFloat, chromeMargin: CGFloat, vertical: CGFloat = 0) {
        self.size = size
        #if os(tvOS)
        band = 90
        #elseif os(macOS)
        band = 52
        #else
        band = 34
        #endif
        top = insets.top + band + vertical
        bottom = insets.bottom + band + vertical
        headY = insets.top + band / 2
        footY = size.height - insets.bottom - band / 2
        leading = margin + insets.leading
        trailing = margin + insets.trailing
        chromeLeading = chromeMargin + insets.leading
        chromeTrailing = chromeMargin + insets.trailing
        let width = max(100, size.width - leading - trailing)
        // Two columns where a line would otherwise run too long to read comfortably.
        columns = width > 1000 ? 2 : 1
        gap = columns > 1 ? max(56, margin * 1.5) : 0
        columnWidth = floor((width - gap * CGFloat(columns - 1)) / CGFloat(columns))
        height = max(100, floor(size.height - top - bottom))
    }

    /// The width between the margins, and its middle, where the running head and the page count are centred.
    var textWidth: CGFloat { size.width - leading - trailing }
    var midX: CGFloat { leading + textWidth / 2 }
    var chromeTextWidth: CGFloat { size.width - chromeLeading - chromeTrailing }
    var chromeMidX: CGFloat { chromeLeading + chromeTextWidth / 2 }
}

/// The reader. In the page layout a swipe, or a tap at either side, turns the page; the middle shows the controls.
/// The scroll layout is one column of chapters read on downwards.
struct NovelReaderView: View {
    @State private var model: NovelReaderModel
    @State private var store = NovelStore.shared
    @State private var fonts = NovelFonts.shared
    @State private var readAloud = NovelReadAloud.shared
    /// A press on the page that already started Read Aloud, until the finger lifts.
    @State private var pressStarted = false
    @State private var chrome = true
    /// Until the reader has dismissed the controls once themselves (#8746), opening a book leaves them up:
    /// auto-hiding after 1.5 s left a first reader with no visible way out, and nothing says a tap brings them back.
    @StoredSetting("novel.chromeDismissed") private var chromeDismissed = false
    @State private var panel: Panel?
    #if os(iOS)
    /// How far the open panel has been pulled down by its grabber; past the threshold it closes (#8790).
    @State private var panelDrag: CGFloat = 0
    #endif
    /// The reader's size, used only to locate the trailing and bottom edges for back gestures.
    @State private var readerSize: CGSize = .zero
    @State private var showContents = false
    @State private var showsSources = false
    @State private var showDownload = false
    @State private var refreshingChapter = false
    /// The contents sheet's tab: it opens on the one used last.
    @State private var contentsShowsBookmarks = false
    /// While another source's copy loads (#1450), and why it couldn't.
    @State private var switching = false
    @State private var switchFailure: String?
    @State private var viewport: CGFloat = 600
    // Page turning.
    @State private var drag: CGFloat = 0
    @State private var turning = false
    @State private var pageKey: NovelPageKey?
    @State private var pageWidth: CGFloat = 400
    /// The chapter slider's value while it is dragged.
    @State private var scrub: Double?
    #if os(iOS)
    /// Taps and keys turning the curled page.
    @State private var curlRequest = NovelCurlRequest()
    /// A cover, ripple or ink turn played over the current page: 0 at rest, 1 once the next page is shown.
    @State private var effectProgress: Double = 0
    @State private var effectForward = true
    /// Where the ripple or ink starts: the tap or the drag that asked for the turn.
    @State private var effectOrigin: CGPoint?
    /// The picture being picked for the background (#1265).
    @State private var pickedPhoto: PhotosPickerItem?
    #elseif os(macOS)
    @State private var picksBackground = false
    #endif
    #if !os(tvOS)
    @State private var picksFont = false
    @State private var fontFailed = false
    @State private var customFontActions = false
    #endif
    @State private var backgroundFailed = false
    /// Reset in the text panel asks first (#11226): it puts every reader setting back, not just the text ones.
    @State private var confirmingReset = false
    /// The purification rule being typed in the text panel (#8868).
    @State private var purifyDraft = ""
    /// The sentence a press asked to remove from every chapter, which the reader can cut down first (#8868).
    @State private var pressedText = ""
    @State private var removesPressedText = false
    /// The word a press asked to look up (#7562), in its sheet.
    #if os(iOS)
    @State private var lookUpTerm: NovelLookUpTerm?
    #endif
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(Store.self) private var appStore
    #endif
    #if os(tvOS)
    @FocusState private var textFocused: Bool
    /// The control the remote is on while the controls show: Contents when they come up, or the page's text had focus
    /// and nothing took it over.
    @FocusState private var controlFocus: String?
    #endif
    private let start: NovelReading

    enum Panel { case text, theme, listen }

    init(reading: NovelReading) {
        start = reading
        _model = State(initialValue: NovelReadAloud.shared.model(for: reading) ?? NovelReaderModel(reading))
    }

    private var dark: Bool { store.appearance.isDark(scheme == .dark) }
    /// The theme the page follows now: in Automatic, the dark theme once the system turns dark (#3230).
    private var activeTheme: NovelTheme { dark && store.appearance == .automatic ? (store.darkTheme ?? store.theme) : store.theme }
    private var activeTextColor: NovelTextColor { dark && store.appearance == .automatic ? store.darkTextColor : store.textColor }
    private var activePageColor: NovelPageColor { dark && store.appearance == .automatic ? store.darkPageColor : store.pageColor }
    private var colors: (background: Color, text: Color) {
        // The theme's pair, with either half set apart from it (#3204, #3231); in Automatic the dark half may
        // follow a second theme (#3230) and its own text and page colours (#5110).
        let theme = activeTheme.colors(dark: dark)
        let textChoice = activeTextColor
        let pageChoice = activePageColor
        // A lone override that clashes with the active appearance's theme half stands down to keep text readable.
        if store.appearance == .automatic {
            let darkText = [.black, .sepia, .blue].contains(textChoice)
            let lightPage = [.white, .gray, .sepia, .green].contains(pageChoice)
            if dark, pageChoice == .theme, darkText { return (theme.background, theme.text) }
            if dark, textChoice == .theme, lightPage { return (theme.background, theme.text) }
            if !dark, pageChoice == .theme, textChoice == .white { return (theme.background, theme.text) }
            if !dark, textChoice == .theme, pageChoice == .black { return (theme.background, theme.text) }
        }
        guard pageChoice != .theme || textChoice != .theme else { return theme }
        // A picked colour can still be lost on the page it meets, the theme's or a picked one (#5016).
        let pair = activeTheme.hex(dark: dark)
        let page = pageChoice.hex ?? pair.background, text = textChoice.hex ?? pair.text
        return (Color(novelHex: page), Color(novelHex: NovelContrast.readableText(page: page, text: text)))
    }
    /// The controls, the panels and the lists over the page keep the theme's own pair: a text or page colour set apart
    /// from it is for the book's page alone (#5110).
    private var controlColors: (background: Color, text: Color) { activeTheme.colors(dark: dark) }
    private var style: NovelTypeStyle {
        NovelTypeStyle(fontSize: store.fontSize, lineHeight: store.lineHeight, font: store.font, text: colors.text, fontsReady: fonts.generation,
                       paragraphSpacing: store.paragraphSpacing, script: store.script,
                       dialogue: .current)
    }
    private var lineHeight: CGFloat { store.fontSize * store.lineHeight }
    #if os(tvOS)
    // The running head and page count, read from the couch: 22 pt light at 60% measured about 4:1 on the brown theme.
    private var chromeFont: CGFloat { CGFloat(store.chromeFontSize) }
    private let chromeWeight = Font.Weight.regular
    private let chromeOpacity = 0.75
    #else
    private var chromeFont: CGFloat { CGFloat(store.chromeFontSize) }
    private let chromeWeight = Font.Weight.light
    private let chromeOpacity = 0.6
    #endif

    var body: some View {
        ZStack {
            pageBackground.ignoresSafeArea()
            if model.place != nil || !model.lines.isEmpty {
                if store.pageTurn == .pages { pager } else { column }
                // The scrolling column has no running head, so the time and battery sit over its top
                // corner instead (#11779); taps pass through to the page underneath.
                if store.pageTurn != .pages, store.showTimeAndBattery {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            NovelReaderStatusStrip()
                                .font(.system(size: chromeFont, weight: chromeWeight).monospacedDigit())
                                .foregroundStyle(store.chromeColor.color ?? colors.text)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(colors.background.opacity(0.85), in: Capsule())
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .opacity(chrome ? 0 : chromeOpacity + 0.25)
                    .allowsHitTesting(false)
                }
            } else if let failure = model.failure {
                // Another source is often the way on (one that needs a web browser never loads on the TV).
                ErrorState(title: L10n.text("Unable to Load"), message: failure, details: "",
                           retry: { Task { await model.retry() } },
                           alternate: (L10n.text("Change Source"), "arrow.left.arrow.right", { showsSources = true }),
                           goBack: { close() }, backTitle: L10n.text("Close"))
                    .padding()
            } else {
                ProgressView().appControlSize(.large)
            }
            #if os(tvOS)
            // Apple TV: Text's and Theme's options take the right side of the screen and the bar steps away, so the
            // page shows beside them as they change.
            if chrome, panel == .text || panel == .theme || panel == .listen {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    switch panel {
                    case .text: textSidePanel
                    case .theme: themeSidePanel
                    default: listenSidePanel
                    }
                }
                .foregroundStyle(controlColors.text)
                .transition(.move(edge: .trailing))
            } else if chrome {
                controls.foregroundStyle(controlColors.text).transition(.opacity)
            }
            #else
            if chrome { controls.foregroundStyle(controlColors.text).transition(.opacity) }
            #endif
            #if !os(tvOS)
            // Read Aloud went on while the reader browsed elsewhere (#10134): the page no longer follows
            // (`follow` keeps the reader's page), so offer the way back to the sentence being read.
            if readingAway {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Button { returnToReading() } label: {
                            Label(L10n.text("Back to Reading"), systemImage: "waveform")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .glassSurface(.regular, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("novel.reader.backToReading")
                        // Paused, the capsule covered the page with no visible way to end the reading (#10528):
                        // stopping was only in the panel's long-press menu. This ends it and the capsule goes.
                        Button { readAloud.stop() } label: {
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 40, height: 40)
                                .glassSurface(.regular, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Stop Reading Aloud"))
                        .accessibilityIdentifier("novel.reader.stopReading")
                    }
                    .foregroundStyle(controlColors.text)
                    .padding(.bottom, chrome ? 120 : 28)
                }
                .transition(.opacity)
            }
            #endif
        }
        .foregroundStyle(colors.text)
        #if os(iOS)
        // Back gestures observe drags alongside the page's own gestures, so swipes still turn pages and vertical
        // drags still scroll. A back fires only for a drag starting in an edge and travelling along that edge's
        // axis. The side edges are on by default (#9093); the edge bounds need the reader's measured size.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { readerSize = $0 }
        .simultaneousGesture(backGesture(in: readerSize), including: store.swipeBack || store.swipeUpBack ? .all : .subviews)
        #endif
        .environment(\.colorScheme, dark ? .dark : .light)
        .task(id: "\(model.autoAdvance)-\(store.autoAdvancePagesPerMinute)-\(store.pageTurn)") {
            await readAutomatically()
        }
        #if os(iOS)
        .statusBarHidden(!chrome && !store.alwaysShowStatusBar)
        .persistentSystemOverlays(chrome ? .automatic : .hidden)
        .background(NovelStatusBarRefresh(hidden: !chrome && !store.alwaysShowStatusBar))
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
        #if os(macOS)
        // Now Playing's volume and close buttons sit in the window's title bar, which goes with the toolbar: it stays while
        // the music covers the window, as in the comic reader (#9410).
        .toolbar(appStore.music.presentsPlayer ? .automatic : .hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden()
        .onAppear { appStore.hidesSidebar = true }
        .onDisappear { appStore.hidesSidebar = false; appStore.readerChromeVisible = true }
        .onChange(of: chrome, initial: true) { _, shown in appStore.readerChromeVisible = shown }
        .modifier(ReaderBarsAtPointer(shown: $chrome, inUse: panel != nil || scrub != nil || showContents || showsSources || showDownload))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.downArrow, .space, .pageDown, .rightArrow]) { _ in turn(forward: true); return .handled }
        .onKeyPress(keys: [.upArrow, .pageUp, .leftArrow]) { _ in turn(forward: false); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        #endif
        #if os(tvOS)
        .onExitCommand {
            // A reader with only an error on it closes: its tools over the error led nowhere.
            let failedOnly = model.failure != nil && model.place == nil && model.lines.isEmpty
            if panel != nil { withAnimation(.smooth) { panel = nil } }
            // The bar goes first, as in the player and the comic reader; the next press leaves.
            else if chrome, !failedOnly { withAnimation(.smooth) { chrome = false } } else { close() }
        }
        // Play/Pause pauses reading aloud wherever focus is: on the bar's buttons it reached only the page before.
        .onPlayPauseCommand { if readAloud.isReading(model) { readAloud.togglePause() } else { withAnimation(.smooth) { chrome.toggle() } } }
        .onChange(of: chrome, initial: true) { _, shown in
            guard shown else { return }
            Task { try? await Task.sleep(for: .milliseconds(80)); controlFocus = "contents" }
        }
        // Into the side panel when it opens, and back to Text when Back closes it.
        .onChange(of: panel) { old, new in
            let side: Set<Panel?> = [.text, .theme, .listen]
            guard side.contains(new) || side.contains(old) else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                controlFocus = side.contains(new) ? "side.first" : old == .text ? "text" : old == .theme ? "theme" : "listen"
            }
        }
        #endif
        .tvFullScreen(isPresented: $showContents) {
            NovelReaderContents(model: model, colors: controlColors, dark: dark, showsBookmarks: $contentsShowsBookmarks, close: { showContents = false }) { index, position in
                showContents = false
                Task { await model.open(index, position: position) }
            }
        }
        // Apple TV: the whole screen, as its other pages; a sheet there is a small card that squeezed the list.
        .tvFullScreen(isPresented: $showsSources) {
            NavigationStack {
                NovelSourcePicker(book: model.book, alternatives: []) { other in switchSource(to: other) }
                    #if !os(tvOS)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { showsSources = false } } }
                    #endif
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 520)
            #elseif !os(tvOS)
            .presentationBackground(controlColors.background)
            #endif
        }
        .tvFullScreen(isPresented: $showDownload) {
            NovelDownloadSheet(model: model,
                               colors: NovelListColors(background: controlColors.background, text: controlColors.text, accent: Brand.accent),
                               close: { showDownload = false })
            #if os(macOS)
            .frame(width: 500, height: 620)
            #elseif !os(tvOS)
            .presentationBackground(controlColors.background)
            #endif
        }
        .onChange(of: store.pageTurn) { old, turn in model.switchLayout(from: old, to: turn) }
        // Read Aloud: the page follows the sentence being read, and turns in the middle of one that runs over it.
        .onChange(of: readAloud.current) { old, new in follow(from: old, to: new) }
        .task(id: "\(String(describing: readAloud.current))-\(readAloud.phase == .playing)-\(readAloud.rate)") { await turnWithinSentence() }
        .onChange(of: chrome) { _, shown in
            if shown, panel == nil, readAloud.isReading(model) { panel = .listen }
            if !shown { chromeDismissed = true }
        }
        .onChange(of: store.font) { _, font in fonts.prepare(font) }
        .task { await store.loadBackground() }
        .task {
            fonts.prepare(store.font)
            readAloud.opened(model)
            if readAloud.isReading(model), let current = readAloud.current, current.chapter == start.chapter {
                // Read aloud since the reader closed: at the sentence being read.
                await model.open(current.chapter, location: current.range.location)
            } else {
                await model.open(start.chapter, position: start.position)
            }
            try? await Task.sleep(for: .seconds(1.5))
            #if DEBUG
            // `-qaNovelTurns <n>` turns n pages on; `-qaNovelPanel text|theme` opens that panel.
            for _ in 0..<UserDefaults.standard.integer(forKey: "qaNovelTurns") {
                turn(forward: true)
                try? await Task.sleep(for: .seconds(0.6))
            }
            // `-qaNovelSwipes <n>`: a finger dragging a third of the way left at 60 Hz, then letting go.
            for _ in 0..<UserDefaults.standard.integer(forKey: "qaNovelSwipes") {
                for step in 1...12 {
                    drag = -CGFloat(step) * pageWidth / 36
                    try? await Task.sleep(for: .milliseconds(16))
                }
                turn(forward: true)
                try? await Task.sleep(for: .seconds(0.8))
            }
            for jump in (UserDefaults.standard.string(forKey: "qaNovelJumps") ?? "").split(separator: ",").compactMap({ Double($0) }) {
                withAnimation(.smooth) { chrome = true }
                scrub = jump
                await scrubbed(to: jump)
                try? await Task.sleep(for: .seconds(4))
            }
            // `-qaNovelMark 1` bookmarks the page; `-qaNovelSwitch <name>` reads on from the source whose name has it.
            if UserDefaults.standard.bool(forKey: "qaNovelMark") { toggleBookmark(nil) }
            if let name = UserDefaults.standard.string(forKey: "qaNovelSwitch"),
               let source = store.searchable.first(where: { $0.name.contains(name) }) {
                var other: NovelBook?
                for await answer in NovelBooks.search(model.book.name, in: [source]) {
                    other = (try? answer.result.get())?.first { $0.match == model.book.match || NovelBookNameMatch.same($0.name, model.book.name) }
                }
                if let other {
                    switchSource(to: other)
                    while switching { try? await Task.sleep(for: .milliseconds(200)) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            switch UserDefaults.standard.string(forKey: "qaNovelPanel") {
            case "bookmarks": contentsShowsBookmarks = true; showContents = true
            case "sources": showsSources = true
            case "text": panel = .text
            case "theme": panel = .theme
            case "listen": panel = .listen
            case "contents": showContents = true
            default: break
            }
            // `-qaNovelReadAloud <n>`: Read Aloud from the sentence holding the n-th character of the page on screen,
            // as a press there would (`-novel.readAloud.voice system` reads with the system voice, no download).
            if let offset = UserDefaults.standard.object(forKey: "qaNovelReadAloud") as? String, let n = Int(offset) {
                if store.pageTurn == .pages, let place = model.place {
                    beginReading(chapter: place.chapter, location: place.location + n, containing: true, haptic: false)
                } else if let anchor = model.anchor, let start = model.typesetStart(ofLine: anchor) {
                    beginReading(chapter: start.chapter, location: start.location + n, containing: true, haptic: false)
                }
            }
            if UserDefaults.standard.bool(forKey: "qaNovelChrome") || panel != nil { return }
            #endif
            // A reader who has never dismissed the controls keeps them until their own tap does (#8746). Nor do they go while
            // in use: a panel opened in that first moment closed by itself (#9427).
            let inUse = panel != nil || scrub != nil || showContents || showsSources || showDownload
            if chromeDismissed, !inUse { withAnimation(.smooth) { chrome = false } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.save(force: true) }
            // Backgrounded mid-swipe, the gesture's onEnded never fires and the page stays
            // half-turned on return (#3152): drop the drag. A turn already animating owns
            // `drag` and finishes it, so it is left alone.
            if phase != .active, !turning, drag != 0 {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { drag = 0 }
            }
        }
        #if os(iOS)
        .sheet(item: $lookUpTerm) { term in
            NovelDictionaryView(term: term.id).ignoresSafeArea().presentationDetents([.medium, .large])
        }
        #endif
        #if !os(tvOS)
        .alert(L10n.text("Remove Text"), isPresented: $removesPressedText) {
            TextField(L10n.text("Text to remove from every chapter"), text: $pressedText)
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Remove"), role: .destructive) { removeFromEveryChapter(pressedText) }
        } message: { Text(L10n.text("Text to remove from every chapter")) }
        #endif
        .onDisappear {
            model.save(force: true)
            // Closing the book stops its reading, unless the reader chose to keep listening.
            readAloud.closed(model)
        }
    }

    // MARK: Pages

    private var pager: some View {
        // The outer reader keeps to the safe area only to learn its insets; the page itself runs edge to edge, with its
        // text and bands inside them (clear of the Dynamic Island and the home indicator).
        GeometryReader { safe in
            pagerBody(insets: safe.safeAreaInsets)
        }
    }

    private func pagerBody(insets: EdgeInsets) -> some View {
        GeometryReader { geometry in
            let frame = NovelPageFrame(size: geometry.size, insets: insets, margin: store.margin,
                                       chromeMargin: store.chromeMargin ?? store.margin, vertical: store.verticalMargin)
            let key = NovelPageKey(style: style, width: frame.columnWidth, height: frame.height, columns: frame.columns)
            ZStack(alignment: .topLeading) {
                if let place = model.place {
                    #if os(iOS)
                    switch store.turnStyle {
                    case .curl: curlPager(place, frame: frame, key: key)
                    case .slide, .instant: slidingPages(place, frame: frame, key: key, width: geometry.size.width)
                    case .cover, .ripple, .ink: effectPages(place, frame: frame, key: key, size: geometry.size)
                    }
                    #else
                    slidingPages(place, frame: frame, key: key, width: geometry.size.width)
                    #endif
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            #if os(iOS)
            // With the curl, UIKit's page curl takes the finger.
            .gesture(swipe(width: geometry.size.width), including: store.turnStyle.usesUIKitPager ? .subviews : .all)
            #endif
            #if !os(tvOS)
            .onTapGesture { location in tap(location, size: geometry.size) }
            // Press and hold a sentence: Read Aloud starts there, unless that trigger is turned off (#7426).
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { value in
                        guard store.longPressReadAloud, case .second(true, let drag?) = value, !pressStarted else { return }
                        pressStarted = true
                        readFromPoint(drag.startLocation, frame: frame, key: key)
                    }
                    .onEnded { value in
                        defer { pressStarted = false }
                        guard store.longPressReadAloud, !pressStarted, case .second(true, let drag) = value else { return }
                        readFromPoint(drag?.startLocation ?? .zero, frame: frame, key: key)
                    }
            )
            #endif
            .onChange(of: key, initial: true) { _, key in pageKey = key }
            .onChange(of: geometry.size.width, initial: true) { _, width in pageWidth = width }
        }
        .ignoresSafeArea()
        #if os(tvOS)
        .focusable(!chrome)
        .focused($textFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .right, .down: turn(forward: true)
            case .left, .up: turn(forward: false)
            default: break
            }
        }
        .onPlayPauseCommand { if readAloud.isReading(model) { readAloud.togglePause() } else { withAnimation(.smooth) { chrome.toggle() } } }
        .onTapGesture { withAnimation(.smooth) { chrome.toggle() } }
        .onChange(of: chrome) { _, shown in if !shown { textFocused = true } }
        #endif
    }

    /// Identified by place, so when a turn ends the page already drawn underneath simply becomes the current one:
    /// nothing is drawn again, nothing flickers.
    @ViewBuilder private func slidingPages(_ place: NovelPlace, frame: NovelPageFrame, key: NovelPageKey, width: CGFloat) -> some View {
        ForEach(layers(place, key: key, width: width), id: \.place) { layer in
            page(layer.place, frame: frame, key: key)
                .overlay(alignment: .trailing) { edgeShade(layer.shade) }
                .offset(x: layer.offset)
                .zIndex(layer.z)
        }
    }

    #if os(iOS)
    /// Cover, ripple and ink: the current page stays put while the next one is revealed with the mode's effect.
    /// The neighbour comes from the same `model.step` as a slide turn, so the book's ends and a chapter that
    /// hasn't arrived still stop a turn where they always did. Nothing is drawn again when the turn ends:
    /// `turn(forward:)` moves the model to that page and resets the progress without an animation.
    @ViewBuilder private func effectPages(_ place: NovelPlace, frame: NovelPageFrame, key: NovelPageKey, size: CGSize) -> some View {
        let style = store.turnStyle
        let timing = style.timing
        let progress = min(1, max(0, effectProgress))
        let target = model.step(from: place, forward: effectForward, key: key)
        ZStack(alignment: .topLeading) {
            page(place, frame: frame, key: key)
                .blur(radius: style == .ink ? timing.inkBlur * progress : 0)
                .opacity(style == .ink ? 1 - progress * 0.35 : 1)
            // There at rest too, wholly masked: a page inserted as the turn starts gets the turn's end at once, and a tap
            // showed it with no ripple or ink (as the slide's, #3685).
            if let target {
                page(target, frame: frame, key: key)
                    .modifier(NovelTurnReveal(style: style, progress: progress, forward: effectForward,
                                              origin: effectOrigin, size: size, timing: timing))
            }
        }
        .overlay {
            if style == .ripple {
                NovelRippleRings(progress: progress, origin: effectOrigin, size: size, timing: timing)
                    .allowsHitTesting(false)
            }
        }
    }

    /// A drag that already brought the effect part of the way plays only the rest of the mode's duration.
    private func effectAnimation(_ timing: NovelTurnTiming, from progress: Double = 0) -> Animation {
        let remaining = timing.duration * max(0.15, 1 - min(1, max(0, progress)))
        switch timing.curve {
        case .easeOut: return .easeOut(duration: remaining)
        case .easeInOut: return .easeInOut(duration: remaining)
        case .smooth: return .smooth(duration: remaining)
        }
    }

    private func curlPager(_ place: NovelPlace, frame: NovelPageFrame, key: NovelPageKey) -> some View {
        // Hosted pages don't inherit the reader's environment: they get its text colour and appearance here.
        let colors = colors, dark = dark
        // Read here so that a hosted page follows its chapter arriving, or failing to.
        _ = (model.missing[place.chapter], model.contents[place.chapter] == nil)
        return NovelCurlPager(place: place, key: key, request: curlRequest, paper: colors.background,
                              step: { model.step(from: $0, forward: $1, key: key) },
                              guardsEdges: store.swipeBack,
                              page: { AnyView(page($0, frame: frame, key: key).foregroundStyle(colors.text).environment(\.colorScheme, dark ? .dark : .light)) },
                              moved: { model.move(to: $0) },
                              blocked: { place, forward in Task { _ = await model.fetchNeighbour(of: place, forward: forward) } })
    }
    #endif

    private struct PageLayer {
        let place: NovelPlace
        let offset: CGFloat
        let z: Double
        /// How strong the lifted page's shadow is, 0 when it lies flat.
        let shade: Double
    }

    /// The pages on screen during a turn. Turning on, the page slides off to the left over the next one, which waits
    /// still beneath; turning back, the previous page slides in from the left over the current one.
    private func layers(_ place: NovelPlace, key: NovelPageKey, width: CGFloat) -> [PageLayer] {
        if drag < 0, let next = model.step(from: place, forward: true, key: key) {
            // The shadow fades as the page leaves, so none is left at the screen's edge when the turn ends.
            let shade = max(0, min(1, 1 + drag / max(1, width)))
            return [PageLayer(place: next, offset: 0, z: 0, shade: 0), PageLayer(place: place, offset: drag, z: 1, shade: shade)]
        }
        if drag > 0, let previous = model.step(from: place, forward: false, key: key) {
            // The shadow fades in as the page arrives, mirroring the turn-on fade.
            let shade = max(0, min(1, drag / max(1, width)))
            return [PageLayer(place: place, offset: 0, z: 0, shade: 0), PageLayer(place: previous, offset: drag - width, z: 1, shade: shade)]
        }
        // At rest, the previous page already waits off screen to the left: a page inserted mid-turn starts at its
        // post-change offset, so turning back popped it in with no slide (#3685). Its shadow stays off until the turn.
        if let previous = model.step(from: place, forward: false, key: key) {
            return [PageLayer(place: previous, offset: -width, z: 0, shade: 0), PageLayer(place: place, offset: drag, z: 1, shade: 0)]
        }
        return [PageLayer(place: place, offset: drag, z: 1, shade: 0)]
    }

    /// The shadow a lifted page casts on the one beneath: a gradient strip past its edge, cheaper than a view shadow.
    /// Always there, its opacity animated with the page: removing it mid-turn left it fading where it had been.
    private func edgeShade(_ shade: Double) -> some View {
        LinearGradient(colors: [.black.opacity(dark ? 0.5 : 0.16), .black.opacity(0)], startPoint: .leading, endPoint: .trailing)
            .frame(width: 22)
            .offset(x: 22)
            .opacity(shade)
            .allowsHitTesting(false)
    }

    /// One screen: the columns, the chapter's title above them and how far the chapter goes below.
    @ViewBuilder private func page(_ place: NovelPlace, frame: NovelPageFrame, key: NovelPageKey) -> some View {
        ZStack(alignment: .topLeading) {
            pageBackground
            if let pages = model.pages(place.chapter, key) {
                let spread = pages.spread(containing: place.location)
                ForEach(0..<frame.columns, id: \.self) { column in
                    let index = spread * frame.columns + column
                    if pages.hasColumn(index) {
                        NovelColumn(pages: pages, index: index, highlight: highlight(in: place.chapter), highlightColor: highlightColor)
                            .frame(width: frame.columnWidth, height: frame.height)
                            .offset(x: frame.leading + CGFloat(column) * (frame.columnWidth + frame.gap), y: frame.top)
                    }
                }
                // Running head: the title stays off a chapter's first page (where it is printed large) and off when
                // hidden (#9002); time and battery sit at the trailing edge and never move the title (#7956, #8153).
                if spread > 0, store.showsChapterTitle || store.showsBookTitle {
                    Text([store.showsBookTitle ? ContentText.display(model.book.name) : nil,
                          store.showsChapterTitle ? model.title(of: place.chapter) : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: chromeFont, weight: chromeWeight))
                        .foregroundStyle(store.chromeColor.color ?? colors.text)
                        .lineLimit(1)
                        .padding(.horizontal, store.showTimeAndBattery ? chromeFont * 7 : 0)
                        .opacity(chrome ? 0 : chromeOpacity)
                        .frame(width: frame.chromeTextWidth)
                        .position(x: frame.chromeMidX, y: frame.headY)
                }
                if store.showTimeAndBattery {
                    NovelReaderStatusStrip()
                        .font(.system(size: chromeFont, weight: chromeWeight).monospacedDigit())
                        .foregroundStyle(store.chromeColor.color ?? colors.text)
                        .opacity(chrome ? 0 : chromeOpacity)
                        .frame(width: frame.chromeTextWidth, alignment: .trailing)
                        .position(x: frame.chromeMidX, y: frame.headY)
                }
                // The next chapter's spinner stays with the page count hidden: it is what a turn is waiting for.
                if store.showsPageCount || store.showsReadingProgress || model.fetching != nil {
                    HStack(spacing: 12) {
                        if store.showsReadingProgress { Text(model.progressText) }
                        if store.showsPageCount {
                            // The progress already counts the chapters.
                            let counts = !store.showsReadingProgress
                            Text(remaining(pages.spreadCount - spread - 1, chaptersLeft: counts ? model.remainingChapters(after: place.chapter) : 0,
                                           hasPrevious: counts && model.previous(place.chapter) != nil))
                        }
                        Spacer(minLength: 8)
                        if model.fetching != nil { ProgressView().appControlSize(.mini) }
                        if store.showsPageCount { Text("\(spread + 1) / \(pages.spreadCount)") }
                    }
                    .font(.system(size: chromeFont, weight: chromeWeight).monospacedDigit())
                    .foregroundStyle(store.chromeColor.color ?? colors.text)
                    .lineLimit(1)
                    .opacity(chrome ? 0 : chromeOpacity)
                    .frame(width: frame.chromeTextWidth)
                    .position(x: frame.chromeMidX, y: frame.footY)
                }
            } else if let failure = model.missing[place.chapter] {
                VStack(spacing: 14) {
                    Text(failure).font(.footnote).multilineTextAlignment(.center).opacity(0.7)
                    Button(L10n.text("Retry")) { Task { await model.refetch(place.chapter) } }
                        .buttonStyle(.bordered)
                }
                .padding(.leading, frame.leading).padding(.trailing, frame.trailing)
                .frame(width: frame.size.width)
                .position(x: frame.size.width / 2, y: frame.size.height / 2)
            } else {
                ProgressView().position(x: frame.size.width / 2, y: frame.size.height / 2)
                    .task(id: place.chapter) { await model.refetch(place.chapter) }
            }
        }
        .frame(width: frame.size.width, height: frame.size.height, alignment: .topLeading)
    }

    /// The page colour, with the picked picture showing through it (#1265). The picture fills the page without
    /// sizing it, and is decoded once, so turning draws nothing new. Clipped only when a picture is set: on iOS 18
    /// a bare `Color` with `.clipped()` keeps its layer pinned at the screen's origin while `.offset(x:)` slides the
    /// rest of the page, covering the page underneath (#2713).
    @ViewBuilder private var pageBackground: some View {
        if let image = store.backgroundImage {
            colors.background.overlay {
                Image(decorative: image, scale: 1).resizable().scaledToFill().opacity(store.backgroundOpacity)
            }
            .clipped()
        } else {
            colors.background
        }
    }

    private func remaining(_ pages: Int, chaptersLeft: Int, hasPrevious: Bool) -> String {
        let pageText = pages <= 0 ? L10n.text("Last page in chapter") : pages == 1 ? L10n.text("1 page left in chapter") : L10n.text("%d pages left in chapter", pages)
        if chaptersLeft > 0 {
            let chapterText = chaptersLeft == 1 ? L10n.text("1 chapter left") : L10n.text("%d chapters left", chaptersLeft)
            return "\(pageText) · \(chapterText)"
        }
        if hasPrevious {
            return "\(pageText) · \(L10n.text("Last chapter"))"
        }
        return pageText
    }

    #if os(iOS)
    private func swipe(width: CGFloat) -> some Gesture {
        // One set of gesture numbers for every mode, so the effects answer the same drag as the slide.
        let timing = store.turnStyle.timing
        return DragGesture(minimumDistance: timing.minimumDistance)
            .onChanged { value in
                guard !turning, let place = model.place, let key = pageKey else { return }
                // Only a drag that already qualifies as a back yields the page turn. A reverse swipe from the
                // same edge still turns the page, and a short edge drag still gives the normal page preview.
                if backGestureClaims(value) {
                    if drag != 0 || effectProgress != 0 { withAnimation(.smooth(duration: 0.2)) { drag = 0; effectProgress = 0 } }
                    return
                }
                // With no animation the page doesn't follow the finger either (#8191).
                if store.turnStyle == .instant { return }
                let dx = value.translation.width
                // Past the book's ends, or before the next chapter arrives, the page only gives a little.
                let open = model.step(from: place, forward: dx < 0, key: key) != nil
                if store.turnStyle.usesEffect, open {
                    // The effect follows the finger: it is drawn from the touch up to the committed turn.
                    effectOrigin = value.startLocation
                    effectForward = dx < 0
                    effectProgress = min(0.85, abs(dx) / width)
                } else {
                    drag = open ? dx : dx * 0.25
                }
            }
            .onEnded { value in
                guard !turning else { return }
                if backGestureClaims(value) { return }
                let travel = value.predictedEndTranslation.width
                effectOrigin = value.startLocation
                if travel < -width * timing.commitFraction { turn(forward: true) }
                else if travel > width * timing.commitFraction { turn(forward: false) }
                else { withAnimation(.smooth(duration: 0.25)) { drag = 0; effectProgress = 0 } }
            }
    }
    #endif

    // MARK: Back gestures

    /// Observes drags alongside the page's own gestures. A back fires only when the drag *starts* inside an edge
    /// and travels far enough along that edge's axis, so no two gestures claim the same drag.
    #if !os(tvOS)
    private func backGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: NovelBackGesture.recognitionDistance)
            .onEnded { value in
                guard store.swipeBack || store.swipeUpBack,
                      panel == nil, !showContents, !showsSources, !showDownload else { return }
                let start = value.startLocation, travel = value.translation
                if store.swipeBack, NovelBackGesture.inLeadingEdge(start), NovelBackGesture.isSwipeBack(travel) {
                    close()
                } else if store.swipeBack, NovelBackGesture.inTrailingEdge(start, in: size),
                          NovelBackGesture.isSwipeBackFromTrailing(travel) {
                    close()
                } else if store.swipeUpBack, NovelBackGesture.inBottomEdge(start, in: size),
                          NovelBackGesture.isSwipeUpBack(travel) {
                    close()
                }
            }
    }

    /// Whether a horizontal page-turn drag belongs to the side back gesture instead. Checking both the edge and
    /// the direction lets a reverse swipe from the same edge keep turning a page.
    private func backGestureClaims(_ value: DragGesture.Value) -> Bool {
        guard store.swipeBack, panel == nil, !showContents, !showsSources, !showDownload else { return false }
        if NovelBackGesture.inLeadingEdge(value.startLocation), NovelBackGesture.isSwipeBack(value.translation) {
            return true
        }
        return NovelBackGesture.inTrailingEdge(value.startLocation, in: readerSize)
            && NovelBackGesture.isSwipeBackFromTrailing(value.translation)
    }
    #endif

    // MARK: Turning

    private func tap(_ location: CGPoint, size: CGSize) {
        #if os(iOS)
        // A ripple or ink turn spreads from the tap that asked for it.
        effectOrigin = location
        #endif
        if panel != nil { withAnimation(.smooth) { panel = nil }; return }
        if chrome { withAnimation(.smooth) { chrome = false }; return }
        // A tap in the outer zones turns a page only while Tap to Turn is on (#3175): with it off,
        // a tap near the top or bottom only shows the chrome, so it never jumps a page by mistake.
        if !store.tapToTurn || NovelTapTurnHitTest.wakesMenu(location: location, size: size) {
            withAnimation(.smooth(duration: 0.2)) { chrome = true }
            return
        }
        if store.pageTurn == .pages {
            switch NovelTapTurnHitTest.pagedDirection(location: location, size: size, mode: store.tapTurnMode) {
            case .previous: turn(forward: false)
            case .next: turn(forward: true)
            case nil: break
            }
        } else {
            switch NovelTapTurnHitTest.scrollDirection(location: location, size: size) {
            case .previous: turn(forward: false)
            case .next: turn(forward: true)
            case nil: break
            }
        }
    }

    private func turn(forward: Bool) {
        if store.pageTurn == .scroll {
            guard let target = model.turn(forward: forward, viewport: viewport, lineHeight: lineHeight) else { return }
            model.scroll(to: target, duration: 0.28)
            return
        }
        guard !turning, let place = model.place, let key = pageKey else { return }
        guard let target = model.step(from: place, forward: forward, key: key) else {
            withAnimation(.smooth(duration: 0.25)) {
                drag = 0
                #if os(iOS)
                effectProgress = 0
                #endif
            }
            Task {
                // Also to a chapter that couldn't be fetched: its page says why, and the next turn goes past it.
                _ = await model.fetchNeighbour(of: place, forward: forward)
                if model.place == place, model.step(from: place, forward: forward, key: key) != nil { turn(forward: forward) }
            }
            return
        }
        #if os(iOS)
        if store.curl { curlRequest = NovelCurlRequest(id: curlRequest.id + 1, forward: forward); return }
        if store.turnStyle == .instant { drag = 0; model.move(to: target); return }
        if store.turnStyle.usesEffect {
            turning = true
            // The page turned to waits on the side of the last turn; the other side's is put there first.
            let waits = effectForward == forward
            effectForward = forward
            if waits { playEffect(to: target) } else {
                Task { try? await Task.sleep(for: .milliseconds(20)); playEffect(to: target) }
            }
            return
        }
        #endif
        turning = true
        withAnimation(.smooth(duration: 0.3)) {
            drag = forward ? -pageWidth : pageWidth
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                model.move(to: target)
                drag = 0
            }
            turning = false
        }
    }

    #if os(iOS)
    private func playEffect(to target: NovelPlace) {
        // A drag has already brought the effect part of the way; a tap starts it at rest.
        withAnimation(effectAnimation(store.turnStyle.timing, from: effectProgress)) {
            effectProgress = 1
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                model.move(to: target)
                effectProgress = 0
            }
            turning = false
        }
    }
    #endif

    private func step(_ forward: Bool) {
        let current = model.currentChapter
        guard let index = forward ? model.next(current) : model.previous(current) else { return }
        Task { await model.open(index) }
    }

    private func close() {
        model.save(force: true)
        dismiss()
    }

    /// Closes the book and lets it read on (#10124).
    private func closeAndListen() {
        readAloud.keep(model)
        dismiss()
    }

    private func refreshChapter() {
        refreshingChapter = true
        let chapter = model.currentChapter
        let position = model.here?.position ?? 0
        let location = store.pageTurn == .pages ? model.place?.location : nil
        Task {
            defer { refreshingChapter = false }
            await model.open(chapter, position: position, location: location, refresh: true)
        }
    }

    /// Marks the place being read, or unmarks the bookmark already on this page.
    private func toggleBookmark(_ marked: NovelBookmark?) {
        if let marked { store.removeBookmark(marked.id, from: model.book); return }
        guard let here = model.here, model.chapters.indices.contains(here.chapter) else { return }
        // Reading puts the book on the shelf, where its bookmarks are kept.
        model.save(force: true)
        store.addBookmark(NovelBookmark(chapterIndex: here.chapter, chapterTitle: model.chapters[here.chapter].title,
                                        position: here.position, excerpt: here.excerpt), to: model.book)
    }

    /// Reads on from another source's copy of the book (#1450), at the same chapter (by title, else by number) and as far
    /// into it. The shelf follows, bookmarks included; if the copy can't be read, the reader stays where it was.
    private func switchSource(to other: NovelBook) {
        guard other.id != model.book.id, !switching else { return }
        let old = model.book, current = model.currentChapter, position = model.here?.position ?? 0
        let title = model.chapters.indices.contains(current) ? model.chapters[current].title : ""
        model.save(force: true)
        switching = true; switchFailure = nil
        Task {
            defer { switching = false }
            do {
                let filled = try await NovelBooks.shared.details(other)
                let list = try await NovelBooks.shared.chapters(filled, refresh: true)
                guard let target = NovelChapterMatch.index(title: title, index: current, in: list) else {
                    throw TVError.unsupported(L10n.text("The source listed no chapters for this book."))
                }
                let next = NovelReaderModel(NovelReading(book: filled, chapters: list, chapter: target, position: position))
                await next.open(target, position: position)
                if let failure = next.failure { throw TVError.unsupported(failure) }
                store.switchSource(of: old, to: filled, chapters: list)
                // Read Aloud is bound to the old model: left running it would keep reading the old
                // source's text over the new page, with the reader showing no way to stop it.
                if readAloud.isReading(model) { readAloud.stop() }
                model = next
                next.save(force: true)
            } catch is CancellationError {
            } catch {
                switchFailure = L10n.text("Couldn’t read this book from %@: %@", store.name(of: other.sourceKey), error.novelMessage)
            }
        }
    }

    // MARK: Scroll layout

    #if os(tvOS)
    private let maxColumn: CGFloat = 1300
    private let topMargin: CGFloat = 60
    #elseif os(macOS)
    private let maxColumn: CGFloat = 760
    private let topMargin: CGFloat = 44
    #else
    private let maxColumn: CGFloat = 720
    private let topMargin: CGFloat = 12
    #endif

    private var column: some View {
        #if os(iOS)
        GeometryReader { geometry in
            NovelNativeColumn(
                model: model,
                lines: model.lines,
                request: model.scrollRequest,
                style: style,
                width: min(maxColumn, max(1, geometry.size.width - 2 * store.margin)),
                viewportWidth: geometry.size.width,
                topMargin: topMargin,
                footerState: .init(loading: model.loadingNext, failure: model.nextFailure, hasNext: model.hasNext),
                footer: AnyView(footer.foregroundStyle(colors.text).environment(\.colorScheme, dark ? .dark : .light)),
                tap: { tap($0, size: geometry.size) },
                highlight: readAloud.isReading(model) ? readAloud.current : nil,
                highlightColor: UIColor(highlightColor),
                longPress: { line, offset in
                    guard store.longPressReadAloud else { return }
                    if store.longPressAction == .lookUp {
                        lookUp(NovelLookUp.term(in: line.text, at: offset))
                    } else if let start = model.typesetStart(ofLine: line.id) {
                        if store.longPressAction == .removeText {
                            askToRemove(model.sentence(chapter: start.chapter, location: start.location + offset))
                        } else {
                            beginReading(chapter: start.chapter, location: start.location + offset, containing: true)
                        }
                    }
                }
            )
            .onAppear { viewport = geometry.size.height }
            .onChange(of: geometry.size.height) { _, height in viewport = height }
        }
        .padding(.vertical, store.verticalMargin)
        #else
        // Reuse the two platform fonts across rows, including when a new batch of rows enters the viewport.
        let font = store.font.font(size: store.fontSize)
        let headingFont = store.font.font(size: store.fontSize * 1.45, bold: true)
        return GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.lines) { line in
                        lineView(line, font: line.heading ? headingFont : font)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.heights[line.id] = $0 }
                    }
                    footer
                }
                .scrollTargetLayout()
                .frame(maxWidth: maxColumn)
                .padding(.horizontal, store.margin)
                .frame(maxWidth: .infinity)
                .padding(.top, topMargin)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollPosition(id: $model.anchor, anchor: .top)
            .onChange(of: model.anchor) { _, _ in model.moved() }
            .onAppear { viewport = geometry.size.height }
            .onChange(of: geometry.size.height) { _, height in viewport = height }
            #if os(iOS) || os(macOS)
            // A scroll drag ending with the finger lifting in the top or bottom zone was also
            // delivered as a tap, turning a page (#3370): only a touch that barely moved counts
            // as a tap, so scrolling never turns a page on lift.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let distance = max(abs(value.translation.width), abs(value.translation.height))
                        model.scrollTouchDistance = max(model.scrollTouchDistance, distance)
                    }
                    .onEnded { value in
                        let distance = max(abs(value.translation.width), abs(value.translation.height))
                        if max(model.scrollTouchDistance, distance) < 10 { tap(value.location, size: geometry.size) }
                        model.scrollTouchDistance = 0
                    }
            )
            #endif
            #if os(tvOS)
            .focusable(!chrome && panel == nil)
            .focused($textFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .down, .right: turn(forward: true)
                case .up, .left: turn(forward: false)
                default: break
                }
            }
            .onPlayPauseCommand { if readAloud.isReading(model) { readAloud.togglePause() } else { withAnimation(.smooth) { chrome.toggle() } } }
            .onTapGesture { withAnimation(.smooth) { chrome.toggle() } }
            .onChange(of: chrome) { _, shown in if !shown { textFocused = true } }
            #endif
        }
        // Above and below the column, the text stops short of the screen's edges.
        .padding(.vertical, store.verticalMargin)
        #endif
    }

    /// A line's text with the part being read aloud marked and quoted dialogue coloured.
    private func marked(_ text: String, line: NovelLine, indent: Int) -> AttributedString {
        var result = AttributedString(text)
        if NovelDialogueHighlight.enabled && !line.heading {
            Self.colorDialogue(in: &result, text: text)
        }
        guard readAloud.isReading(model), let part = model.highlight(in: line, utterance: readAloud.current),
              let range = Range(NSRange(location: part.location + indent, length: part.length), in: text),
              let marked = Range(range, in: result) else { return result }
        result[marked].backgroundColor = highlightColor
        return result
    }

    /// Applies the shared dialogue palette to a SwiftUI `AttributedString` line. Detection is UTF-16 based; convert
    /// each one-character NSRange back into a SwiftUI `Range` so the colour lands on the glyph, not a byte offset.
    private static func colorDialogue(in attributed: inout AttributedString, text: String) {
        let ns = text as NSString
        let mode = NovelDialogueHighlight.mode
        let palette = NovelDialogueHighlight.colors
        for span in NovelDialogueHighlight.ranges(in: ns) {
            guard let swiftRange = Range(span, in: text) else { continue }
            switch mode {
            case .single:
                if let c = NovelDialogueHighlight.color(at: 0, palette: palette),
                   let run = Range(swiftRange, in: attributed) {
                    attributed[run].foregroundColor = Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
                }
            case .gradient:
                let characters = Array(text[swiftRange].indices)
                for (i, charIndex) in characters.enumerated() {
                    let fraction = characters.count <= 1 ? 0 : Double(i) / Double(characters.count - 1)
                    if let c = NovelDialogueHighlight.color(at: fraction, palette: palette),
                       let run = Range(charIndex..<text.index(after: charIndex), in: attributed) {
                        attributed[run].foregroundColor = Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
                    }
                }
            }
        }
    }

    @ViewBuilder private func lineView(_ line: NovelLine, font: Font) -> some View {
        if let image = line.image {
            NovelChapterImage(image: image, book: model.book)
                .padding(.vertical, store.fontSize * 0.8)
                .frame(maxWidth: .infinity)
                .id(line.id)
        } else if line.heading {
            Text(marked(line.text, line: line, indent: 0))
                .font(font)
                .lineSpacing(store.fontSize * 0.3)
                .padding(.top, line.offset == 0 && line.chapter == model.loaded.first ? store.fontSize * 1.2 : store.fontSize * 3)
                .padding(.bottom, store.fontSize * 1.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(line.id)
        } else {
            Text(marked((line.continued ? "" : "\u{3000}\u{3000}") + line.text, line: line, indent: line.continued ? 0 : 2))
                .font(font)
                .lineSpacing(max(0, store.fontSize * (store.lineHeight - 1.3)))
                .padding(.top, line.continued ? max(0, store.fontSize * (store.lineHeight - 1.3)) : store.fontSize * (store.paragraphSpacing + 0.15))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                #if os(macOS)
                .contextMenu {
                    Button(L10n.text("Read Aloud from Here")) {
                        if let start = model.typesetStart(ofLine: line.id) { beginReading(chapter: start.chapter, location: start.location, containing: true) }
                    }
                }
                #endif
                .id(line.id)
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 14) {
            if model.loadingNext { ProgressView() }
            else if let failure = model.nextFailure {
                Text(failure).font(.footnote).multilineTextAlignment(.center).opacity(0.7)
                Button(L10n.text("Try Again")) { Task { await model.loadNext() } }.controlButton()
            } else if !model.hasNext {
                Text(L10n.text("The End")).font(store.font.font(size: store.fontSize, bold: true)).opacity(0.6)
                Text(L10n.text("You've reached the latest chapter.")).font(.footnote).opacity(0.5)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 50)
        // A short chapter leaves the foot on screen with no scrolling to read on: load the next one as it shows.
        #if !os(iOS)
        .onAppear { if model.hasNext, model.nextFailure == nil { Task { await model.loadNext() } } }
        #endif
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(NovelRoundButtonStyle(size: 40))
                    .accessibilityLabel(L10n.text("Close"))
                    .accessibilityIdentifier("novel.reader.close")
                #if !os(tvOS)
                if Incognito.shared.covers(.novels) {
                    IncognitoMenu(iconOnly: true)
                        .frame(width: 40, height: 40)
                }
                #endif
                VStack(spacing: 2) {
                    #if os(tvOS)
                    Text(ContentText.display(model.book.name)).font(.system(size: 29, weight: .semibold))
                    Text(model.currentTitle).font(.system(size: 23)).opacity(0.7)
                    #else
                    Text(ContentText.display(model.book.name)).font(.footnote.weight(.semibold))
                    Text(model.currentTitle).font(.caption2).opacity(0.6)
                    #endif
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                let marked = model.bookmark(among: store.bookmarks(model.book, in: model.chapters), key: pageKey)
                Button { toggleBookmark(marked) } label: { Image(systemName: marked == nil ? "bookmark" : "bookmark.fill") }
                    .buttonStyle(NovelRoundButtonStyle(size: 40))
                    .disabled(model.here == nil)
                    .accessibilityLabel(marked == nil ? L10n.text("Add Bookmark") : L10n.text("Remove Bookmark"))
                    .accessibilityIdentifier("novel.reader.bookmark")
                Button { showDownload = true } label: { Image(systemName: "arrow.down.circle") }
                    .buttonStyle(NovelRoundButtonStyle(size: 40))
                    .accessibilityLabel(L10n.text("Download Chapters"))
                    .accessibilityIdentifier("novel.reader.download")
                Button(action: refreshChapter) {
                    if refreshingChapter { ProgressView().appControlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(NovelRoundButtonStyle(size: 40))
                .disabled(refreshingChapter || model.here == nil)
                .accessibilityLabel(L10n.text("Reload"))
                Button { showsSources = true } label: {
                    if switching { ProgressView().appControlSize(.small) } else { Image(systemName: "arrow.left.arrow.right") }
                }
                .buttonStyle(NovelRoundButtonStyle(size: 40))
                .disabled(switching)
                .accessibilityLabel(L10n.text("Change Source"))
                .accessibilityIdentifier("novel.reader.source")
            }
            #if os(macOS)
            // Up in the title bar, as in the manga reader: under the 52 pt title bar the buttons sat far below the top edge.
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 22)
            #else
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 22)
            #endif
            #if os(tvOS)
            // A section of its own across the screen: Up from the bar's tabs, which sit below the title between the
            // buttons, found nothing above them and stayed put, so Bookmark, Download, Reload and Change Source were
            // out of the remote's reach.
            .focusSection()
            #endif
            // The theme's page colour fades in behind the bar, so the text never runs under the buttons.
            .background {
                LinearGradient(stops: [.init(color: controlColors.background, location: 0), .init(color: controlColors.background, location: 0.8),
                                       .init(color: controlColors.background.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            }
            Spacer(minLength: 0)
            if let failure = switchFailure {
                Text(failure).font(.footnote).padding(.horizontal, 16).padding(.vertical, 10)
                    .glassSurface(.regular, in: Capsule()).padding(.bottom, 10)
                    .onTapGesture { switchFailure = nil }
            }
            if let failure = model.nextFailure, store.pageTurn == .pages {
                Text(failure).font(.footnote).padding(.horizontal, 16).padding(.vertical, 10)
                    .glassSurface(.regular, in: Capsule()).padding(.bottom, 10)
            }
            #if os(iOS)
            // The music playing (#3465), while no panel is open; above the bar's shade, which reaches up behind it.
            if panel == nil { ReaderMusicStrip().zIndex(1).transition(.opacity) }
            #endif
            bottomPanel
                #if os(tvOS)
                .focusSection()
                #endif
                .background(alignment: .bottom) {
                    LinearGradient(colors: [controlColors.background.opacity(0), controlColors.background.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                        .padding(.top, -60)
                        .ignoresSafeArea(edges: .bottom)
                }
        }
        #if os(tvOS)
        .focusSection()
        .defaultFocus($controlFocus, "contents")
        #endif
        #if os(macOS)
        .modifier(ReaderBarsInTitleBar())
        #endif
    }

    private var bottomPanel: some View {
        VStack(spacing: 16) {
            #if os(iOS)
            if panel != nil { panelGrabber }
            #endif
            switch panel {
            case .text, .theme:
                // The theme options (two swatch grids, colour rows and the background picker) are far taller
                // than the text ones were. Unbounded, the panel filled the screen, hid the page and the text
                // jumped as options changed (#4493, #4759), so it is capped and scrolls the rest. The text
                // panel has since grown past the same height — dialogue highlighting, script and page-turn
                // pickers, the swipe-back toggles — and unbounded it filled the screen with sliders that
                // swallowed every drag, so it could not be swiped away as the theme panel can (#8790).
                // Both panels now open the same capped, scrolling way and the page stays put.
                ScrollView {
                    if panel == .text { textSettings } else { themeSettings }
                }
                #if os(iOS)
                // The indicator otherwise runs over the switch and the photo picker while scrolling.
                .scrollIndicators(.hidden)
                #endif
                .frame(maxHeight: panelMaxHeight)
            case .listen: NovelReadAloudPanel(model: model, text: controlColors.text, start: startReading, keepListening: closeAndListen)
            case nil: EmptyView()
            }
            if panel != nil { Divider().opacity(0.5) }
            chapterRow
            #if os(tvOS)
            // Apple TV: the speed only while pages turn by themselves, a row of its own; in the bar it squeezed the
            // buttons' names out.
            if model.autoAdvance { NovelReaderSpeedControl() }
            #endif
            HStack(spacing: tabSpacing) {
                #if !os(tvOS)
                NovelReaderSpeedControl()
                #endif
                tab("contents", L10n.text("Contents"), "list.bullet", selected: false) { showContents = true }
                tab("text", L10n.text("Text"), "Aa", selected: panel == .text) { toggle(.text) }
                tab("theme", L10n.text("Theme"), "paintpalette", selected: panel == .theme) { toggle(.theme) }
                tab("layout", store.pageTurn == .pages ? L10n.text("Paged") : L10n.text("Scroll"),
                    store.pageTurn == .pages ? "book.pages" : "scroll", selected: false) {
                    store.pageTurn = store.pageTurn == .pages ? .scroll : .pages
                }
                tab("automatic", L10n.text(store.pageTurn == .pages ? "Auto Turn Pages" : "Auto Scroll"),
                    model.autoAdvance ? "pause.fill" : "play.fill", selected: model.autoAdvance) {
                    model.autoAdvance.toggle()
                }
                .accessibilityLabel(L10n.text(model.autoAdvance ? "Pause Automatic Reading" : "Start Automatic Reading"))
                tab("listen", L10n.text("Read Aloud"), readAloud.isReading(model) ? "waveform" : "headphones",
                    selected: panel == .listen || readAloud.isReading(model)) { toggle(.listen) }
                .accessibilityIdentifier("novel.reader.readAloud")
            }
        }
        #if os(tvOS)
        .padding(.horizontal, 28).padding(.vertical, 20)
        #else
        .padding(.horizontal, 12).padding(.vertical, 16)
        #endif
        .frame(maxWidth: panelWidth)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 6)
        #if os(iOS)
        .offset(y: panelDrag)
        #endif
        .animation(.smooth(duration: 0.25), value: panel)
    }

    #if os(iOS)
    /// The sheet-style grabber over an open panel: pull it down to close the panel, as a sheet is
    /// dismissed (#8790). The gesture lives on the grabber alone, so it never fights the panel's
    /// sliders, toggles or its own scrolling; a short pull springs back.
    private var panelGrabber: some View {
        Capsule()
            .fill(controlColors.text.opacity(0.35))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in panelDrag = max(0, value.translation.height) }
                .onEnded { value in
                    if value.translation.height > 80 || value.predictedEndTranslation.height > 160 {
                        withAnimation(.smooth(duration: 0.25)) { panel = nil; panelDrag = 0 }
                    } else {
                        withAnimation(.smooth(duration: 0.25)) { panelDrag = 0 }
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("Close"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { withAnimation(.smooth(duration: 0.25)) { panel = nil } }
    }
    #endif

    #if os(tvOS)
    private let panelWidth: CGFloat = 1500
    private let tabSpacing: CGFloat = 18
    private let panelMaxHeight: CGFloat = 560
    #else
    private let panelWidth: CGFloat = 560
    private let tabSpacing: CGFloat = 6
    private let panelMaxHeight: CGFloat = 470
    #endif

    private func toggle(_ next: Panel) { withAnimation(.smooth(duration: 0.25)) { panel = panel == next ? nil : next } }

    // MARK: Read Aloud

    /// The sentence being read, where it falls in `chapter`.
    private func highlight(in chapter: Int) -> NSRange? {
        guard readAloud.isReading(model), let current = readAloud.current, current.chapter == chapter else { return nil }
        return current.range
    }

    /// A soft blue behind the type, as text selected in a book, on every theme.
    private var highlightColor: Color { Color(red: 0.25, green: 0.55, blue: 1.0).opacity(dark ? 0.42 : 0.34) }

    /// Reads from the page on screen.
    private func startReading() {
        if store.pageTurn == .pages, let place = model.place {
            beginReading(chapter: place.chapter, location: place.location, containing: false, haptic: false)
        } else if let anchor = model.anchor, let start = model.typesetStart(ofLine: anchor) {
            beginReading(chapter: start.chapter, location: start.location, containing: false, haptic: false)
        }
    }

    private func beginReading(chapter: Int, location: Int, containing: Bool, haptic: Bool = true) {
        #if os(iOS)
        if haptic { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        #endif
        model.autoAdvance = false
        readAloud.start(model, chapter: chapter, location: location, containing: containing)
        // The voice isn't here yet: the panel shows its download, and reading starts when it's done.
        if readAloud.waitsForModel { withAnimation(.smooth(duration: 0.25)) { chrome = true; panel = .listen } }
    }

    /// The system dictionary on `term` (#7562): a sheet on iPhone and iPad, the Dictionary app on the Mac.
    private func lookUp(_ term: String) {
        guard !term.isEmpty else { return }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        lookUpTerm = NovelLookUpTerm(id: term)
        #elseif os(macOS)
        var address = URLComponents()
        address.scheme = "dict"; address.host = ""; address.path = "/" + term
        if let url = address.url { NSWorkspace.shared.open(url) }
        #endif
    }

    /// Remove Text on a pressed sentence (#8868): asks first, as it goes from every chapter.
    private func askToRemove(_ sentence: String) {
        guard !sentence.isEmpty else { return }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
        pressedText = sentence
        removesPressedText = true
    }

    /// The press at `point` on the page: the sentence under it.
    private func readFromPoint(_ point: CGPoint, frame: NovelPageFrame, key: NovelPageKey) {
        guard let place = model.place, let pages = model.pages(place.chapter, key) else { return }
        let x = point.x - frame.leading, y = point.y - frame.top
        guard x >= 0, y >= 0, y <= frame.height else { return }
        let column = min(frame.columns - 1, max(0, Int(x / (frame.columnWidth + frame.gap))))
        let inColumn = CGPoint(x: x - CGFloat(column) * (frame.columnWidth + frame.gap), y: y)
        guard let location = pages.characterIndex(column: pages.spread(containing: place.location) * frame.columns + column, at: inColumn) else { return }
        if store.longPressAction == .lookUp {
            lookUp(model.lookUpTerm(chapter: place.chapter, location: location))
        } else if store.longPressAction == .removeText {
            askToRemove(model.sentence(chapter: place.chapter, location: location))
        } else {
            beginReading(chapter: place.chapter, location: location, containing: true)
        }
    }

    /// The sentence being read is not on the page on screen: the reader browsed away from it (#10134).
    private var readingAway: Bool {
        guard readAloud.isReading(model), let current = readAloud.current, let place = model.place else { return false }
        if store.pageTurn == .pages {
            guard let key = pageKey, let shown = model.pages(place.chapter, key)?.spread(containing: place.location),
                  let pages = model.pages(current.chapter, key) else { return current.chapter != place.chapter }
            return current.chapter != place.chapter
                || pages.spread(containing: current.range.location) != shown
                    && pages.spread(containing: max(current.range.location, NSMaxRange(current.range) - 1)) != shown
        }
        guard let line = model.lineID(containing: current.range.location, chapter: current.chapter),
              let offset = model.offset(ofLine: line) else { return current.chapter != place.chapter }
        return offset < 0 || offset >= viewport * 0.8
    }

    /// Back to the sentence being read, from wherever the reader browsed to (#10134).
    private func returnToReading() {
        guard let current = readAloud.current else { return }
        if store.pageTurn == .pages, let key = pageKey, let pages = model.pages(current.chapter, key) {
            model.move(to: NovelPlace(chapter: current.chapter,
                                      location: pages.location(ofSpread: pages.spread(containing: current.range.location))))
        } else if store.pageTurn != .pages, let line = model.lineID(containing: current.range.location, chapter: current.chapter),
                  model.typesetStart(ofLine: line) != nil {
            model.scroll(to: line, duration: 0.4)
        } else {
            // A chapter no longer laid out here is opened at the sentence.
            Task { await model.open(current.chapter, location: current.range.location) }
        }
    }

    /// Brings the sentence being read on screen, as long as the reader was following along: the sentence before it was
    /// on screen. A reader who turned away to look back keeps their page.
    private func follow(from old: NovelUtterance?, to new: NovelUtterance?) {
        guard let new, readAloud.isReading(model) else { return }
        if store.pageTurn == .pages {
            guard let place = model.place, let key = pageKey, let pages = model.pages(new.chapter, key),
                  let shown = model.pages(place.chapter, key)?.spread(containing: place.location) else { return }
            func onScreen(_ utterance: NovelUtterance) -> Bool {
                guard utterance.chapter == place.chapter, let set = model.pages(utterance.chapter, key) else { return false }
                return set.spread(containing: utterance.range.location) == shown
                    || set.spread(containing: max(utterance.range.location, NSMaxRange(utterance.range) - 1)) == shown
            }
            guard !onScreen(new), old.map(onScreen) ?? true else { return }
            let target = NovelPlace(chapter: new.chapter, location: pages.location(ofSpread: pages.spread(containing: new.range.location)))
            if !turning, model.step(from: place, forward: true, key: key) == target { turn(forward: true) } else { model.move(to: target) }
        } else {
            guard let line = model.lineID(containing: new.range.location, chapter: new.chapter) else { return }
            func visible(_ id: String) -> Bool {
                guard let offset = model.offset(ofLine: id) else { return false }
                return offset >= 0 && offset < viewport * 0.8
            }
            guard !visible(line) else { return }
            let wasVisible = old.flatMap { model.lineID(containing: $0.range.location, chapter: $0.chapter) }.map(visible) ?? true
            guard wasVisible else { return }
            model.scroll(to: line, duration: 0.4)
        }
    }

    /// A sentence that runs on over the page's foot: the page turns when the voice reaches the turn, judged by the share
    /// of the sentence's characters on this page.
    private func turnWithinSentence() async {
        guard store.pageTurn == .pages, readAloud.isReading(model), readAloud.phase == .playing, let current = readAloud.current,
              let place = model.place, place.chapter == current.chapter, let key = pageKey,
              let pages = model.pages(current.chapter, key) else { return }
        let spread = pages.spread(containing: place.location)
        guard pages.spread(containing: current.range.location) == spread, spread + 1 < pages.spreadCount else { return }
        let next = pages.location(ofSpread: spread + 1)
        guard NSMaxRange(current.range) > next else { return }
        let share = Double(next - current.range.location) / Double(max(1, current.range.length))
        let wait = readAloud.currentDuration * share / max(0.5, readAloud.rate) - Date().timeIntervalSince(readAloud.currentStarted)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled, readAloud.current == current, readAloud.phase == .playing, model.place == place else { return }
        turn(forward: true)
    }

    private func readAutomatically() async {
        guard model.autoAdvance else { return }
        let duration = 60 / store.autoAdvancePagesPerMinute
        while !Task.isCancelled, model.autoAdvance {
            if store.pageTurn == .scroll {
                #if os(iOS)
                if model.isManuallyScrolling {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    continue
                }
                #endif
                // A line at a time, at a screen per `duration`. One animation for the whole screen ran on after Pause
                // until the screen was done, and Start again set off one more screen from where that one was going, in
                // the same time: faster with each tap (#4800). A finger's scroll stops the line under way, and the
                // next line goes on from where the finger left the page.
                if let target = model.turn(forward: true, viewport: viewport, lineHeight: lineHeight),
                   target != model.anchor, let step = model.scrollStep(viewport: viewport, lineHeight: lineHeight) {
                    let seconds = duration * step.share
                    model.scroll(to: step.line, duration: seconds, linear: true)
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                } else if model.loadingNext {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                } else if let last = model.loaded.last, model.next(last) != nil {
                    await model.loadNext()
                } else {
                    model.autoAdvance = false
                    return
                }
            } else {
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                guard !Task.isCancelled, model.autoAdvance, let place = model.place else { return }
                if let key = pageKey, model.step(from: place, forward: true, key: key) != nil {
                    turn(forward: true)
                } else if model.next(place.chapter) != nil {
                    guard await model.fetchNeighbour(of: place, forward: true), model.place == place else {
                        model.autoAdvance = false
                        return
                    }
                    turn(forward: true)
                } else {
                    model.autoAdvance = false
                    return
                }
            }
        }
    }

    /// The chapter buttons with the slider between them on one centre line, and where reading is beneath.
    private var chapterRow: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 14) {
                Button { step(false) } label: { Image(systemName: "chevron.backward.2") }
                    .buttonStyle(NovelRoundButtonStyle(size: 38))
                    .disabled(model.previous(model.currentChapter) == nil)
                    .accessibilityLabel(L10n.text("Previous Chapter"))
                #if os(tvOS)
                chapterLabel.frame(maxWidth: .infinity)
                #else
                if model.readable.count > 1 {
                    Slider(value: Binding(get: { scrub ?? Double(model.readableIndex) }, set: { scrub = $0.rounded() }),
                           in: 0...Double(model.readable.count - 1)) { editing in
                        guard !editing, let value = scrub else { return }
                        Task { await scrubbed(to: value) }
                    }
                    .tint(controlColors.text.opacity(0.75))
                } else {
                    Spacer(minLength: 0)
                }
                #endif
                Button { step(true) } label: { Image(systemName: "chevron.forward.2") }
                    .buttonStyle(NovelRoundButtonStyle(size: 38))
                    .disabled(model.next(model.currentChapter) == nil)
                    .accessibilityLabel(L10n.text("Next Chapter"))
            }
            #if !os(tvOS)
            chapterLabel
            #endif
        }
    }

    /// Opens the chapter the slider was let go at. The thumb stays there until the chapter is open; clearing it first
    /// sent it back to the old chapter for a moment.
    private func scrubbed(to value: Double) async {
        let readable = model.readable
        guard !readable.isEmpty else { return }
        await model.open(readable[min(readable.count - 1, max(0, Int(value)))].index)
        if scrub == value { scrub = nil }
    }

    /// The chapter the slider points at while dragged, otherwise "12 / 340".
    private var chapterLabel: some View {
        Group {
            if let scrub, model.readable.indices.contains(Int(scrub)) {
                Text(model.title(of: model.readable[Int(scrub)].index))
            } else {
                Text(model.progressText)
            }
        }
        .font(.caption.monospacedDigit()).opacity(0.7).lineLimit(1)
    }

    private func tab(_ id: String, _ title: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        // Apple TV: a glass pill with the icon before the word, as the TV app's buttons; focus is the only highlight.
        Button(action: action) {
            HStack(spacing: 12) {
                if symbol == "Aa" { Text("Aa").font(.system(size: 28, weight: .medium, design: .serif)).fixedSize() }
                else { Image(systemName: symbol) }
                Text(title).lineLimit(1).fixedSize()
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity)
        }
        .glassPill(lift: 1.04, selected: selected)
        .focused($controlFocus, equals: id)
        #else
        Button(action: action) {
            VStack(spacing: 4) {
                // "Aa" as text: the textformat symbols turn into 大小 in Chinese.
                Group {
                    if symbol == "Aa" { Text("Aa").font(.system(size: 18, weight: .medium, design: .serif)) }
                    else { Image(systemName: symbol).font(.system(size: 18, weight: .regular)) }
                }
                .frame(height: 22)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            // Six controls share a phone's width: a long title at a large text size must shrink
            // inside its share, not push the row past the panel's edges (#5193).
            .background(selected ? AnyShapeStyle(controlColors.text.opacity(0.12)) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #endif
    }

    #if os(tvOS)
    /// Text on Apple TV: the options down the right side as Settings' rows, read from the sofa and reached with the
    /// remote. Folded into the bar's panel as on the phone, they were more than the screen's height and shrank to a
    /// size no one could read or move through.
    private var textSidePanel: some View {
        let chosen = store.font == .custom && !fonts.hasCustomFont ? NovelFontChoice.system : store.font
        let offered = NovelFontChoice.allCases.filter { $0 != .custom || fonts.hasCustomFont }
        let highlight = NovelDialogueHighlight.enabled
        return sidePanel(L10n.text("Text")) {
                TVSettingsSection {
                    sideStepper(L10n.text("Font Size"), value: $store.fontSize, range: NovelStore.fontRange, step: 1, first: true) { "\(Int($0))" }
                    sideStepper(L10n.text("Line Spacing"), value: $store.lineHeight, range: NovelStore.lineHeightRange, step: 0.05) { String(format: "%.2f", $0) }
                    sideStepper(L10n.text("Paragraph Spacing"), value: $store.paragraphSpacing, range: NovelStore.paragraphSpacingRange, step: 0.1) {
                        String(format: "%.1f", $0)
                    }
                    sideStepper(L10n.text("Side Margins"), value: $store.margin, range: NovelStore.marginRange, step: marginStep) { "\(Int($0))" }
                    sideStepper(L10n.text("Header/Footer Font Size"), value: $store.chromeFontSize,
                                range: NovelStore.chromeFontSizeRange, step: 1) { "\(Int($0))" }
                    sideStepper(L10n.text("Header/Footer Margins"),
                                value: Binding(get: { store.chromeMargin ?? store.margin }, set: { store.chromeMargin = $0 }),
                                range: NovelStore.marginRange, step: marginStep) { "\(Int($0))" }
                    sideStepper(L10n.text("Top & Bottom"), value: $store.verticalMargin, range: NovelStore.verticalMarginRange, step: marginStep) { "\(Int($0))" }
                }
                TVSettingsSection(title: L10n.text("Font")) {
                    ForEach(offered) { choice in
                        Button { store.font = choice } label: {
                            HStack(spacing: 18) {
                                Text(choice.title).font(choice.font(size: 29)).lineLimit(1)
                                Spacer(minLength: 24)
                                if fonts.downloading.contains(choice) { ProgressView() }
                                if chosen == choice { Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        }
                        .glassRow()
                        .accessibilityAddTraits(chosen == choice ? .isSelected : [])
                    }
                }
                TVSettingsSection(title: L10n.text("Chinese Script")) {
                    ForEach([(NovelScript.original, "Original Text"), (.traditional, "Traditional"), (.simplified, "Simplified")], id: \.0) { script, title in
                        TVSettingsAction(title: L10n.text(title), value: store.script == script ? "✓" : nil) {
                            store.script = script
                            model.reconvert()
                        }
                        .accessibilityAddTraits(store.script == script ? .isSelected : [])
                    }
                }
                TVSettingsSection(title: L10n.text("Dialogue Highlight"),
                                  footer: highlight ? L10n.text("Select a color to change it. Press and hold one to remove it.") : nil) {
                    TVSettingsToggle(title: L10n.text("Dialogue Highlight"), isOn: Binding(
                        get: { highlight }, set: { NovelDialogueHighlight.enabled = $0; model.reconvert() }))
                    if highlight { dialogueColorRows }
                }
                // #11226: the reader settings can be put back to their defaults from the text panel, as they
                // already can from the Novels section (#7901); asking first, since every reader setting goes.
                TVSettingsSection {
                    TVSettingsAction(title: L10n.text("Reset Reader Settings"), destructive: true) { confirmingReset = true }
                }
        }
        .alert(L10n.text("Reset all reader settings?"), isPresented: $confirmingReset) {
            Button(L10n.text("Reset"), role: .destructive) {
                store.resetReaderSettings()
                model.reconvert()
            }
            Button(L10n.text("Cancel"), role: .cancel) { }
        } message: {
            Text(L10n.text("Text, colors, background and page turning go back to how they came. Your books and places stay."))
        }
    }

    /// Theme on Apple TV, as Text: the appearance, the page themes as rows each showing its colours, and the text and
    /// page colours that can be set apart from the theme.
    private var themeSidePanel: some View {
        let pair = activeTheme.colors(dark: dark)
        return sidePanel(L10n.text("Theme")) {
            TVSettingsSection(title: L10n.text("Appearance")) {
                ForEach(NovelAppearance.allCases) { appearance in
                    TVSettingsAction(title: appearance.title, value: store.appearance == appearance ? "✓" : nil) { store.appearance = appearance }
                        .focused($controlFocus, equals: appearance == NovelAppearance.allCases.first ? "side.first" : nil)
                        .accessibilityAddTraits(store.appearance == appearance ? .isSelected : [])
                }
            }
            // In Automatic the first list is the day's light half and a second picks the dark one (#3230).
            themeRows(store.appearance == .automatic ? L10n.text("Light Theme") : L10n.text("Theme"),
                      dark: store.appearance == .automatic ? false : dark, selection: store.theme) { store.theme = $0 }
            if store.appearance == .automatic {
                themeRows(L10n.text("Dark Theme"), dark: true, selection: store.darkTheme ?? store.theme) { store.darkTheme = $0 }
            }
            if store.appearance == .automatic {
                let lightPair = store.theme.colors(dark: false)
                let lightPage = store.pageColor.color ?? lightPair.background
                let lightText = store.textColor.color ?? lightPair.text
                TVSettingsSection(title: L10n.text("Light Text Color")) {
                    ForEach(NovelTextColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: choice.color ?? lightPair.text, page: lightPage,
                                       selected: store.textColor == choice) { store.textColor = choice }
                    }
                }
                TVSettingsSection(title: L10n.text("Light Page Color")) {
                    ForEach(NovelPageColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: lightText, page: choice.color ?? lightPair.background,
                                       selected: store.pageColor == choice) { store.pageColor = choice }
                    }
                }
                let darkPair = (store.darkTheme ?? store.theme).colors(dark: true)
                let darkPage = store.darkPageColor.color ?? darkPair.background
                let darkText = store.darkTextColor.color ?? darkPair.text
                TVSettingsSection(title: L10n.text("Dark Text Color")) {
                    ForEach(NovelTextColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: choice.color ?? darkPair.text, page: darkPage,
                                       selected: store.darkTextColor == choice) { store.darkTextColor = choice }
                    }
                }
                TVSettingsSection(title: L10n.text("Dark Page Color")) {
                    ForEach(NovelPageColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: darkText, page: choice.color ?? darkPair.background,
                                       selected: store.darkPageColor == choice) { store.darkPageColor = choice }
                    }
                }
            } else {
                TVSettingsSection(title: L10n.text("Text Color")) {
                    ForEach(NovelTextColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: choice.color ?? pair.text, page: colors.background,
                                       selected: store.textColor == choice) { store.textColor = choice }
                    }
                }
                TVSettingsSection(title: L10n.text("Page Color")) {
                    ForEach(NovelPageColor.allCases) { choice in
                        colorChoiceRow(choice.title, text: colors.text, page: choice.color ?? pair.background,
                                       selected: store.pageColor == choice) { store.pageColor = choice }
                    }
                }
            }
            TVSettingsSection(title: L10n.text("Header/Footer Color")) {
                ForEach(NovelTextColor.allCases) { choice in
                    colorChoiceRow(choice.title, text: choice.color ?? colors.text, page: colors.background,
                                   selected: store.chromeColor == choice) { store.chromeColor = choice }
                }
            }
        }
    }

    private func themeRows(_ title: String, dark: Bool, selection: NovelTheme, set: @escaping (NovelTheme) -> Void) -> some View {
        TVSettingsSection(title: title) {
            ForEach(NovelTheme.allCases) { theme in
                let swatch = theme.colors(dark: dark)
                colorChoiceRow(theme.title, text: swatch.text, page: swatch.background, selected: selection == theme) { set(theme) }
            }
        }
    }

    /// A choice drawn as "Aa" in its text colour on its page colour, with a tick on the chosen one.
    private func colorChoiceRow(_ title: String, text: Color, page: Color, selected: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack(spacing: 22) {
                Text("Aa").font(.system(size: 26, weight: .semibold, design: .serif)).foregroundStyle(text)
                    .frame(width: 84, height: 52)
                    .background(page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.2), lineWidth: 1) }
                Text(title).font(.system(size: 29, weight: .medium)).lineLimit(1)
                Spacer(minLength: 24)
                if selected { Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)) }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        }
        .glassRow()
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The right side of the screen for a panel's rows, over the page in its own colour.
    /// Listen as a side panel too: the player's buttons at the TV's size, then speed, sleep timer and voice as Settings
    /// rows. In the bar its print was the phone's footnotes and its speeds six small pills.
    private var listenSidePanel: some View {
        let reading = NovelReadAloud.shared, kokoro = KokoroModel.shared
        let active = reading.isReading(model)
        let playing = active && reading.phase != .paused
        let rates = NovelReadAloud.rates
        let rateIndex = rates.firstIndex { abs($0 - reading.rate) < 0.01 } ?? 1
        let timers: [NovelSleepTimer?] = [nil] + NovelSleepTimer.choices
        let timerIndex = timers.firstIndex(of: reading.sleepTimer) ?? 0
        return sidePanel(L10n.text("Listen")) {
            VStack(alignment: .leading, spacing: 40) {
                HStack(spacing: 14) {
                    Image(systemName: active && reading.phase == .playing ? "waveform" : "headphones")
                        .symbolEffect(.variableColor.iterative, isActive: active && reading.phase == .playing)
                    Text(reading.statusText(active: active)).lineLimit(1)
                    if active, reading.phase == .starting || reading.phase == .buffering { ProgressView() }
                }
                .font(.system(size: 29, weight: .medium))
                HStack(spacing: 28) {
                    Button { reading.skip(-1) } label: { Image(systemName: "backward.fill") }
                        .buttonStyle(NovelRoundButtonStyle()).disabled(!active)
                        .accessibilityLabel(L10n.text("Previous Sentence"))
                    Button { if active { reading.togglePause() } else { startReading() } } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(NovelRoundButtonStyle(size: 96))
                    .disabled(reading.waitsForModel)
                    .focused($controlFocus, equals: "side.first")
                    .accessibilityLabel(playing ? L10n.text("Pause") : L10n.text("Read Aloud"))
                    Button { reading.skip(1) } label: { Image(systemName: "forward.fill") }
                        .buttonStyle(NovelRoundButtonStyle()).disabled(!active)
                        .accessibilityLabel(L10n.text("Next Sentence"))
                    if active {
                        Button { reading.stop() } label: { Image(systemName: "stop.fill") }
                            .buttonStyle(NovelRoundButtonStyle())
                            .accessibilityLabel(L10n.text("Stop Reading Aloud"))
                    }
                }
                if let failure = reading.failure {
                    Text(failure).font(.system(size: 23)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if active, reading.kokoroFailed {
                    Text(L10n.text("The voice model couldn't run, so the system voice is reading. If memory is short, closing other apps and starting again may help."))
                        .font(.system(size: 23)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 28)
            TVSettingsSection {
                sideStepper(L10n.text("Speed"), value: Binding(get: { Double(rateIndex) }, set: { reading.rate = rates[Int($0)] }),
                            range: 0...Double(rates.count - 1), step: 1) { NovelReadAloudPanel.rateLabel(rates[Int($0)]) }
                // One row that steps through the choices: seven rows for a timer outweighed the rest of the panel.
                TVSettingsAction(title: L10n.text("Sleep Timer"), value: reading.sleepTimer?.title ?? L10n.text("Off")) {
                    reading.setSleepTimer(timers[(timerIndex + 1) % timers.count])
                }
                if active { TVSettingsAction(title: L10n.text("Close Book and Keep Listening")) { closeAndListen() } }
            }
            if reading.voice.isKokoro, !kokoro.isReady {
                let progress: Double? = if case .downloading(let done) = kokoro.state { done } else { nil }
                TVSettingsSection(title: L10n.text("Natural Voice"), footer: {
                    if case .failed(let message) = kokoro.state { return message }
                    return L10n.text("Kokoro reads in a natural voice, right on this device. It downloads once (%@).",
                                     kokoro.downloadSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "388 MB")
                }()) {
                    if let progress {
                        TVSettingsAction(title: L10n.text("Downloading…"), value: progress.formatted(.percent.precision(.fractionLength(0))), busy: true) {
                            kokoro.cancel(); reading.cancelPending()
                        }
                    } else {
                        TVSettingsAction(title: L10n.text("Download Voice")) { kokoro.download() }
                    }
                    TVSettingsAction(title: L10n.text("Use System Voice")) { reading.voice = .system }
                }
            }
            TVSettingsSection(title: L10n.text("Voice")) {
                let voices = (Kokoro.isAvailable ? NovelVoice.kokoroWomen + NovelVoice.kokoroMen + NovelVoice.kokoroEnglish : [])
                    + [NovelVoice.system] + NovelVoice.systemVoices + (NovelAISpeechSettings.stored != nil ? [NovelVoice.ai] : [])
                ForEach(voices, id: \.self) { voice in
                    TVSettingsAction(title: voice.title, value: voice == reading.voice ? "✓" : nil) { reading.voice = voice }
                        .accessibilityAddTraits(voice == reading.voice ? .isSelected : [])
                }
            }
        }
        .task { await kokoro.loadSize() }
        .onAppear { reading.showSettings(for: model.book.id) }
    }

    private func sidePanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                Text(title).font(.system(size: 44, weight: .bold)).padding(.leading, 28)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            // One colour for every row, as Settings: the page's own text colour on some rows and the system's on the
            // rest read as two styles.
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassRowInsets()
            .padding(.vertical, 50)
        }
        .scrollClipDisabled()
        .frame(width: 780)
        .frame(maxHeight: .infinity)
        .background {
            // Opaque: the page's lines showed through a nearly opaque panel and crossed its rows.
            Rectangle().fill(controlColors.background)
                .shadow(color: .black.opacity(0.35), radius: 40)
                .ignoresSafeArea()
        }
        .focusSection()
        .defaultFocus($controlFocus, "side.first")
    }

    /// Single colour or gradient, then each colour: Select steps it through the palette, press and hold removes it.
    @ViewBuilder private var dialogueColorRows: some View {
        let mode = NovelDialogueHighlight.mode
        TVSettingsAction(title: L10n.text("Mode"), value: L10n.text(mode == .single ? "Single Color" : "Gradient")) {
            NovelDialogueHighlight.mode = mode == .single ? .gradient : .single
            model.reconvert()
        }
        let palette = NovelDialogueHighlight.colors
        ForEach(Array(palette.indices), id: \.self) { index in
            Button {
                var colors = NovelDialogueHighlight.colors
                let options = NovelDialogueHighlight.defaultColors
                colors[index] = options[((options.firstIndex(of: colors[index]) ?? -1) + 1) % options.count]
                NovelDialogueHighlight.colors = colors
                model.reconvert()
            } label: {
                TVSettingsRowLabel(title: "\(L10n.text("Color")) \(index + 1)") {
                    if let rgb = NovelDialogueHighlight.rgb(palette[index]) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b)))
                            .frame(width: 96, height: 44)
                    }
                }
            }
            .glassRow()
            .contextMenu {
                if palette.count > 1 {
                    Button(role: .destructive) {
                        var colors = NovelDialogueHighlight.colors
                        colors.remove(at: index)
                        NovelDialogueHighlight.colors = colors
                        model.reconvert()
                    } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
                }
            }
        }
        if palette.count < NovelDialogueHighlight.maxColors {
            TVSettingsAction(title: L10n.text("Add Color")) {
                var colors = NovelDialogueHighlight.colors
                colors.append(NovelDialogueHighlight.defaultColors[colors.count % NovelDialogueHighlight.defaultColors.count])
                NovelDialogueHighlight.colors = colors
                model.reconvert()
            }
        }
    }

    /// A number as a row: its name, then − and + either side of the value; left and right move between them.
    private func sideStepper(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, first: Bool = false,
                             format: @escaping (Double) -> String) -> some View {
        func set(_ next: Double) { value.wrappedValue = min(range.upperBound, max(range.lowerBound, (next / step).rounded() * step)) }
        return HStack(spacing: 20) {
            Text(title).font(.system(size: 29, weight: .medium)).lineLimit(1)
            Spacer(minLength: 24)
            Button { set(value.wrappedValue - step) } label: { Image(systemName: "minus") }
                .buttonStyle(NovelRoundButtonStyle())
                .accessibilityLabel("\(title), \(L10n.text("Decrease"))")
            Text(format(value.wrappedValue)).font(.system(size: 31, weight: .semibold).monospacedDigit())
                .frame(minWidth: 96)
            Button { set(value.wrappedValue + step) } label: { Image(systemName: "plus") }
                .buttonStyle(NovelRoundButtonStyle())
                .focused($controlFocus, equals: first ? "side.first" : nil)
                .accessibilityLabel("\(title), \(L10n.text("Increase"))")
        }
        .padding(.leading, 28).padding(.trailing, 8).padding(.vertical, 6)
    }
    #endif

    private var textSettings: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Text("A").font(.system(size: smallA)).frame(width: aWidth, alignment: .leading)
                NovelAdjuster(value: $store.fontSize, range: NovelStore.fontRange, step: 1, label: L10n.text("Font Size")) { "\(Int($0))" }
                Text("A").font(.system(size: smallA * 1.7)).frame(width: largeAWidth)
            }
            HStack(spacing: 12) {
                Text(L10n.text("Line Spacing")).font(.caption).opacity(0.75).lineLimit(1).frame(width: labelWidth, alignment: .leading)
                NovelAdjuster(value: $store.lineHeight, range: NovelStore.lineHeightRange, step: 0.05, label: L10n.text("Line Spacing")) { String(format: "%.2f", $0) }
                #if os(tvOS)
                Color.clear.frame(width: largeAWidth, height: 1)
                #endif
            }
            // #1430: paragraphs, and margins at the sides and above and below the text.
            adjusterRow(L10n.text("Paragraph Spacing"), value: $store.paragraphSpacing, range: NovelStore.paragraphSpacingRange, step: 0.1) {
                String(format: "%.1f", $0)
            }
            adjusterRow(L10n.text("Side Margins"), value: $store.margin, range: NovelStore.marginRange, step: 2) { "\(Int($0))" }
            adjusterRow(L10n.text("Top & Bottom"), value: $store.verticalMargin, range: NovelStore.verticalMarginRange, step: marginStep) { "\(Int($0))" }
            dialogueHighlightSettings
            // #1007: chapters in Traditional or Simplified characters, converted as they arrive.
            pickerRow(L10n.text("Chinese Script"), selection: Binding(get: { store.script }, set: { store.script = $0; model.reconvert() })) {
                Text(L10n.text("Original Text")).tag(NovelScript.original)
                Text(L10n.text("Traditional")).tag(NovelScript.traditional)
                Text(L10n.text("Simplified")).tag(NovelScript.simplified)
            }
            #if os(iOS)
            // #1437, #1452: pages curl over as in Books, or slide. The five modes share one saved choice;
            // a menu keeps all of them readable where two segments used to sit.
            if store.pageTurn == .pages {
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Page Turn"))
                    Picker(L10n.text("Page Turn"), selection: $store.turnStyle) {
                        ForEach(NovelTurnStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    Spacer(minLength: 0)
                }
            }
            #endif
            #if os(iOS)
            // #6860, #1765: leave the book with a swipe from the screen's edge. Off until chosen: the same edges turn pages.
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.text("Swipe from Side Edges to Go Back"), isOn: $store.swipeBack).settingsSwitch()
                Toggle(L10n.text("Swipe Up from Bottom Edge to Go Back"), isOn: $store.swipeUpBack).settingsSwitch()
                if store.swipeBack || store.swipeUpBack {
                    Text(L10n.text("Start the drag inside the screen edge. A swipe in the text still turns the page and a vertical drag still scrolls."))
                        .opacity(0.75).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            // iOS 26 draws a switch a little wider than the room it asks for, and the panel's scroll view cut its end off (#9422).
            .padding(.trailing, 4)
            #endif
            // #3175: taps in the outer zones turn a page; off, a tap only shows the chrome, so a
            // tap near the top or bottom never jumps a page by mistake. Apple TV has no tap zones: the remote turns pages.
            #if !os(tvOS)
            HStack(spacing: 12) {
                settingLabel(L10n.text("Tap to Turn Pages"))
                Toggle(L10n.text("Tap to Turn Pages"), isOn: $store.tapToTurn).labelsHidden().settingsSwitch()
                Spacer(minLength: 0)
            }
            if store.tapToTurn, store.pageTurn == .pages {
                pickerRow(L10n.text("Tap Turn Direction"), selection: $store.tapTurnMode) {
                    ForEach(NovelTapTurnMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
            #endif
            // #7426: pressing and holding a sentence starts Read Aloud, which a resting finger sets off by
            // accident. Off, only that trigger goes: the Listen panel still starts it. Apple TV has no press.
            #if !os(tvOS)
            // Or it looks the word up (#7562), or removes the sentence from every chapter (#8868).
            pickerRow(L10n.text("Press and Hold"), selection: $store.longPress) {
                Text(L10n.text("Off")).tag(NovelLongPressAction?.none)
                ForEach(NovelLongPressAction.allCases) { action in
                    Text(action.title).tag(Optional(action))
                }
            }
            // #3221, #8868: text a site wraps around its chapters, removed from every chapter.
            VStack(alignment: .leading, spacing: 8) {
                settingLabel(L10n.text("Remove Text"))
                ForEach(store.purifyRules, id: \.self) { rule in
                    HStack(spacing: 8) {
                        Text(rule).font(.caption).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            store.purifyRules.removeAll { $0 == rule }
                            model.reconvert()
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Remove"))
                    }
                }
                HStack(spacing: 8) {
                    TextField(L10n.text("Text to remove from every chapter"), text: $purifyDraft)
                        .font(.caption)
                        .onSubmit(addPurifyRule)
                    Button(L10n.text("Add"), action: addPurifyRule)
                        .disabled(purifyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            #endif
            // #9002: the running head and the foot, each hidable for a bare page; the scrolling column has neither.
            if store.pageTurn == .pages {
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Show Chapter Title"))
                    Toggle(L10n.text("Show Chapter Title"), isOn: $store.showsChapterTitle).labelsHidden().settingsSwitch()
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Show Page Count"))
                    Toggle(L10n.text("Show Page Count"), isOn: $store.showsPageCount).labelsHidden().settingsSwitch()
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Show Book Title"))
                    Toggle(L10n.text("Show Book Title"), isOn: $store.showsBookTitle).labelsHidden().settingsSwitch()
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Show Reading Progress"))
                    Toggle(L10n.text("Show Reading Progress"), isOn: $store.showsReadingProgress).labelsHidden().settingsSwitch()
                    Spacer(minLength: 0)
                }
                adjusterRow(L10n.text("Header/Footer Font Size"), value: $store.chromeFontSize,
                            range: NovelStore.chromeFontSizeRange, step: 1) { "\(Int($0))" }
                colorRow(L10n.text("Header/Footer Color"), NovelTextColor.allCases.map { choice in
                    (choice.title, choice.color ?? colors.text, colors.background, store.chromeColor == choice,
                     { store.chromeColor = choice })
                })
                adjusterRow(L10n.text("Header/Footer Margins"),
                            value: Binding(get: { store.chromeMargin ?? store.margin }, set: { store.chromeMargin = $0 }),
                            range: NovelStore.marginRange, step: marginStep) { "\(Int($0))" }
            }
            // Chosen with no custom font on this device, the text is in the system font.
            let chosen = store.font == .custom && !fonts.hasCustomFont ? NovelFontChoice.system : store.font
            #if os(tvOS)
            // Apple TV adds no font file, so Custom is offered only when one is there.
            let offered = NovelFontChoice.allCases.filter { $0 != .custom || fonts.hasCustomFont }
            #else
            // One row for every font (#5081): the last tile adds a font from a .ttf, .otf or .ttc file, then is that
            // font. Tapped again while chosen, or held, it offers Change Font… and Remove.
            let offered = NovelFontChoice.allCases
            #endif
            HStack(spacing: 8) {
                ForEach(offered) { choice in
                    Button {
                        #if !os(tvOS)
                        if choice == .custom {
                            if !fonts.hasCustomFont { picksFont = true; return }
                            if chosen == .custom { customFontActions = true; return }
                        }
                        #endif
                        store.font = choice
                    } label: {
                        #if os(tvOS)
                        // Apple TV: the tabs' glass pills, the chosen one lighter.
                        HStack(spacing: 10) {
                            Text(choice.title).font(choice.font(size: 28))
                            if fonts.downloading.contains(choice) { ProgressView() }
                        }
                        .frame(maxWidth: .infinity)
                        #else
                        HStack(spacing: 6) {
                            if choice == .custom, !fonts.hasCustomFont {
                                Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                            }
                            Text(choice.title).font(choice.font(size: 16)).lineLimit(1).minimumScaleFactor(0.7)
                            if fonts.downloading.contains(choice) { ProgressView().appControlSize(.mini) }
                        }
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(chosen == choice ? AnyShapeStyle(controlColors.text.opacity(0.14)) : AnyShapeStyle(controlColors.text.opacity(0.05)),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(controlColors.text.opacity(chosen == choice ? 0.6 : 0), lineWidth: 1.5)
                        }
                        #endif
                    }
                    #if os(tvOS)
                    .glassPill(lift: 1.04, selected: chosen == choice)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityAddTraits(chosen == choice ? .isSelected : [])
                    #if !os(tvOS)
                    .accessibilityLabel(choice == .custom && !fonts.hasCustomFont ? L10n.text("Choose Font…") : choice.title)
                    .accessibilityIdentifier(choice == .custom ? "novel.font.choose" : "novel.font.\(choice.rawValue)")
                    .contextMenu {
                        if choice == .custom, fonts.hasCustomFont { customFontMenu }
                    }
                    #endif
                }
            }
            #if !os(tvOS)
            .confirmationDialog(L10n.text("Custom Font"), isPresented: $customFontActions, titleVisibility: .visible) {
                customFontMenu
            }
            .fileImporter(isPresented: $picksFont, allowedContentTypes: [.font]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    let used = await fonts.importFont(url)
                    fontFailed = !used
                    if used { store.font = .custom }
                }
            }
            #endif
            #if !os(tvOS)
            if fontFailed {
                Text(L10n.text("This font can't be used.")).font(.caption).opacity(0.75)
            }
            #endif
            // #11226: the reader settings can be put back to their defaults from here, as they already can
            // from the Novels section (#7901); asking first, since every reader setting goes, not just text.
            Button(L10n.text("Reset Reader Settings"), role: .destructive) { confirmingReset = true }
                .font(.caption)
                .buttonStyle(.plain)
                .accessibilityIdentifier("novel.reader.reset")
        }
        .alert(L10n.text("Reset all reader settings?"), isPresented: $confirmingReset) {
            Button(L10n.text("Reset"), role: .destructive) {
                store.resetReaderSettings()
                model.reconvert()
            }
            Button(L10n.text("Cancel"), role: .cancel) { }
        } message: {
            Text(L10n.text("Text, colors, background and page turning go back to how they came. Your books and places stay."))
        }
    }

    #if !os(tvOS)
    @ViewBuilder private var customFontMenu: some View {
        Button(L10n.text("Change Font…")) { picksFont = true }
        Button(L10n.text("Remove"), role: .destructive) {
            fonts.removeCustomFont()
            if store.font == .custom { store.font = .system }
        }
        .accessibilityIdentifier("novel.font.remove")
    }
    #endif

    /// Quoted-dialogue highlighting: a switch, solid/gradient choice and an editable palette. Everything it reads and
    /// writes lives in `NovelDialogueHighlight`, the single source of truth both readers use to colour dialogue.
    @ViewBuilder
    private var dialogueHighlightSettings: some View {
        #if os(tvOS)
        // No DisclosureGroup on tvOS: the rows sit in the panel as they are.
        dialogueHighlightRows
        #else
        DisclosureGroup {
            dialogueHighlightRows
        } label: {
            Text(L10n.text("Dialogue Highlight")).font(.caption).opacity(0.75)
        }
        #endif
    }

    private var dialogueHighlightRows: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Dialogue Highlight"))
                    Toggle(L10n.text("Dialogue Highlight"), isOn: Binding(
                        get: { NovelDialogueHighlight.enabled },
                        set: { NovelDialogueHighlight.enabled = $0; model.reconvert() }
                    )).labelsHidden().settingsSwitch()
                    Spacer(minLength: 0)
                }
                // Solid/gradient, then the palette as swatches with a remove button and an add row.
                HStack(spacing: 12) {
                    settingLabel(L10n.text("Mode"))
                    Picker(L10n.text("Mode"), selection: Binding(
                        get: { NovelDialogueHighlight.mode },
                        set: { NovelDialogueHighlight.mode = $0; model.reconvert() }
                    )) {
                        Text(L10n.text("Single Color")).tag(NovelDialogueHighlight.Mode.single)
                        Text(L10n.text("Gradient")).tag(NovelDialogueHighlight.Mode.gradient)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    #if os(tvOS)
                    Color.clear.frame(width: largeAWidth, height: 1)
                    #endif
                }
                ForEach(Array(NovelDialogueHighlight.colors.indices), id: \.self) { index in
                    let hex = NovelDialogueHighlight.colors[index]
                    HStack(spacing: 12) {
                        Text("\(L10n.text("Color")) \(index + 1)")
                            .font(.caption).opacity(0.75).frame(width: labelWidth, alignment: .leading)
                        #if os(tvOS)
                        // ColorPicker is unavailable on tvOS: a swatch cycles the built-in palette instead.
                        Button {
                            var palette = NovelDialogueHighlight.colors
                            let current = NovelDialogueHighlight.defaultColors.firstIndex(of: hex) ?? -1
                            palette[index] = NovelDialogueHighlight.defaultColors[(current + 1) % NovelDialogueHighlight.defaultColors.count]
                            NovelDialogueHighlight.colors = palette
                            model.reconvert()
                        } label: {
                            if let rgb = NovelDialogueHighlight.rgb(hex) {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b)))
                                    .frame(width: 44, height: 30)
                            }
                        }.buttonStyle(.plain)
                        #else
                        if let rgb = NovelDialogueHighlight.rgb(hex) {
                            ColorPicker("", selection: Binding(
                                get: { Color(red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b)) },
                                set: { updated in
                                    var palette = NovelDialogueHighlight.colors
                                    palette[index] = Self.hex(updated)
                                    NovelDialogueHighlight.colors = palette
                                    model.reconvert()
                                }
                            )).labelsHidden().frame(width: 44, height: 30)
                        }
                        #endif
                        Spacer(minLength: 0)
                        Button {
                            var palette = NovelDialogueHighlight.colors
                            palette.remove(at: index)
                            NovelDialogueHighlight.colors = palette
                            model.reconvert()
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(controlColors.text.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(L10n.text("Remove")) \(L10n.text("Color")) \(index + 1)")
                    }
                }
                if NovelDialogueHighlight.colors.count < NovelDialogueHighlight.maxColors {
                    Button {
                        var palette = NovelDialogueHighlight.colors
                        palette.append(NovelDialogueHighlight.defaultColors[palette.count % NovelDialogueHighlight.defaultColors.count])
                        NovelDialogueHighlight.colors = palette
                        model.reconvert()
                    } label: {
                        Label(L10n.text("Add Color"), systemImage: "plus.circle")
                            .font(.caption).foregroundStyle(controlColors.text.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 6)
    }

    /// A SwiftUI `Color` as `#RRGGBB` for the shared palette.
    private static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        NSColor(color).usingColorSpace(.deviceRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    /// Adds the typed purification rule and shows the open chapters without its text (#8868).
    private func addPurifyRule() {
        if removeFromEveryChapter(purifyDraft) { purifyDraft = "" }
    }

    @discardableResult private func removeFromEveryChapter(_ text: String) -> Bool {
        let rule = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty, !store.purifyRules.contains(rule) else { return false }
        store.purifyRules.append(rule)
        model.reconvert()
        return true
    }

    private func settingLabel(_ title: String) -> some View {
        Text(title).font(.caption).opacity(0.75).lineLimit(1).frame(width: labelWidth, alignment: .leading)
    }

    private func adjusterRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                             format: @escaping (Double) -> String) -> some View {
        HStack(spacing: 12) {
            settingLabel(title)
            NovelAdjuster(value: value, range: range, step: step, label: title, format: format)
            #if os(tvOS)
            Color.clear.frame(width: largeAWidth, height: 1)
            #endif
        }
    }

    private func pickerRow<Value: Hashable, Options: View>(_ title: String, selection: Binding<Value>,
                                                          @ViewBuilder options: () -> Options) -> some View {
        HStack(spacing: 12) {
            settingLabel(title)
            Picker(title, selection: selection, content: options).pickerStyle(.segmented).labelsHidden()
            #if os(tvOS)
            Color.clear.frame(width: largeAWidth, height: 1)
            #endif
        }
    }

    /// A row of colour chips (#3204, #3231): an "Aa" in the colour it would set, on the page colour it would
    /// leave, so the pair can be read before it is tapped.
    private func colorRow(_ title: String, _ chips: [(title: String, foreground: Color, background: Color, selected: Bool, pick: () -> Void)]) -> some View {
        let swatches = HStack(spacing: 10) {
            ForEach(chips.indices, id: \.self) { index in
                let chip = chips[index]
                Button(action: chip.pick) {
                    Text("Aa").font(.system(size: 12, weight: .semibold, design: .serif))
                        .foregroundStyle(chip.foreground)
                        .frame(width: 34, height: 34)
                        .background(chip.background, in: Circle())
                        .overlay {
                            Circle().strokeBorder(controlColors.text.opacity(chip.selected ? 0.9 : 0.2), lineWidth: chip.selected ? 2 : 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(chip.title)
                .accessibilityAddTraits(chip.selected ? .isSelected : [])
            }
        }
        // The label and the six chips are wider than the panel on an iPhone: the row pushed the whole reader past the
        // screen's sides, the top bar's buttons with it (#4759). There the chips go under their label.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                settingLabel(title)
                swatches
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                settingLabel(title)
                swatches
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    #if !os(tvOS)
    /// A picture behind the page (#1265): picked from Photos on iPhone and iPad, from a file on the Mac.
    private var backgroundSettings: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                settingLabel(L10n.text("Background Image"))
                Spacer(minLength: 0)
                let choose = store.backgroundImage == nil ? L10n.text("Choose Image…") : L10n.text("Change Image…")
                #if os(iOS)
                PhotosPicker(selection: $pickedPhoto, matching: .images) { Text(choose).lineLimit(1) }
                    .fixedSize()
                #else
                Button { picksBackground = true } label: { Text(choose).lineLimit(1) }
                    .fixedSize()
                #endif
                if store.backgroundImage != nil {
                    Button(role: .destructive) { store.removeBackground() } label: { Image(systemName: "trash") }
                        .accessibilityLabel(L10n.text("Remove"))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if store.backgroundImage != nil {
                adjusterRow(L10n.text("Image Opacity"), value: $store.backgroundOpacity, range: NovelStore.backgroundOpacityRange, step: 0.05) {
                    "\(Int(($0 * 100).rounded()))%"
                }
            }
            if backgroundFailed {
                Text(L10n.text("This picture can't be used.")).font(.caption).opacity(0.75)
            }
        }
        #if os(iOS)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                var used = false
                if let data { used = await store.setBackground(data) }
                backgroundFailed = !used
                pickedPhoto = nil
            }
        }
        #else
        .fileImporter(isPresented: $picksBackground, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: url)
                if scoped { url.stopAccessingSecurityScopedResource() }
                var used = false
                if let data { used = await store.setBackground(data) }
                backgroundFailed = !used
            }
        }
        #endif
    }
    #endif

    private var themeSettings: some View {
        VStack(spacing: 14) {
            Picker(L10n.text("Appearance"), selection: $store.appearance) {
                ForEach(NovelAppearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // In Automatic the one grid is the day's light half, and a second picks the dark one (#3230);
            // with a fixed appearance there is only the half the page ever shows.
            themeGrid(dark: store.appearance == .automatic ? false : dark, selection: store.theme) { store.theme = $0 }
            if store.appearance == .automatic {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("Dark Theme")).font(.caption).opacity(0.75)
                        .accessibilityAddTraits(.isHeader)
                    themeGrid(dark: true, selection: store.darkTheme ?? store.theme) { store.darkTheme = $0 }
                }
            }
            // Either half of the theme's pair can be set apart from it (#3204, #3231): the chips show the
            // colour against the page as it now reads.
            if store.appearance == .automatic {
                let lightPair = store.theme.colors(dark: false)
                let lightPage = store.pageColor.color ?? lightPair.background
                let lightText = store.textColor.color ?? lightPair.text
                colorRow(L10n.text("Light Text Color"), NovelTextColor.allCases.map { choice in
                    (choice.title, choice.color ?? lightPair.text, lightPage, store.textColor == choice, { store.textColor = choice })
                })
                colorRow(L10n.text("Light Page Color"), NovelPageColor.allCases.map { choice in
                    (choice.title, lightText, choice.color ?? lightPair.background, store.pageColor == choice, { store.pageColor = choice })
                })
                let darkPair = (store.darkTheme ?? store.theme).colors(dark: true)
                let darkPage = store.darkPageColor.color ?? darkPair.background
                let darkText = store.darkTextColor.color ?? darkPair.text
                colorRow(L10n.text("Dark Text Color"), NovelTextColor.allCases.map { choice in
                    (choice.title, choice.color ?? darkPair.text, darkPage, store.darkTextColor == choice, { store.darkTextColor = choice })
                })
                colorRow(L10n.text("Dark Page Color"), NovelPageColor.allCases.map { choice in
                    (choice.title, darkText, choice.color ?? darkPair.background, store.darkPageColor == choice, { store.darkPageColor = choice })
                })
            } else {
                let pair = activeTheme.colors(dark: dark)
                colorRow(L10n.text("Text Color"), NovelTextColor.allCases.map { choice in
                    (choice.title, choice.color ?? pair.text, colors.background, store.textColor == choice, { store.textColor = choice })
                })
                colorRow(L10n.text("Page Color"), NovelPageColor.allCases.map { choice in
                    (choice.title, colors.text, choice.color ?? pair.background, store.pageColor == choice, { store.pageColor = choice })
                })
            }
            #if os(iOS)
            // Off by default: the status bar shows with the controls only, as before.
            HStack(spacing: 12) {
                Text(L10n.text("Always Show Status Bar")).font(.caption).opacity(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(L10n.text("Always Show Status Bar"), isOn: $store.alwaysShowStatusBar)
                    .labelsHidden().settingsSwitch()
                    .fixedSize()
                    .padding(.trailing, 8)
            }
            #endif
            // On unless turned off (#7956, #8153, #11779): the top of each page, or over the scrolling column.
            HStack(spacing: 12) {
                Text(L10n.text("Show Time and Battery")).font(.caption).opacity(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(L10n.text("Show Time and Battery"), isOn: $store.showTimeAndBattery)
                    .labelsHidden().settingsSwitch()
                    .fixedSize()
                    .padding(.trailing, 8)
            }
            #if !os(tvOS)
            backgroundSettings
            #endif
        }
    }

    /// The page themes as swatches, each drawn in the half of the day it would serve.
    private func themeGrid(dark: Bool, selection: NovelTheme, set: @escaping (NovelTheme) -> Void) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: themeColumns), spacing: 10) {
            ForEach(NovelTheme.allCases) { theme in
                let swatch = theme.colors(dark: dark)
                let selected = selection == theme
                Button { set(theme) } label: {
                    VStack(spacing: 1) {
                        Text("Aa").font(.system(size: 18, weight: .semibold, design: .serif))
                        Text(theme.title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(swatch.text)
                    .frame(maxWidth: .infinity).frame(height: 58)
                    .background(swatch.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? controlColors.text : controlColors.text.opacity(0.15), lineWidth: selected ? 2 : 1)
                    }
                }
                #if os(tvOS)
                .buttonStyle(.card)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel(theme.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    #if os(tvOS)
    private let themeColumns = 6
    private let labelWidth: CGFloat = 240
    /// The small A sits in the labels' column on Apple TV, so the three adjusters line up.
    private let aWidth: CGFloat? = 240
    private let largeAWidth: CGFloat? = 60
    private let smallA: CGFloat = 22
    private let marginStep = 4.0
    #else
    private let marginStep = 2.0
    private let themeColumns = 4
    private let labelWidth: CGFloat = 112
    private let aWidth: CGFloat? = nil
    private let largeAWidth: CGFloat? = nil
    private let smallA: CGFloat = 13
    #endif
}

#if os(iOS)
/// A native scroll surface with measured row heights. UIKit can recycle a paragraph without revising the height
/// of the text above it as it re-enters the viewport.
private struct NovelNativeColumn: UIViewRepresentable {
    struct FooterState: Equatable {
        var loading: Bool
        var failure: String?
        var hasNext: Bool
    }

    let model: NovelReaderModel
    let lines: [NovelLine]
    let request: NovelScrollRequest?
    let style: NovelTypeStyle
    let width: CGFloat
    let viewportWidth: CGFloat
    let topMargin: CGFloat
    let footerState: FooterState
    let footer: AnyView
    let tap: (CGPoint) -> Void
    /// The sentence being read aloud, marked where it falls, and the press that starts reading at a character
    /// (an offset in the line's text, without its indent).
    var highlight: NovelUtterance?
    var highlightColor: UIColor = .clear
    var longPress: (NovelLine, Int) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITableView {
        let table = Table(frame: .zero, style: .plain)
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.showsVerticalScrollIndicator = false
        table.contentInsetAdjustmentBehavior = .never
        table.contentInset = UIEdgeInsets(top: topMargin, left: 0, bottom: 40, right: 0)
        table.contentOffset.y = -topMargin
        table.estimatedRowHeight = 0
        table.allowsSelection = false
        table.register(Coordinator.Cell.self, forCellReuseIdentifier: "paragraph")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.afterLayout = { [weak coordinator = context.coordinator] in coordinator?.layoutReady($0) }
        let gesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        gesture.cancelsTouchesInView = false
        gesture.delegate = context.coordinator
        table.addGestureRecognizer(gesture)
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.45
        table.addGestureRecognizer(press)
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) { context.coordinator.apply(self, to: table) }
    static func dismantleUIView(_ table: UITableView, coordinator: Coordinator) { coordinator.endInteraction() }

    private final class Table: UITableView {
        var afterLayout: ((UITableView) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            afterLayout?(self)
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
        final class Cell: UITableViewCell {
            let paragraph = UILabel()
            var textWidth: CGFloat = 0
            var textTop: CGFloat = 0
            var textBottom: CGFloat = 0

            override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
                super.init(style: style, reuseIdentifier: reuseIdentifier)
                backgroundColor = .clear
                selectionStyle = .none
                paragraph.numberOfLines = 0
                contentView.addSubview(paragraph)
            }
            required init?(coder: NSCoder) { nil }

            override func layoutSubviews() {
                super.layoutSubviews()
                paragraph.frame = CGRect(x: max(0, (contentView.bounds.width - textWidth) / 2), y: textTop,
                                         width: textWidth, height: max(0, contentView.bounds.height - textTop - textBottom))
            }
        }

        private var column: NovelNativeColumn
        private var rows: [NovelLine] = []
        private var rowIDs: [String: Int] = [:]
        private var heights: [CGFloat] = []
        private let measuring = UILabel()
        private let footerHost = UIHostingController(rootView: AnyView(EmptyView()))
        private var lastRequest: UUID?
        private var footerState: FooterState?
        private var isUpdating = false
        private var queuedNext = false
        private var scrollAnimation: UIViewPropertyAnimator?
        private var pending: (row: Int, offset: CGFloat, duration: Double?, linear: Bool)?
        private var bodyFont: UIFont
        private var headingFont: UIFont

        init(_ column: NovelNativeColumn) {
            self.column = column
            bodyFont = column.style.bodyFont()
            headingFont = column.style.headingFont()
            super.init()
            measuring.numberOfLines = 0
        }

        func apply(_ next: NovelNativeColumn, to table: UITableView) {
            let styleChanged = next.style != column.style || next.width != column.width
            let viewportChanged = next.viewportWidth != column.viewportWidth
            let rowsChanged = rows != next.lines
            let readerChanged = column.model !== next.model
            let oldTop = table.contentOffset.y
            let topPath = table.indexPathForRow(at: CGPoint(x: table.bounds.midX, y: max(0, oldTop)))
            let oldRow = topPath.flatMap { rows.indices.contains($0.row) ? rows[$0.row].id : nil }
            let oldOffset = topPath.map { oldTop - table.rectForRow(at: $0).minY } ?? 0
            let oldCount = rows.count
            let highlightChanged = next.highlight != column.highlight || next.highlightColor != column.highlightColor
            column = next
            isUpdating = true
            defer { isUpdating = false }
            if highlightChanged, !(styleChanged || rowsChanged || readerChanged) {
                // Only the marked words change: the cells on screen are set again, nothing is measured.
                for path in table.indexPathsForVisibleRows ?? [] where rows.indices.contains(path.row) {
                    (table.cellForRow(at: path) as? Cell)?.paragraph.attributedText = text(for: rows[path.row])
                }
            }

            if styleChanged || rowsChanged || readerChanged {
                let appended = !styleChanged && !readerChanged && oldCount > 0 && next.lines.count > oldCount
                    && next.lines.prefix(oldCount).elementsEqual(rows)
                rows = next.lines
                if !appended {
                    bodyFont = next.style.bodyFont()
                    headingFont = next.style.headingFont()
                    heights.removeAll(keepingCapacity: true)
                    rowIDs.removeAll(keepingCapacity: true)
                }
                for index in heights.count..<rows.count {
                    let line = rows[index]
                    rowIDs[line.id] = index
                    let height = height(of: line)
                    heights.append(height)
                    next.model.heights[line.id] = height
                }
                UIView.performWithoutAnimation {
                    if appended {
                        table.insertRows(at: (oldCount..<rows.count).map { IndexPath(row: $0, section: 0) }, with: .none)
                        if abs(table.contentOffset.y - oldTop) > 0.5 {
                            table.setContentOffset(CGPoint(x: 0, y: oldTop), animated: false)
                        }
                    } else {
                        table.reloadData()
                    }
                }
            }
            if footerState != next.footerState || styleChanged || viewportChanged {
                footerState = next.footerState
                footerHost.rootView = next.footer
                footerHost.view.backgroundColor = .clear
                let width = max(1, next.viewportWidth)
                let height = footerHost.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
                footerHost.view.frame = CGRect(x: 0, y: 0, width: width, height: ceil(height))
                table.tableFooterView = footerHost.view
            }
            if let request = next.request, request.id != lastRequest, let index = rowIDs[request.line] {
                lastRequest = request.id
                pending = (index, 0, request.duration, request.linear)
            } else if (styleChanged || rowsChanged && rows.count <= oldCount), let oldRow, let index = rowIDs[oldRow] {
                pending = (index, oldOffset, nil, false)
            }
            applyPending(to: table)
        }

        private func height(of line: NovelLine) -> CGFloat {
            measuring.attributedText = text(for: line)
            let padding = padding(for: line)
            let textHeight = measuring.sizeThatFits(CGSize(width: column.width, height: .greatestFiniteMagnitude)).height
            return max(1, ceil(textHeight + padding.top + padding.bottom))
        }

        func layoutReady(_ table: UITableView) {
            guard !isUpdating else { return }
            applyPending(to: table)
            checkNext(table)
        }

        private func applyPending(to table: UITableView) {
            guard let pending, !table.bounds.isEmpty else { return }
            self.pending = nil
            scroll(table, to: pending.row, offset: pending.offset, duration: pending.duration, linear: pending.linear)
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { heights[indexPath.row] }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "paragraph", for: indexPath) as! Cell
            let line = rows[indexPath.row]
            let padding = padding(for: line)
            cell.paragraph.attributedText = text(for: line)
            cell.paragraph.accessibilityTraits = line.heading ? [.staticText, .header] : .staticText
            cell.textWidth = column.width
            cell.textTop = padding.top
            cell.textBottom = padding.bottom
            cell.setNeedsLayout()
            restorePicture(of: line, at: indexPath, in: tableView)
            return cell
        }

        /// A picture let go since its chapter arrived, e.g. in the background, is decoded again and drawn in the room
        /// its row kept (#7439).
        private func restorePicture(of line: NovelLine, at path: IndexPath, in table: UITableView) {
            let book = column.model.book
            guard let image = line.image, NovelIllustrations.cached(book, file: image.file) == nil else { return }
            let file = image.file
            guard NovelIllustrations.size(book, file: file) != nil else {
                // Not here when the chapter was laid out: the row grows to the picture once it has come (#3584).
                guard image.url != nil else { return }
                Task { [weak self, weak table] in
                    guard await NovelIllustrations.fetch(book, image) != nil, let self, let table,
                          rows.indices.contains(path.row), rows[path.row] == line else { return }
                    let height = height(of: line)
                    heights[path.row] = height
                    column.model.heights[line.id] = height
                    UIView.performWithoutAnimation { table.reloadRows(at: [path], with: .none) }
                }
                return
            }
            Task { [weak self, weak table] in
                guard let picture = await NovelIllustrations.pictures(book, files: [file])[file], let self, let table,
                      rows.indices.contains(path.row), rows[path.row] == line else { return }
                (table.cellForRow(at: path) as? Cell)?.paragraph.attributedText = text(for: line, picture: picture)
            }
        }

        private func padding(for line: NovelLine) -> (top: CGFloat, bottom: CGFloat) {
            let size = column.style.fontSize
            if line.heading {
                // The first chapter's heading sits at the column's top, under the controls bar (4 + 40 + 22 pt
                // with its fade) past the column's 12 pt top margin: at 1.2× the font size its first line ran
                // under the buttons and the fade (#6625). 54 pt of padding puts it clear of the bar.
                let top = line.chapter == rows.first?.chapter ? max(size * 1.2, 54) : size * 3
                return (top, size * 1.8)
            }
            return (line.continued ? max(0, size * (column.style.lineHeight - 1.3))
                                  : size * (column.style.paragraphSpacing + 0.15), 0)
        }

        private func text(for line: NovelLine, picture: CGImage? = nil) -> NSAttributedString {
            if let image = line.image {
                let result = NSMutableAttributedString()
                // Decoded off the main thread as the chapter arrived (`NovelIllustrations.prepare`).
                let book = column.model.book
                if let attachment = NovelTypeStyle.imageAttachment(picture ?? NovelIllustrations.cached(book, file: image.file),
                                                                  size: NovelIllustrations.size(book, file: image.file),
                                                                  fit: CGSize(width: max(1, column.width - 8), height: .greatestFiniteMagnitude)) {
                    result.append(NSAttributedString(attachment: attachment))
                } else if !image.alt.isEmpty {
                    result.append(NSAttributedString(string: image.alt, attributes: [.font: bodyFont]))
                }
                return result
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = line.heading ? column.style.fontSize * 0.3
                : max(0, column.style.fontSize * (column.style.lineHeight - 1.3))
            // Justified like the paged layout (`NovelTypeStyle.text`): left-aligned, the right edge
            // was ragged, so the right margin looked wider than the left (#8161, #8163).
            if !line.heading {
                paragraph.alignment = .justified
                paragraph.hyphenationFactor = 0.8
            }
            let indent = line.heading || line.continued ? 0 : 2
            let result = NSMutableAttributedString(
                string: (indent > 0 ? "\u{3000}\u{3000}" : "") + line.text,
                attributes: [.font: line.heading ? headingFont : bodyFont, .paragraphStyle: paragraph,
                             .foregroundColor: UIColor(column.style.text)]
            )
            if NovelDialogueHighlight.enabled && !line.heading {
                NovelTypeStyle.highlightDialogue(in: result, from: 0,
                                                 style: .current)
            }
            if let part = column.model.highlight(in: line, utterance: column.highlight) {
                result.addAttribute(.backgroundColor, value: column.highlightColor, range: NSRange(location: part.location + indent, length: part.length))
            }
            return result
        }

        /// A press held on a line: Read Aloud from the character under the finger.
        @objc func pressed(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let table = gesture.view as? UITableView else { return }
            let point = gesture.location(in: table)
            guard let path = table.indexPathForRow(at: point), rows.indices.contains(path.row) else { return }
            let line = rows[path.row]
            let rect = table.rectForRow(at: path)
            let padding = padding(for: line)
            let local = CGPoint(x: point.x - max(0, (rect.width - column.width) / 2), y: point.y - rect.minY - padding.top)
            // The label's text laid out again by TextKit at the label's width, to find the character.
            let storage = NSTextStorage(attributedString: text(for: line))
            let manager = NSLayoutManager()
            storage.addLayoutManager(manager)
            let container = NSTextContainer(size: CGSize(width: column.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            var fraction: CGFloat = 0
            let glyph = manager.glyphIndex(for: local, in: container, fractionOfDistanceThroughGlyph: &fraction)
            let indent = line.heading || line.continued ? 0 : 2
            column.longPress(line, line.heading ? 0 : max(0, manager.characterIndexForGlyph(at: glyph) - indent))
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isUpdating, let table = scrollView as? UITableView else { return }
            let top = CGPoint(x: table.bounds.midX, y: max(0, table.contentOffset.y))
            if let index = table.indexPathForRow(at: top), rows.indices.contains(index.row) {
                column.model.followedScroll(to: rows[index.row].id)
            }
            checkNext(table)
        }

        private func checkNext(_ table: UITableView) {
            guard !queuedNext, column.footerState.hasNext, !column.footerState.loading, column.footerState.failure == nil,
                  !rows.isEmpty, table.bounds.height > 0,
                  table.contentOffset.y + table.bounds.height >= table.contentSize.height - 160 else { return }
            queuedNext = true
            let model = column.model
            Task { @MainActor [weak self] in
                defer { self?.queuedNext = false }
                await model.loadNext()
            }
        }

        private func scroll(_ table: UITableView, to row: Int, offset: CGFloat, duration: Double?, linear: Bool) {
            if scrollAnimation?.isRunning == true { scrollAnimation?.stopAnimation(true) }
            table.layoutIfNeeded()
            let rowTop = table.rectForRow(at: IndexPath(row: row, section: 0)).minY
            let minY = -table.adjustedContentInset.top
            let maxY = max(minY, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
            let rowOffset = min(offset, max(0, heights[row] - 1))
            let y = row == 0 && offset == 0 ? minY : rowTop + rowOffset
            let target = CGPoint(x: 0, y: min(maxY, max(minY, y)))
            if let duration, duration > 0 {
                let animation = UIViewPropertyAnimator(duration: duration, curve: linear ? .linear : .easeInOut) {
                    table.contentOffset = target
                }
                scrollAnimation = animation
                animation.startAnimation()
            } else {
                table.setContentOffset(target, animated: false)
            }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            column.model.isManuallyScrolling = true
            let y = scrollView.layer.presentation()?.bounds.minY
            if scrollAnimation?.isRunning == true {
                scrollAnimation?.stopAnimation(true)
                if let y { scrollView.contentOffset.y = y }
            }
            scrollAnimation = nil
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { endInteraction() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { endInteraction() }

        func endInteraction() { column.model.isManuallyScrolling = false }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let table = gestureRecognizer.view as? UITableView else { return false }
            return table.tableFooterView?.frame.contains(touch.location(in: table)) != true
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let table = gesture.view as? UITableView else { return }
            let point = gesture.location(in: table)
            column.tap(CGPoint(x: point.x - table.bounds.minX, y: point.y - table.bounds.minY))
        }
    }
}
#endif

private struct NovelReaderSpeedControl: View {
    @State private var store = NovelStore.shared
    @State private var showsSpeed = false

    var body: some View {
        #if os(tvOS)
        HStack(spacing: 20) {
            Image(systemName: "speedometer").font(.system(size: 28))
            Text(L10n.text("Reading Speed")).font(.system(size: 29, weight: .medium))
            Spacer(minLength: 24)
            Button { store.autoAdvancePagesPerMinute = max(NovelStore.autoAdvanceRange.lowerBound, store.autoAdvancePagesPerMinute - 1) } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(NovelRoundButtonStyle())
            .accessibilityLabel(L10n.text("Decrease Reading Speed"))
            Text(L10n.text("%lld pages per minute", Int64(store.autoAdvancePagesPerMinute)))
                .font(.system(size: 29, weight: .semibold).monospacedDigit())
                .fixedSize()
            Button { store.autoAdvancePagesPerMinute = min(NovelStore.autoAdvanceRange.upperBound, store.autoAdvancePagesPerMinute + 1) } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(NovelRoundButtonStyle())
            .accessibilityLabel(L10n.text("Increase Reading Speed"))
        }
        .padding(.horizontal, 24)
        #else
        // An icon over its name, as the bar's other controls: alone it was the one button there with no label.
        Button { showsSpeed = true } label: {
            VStack(spacing: 4) {
                Image(systemName: "speedometer").font(.system(size: 18, weight: .regular)).frame(height: 22)
                Text(L10n.text("Reading Speed")).font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Above the button: it sits in the bar at the foot of the screen, and a popover hung below it had no room there and
        // was squeezed to a sliver (#4798, #5085). The comic reader's is in its top bar, so its popover hangs below.
        .popover(isPresented: $showsSpeed, arrowEdge: .bottom) {
            ReadingSpeedPanel(pagesPerMinute: $store.autoAdvancePagesPerMinute, range: NovelStore.autoAdvanceRange)
        }
        .accessibilityLabel(L10n.text("Reading Speed"))
        .accessibilityValue(L10n.text("%lld pages per minute", Int64(store.autoAdvancePagesPerMinute)))
        #endif
    }
}

/// A slider; on Apple TV, which has none, a minus and a plus button around the value.
private struct NovelAdjuster: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let format: (Double) -> String
    var body: some View {
        #if os(tvOS)
        HStack(spacing: 20) {
            Button { value = max(range.lowerBound, value - step) } label: { Image(systemName: "minus") }
            Text(format(value)).font(.body.monospacedDigit()).frame(minWidth: 80)
            Button { value = min(range.upperBound, value + step) } label: { Image(systemName: "plus") }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(label)
        #else
        // No `step:` — it draws a tick for every value; the value is rounded to the step instead.
        Slider(value: Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, ($0 / step).rounded() * step)) }), in: range) { Text(label) }
            .labelsHidden()
            .tint(Color.primary.opacity(0.7))
        #endif
    }
}

/// A round glass button for the reader's controls, in the page's text colour.
struct NovelRoundButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, size: size) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        var body: some View {
            #if os(tvOS)
            // Apple TV: bigger, and white with a dark symbol under focus, as the system's round buttons.
            configuration.label
                // 72 unless a larger one is asked for (Listen's play button).
                .font(.system(size: max(72, size) * 0.39, weight: .semibold))
                .foregroundStyle(focused ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                .frame(width: max(72, size), height: max(72, size))
                .glassSurface(focused ? .regular.tint(.white).interactive() : .regular, in: Circle())
                .scaleEffect(configuration.isPressed ? 1.05 : focused ? 1.15 : 1)
                .opacity(enabled ? 1 : 0.35)
                .animation(.easeOut(duration: 0.15), value: focused)
            #else
            configuration.label
                .font(.system(size: size * 0.38, weight: .semibold))
                .frame(width: size, height: size)
                .glassSurface(.regular.interactive(), in: Circle())
                .contentShape(Circle())
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            #endif
        }
    }
}

#if !os(tvOS)
/// Writing on a bookmark (#7935): the place is already marked, this adds the reader's own words.
private struct BookmarkNoteEditor: View {
    let bookmark: NovelBookmark
    let colors: (background: Color, text: Color)
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(bookmark: NovelBookmark, colors: (background: Color, text: Color), save: @escaping (String) -> Void) {
        self.bookmark = bookmark; self.colors = colors; self.save = save
        _text = State(initialValue: bookmark.note ?? "")
    }

    var body: some View {
        #if os(macOS)
        // A plain fixed-size sheet, as the contents it opens from (`NovelReaderContents`).
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.text("Note")).font(.headline)
                Spacer(minLength: 0)
                Button(L10n.text("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Save")) { save(text); dismiss() }
                    .keyboardShortcut("s")
            }
            .padding(.horizontal, 16).padding(.top, 16)
            editor
        }
        .foregroundStyle(colors.text)
        .frame(width: 440, height: 340)
        .background(colors.background)
        #else
        NavigationStack {
            editor
                .foregroundStyle(colors.text)
                .background(colors.background.ignoresSafeArea())
                .navigationTitle(L10n.text("Note"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Save")) { save(text); dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        #endif
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(bookmark.chapterTitle).font(.headline).lineLimit(1)
            if !bookmark.excerpt.isEmpty {
                Text(bookmark.excerpt).font(.callout).opacity(0.7).lineLimit(3)
            }
            TextEditor(text: $text).steady()
                .frame(minHeight: 140)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(colors.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("novel.reader.bookmark.note")
            Spacer(minLength: 0)
        }
        .padding(16)
    }
}
#endif

/// The table of contents inside the reader, the current chapter in view, and the book's bookmarks beside it.
private struct NovelReaderContents: View {
    let model: NovelReaderModel
    let colors: (background: Color, text: Color)
    let dark: Bool
    @Binding var showsBookmarks: Bool
    let close: () -> Void
    /// A chapter, and how far into it.
    let open: (Int, Double) -> Void
    @State private var store = NovelStore.shared
    @State private var editingNote: NovelBookmark?

    private var bookmarks: [NovelBookmark] { store.bookmarks(model.book, in: model.chapters) }

    var body: some View {
        #if os(macOS)
        // A plain fixed-size sheet on the Mac, without NavigationStack, toolbar, .searchable or .presentationBackground:
        // on macOS 15 those together inside a sheet looped NSHostingView's constraint updates until AppKit raised an
        // exception in -[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints] (#2138, #2331).
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(showsBookmarks ? L10n.text("Bookmarks") : L10n.text("Contents"))
                    .font(.headline)
                Spacer(minLength: 0)
                Button(L10n.text("Done"), action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Layout.gutter).padding(.top, 16).padding(.bottom, 6)
            contentsBody(horizontalPadding: Layout.gutter)
        }
        .foregroundStyle(colors.text)
        .frame(width: 500, height: 620)
        .background(colors.background)
        .environment(\.colorScheme, dark ? .dark : .light)
        #else
        NavigationStack {
            contentsBody(horizontalPadding: 16)
                .background(colors.background.ignoresSafeArea())
                #if !os(tvOS)
                // Apple TV draws a stack's title dimmed while focus is below it, grey on the page; the switch under it
                // already names the list.
                .navigationTitle(showsBookmarks ? L10n.text("Bookmarks") : L10n.text("Contents"))
                #endif
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if !os(tvOS)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done"), action: close) } }
                #endif
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        #if !os(tvOS)
        .presentationBackground(colors.background)
        #endif
        #endif
    }

    private func contentsBody(horizontalPadding: CGFloat) -> some View {
        VStack(spacing: 0) {
            #if os(tvOS)
            Picker(L10n.text("Show"), selection: $showsBookmarks) {
                Text(L10n.text("Contents")).tag(false)
                Text(L10n.text("Bookmarks")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, horizontalPadding).padding(.vertical, 8)
            .accessibilityIdentifier("novel.reader.contentsKind")
            #else
            // In the reading theme's own colours: the system's segmented control stayed grey on a sepia or green page.
            HStack(spacing: 0) {
                contentsKind(L10n.text("Contents"), bookmarks: false)
                contentsKind(L10n.text("Bookmarks"), bookmarks: true)
            }
            .padding(2)
            .background(colors.text.opacity(0.08), in: Capsule())
            .padding(.horizontal, horizontalPadding).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("novel.reader.contentsKind")
            #endif
            if showsBookmarks {
                bookmarkList
            } else {
                let book = model.book, displayChapters = model.displayChapters
                NovelChapterList(book: book, chapters: displayChapters, current: model.currentChapter,
                                 colors: NovelListColors(background: colors.background, text: colors.text, accent: Brand.accent)) { open($0, 0) }
                    download: { indexes, progress in
                        _ = await NovelBooks.shared.downloadChapters(book, chapters: displayChapters, indexes, progress: progress)
                    }
            }
        }
        #if !os(tvOS)
        .sheet(item: $editingNote) { bookmark in
            BookmarkNoteEditor(bookmark: bookmark, colors: colors) { note in
                store.setBookmarkNote(note, on: bookmark.id, in: model.book)
            }
        }
        #endif
    }
}

extension NovelReaderContents {
    #if !os(tvOS)
    fileprivate func contentsKind(_ title: String, bookmarks: Bool) -> some View {
        let selected = showsBookmarks == bookmarks
        return Button { withAnimation(.snappy(duration: 0.2)) { showsBookmarks = bookmarks } } label: {
            Text(title).font(.footnote.weight(selected ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(colors.text.opacity(selected ? 1 : 0.7))
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(colors.text.opacity(selected ? 0.18 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    #endif

    @ViewBuilder fileprivate var bookmarkList: some View {
        if bookmarks.isEmpty {
            ContentUnavailableView(L10n.text("No Bookmarks"), systemImage: "bookmark",
                                   description: Text(L10n.text("Use the bookmark button at the top of the page to mark your place.")))
                .foregroundStyle(colors.text)
                .frame(maxHeight: .infinity)
        } else {
            #if os(tvOS)
            // Settings-style rows: the list's focus turned the page-coloured text pale on white (owner's QA, 12-22).
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(bookmarks) { bookmark in
                        Button { open(bookmark.chapterIndex, bookmark.position) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 18) {
                                    Text(bookmark.chapterTitle).font(.system(size: 29, weight: .medium)).lineLimit(1)
                                    Spacer(minLength: 24)
                                    Text(bookmark.created, format: .dateTime.month().day()).font(.system(size: 23)).foregroundStyle(.secondary)
                                }
                                if !bookmark.excerpt.isEmpty {
                                    Text(bookmark.excerpt).font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(2)
                                }
                                if let note = bookmark.note, !note.isEmpty {
                                    Text(note).font(.system(size: 23)).lineLimit(3)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .glassRow()
                        .accessibilityIdentifier("novel.reader.bookmark." + bookmark.id.uuidString)
                        .contextMenu {
                            Button(role: .destructive) { store.removeBookmark(bookmark.id, from: model.book) } label: {
                                Label(L10n.text("Remove Bookmark"), menuIcon: "trash")
                            }
                        }
                    }
                }
                .glassRowInsets()
                .padding(.horizontal, 40)
            }
            .scrollClipDisabled()
            #else
            List {
                ForEach(bookmarks) { bookmark in
                    Button { open(bookmark.chapterIndex, bookmark.position) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(bookmark.chapterTitle).font(.body.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(bookmark.created, format: .dateTime.month().day()).font(.caption).opacity(0.6)
                            }
                            if !bookmark.excerpt.isEmpty { Text(bookmark.excerpt).font(.callout).opacity(0.7).lineLimit(2) }
                            if let note = bookmark.note, !note.isEmpty { Text(note).font(.callout).lineLimit(3) }
                        }
                        .foregroundStyle(colors.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("novel.reader.bookmark." + bookmark.id.uuidString)
                    .contextMenu {
                        Button { editingNote = bookmark } label: {
                            Label(L10n.text("Note"), menuIcon: "square.and.pencil")
                        }
                        Button(role: .destructive) { store.removeBookmark(bookmark.id, from: model.book) } label: {
                            Label(L10n.text("Remove Bookmark"), menuIcon: "trash")
                        }
                    }
                    #if !os(tvOS)
                    .listRowBackground(colors.background)
                    #endif
                }
                #if !os(tvOS)
                .onDelete { offsets in
                    let marked = bookmarks
                    for offset in offsets { store.removeBookmark(marked[offset].id, from: model.book) }
                }
                #endif
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            #endif
        }
    }
}

extension View {
    /// A sheet, or on Apple TV a full-screen cover: a tvOS sheet is a card in the middle of the screen, too small for a
    /// list read across a room.
    @ViewBuilder func tvFullScreen<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                                  @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #else
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }
}

/// Subtle time and (on iOS) battery indicator drawn inside the full-screen reader's running head (#7956, #8153).
private struct NovelReaderStatusStrip: View {
    #if !os(tvOS)
    /// Shared monitoring with the player's readout: a page turned away must not switch it off for the one on screen.
    @State private var battery = PlayerBattery()
    #endif

    var body: some View {
        HStack(spacing: 6) {
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened))
            }
            #if !os(tvOS)
            if let level = battery.level {
                HStack(spacing: 3) {
                    Image(systemName: symbol(level))
                    Text(level.formatted(.percent.precision(.fractionLength(0))))
                }
            }
            #endif
        }
        .lineLimit(1)
        #if !os(tvOS)
        .onAppear { battery.start() }
        .onDisappear { battery.stop() }
        #endif
    }

    #if !os(tvOS)
    private func symbol(_ level: Double) -> String {
        if battery.charging { return "battery.100percent.bolt" }
        switch level {
        case 0.88...: return "battery.100percent"
        case 0.63...: return "battery.75percent"
        case 0.38...: return "battery.50percent"
        case 0.13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
    #endif
}

#if os(iOS)
private struct NovelLookUpTerm: Identifiable { let id: String }

/// The system dictionary for one term, as other readers show it.
private struct NovelDictionaryView: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
#endif
