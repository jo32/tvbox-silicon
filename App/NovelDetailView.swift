import SwiftUI
import TVCore

/// What the reader opens: a book's table of contents and where to start.
struct NovelReading: Identifiable {
    let book: NovelBook
    let chapters: [NovelChapter]
    var chapter: Int
    /// How far into that chapter, 0–1.
    var position: Double
    var id: String { book.id }
}

/// A book's page: cover, author, intro, the latest chapter, Read / Continue, the table of contents and the source it is
/// read from, which can be switched to another that has the same book.
struct NovelDetailView: View {
    #if !os(tvOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The cover on its way to the shelf button, and how many have landed there (`ShelfFlight`).
    @State private var flight: Int?
    @State private var landings = 0
    #endif
    @State private var book: NovelBook
    @State private var alternatives: [NovelBook]
    @State private var store = NovelStore.shared
    @State private var details: NovelBook?
    @State private var chapters: [NovelChapter] = []
    @State private var failure: String?
    @State private var reading: NovelReading?
    #if os(tvOS)
    /// Read was pressed before the chapters loaded.
    @State private var waitsToRead = false
    #endif
    /// The hero's cover, which the reader grows out of.
    @State private var heroZoom = CoverZoom()
    #if os(macOS)
    @Environment(\.coverLanding) private var landing
    /// The book swings in from its spine, unless its cover comes flying from the list.
    private var swingsIn: Bool { landing?.waits != true }
    #else
    private let swingsIn = true
    @Environment(\.coverZoomSpace) private var covers
    #endif
    @State private var heroCover: CGImage?
    #if !os(tvOS)
    @State private var heroGlow: CGImage?
    @State private var heroTint: MangaTint?
    @Environment(\.colorScheme) private var scheme
    #endif
    @Environment(\.openRoute) private var openRoute
    @Environment(Store.self) private var appStore
    #if os(macOS)
    @State private var macPastHero = false
    #endif

    /// Opens the reader where the viewer stopped as soon as the chapters load, once: a Continue Reading widget's tap.
    private let continuesReading: Bool
    @State private var continued = false

    init(book: NovelBook, alternatives: [NovelBook] = [], continuesReading: Bool = false) {
        self.continuesReading = continuesReading
        // A shelf book opens from the source it was last read from.
        let saved = NovelStore.shared.shelfBook(book)?.book
        _book = State(initialValue: saved ?? book)
        _alternatives = State(initialValue: alternatives)
    }

    /// The book as its source gives it: what is read, listened to and saved. The picked cover is only drawn over it,
    /// or saving a reading place would write that cover over the source's own.
    private var original: NovelBook { details ?? book }
    private var current: NovelBook {
        var shown = original
        // A cover picked from another source's copy stands over this source's own (#2046).
        if let cover = entry?.coverOverride, !cover.isEmpty { shown.cover = cover }
        return shown
    }
    /// The shelf's copy, found by the filled-in details too: a list entry without the author doesn't match the shelf's.
    private var entry: NovelLibrary.ShelfBook? { store.shelfBook(original) ?? store.shelfBook(book) }
    private func toggleShelf() { store.toggleShelf(entry?.book ?? original, chapters: chapters) }
    private var readable: [NovelChapter] { chapters.filter { !$0.isVolume } }

    var body: some View {
        page
            .task(id: book.id) { await load() }
            .task(id: heroCoverKey) { await loadHeroCover() }
            // What the search found on other sources stays the book's Change Source list, here and in the reader (#6703).
            .onAppear { store.keepAlternatives(alternatives, for: book) }
            // Listening starts here and Now Playing minimizes back to this page (#9132).
            .musicPlayerInset()
            // The reader changed the source (#1450): the page follows, so Continue opens the copy the place belongs to.
            .onChange(of: entry?.book.id) { _, _ in
                guard let saved = entry?.book, saved.sourceKey != book.sourceKey else { return }
                if !alternatives.contains(where: { $0.id == book.id }) { alternatives.insert(book, at: 0) }
                book = saved; details = nil; chapters = []; heroCover = nil
            }
            #if os(macOS)
            .onChange(of: reading?.id) { _, _ in
                if let reading { openRoute?(Route(cover: heroZoom) { AnyView(NovelReaderView(reading: reading)) }); self.reading = nil }
            }
            #else
            .fullScreenCover(item: $reading) {
                NovelReaderView(reading: $0).interactiveDismissDisabled().grows(from: heroZoom).environment(\.coverZoomSpace, covers)
            }
            #endif
    }

    private func load(refresh: Bool = false) async {
        failure = nil
        if refresh { details = nil; chapters = [] }
        // The saved table of contents first: a shelf book stays readable while its source is
        // unreachable, instead of spinning with Continue disabled until the fetch gives up.
        if chapters.isEmpty, let saved = await NovelBooks.shared.savedChapters(book) { chapters = saved }
        if continuesReading, !continued, reading == nil, !chapters.isEmpty { continued = true; readOn() }
        do {
            // A details failure must not keep the chapters from loading: with a saved list the
            // page already has everything Continue needs.
            let filled: NovelBook
            do {
                filled = try await NovelBooks.shared.details(book)
                details = filled
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if chapters.isEmpty { throw error }
                filled = book
            }
            // A book already on the shelf used to read only its saved table of contents, so new chapters never
            // showed until it was removed and re-added (#2742): refresh on open too. Offline, chapters() still
            // falls back to the saved copy.
            chapters = try await NovelBooks.shared.chapters(filled, refresh: true)
            store.syncChapters(chapters, for: filled)
            if continuesReading, !continued, reading == nil { continued = true; readOn() }
            #if os(tvOS)
            if waitsToRead { waitsToRead = false; if reading == nil { readOn() } }
            #endif
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaNovelRead"), reading == nil { readOn() }
            #endif
        } catch is CancellationError {
        } catch {
            // With chapters on the page the book is readable; a failed refresh is not a dead end.
            if chapters.isEmpty { failure = error.novelMessage }
        }
    }

    /// Once more when the details are in, which is when a book is known to have no cover.
    private var heroCoverKey: String { current.cover + (details == nil ? "" : "|") }

    private func loadHeroCover() async {
        var found: CGImage?
        if let request = current.coverRequest { found = await PosterPalette.image(request.url, headers: request.headers) }
        // Without a cover, the drawn one: the page shows the book either way.
        if found == nil, details != nil || NovelLibrary.isLocal(book), !Task.isCancelled { found = DrawnCover.picture(title: current.name, author: current.author) }
        guard let image = found, image !== heroCover, !Task.isCancelled else { return }
        #if os(tvOS)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = image }
        #else
        let glow = MangaDetailBackdrop.glow(image)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = image; heroGlow = glow; heroTint = MangaTint(image) }
        #endif
    }

    /// Read from the start, or Continue where the viewer stopped.
    private func readOn() {
        let start = entry?.readingStart(in: chapters, fromShelf: false) ?? (chapter: readable.first?.index ?? 0, position: 0)
        read(at: start.chapter, position: start.position)
    }

    private func read(at index: Int, position: Double) {
        guard !chapters.isEmpty else { return }
        // An audiobook's chapters play in the music player (#1130); Continue picks up at the second it stopped.
        if current.isAudio {
            let seconds = position > 0 && entry?.chapterIndex == index ? entry?.seconds : nil
            appStore.listen(to: original, chapters: chapters, from: index, at: seconds)
            return
        }
        reading = NovelReading(book: original, chapters: chapters, chapter: min(index, chapters.count - 1), position: position)
    }

    private func switchTo(_ other: NovelBook) {
        guard other.id != book.id else { return }
        let old = book
        // The shelf's copy, found before the page moves on: the guard below used the unfilled book, so a shelf entry
        // whose author the old source filled in never matched and the switch never ran (#2308).
        let shelfEntry = entry
        if !alternatives.contains(where: { $0.id == old.id }) { alternatives.insert(old, at: 0) }
        book = other; details = nil; chapters = []; heroCover = nil
        Task {
            guard let shelfEntry else { return }
            // The shelf follows to the new source, its place kept by chapter title.
            if let filled = try? await NovelBooks.shared.details(other), let list = try? await NovelBooks.shared.chapters(filled, refresh: true) {
                store.switchSource(of: shelfEntry.book, to: filled, chapters: list)
            }
        }
    }

    // MARK: Shared parts

    private var kindWords: [String] { current.kind.split(whereSeparator: { ",， \n".contains($0) }).map(String.init) }
    /// The source's genres, each once. Many rules put the day and time of the last update among them.
    private var kinds: [String] {
        var known = Set<String>()
        return kindWords.filter { $0.contains(where: \.isLetter) }.map { ContentText.display($0) }.filter { known.insert($0).inserted }.prefix(8).map { $0 }
    }
    private var updated: String? { kindWords.first { $0.wholeMatch(of: /\d{4}[-\/.]\d{1,2}[-\/.]\d{1,2}/) != nil } }
    /// Some rules pick several elements for the count, one per line: the first is the count.
    private var words: String? {
        current.wordCount.split(whereSeparator: \.isNewline).first.map { ContentText.display($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    #if os(tvOS)
    private var facts: String {
        [current.author.isEmpty ? nil : ContentText.display(current.author), kinds.isEmpty ? nil : kinds.prefix(3).joined(separator: " "), words]
            .compactMap { $0 }.joined(separator: " · ")
    }
    #endif

    private var readTitle: String { entry?.started == true ? L10n.text("Continue") : current.isAudio ? L10n.text("Listen") : L10n.text("Read") }
    private var readSymbol: String { current.isAudio ? "headphones" : "book.fill" }
    private var progressText: String? { entry.flatMap { $0.started ? NovelProgressText.short($0) : nil } }

    /// The table of contents and the source, as rows under the intro.
    @ViewBuilder private var rows: some View {
        VStack(alignment: .leading, spacing: 12) { contentsRow; sourceRow }.tvFocusSection()
    }
    @ViewBuilder private var contentsRow: some View {
        if !current.lastChapter.isEmpty || !readable.isEmpty {
            RouteLink {
                NovelTOCView(book: original, chapters: chapters)
            } label: {
                // One line, as tall as the Source row: the latest chapter, the count at the right end. A "Contents"
                // title said nothing the icon doesn't.
                NovelRow(symbol: "list.bullet",
                         title: readable.last.map { L10n.text("Latest: %@", ContentText.display($0.title)) } ?? ContentText.display(current.lastChapter),
                         detail: readable.isEmpty ? "" : L10n.text("%lld chapters", readable.count))
            }
            .novelRowButton()
            .accessibilityHint(L10n.text("Contents"))
            .disabled(chapters.isEmpty)
            .accessibilityIdentifier("novel.contents")
        }
    }
    private var sourceRow: some View {
        RouteLink {
            NovelSourcePicker(book: original, alternatives: alternatives) { switchTo($0) }
        } label: {
            NovelRow(symbol: "arrow.left.arrow.right", title: L10n.text("Source"), detail: ContentText.display(store.name(of: book.sourceKey)),
                     note: alternatives.count > 1 ? L10n.text("%lld sources have this book", alternatives.count) : nil)
        }
        .novelRowButton()
        .accessibilityIdentifier("novel.source")
    }

    @ViewBuilder private var status: some View {
        if let failure {
            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure) {
                HStack(spacing: 12) {
                    Button(L10n.text("Try Again")) { Task { await load(refresh: true) } }.controlButton()
                    RouteLink { NovelSourcePicker(book: original, alternatives: alternatives) { switchTo($0) } } label: {
                        Text(L10n.text("Change Source"))
                    }
                    .controlButton()
                }
            }
        } else if chapters.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(30)
        }
    }

    // MARK: Pages

    #if !os(tvOS)
    /// As the comic page: the book itself, turning in space, then its title, Read and what can be done with it, in the
    /// cover's colours, light or dark.
    private var page: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, wide = BookPage.isWide(width)
            wholePage(wide: wide) { ScrollView {
                #if os(iOS)
                if failure != nil, PlayerLayoutLibrary.shared.redraws(.book) != nil { status.padding(.horizontal, DiscoverLayout.gutter) }
                LayoutDetail(page: .book, title: layoutTitle, items: layoutChapters, wide: wide, open: { openChapter(readable[$0].index) }, read: { if !chapters.isEmpty { readOn() } },
                             part: { layoutPart($0, size: $1, width: width) }) {
                                 if LayoutSections<EmptyView>.arranges(.book) {
                                     LayoutSections(page: .book, wide: wide, title: layoutTitle, part: { layoutSection($0, geometry.size) ?? layoutPart($0, size: $1, width: width) }) { EmptyView() }
                                         .padding(.bottom, 56).modifier(ShelfFlight(cover: heroCover, flight: flight, landed: land))
                                 } else { blocks(geometry.size) }
                             }
                #else
                blocks(geometry.size)
                #endif
            }
            .scrollIndicators(.hidden)
            #if os(macOS)
            .macHeroScroll(heroHeight: 420, past: $macPastHero)
            #else
            .refreshable { await load(refresh: true) }
            #endif
            }
        }
        .background { MangaTitleBackdrop(glow: heroGlow, tint: heroTint) }
        #if os(macOS)
        .navigationTitle(macPastHero ? ContentText.display(current.name) : "")
        .bandlessToolbar()
        #else
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { moreMenu } }
        .animation(.smooth(duration: 0.3), value: chapters.isEmpty)
    }

    private func openChapter(_ index: Int) { read(at: index, position: entry?.chapterIndex == index ? entry?.position ?? 0 : 0) }
    private var chapterGrid: some View {
        NovelChapterGrid(chapters: chapters, current: entry.flatMap { $0.started ? $0.chapterIndex : nil }) { openChapter($0) }
    }

    private func blocks(_ size: CGSize) -> some View {
        let width = size.width, wide = BookPage.isWide(width)
        return VStack(alignment: .leading, spacing: wide ? 36 : 26) {
            if wide { wideHero(size) } else { tallHero(width: width) }
            chapterBlock(width)
        }
        .padding(.bottom, 56)
        .modifier(ShelfFlight(cover: heroCover, flight: flight, landed: land))
    }

    private func wideHero(_ size: CGSize) -> some View {
        BookPageHero(page: size, facts: factTable) { volume(width: $0) } words: {
            heading(wide: true, standing: !BookPage.hasFacts(size, factTable))
            actionRow.frame(maxWidth: 460).padding(.top, 22)
            about(wide: true).frame(maxWidth: BookPage.prose, alignment: .leading).padding(.top, 22)
        }
    }
    @ViewBuilder private func chapterBlock(_ width: CGFloat) -> some View {
        if BookPage.isWide(width) {
            VStack(alignment: .leading, spacing: 18) {
                status
                if !chapters.isEmpty { chapterGrid }
            }
            .padding(.horizontal, BookPage.margin(width))
        } else {
            VStack(alignment: .leading, spacing: 18) { status; rows }
                .padding(.horizontal, DiscoverLayout.gutter)
                .frame(maxWidth: Layout.maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
    #if os(iOS)
    /// The sections of the page as it is, for a script whose base is standard.
    private func layoutSection(_ name: String, _ size: CGSize) -> AnyView? {
        let width = size.width, gutter = DiscoverLayout.gutter
        switch name {
        case "top": return BookPage.isWide(width) ? AnyView(wideHero(size)) : AnyView(tallHero(width: width))
        case "book": return AnyView(tallBook(width).padding(.horizontal, gutter))
        case "heading": return AnyView(heading(wide: false, standing: true).padding(.horizontal, gutter))
        case "actions": return AnyView(actionRow.padding(.top, 18).padding(.horizontal, gutter))
        case "about": return AnyView(about(wide: false).padding(.top, 20).padding(.horizontal, gutter))
        case "chapters": return AnyView(chapterBlock(width))
        default: return nil
        }
    }
    #endif

    /// The book is on the shelf from the tap on; the button says so when its cover gets there.
    private func shelve() {
        let adds = entry == nil
        if adds, !reduceMotion {
            #if os(iOS)
            // A layout project draws the page's parts itself, so there is no way from one to the other.
            if PlayerLayoutLibrary.shared.redraws(.book) != nil { toggleShelf(); return land() }
            #endif
            toggleShelf()
            flight = landings + 1
        } else {
            flight = nil
            withAnimation(ContinuousMotion.settle) { toggleShelf() }
        }
    }
    private func land() {
        flight = nil
        landings += 1
    }

    #if os(iOS)
    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    /// The page as a layout project's scene.
    private func wholePage<Page: View>(wide: Bool, @ViewBuilder _ page: @escaping () -> Page) -> some View {
        LayoutWhole(page: .book, book: heroZoom, away: reading != nil, title: layoutTitle, items: layoutChapters, wide: wide, more: { layoutRows(from: $0) }, open: { if readable.indices.contains($0) { openChapter(readable[$0].index) } },
                    does: ["read": { if !chapters.isEmpty { readOn() } }, "retry": { Task { await load(refresh: true) } }, "favorite": shelve, "source": changeSource,
                           "contents": { if !chapters.isEmpty { openRoute?(Route { AnyView(NovelTOCView(book: original, chapters: chapters)) }) } }], standard: page)
    }
    private var layoutTitle: PageData.Title {
        .init(name: ContentText.display(current.name), overview: ContentText.display(current.intro.trimmingCharacters(in: .whitespacesAndNewlines)), kind: current.isAudio ? "audiobook" : "book",
              genres: kinds.joined(separator: " / "), source: ContentText.display(store.name(of: book.sourceKey)), poster: current.coverRequest?.url, headers: current.coverRequest?.headers ?? [:],
              author: ContentText.display(current.author), count: chapters.isEmpty ? nil : readable.count, status: words ?? "", tags: kinds, place: progressText ?? "", saved: entry != nil,
              busy: continuesReading && chapters.isEmpty && failure == nil, failed: chapters.isEmpty ? failure ?? "" : "")
    }
    private var layoutChapters: [PageData.Row] { layoutRows(from: 0) }
    private func layoutRows(from: Int) -> [PageData.Row] {
        let place = entry.flatMap { $0.started ? $0.chapterIndex : nil }
        return readable.dropFirst(from).prefix(PageData.mostRows).map { .init(name: ContentText.display($0.title), read: place.map { [at = $0.index] in at < $0 } ?? false, current: $0.index == place) }
    }
    /// The page's blocks by the names a script has for them, without margins of their own.
    private func layoutPart(_ name: String, size: CGFloat?, width: CGFloat) -> AnyView? {
        switch name {
        case "Book": AnyView(volume(width: size ?? min(max(width * 0.46, 150), 210)).padding(.bottom, 20))
        case "Heading": AnyView(heading(wide: false, standing: true).frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": AnyView(actionRow)
        case "Genres", "Tags": kinds.isEmpty ? nil : AnyView(genreRow.frame(maxWidth: .infinity, alignment: .leading))
        case "Overview": current.intro.isEmpty ? nil : AnyView(introduction(.subheadline).frame(maxWidth: .infinity, alignment: .leading))
        case "Contents": chapters.isEmpty ? (failure == nil ? AnyView(status) : nil) : AnyView(contentsRow)
        case "Source": AnyView(sourceRow)
        case "Chapters": chapters.isEmpty ? (failure == nil ? AnyView(status) : nil) : AnyView(chapterGrid)
        default: nil
        }
    }
    #else
    private func wholePage<Page: View>(wide: Bool, @ViewBuilder _ page: () -> Page) -> some View { page() }
    #endif

    private var moreMenu: some View {
        Menu {
            Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { await load(refresh: true) } }
                .keyboardShortcut("r", modifiers: .command)
            Button(L10n.text("Change Source"), menuIcon: "arrow.triangle.branch", action: changeSource)
            if let entry { NovelCacheItem(entry: entry) }
            if entry?.started == true, !chapters.isEmpty {
                Button(L10n.text("Start Over"), menuIcon: "arrow.counterclockwise") { read(at: readable.first?.index ?? 0, position: 0) }
                    .accessibilityIdentifier("novel.startOver")
            }
        } label: { Image(systemName: "ellipsis") }
        .menuIndicator(.hidden)
        .accessibilityLabel(L10n.text("More"))
        .accessibilityIdentifier("novel.more")
    }

    private func changeSource() {
        openRoute?(Route { AnyView(NovelSourcePicker(book: original, alternatives: alternatives) { switchTo($0) }) })
    }

    private func volume(width: CGFloat) -> some View {
        MangaBook3D(cover: heroCover, title: current.name, width: width, chapters: readable.count, swingsIn: swingsIn)
            .shelfPlace(.book)
            #if os(iOS)
            // The zoom keeps only what is inside its frame: room for the turned book's corners and its shadow.
            .padding(44)
            .readerCover(heroZoom, cornerRadius: 0)
            .padding(-44)
            #elseif os(macOS)
            .modifier(MacBookCover(reader: heroZoom, picture: heroCover))
            #endif
            .simultaneousGesture(TapGesture().onEnded { if !chapters.isEmpty { readOn() } })
    }

    private func tallBook(_ width: CGFloat) -> some View {
        volume(width: min(max(width * 0.46, 150), 210)).frame(maxWidth: .infinity).padding(.top, 14).padding(.bottom, 34)
    }
    private func tallHero(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tallBook(width)
            heading(wide: false, standing: true)
            actionRow.padding(.top, 18)
            about(wide: false).padding(.top, 20)
        }
        .padding(.horizontal, DiscoverLayout.gutter)
    }

    /// The title, then a line each for the author, the source, and how long the book is.
    private func heading(wide: Bool, standing: Bool) -> some View {
        // A wide page has room for the author and the source side by side.
        let line = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
        return VStack(alignment: .leading, spacing: wide ? 9 : 7) {
            Text(ContentText.display(current.name)).font(wide ? BookPage.serifTitle : .system(.title, design: .serif, weight: .bold)).lineLimit(3).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                #if os(macOS)
                .textSelection(.enabled)
                #endif
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 3)
            line {
                if !current.author.isEmpty { fact("person", ContentText.display(current.author)) }
                if standing {
                    Button(action: changeSource) { fact("globe", ContentText.display(store.name(of: book.sourceKey))).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help(alternatives.count > 1 ? L10n.text("%lld sources have this book", alternatives.count) : L10n.text("Change Source"))
                        .accessibilityHint(L10n.text("Change Source"))
                }
            }
            if standing {
                let length = [readable.isEmpty ? nil : L10n.text("%lld chapters", readable.count), words, updated.map { L10n.text("Updated %@", $0) }].compactMap { $0 }
                Text(length.isEmpty ? " " : length.joined(separator: " · ")).lineLimit(1).foregroundStyle(.secondary)
            }
            BangumiLine(book: .init(current))
        }
        .font(wide ? BookPage.facts : .subheadline)
    }

    /// How long the book is and how new, for a wide page's table.
    private var factTable: [BookFact] {
        [BookFact(name: L10n.text("Source"), value: ContentText.display(store.name(of: book.sourceKey))),
         readable.isEmpty ? nil : BookFact(name: L10n.text("Chapters"), value: readable.count.formatted()),
         words.map { BookFact(name: L10n.text("Word Count"), value: $0) },
         updated.map { BookFact(name: L10n.text("Updated"), value: $0) }].compactMap { $0 }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
    }

    /// Read, or Continue where reading stopped, in the cover's colour; beside it one glass group: contents, the shelf, the
    /// source.
    private var actionRow: some View {
        let shelved = entry != nil && flight == nil, tint = heroTint ?? .plain
        return HStack(spacing: 12) {
            Button(action: readOn) {
                HStack(spacing: 10) {
                    Image(systemName: readSymbol).font(.system(size: 16, weight: .semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(readTitle).font(.headline)
                        if let progressText { Text(progressText).font(.caption.weight(.medium)).opacity(0.75) }
                    }
                    .lineLimit(1)
                }
                .minimumScaleFactor(0.8)
                .foregroundStyle(tint.onButton(scheme))
                .padding(.horizontal, 18).frame(maxWidth: .infinity).frame(height: 50)
                .background(Capsule().fill(tint.button(scheme)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(chapters.isEmpty).opacity(chapters.isEmpty ? 0.6 : 1)
            .accessibilityIdentifier("novel.read")
            HStack(spacing: 0) {
                RouteLink { NovelTOCView(book: original, chapters: chapters) } label: { groupIcon("list.bullet") }
                    .buttonStyle(.plain).disabled(chapters.isEmpty)
                    .help(L10n.text("Contents")).accessibilityLabel(L10n.text("Contents"))
                Button(action: shelve) {
                    groupIcon(shelved ? "books.vertical.fill" : "plus")
                        .foregroundStyle(shelved ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                        // A landing swaps the symbol at once, under the cover: replacing it left the button empty for a moment.
                        .contentTransition(shelved && !reduceMotion ? .identity : .symbolEffect(.replace))
                        .modifier(ShelfLanding(landings: landings, colors: [tint.button(scheme), Brand.accent, .yellow]))
                        .shelfPlace(.mark)
                }
                .buttonStyle(.plain)
                .help(shelved ? L10n.text("On Bookshelf") : L10n.text("Add to Bookshelf"))
                .accessibilityLabel(shelved ? L10n.text("On Bookshelf") : L10n.text("Add to Bookshelf"))
                .accessibilityAddTraits(shelved ? .isSelected : [])
                .accessibilityIdentifier("novel.shelf")
                Button(action: changeSource) { groupIcon("arrow.left.arrow.right") }
                    .buttonStyle(.plain)
                    .help(L10n.text("Change Source")).accessibilityLabel(L10n.text("Change Source"))
            }
            .padding(.horizontal, 6)
            .glassSurface(.regular, in: Capsule())
        }
    }

    private func groupIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 50).contentShape(Rectangle())
    }

    @ViewBuilder private func about(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if !kinds.isEmpty { genreRow }
            if !current.intro.isEmpty { introduction(wide ? BookPage.facts : .subheadline) }
        }
    }
    private func introduction(_ font: Font) -> some View {
        FoldingText(text: ContentText.display(current.intro.trimmingCharacters(in: .whitespacesAndNewlines)), font: font)
    }
    private var genreRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(kinds, id: \.self) { kind in
                    Text(kind).font(.footnote.weight(.medium)).lineLimit(1)
                        .padding(.horizontal, 11).padding(.vertical, 6).background(.primary.opacity(0.08), in: Capsule())
                }
            }
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
    }
    #else
    /// Apple TV, as the Mac's page: the book beside its title, facts, intro and buttons, over a blur of the cover, then the
    /// chapters in columns under it.
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                TVBookHero(cover: heroCover, title: current.name, chapters: readable.count) {
                    Text(ContentText.display(current.name)).font(.system(size: 60, weight: .bold, design: .serif)).lineLimit(2).minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.4), radius: 12)
                    if !facts.isEmpty { Text(facts).font(.callout.weight(.medium)).lineLimit(1).opacity(0.75) }
                    BangumiLine(book: .init(current))
                    if !current.intro.isEmpty {
                        Text(ContentText.display(current.intro.trimmingCharacters(in: .whitespacesAndNewlines))).font(.callout).lineSpacing(4).lineLimit(4)
                            .opacity(0.85).frame(maxWidth: 1150, alignment: .leading)
                    }
                    tvActions.padding(.top, 14)
                }
                VStack(alignment: .leading, spacing: 20) {
                    status
                    if !chapters.isEmpty {
                        NovelChapterTVGrid(chapters: chapters, current: entry.flatMap { $0.started ? $0.chapterIndex : nil }) { index in
                            read(at: index, position: entry?.chapterIndex == index ? entry?.position ?? 0 : 0)
                        }
                    }
                }
                .padding(.horizontal, 52)
            }
            .padding(.bottom, 60)
        }
        .scrollClipDisabled()
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .animation(.smooth(duration: 0.3), value: chapters.isEmpty)
    }

    private var tvActions: some View {
        let shelved = entry != nil
        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                // On from the start, so focus begins here and not on the shelf button: pressed early, it reads once the
                // chapters load.
                Button { if chapters.isEmpty { waitsToRead = true; if failure != nil { Task { await load(refresh: true) } } } else { readOn() } } label: {
                    SteadyLabel(title: readTitle, symbol: readSymbol, options: [(readTitle, readSymbol), (L10n.text("Continue"), readSymbol)]).padding(.horizontal, 10)
                }
                    .controlButton(prominent: true)
                    .accessibilityIdentifier("novel.read")
                Button { toggleShelf() } label: {
                    SteadyLabel(title: shelved ? L10n.text("On Bookshelf") : L10n.text("Add to Bookshelf"), symbol: shelved ? "books.vertical.fill" : "plus",
                                options: [(L10n.text("On Bookshelf"), "books.vertical.fill"), (L10n.text("Add to Bookshelf"), "plus")])
                }
                .controlButton()
                RouteLink { NovelSourcePicker(book: original, alternatives: alternatives) { switchTo($0) } } label: {
                    Label(store.name(of: book.sourceKey), systemImage: "arrow.left.arrow.right").lineLimit(1)
                }
                .controlButton()
                .accessibilityHint(L10n.text("Change Source"))
                .accessibilityIdentifier("novel.source")
                // Last: it comes and goes with the reading place, and must not move the others.
                if entry?.started == true, !chapters.isEmpty {
                    Button { read(at: readable.first?.index ?? 0, position: 0) } label: { Label(L10n.text("Start Over"), systemImage: "arrow.counterclockwise") }
                        .controlButton()
                }
            }
            // Its line is kept when there is no place yet, so the buttons above stay where they are.
            Text(progressText ?? " ").font(.system(size: 25)).opacity(0.7).lineLimit(1).padding(.leading, 8)
                .accessibilityHidden(progressText == nil)
        }
        .tvFocusSection()
    }
    #endif
}

/// A row on the book page: a symbol, a title, a value, and a line under it.
struct NovelRow: View {
    let symbol: String
    let title: String
    var detail: String = ""
    var note: String? = nil
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 28).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 8)
                    // Truncates when the row runs out of room, as the name does: fixed at its full width, a long
                    // detail (a copy's remarks under Change Source, #7863) pushed the name out of the row and the
                    // row past the screen's edge. A short one still shows whole: the stack sizes it first.
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            #if !os(tvOS)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension View {
    /// A wide glass row button: tvOS's focus plate, a glass card elsewhere.
    @ViewBuilder func novelRowButton() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain)
            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            // The whole card takes the tap, not just the name on it (#6974): the glass is on the button, so the
            // hit shape has to be stated after it, as the episode cells state theirs.
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        #endif
    }
}

// MARK: - Contents

/// A book's table of contents: volumes as headings, the chapter last read marked, a chapter opens the reader.
struct NovelTOCView: View {
    let book: NovelBook
    let chapters: [NovelChapter]
    @State private var store = NovelStore.shared
    @State private var reading: NovelReading?
    @Environment(\.openRoute) private var openRoute
    @Environment(Store.self) private var appStore

    private var last: Int? { store.shelfBook(book).flatMap { $0.started ? $0.chapterIndex : nil } }

    var body: some View {
        NovelChapterList(book: book, chapters: chapters, current: last) { index in open(index) }
            .background { Backdrop() }
            .screenTitle(L10n.text("Contents"))
            #if os(macOS)
            .onChange(of: reading?.id) { _, _ in
                if let reading { openRoute?(Route { AnyView(NovelReaderView(reading: reading)) }); self.reading = nil }
            }
            #else
            .fullScreenCover(item: $reading) { NovelReaderView(reading: $0) }
            #endif
    }

    private func open(_ index: Int) {
        let saved = store.shelfBook(book)
        if book.isAudio {
            appStore.listen(to: book, chapters: chapters, from: index, at: saved?.chapterIndex == index ? saved?.seconds : nil)
            return
        }
        let position = saved?.chapterIndex == index ? saved?.position ?? 0 : 0
        reading = NovelReading(book: book, chapters: chapters, chapter: index, position: position)
    }
}

// MARK: - Change source

/// The same book from other sources: the ones the search found, or a new search of every source by its title.
struct NovelSourcePicker: View {
    let book: NovelBook
    let alternatives: [NovelBook]
    let pick: (NovelBook) -> Void
    @State private var store = NovelStore.shared
    @State private var found: [NovelBook] = []
    @State private var searching = false
    @State private var searched = 0
    /// Filters the sources already listed, so switching source doesn't mean scrolling the whole list (#4020).
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var all: [NovelBook] {
        var seen = Set<String>()
        let unique = ([book] + alternatives + found).filter { seen.insert($0.sourceKey).inserted }
        let matched: [NovelBook]
        if query.isEmpty {
            matched = unique
        } else {
            // The rows show the source's name and the book's author, so match what is on screen as well as
            // the book's title from that source.
            matched = unique.filter { other in
                store.name(of: other.sourceKey).localizedCaseInsensitiveContains(query)
                    || other.name.localizedCaseInsensitiveContains(query)
                    || other.author.localizedCaseInsensitiveContains(query)
            }
        }
        // The book's pinned sources lead, in pin order (#4600). Filtering and sorting happen on copies, so the
        // current, alternatives and found lists keep their own order for picking.
        return store.sourcePins.ordered(matched, for: book)
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        listBody
        #endif
    }

    /// A long press: this source's cover for the book, or the source's own again (#2046).
    @ViewBuilder private func coverItems(_ other: NovelBook) -> some View {
        if other.coverRequest != nil {
            Button(L10n.text("Use This Cover"), menuIcon: "photo") { store.setCoverOverride(other.cover, for: book) }
        }
        if store.shelfBook(book)?.coverOverride != nil {
            Button(L10n.text("Use Source Cover"), menuIcon: "arrow.counterclockwise") { store.setCoverOverride(nil, for: book) }
        }
    }

    #if os(tvOS)
    /// Apple TV: a Settings page, the book on the left and its sources as rows on the right, each with its newest chapter
    /// under its name and a tick on the one being read. The phone's list, centred under the search keyboard, was a
    /// narrow column of small print.
    private var tvBody: some View {
        TVSettingsListPage(symbol: "arrow.left.arrow.right", title: L10n.text("Change Source"), subtitle: ContentText.display(book.name)) {
            TVSettingsSection {
                TVSettingsField(title: L10n.text("Search Sources"), text: $query, prose: true, emptyValue: L10n.text("All Sources"))
            }
            TVSettingsSection {
                TVSettingsColumns {
                    ForEach(all) { other in
                        let current = other.sourceKey == book.sourceKey
                        let pinned = store.sourcePins.isPinned(other.sourceKey, for: book)
                        Button {
                            pick(other)
                            dismiss()
                        } label: {
                            TVSettingsRowLabel(title: store.name(of: other.sourceKey),
                                               detail: other.lastChapter.isEmpty ? nil : L10n.text("Latest: %@", other.lastChapter),
                                               value: current ? "✓" : nil) {
                                if pinned { Image(systemName: "pin.fill").font(.system(size: 22)) }
                            }
                        }
                        .glassRow()
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .contextMenu {
                            Button { store.sourcePins.toggle(other.sourceKey, for: book) } label: {
                                Label(L10n.text(pinned ? "Unpin" : "Pin to Top"), systemImage: pinned ? "pin.slash" : "pin")
                            }
                            coverItems(other)
                        }
                    }
                }
                if all.isEmpty && !query.isEmpty {
                    TVSettingsRowLabel(title: L10n.text("No Matching Sources")).foregroundStyle(.secondary).padding(.horizontal, 28)
                }
            }
            // One row in one place: while the search runs it counts the sources asked, then offers to search again.
            TVSettingsSection {
                TVSettingsAction(title: searching ? L10n.text("Searched %lld of %lld sources", searched, store.searchable.count) : L10n.text("Search All Sources"),
                                 busy: searching) { Task { await search(refresh: true) } }
                    .disabled(searching)
                    .accessibilityIdentifier("novel.source.search")
            }
        }
        .task { if alternatives.count <= 1 { await search() } }
    }
    #endif

    private var listBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(all) { other in
                    let pinned = store.sourcePins.isPinned(other.sourceKey, for: book)
                    HStack(spacing: 6) {
                        Button {
                            pick(other)
                            dismiss()
                        } label: {
                            NovelRow(symbol: other.sourceKey == book.sourceKey ? "checkmark.circle.fill" : "circle", title: store.name(of: other.sourceKey),
                                     detail: other.author, note: other.lastChapter.isEmpty ? nil : L10n.text("Latest: %@", other.lastChapter))
                        }
                        .novelRowButton()
                        // Pinned sources stay at the top of this book's list (#4600); its own button leaves the row
                        // free to open the source as before.
                        Button {
                            store.sourcePins.toggle(other.sourceKey, for: book)
                        } label: {
                            Image(systemName: pinned ? "pin.fill" : "pin")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(pinned ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                                .frame(width: 36, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text(pinned ? "Unpin" : "Pin to Top"))
                        .accessibilityLabel(L10n.text(pinned ? "Unpin" : "Pin to Top"))
                        .accessibilityAddTraits(pinned ? .isSelected : [])
                        .accessibilityIdentifier("novel.source.pin." + other.sourceKey)
                    }
                    .contextMenu { coverItems(other) } preview: {
                        NovelCover(book: other).frame(width: 210, height: 280)
                    }
                }
                if all.isEmpty && !query.isEmpty {
                    Text(L10n.text("No Matching Sources")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 24)
                }
                HStack(spacing: 12) {
                    if searching {
                        ProgressView().appControlSize(.small)
                        Text(L10n.text("Searched %lld of %lld sources", searched, store.searchable.count)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    } else {
                        Button { Task { await search(refresh: true) } } label: { Label(L10n.text("Search All Sources"), systemImage: "magnifyingglass") }
                            .controlButton()
                            .accessibilityIdentifier("novel.source.search")
                    }
                }
                .padding(.top, 12)
            }
            .padding(Layout.gutter)
            .frame(maxWidth: 900).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(L10n.text("Change Source"))
        .searchable(text: $query, prompt: L10n.text("Search Sources"))
        .task { if alternatives.count <= 1 { await search() } }
    }

    private func search(refresh: Bool = false) async {
        guard !searching else { return }
        // Picking an unusable source and reopening the picker re-searched every source (#2971). Reuse what the
        // last search found for this title; the button still forces a fresh search.
        if !refresh, let cached = store.sourceAlternatives[book.match], !cached.isEmpty {
            found = cached.filter { $0.match == book.match || (book.author.isEmpty && NovelBookNameMatch.same($0.name, book.name)) }
            if !found.isEmpty { return }
        }
        searching = true; searched = 0
        defer { searching = false }
        for await answer in NovelBooks.search(book.name, in: store.searchable) {
            searched += 1
            if case .success(let books) = answer.result {
                found += books.filter { $0.match == book.match || (book.author.isEmpty && NovelBookNameMatch.same($0.name, book.name)) }
            }
        }
        // An empty answer (offline, every source down) is not kept: caching it left the picker with
        // only the current source on every later visit, long after the network came back.
        if !found.isEmpty { store.sourceAlternatives[book.match] = found }
    }
}

enum NovelBookNameMatch {
    static func same(_ a: String, _ b: String) -> Bool { NovelChapterTitle.key(a) == NovelChapterTitle.key(b) }
}

#if !os(macOS)
/// Behind the hero on the iPad and Apple TV, as the Mac's: a blur of the cover across it, the cover itself sharp in the top
/// trailing corner fading into the blur, darker toward the text at the leading edge and the foot.
struct NovelHeroBackdrop: View {
    let image: CGImage?
    /// How much of the backdrop lies above the screen (Apple TV): the cover starts under it, so its top shows.
    var above: CGFloat = 0
    /// Off where the page shows the cover itself (a comic's book).
    var showsCover = true
    var body: some View {
        // Black at exactly the hero's size, the pictures over it: a filled picture as the base grew the backdrop past
        // the hero (a background is centred on its view), over the chapters below.
        Color.black
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .blur(radius: 60, opaque: true).saturation(1.25).opacity(0.8)
                        .transition(.opacity)
                }
            }
            .overlay {
                if showsCover, let image {
                    GeometryReader { proxy in
                        // Its own size, so the fades run across the picture and not a wider box around it.
                        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
                        let height = min((proxy.size.height - above) * (above > 0 ? 1 : 0.9), proxy.size.width * 0.5 / aspect)
                        Image(decorative: image, scale: 1).resizable()
                            .frame(width: height * aspect, height: height)
                            .mask {
                                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.4)],
                                               startPoint: .leading, endPoint: .trailing)
                            }
                            .mask {
                                LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                               startPoint: .top, endPoint: .bottom)
                            }
                            .padding(.top, above)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    .transition(.opacity)
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.8), location: 0), .init(color: .black.opacity(0.45), location: 0.45),
                                       .init(color: .clear, location: 0.8)], startPoint: .leading, endPoint: .trailing)
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.85), location: 0.85)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            // The foot fades out into the page under it (the iPad's is tinted by the cover), with no edge.
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.4), value: image != nil)
    }
}
#endif
