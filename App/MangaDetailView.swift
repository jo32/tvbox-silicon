import SwiftUI
import TVCore

/// What the reader opens: a comic's chapters and where to start.
struct MangaReading: Identifiable {
    let comic: MangaComic
    let chapters: [MangaChapter]
    var chapter: Int
    var page: Int
    /// Which half of a split spread to open on, when continuing.
    var part: String? = nil
    /// `MangaDetails.groupEnds`; empty where only the chapters are known.
    var groupEnds: [Int] = []
    var id: String { comic.identity }
}

/// A comic's page: cover, details, tags, chapters, and the Read / Continue button.
struct MangaDetailView: View {
    /// The heart is springing, just after a tap saved the comic.
    @State private var celebrating = false
    let comic: MangaComic
    /// Opens the reader where the viewer stopped as soon as the chapters load: a Continue Reading widget's tap.
    var continuesReading = false
    @State private var store = MangaStore.shared
    @State private var details: MangaDetails?
    @State private var failure: String?
    @State private var reading: MangaReading?
    /// Kept for every comic, as the video page keeps its episode order (#9397).
    @AppStorage("mangaChaptersReversed") private var newestFirst = false
    /// Which chapters the list shows: "all", "unread", "cached" (not on Apple TV) or "bookmarked".
    @State private var chapterFilter = "all"
    /// The chapter search, on a long run: a title word, or a bare chapter number to jump to.
    @State private var chapterQuery = ""
    @State private var searchingChapters = false
    @FocusState private var chapterSearchFocused: Bool
    @State private var group = 0
    @State private var expanded = false
    /// The hero's title in full: a long one stops at three lines until tapped.
    @State private var titleExpanded = false
    /// A source switch is in flight.
    @State private var switchingSource = false
    #if !os(tvOS)
    /// Chapters chosen to cache (#3700); nil when not choosing.
    @State private var selection: Set<String>?
    /// The last chapter tapped while choosing: where a "Select to Here" range starts (#6539).
    @State private var selectionAnchor: String?
    #endif
    @Environment(\.openRoute) private var openRoute

    private var current: MangaComic { details?.comic ?? comic }
    private var chapters: [MangaChapter] { details?.chapters ?? [] }
    private var coverURL: String { current.cover.isEmpty ? comic.cover : current.cover }

    #if os(macOS)
    @State private var macPastHero = false
    #endif
    #if os(tvOS)
    /// Read was pressed before the chapters loaded.
    @State private var waitsToRead = false
    #endif
    #if !os(macOS)
    /// The hero's cover, which the reader grows out of.
    @State private var heroZoom = CoverZoom()
    @Environment(\.coverZoomSpace) private var covers
    #endif
    /// The cover, loaded once for the hero.
    @State private var heroCover: CGImage?
    #if !os(tvOS)
    /// The cover at a dozen pixels: drawn screen-wide it is the page's glow, a blur that costs nothing to draw.
    @State private var heroGlow: CGImage?
    #endif

    var body: some View {
        page
            .modifier(MangaNoticeBanner())
            .task { if details == nil { await load() } }
            #if os(macOS)
            .onChange(of: reading?.id) { _, _ in
                if let reading { openRoute?(Route { AnyView(MangaReaderView(reading: reading)) }); self.reading = nil }
            }
            #else
            .fullScreenCover(item: $reading) {
                MangaReaderView(reading: $0).interactiveDismissDisabled().grows(from: heroZoom).environment(\.coverZoomSpace, covers)
            }
            #endif
    }

    #if os(macOS)
    private var page: some View { macPage }
    #elseif os(iOS)
    private var page: some View { phonePage }
    #else
    /// Apple TV, as the book page: the cover large in the hero's corner over a blur of itself, the title, facts and
    /// description at its foot over the buttons, then the tags and chapters. One title, which scrolls away with its hero:
    /// a second one pinned over it cut through it (QA, 12-22).
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                hero
                VStack(alignment: .leading, spacing: 56) {
                    if let details {
                        if details.tags.contains(where: { MangaTagKind($0.name) != .status }) { tags(details) }
                        MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
                        chapterList(details)
                        if !details.recommend.isEmpty {
                            MangaShelfRow(title: L10n.text("Related"), comics: details.recommend)
                                .padding(.leading, -Layout.gutter).padding(.trailing, -80)
                        }
                    } else if let failure {
                        EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                            Task { await load(fresh: true) }
                        }
                    } else {
                        VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
                    }
                }
                .padding(.horizontal, 80)
            }
            .padding(.bottom, 60)
        }
        .scrollClipDisabled()
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .animation(.smooth(duration: 0.3), value: details == nil)
        .task(id: coverURL + (details == nil ? "" : "|")) { await loadHeroCover() }
    }
    #endif

    private func load(fresh: Bool = false) async {
        failure = nil
        // A refresh of a page already showing chapters says what it found, so a pull that changes nothing on screen
        // still reads as done (#7538).
        let shown = fresh ? details?.chapters.count : nil
        do {
            #if DEBUG
            let loaded = MangaQA.fakeChapters(try await MangaRuntime.shared.details(comic.sourceKey, id: comic.id, fresh: fresh))
            #else
            let loaded = try await MangaRuntime.shared.details(comic.sourceKey, id: comic.id, fresh: fresh)
            #endif
            try Task.checkCancellation()
            details = loaded
            if let shown {
                let added = loaded.chapters.count - shown
                store.notice = added > 0 ? L10n.text("%lld new chapters", added) : L10n.text("Up to Date")
            }
            store.saw(loaded.chapters.count, of: comic)
            if let index = store.progress(comic).flatMap({ progress in loaded.groups.firstIndex { $0.chapters.contains { $0.id == progress.chapterID } } }) { group = index }
            if continuesReading, reading == nil, !fresh { readOn() }
            #if os(tvOS)
            if waitsToRead { waitsToRead = false; if reading == nil { readOn() } }
            #endif
            #if DEBUG
            // `-qaMangaReadUpTo <n>` and `-qaMangaBookmarks <n,n>`: what the chapters' long-press menu does, for screenshots.
            if let upTo = UserDefaults.standard.object(forKey: "qaMangaReadUpTo") as? String, let at = Int(upTo), loaded.chapters.indices.contains(at) {
                store.markChaptersRead(upTo: loaded.chapters[at], in: loaded.chapters, chapters: loaded.chapters, groupEnds: loaded.groupEnds, of: named)
            }
            for at in (UserDefaults.standard.string(forKey: "qaMangaBookmarks") ?? "").split(separator: ",").compactMap({ Int($0) })
            where loaded.chapters.indices.contains(at) && !store.isBookmarked(loaded.chapters[at].id, of: comic) {
                store.toggleBookmark(loaded.chapters[at], at: at, of: named)
            }
            #if !os(tvOS)
            // `-qaMangaDownload all|unread|<n,n>` caches those chapters; `-qaMangaSelect <n,n>` chooses chapters to cache.
            if let spec = UserDefaults.standard.string(forKey: "qaMangaDownload") {
                let picked = spec == "all" ? loaded.chapters : spec == "unread" ? loaded.chapters.filter { !store.isChapterRead($0, of: comic) }
                    : spec.split(separator: ",").compactMap { Int($0) }.filter(loaded.chapters.indices.contains).map { loaded.chapters[$0] }
                ComicDownloadLibrary.shared.download(picked, of: named, in: loaded.chapters)
            }
            if let spec = UserDefaults.standard.string(forKey: "qaMangaSelect") {
                selection = Set(spec.split(separator: ",").compactMap { Int($0) }.filter(loaded.chapters.indices.contains).map { loaded.chapters[$0].id })
            }
            #endif
            if UserDefaults.standard.bool(forKey: "qaMangaRead"), reading == nil { read(at: max(0, UserDefaults.standard.integer(forKey: "qaMangaChapter")), page: UserDefaults.standard.integer(forKey: "qaMangaStartPage")) }
            #endif
        } catch is CancellationError { return }
        catch {
            // A refresh that fails keeps the chapter list already shown and says so, instead of replacing it
            // with the error page (#7169).
            if details == nil { failure = error.mangaMessage } else { store.notice = error.mangaMessage }
        }
    }

    /// Read from the start, or Continue where the viewer stopped.
    private func readOn() {
        if let progress = store.progress(comic), let index = chapters.firstIndex(where: { $0.id == progress.chapterID }) ?? (chapters.isEmpty ? 0 : nil) {
            read(at: index, page: progress.page, part: progress.part)
        } else {
            read(at: 0, page: 0)
        }
    }

    private func read(at index: Int, page: Int, part: String? = nil) {
        guard let details else { return }
        reading = MangaReading(comic: details.comic.merged(comic), chapters: details.chapters, chapter: index, page: page, part: part, groupEnds: details.groupEnds)
    }

    /// Switches to this comic on another installed source (#2489): searches the other source by title and opens the
    /// first match, like the novel detail's source switch. Hidden when there is only this source. A source with no
    /// match, or one that fails, says so in the notice instead of opening an empty page.
    private var sourceSwitchMenu: some View {
        let others = store.visibleSources.filter { $0.key != comic.sourceKey }
        return Group {
            if !others.isEmpty {
                Menu {
                    ForEach(others) { source in
                        Button(source.name) { Task { await switchSource(to: source) } }
                    }
                } label: {
                    Label(L10n.text("Switch Source"), systemImage: "arrow.left.arrow.right")
                }
                .disabled(switchingSource)
                .accessibilityIdentifier("manga.switchSource")
            }
        }
    }

    private func switchSource(to source: MangaInstalledSource) async {
        guard !switchingSource else { return }
        switchingSource = true
        defer { switchingSource = false }
        do {
            let info = try await MangaRuntime.shared.info(source.key)
            let page = try await MangaRuntime.shared.search(source.key, keyword: current.title,
                                                            options: MangaOptionRows.defaults(info.searchOptions).map(Optional.some), cursor: nil)
            guard let match = page.comics.first else {
                store.notice = L10n.text("No match for %@ in %@", current.title, source.name)
                return
            }
            openRoute?(Route { AnyView(MangaDetailView(comic: match)) })
        } catch is CancellationError { return }
        catch {
            store.notice = error.mangaMessage
        }
    }

    // MARK: Header

    private static func statusColor(_ status: MangaStatus) -> Color {
        switch status {
        case .ongoing: .green
        case .completed: Color(red: 0.45, green: 0.68, blue: 1)
        case .hiatus: .orange
        case .discontinued: .red
        default: .gray
        }
    }

    #if os(tvOS)
    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(ContentText.display(current.title)).font(.system(size: 66, weight: .bold, design: .serif)).lineLimit(2).minimumScaleFactor(0.6)
                .frame(maxWidth: 1100, alignment: .leading).shadow(color: .black.opacity(0.4), radius: 12)
            factsLine.font(.callout.weight(.medium)).lineLimit(1).frame(maxWidth: 1100, alignment: .leading)
            if !current.description.isEmpty {
                Text(ContentText.display(current.description.trimmingCharacters(in: .whitespacesAndNewlines))).font(.callout).lineSpacing(4).lineLimit(3)
                    .opacity(0.85).frame(maxWidth: 1050, alignment: .leading)
            }
            tvActions.padding(.top, 18)
        }
        .padding(.horizontal, 80).padding(.bottom, 20)
        .frame(maxWidth: .infinity, minHeight: 800, alignment: .bottomLeading)
        // Up past the screen's top edge; its foot ends black, as the page under it.
        .background { NovelHeroBackdrop(image: heroCover, above: 240).padding(.top, -300).padding(.horizontal, -100) }
        .foregroundStyle(.white)
    }

    /// The status (a coloured dot and the word in the viewer's language), the author, how many chapters, the source, and
    /// the day it last updated.
    private var factsLine: some View {
        var parts: [String] = []
        if !current.subtitle.isEmpty { parts.append(ContentText.display(current.subtitle)) }
        if let details, !details.isSingle, !chapters.isEmpty { parts.append(L10n.text("%lld Chapters", chapters.count)) }
        parts.append(store.name(of: comic.sourceKey))
        if let update = details?.updateTime, !update.isEmpty { parts.append(L10n.text("Updated %@", update)) }
        let status = details?.facts.status
        return HStack(spacing: 12) {
            if let status {
                Circle().fill(Self.statusColor(MangaStatus(status.value))).frame(width: 12, height: 12)
                Text(MangaStatus.text(status.value)).fontWeight(.semibold)
                Text("·").opacity(0.75)
            }
            Text(parts.joined(separator: " · ")).opacity(0.75)
        }
    }

    private var tvActions: some View {
        let progress = store.progress(comic)
        let saved = store.isFavorite(comic)
        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                // On from the start, so focus begins here and not on Favorite: pressed early, it reads once the chapters load.
                Button { if details == nil { waitsToRead = true; if failure != nil { Task { await load(fresh: true) } } } else { readOn() } } label: {
                    SteadyLabel(title: progress == nil ? L10n.text("Read") : L10n.text("Continue"), symbol: "book.fill",
                                options: [(L10n.text("Read"), "book.fill"), (L10n.text("Continue"), "book.fill")]).padding(.horizontal, 10)
                }
                .controlButton(prominent: true)
                .accessibilityIdentifier("manga.read")
                Button { store.toggleFavorite(current) } label: {
                    SteadyLabel(title: saved ? L10n.text("Saved") : L10n.text("Favorite"), symbol: saved ? "heart.fill" : "heart",
                                options: [(L10n.text("Saved"), "heart.fill"), (L10n.text("Favorite"), "heart")])
                }
                .controlButton()
                sourceSwitchMenu.controlButton()
            }
            // Where reading stopped. Its line is kept when there is no place yet, so the buttons stay where they are.
            Text(progress.map { MangaProgressText.short($0) } ?? " ").font(.system(size: 25)).opacity(0.7).lineLimit(1).padding(.leading, 8)
                .accessibilityHidden(progress == nil)
        }
        .tvFocusSection()
    }
    #endif

    // MARK: Tags and chapters

    #if os(tvOS)
    /// The groups the app knows, in its own language; the rest as the source names them.
    private func tagName(_ name: String) -> String {
        switch MangaTagKind(name) {
        case .author: L10n.text("Author")
        case .artist: L10n.text("Artist")
        case .genre: L10n.text("Genre")
        default: ContentText.display(name)
        }
    }

    private func tags(_ details: MangaDetails) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // The status is in the hero. The names share one column, so the pills start in line.
            ForEach(Array(details.tags.filter { MangaTagKind($0.name) != .status && !$0.values.isEmpty }.enumerated()), id: \.offset) { _, tag in
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(tagName(tag.name)).font(.system(size: 25, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                        .frame(width: 150, alignment: .leading)
                    MangaFlow(spacing: 12) {
                        ForEach(tag.values, id: \.self) { value in
                            RouteLink { MangaTagResults(source: comic.sourceKey, namespace: tag.name, tag: value) } label: {
                                Text(ContentText.display(value)).lineLimit(1)
                            }
                            .mangaPill()
                        }
                    }
                }
            }
        }
        .tvFocusSection()
    }
    #else
    /// The comic's tags as one quiet set of chips with no label (a tap still goes where the source sends it, #8152); a
    /// group the page doesn't know (a hentai site's "female", "parody") keeps its name as a small heading over its chips.
    /// Authors, artists and the status are in the hero, not here.
    @ViewBuilder private func tagSection(_ facts: MangaDetailFacts) -> some View {
        if !facts.genres.isEmpty || !facts.groups.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                if !facts.genres.isEmpty {
                    MangaFlow(spacing: 8) {
                        ForEach(facts.genres, id: \.self) { tagChip($0.namespace, $0.value) }
                    }
                }
                ForEach(Array(facts.groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(ContentText.display(group.name)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                        MangaFlow(spacing: 8) {
                            ForEach(group.values, id: \.self) { tagChip(group.name, $0) }
                        }
                    }
                }
            }
            .accessibilityIdentifier("manga.tags")
        }
    }

    private func tagChip(_ namespace: String, _ value: String) -> some View {
        RouteLink { MangaTagResults(source: comic.sourceKey, namespace: namespace, tag: value) } label: {
            Text(ContentText.display(value)).lineLimit(1)
        }
        .buttonStyle(MangaTagChipStyle())
    }

    /// Who made it, each name a link to what the source has by them (as a tag tap).
    private func creatorLinks(_ creators: [MangaDetailFacts.Tag], centered: Bool) -> some View {
        MangaFlow(spacing: 4, centered: centered) {
            ForEach(Array(creators.enumerated()), id: \.offset) { index, creator in
                RouteLink { MangaTagResults(source: comic.sourceKey, namespace: creator.namespace, tag: creator.value) } label: {
                    Text(ContentText.display(creator.value)) + Text(index < creators.count - 1 ? "," : "")
                }
                .buttonStyle(.plain)
                .lineLimit(1)
            }
        }
        .accessibilityIdentifier("manga.creators")
    }

    /// One quiet line: the status (a coloured dot and the word in the viewer's language), how many chapters, the source and
    /// the day it last updated.
    private var factsText: Text {
        var parts: [String] = []
        if let details, !details.isSingle, !chapters.isEmpty { parts.append(L10n.text("%lld Chapters", chapters.count)) }
        parts.append(store.name(of: comic.sourceKey))
        if let update = details?.updateTime, !update.isEmpty { parts.append(L10n.text("Updated %@", update)) }
        let rest = Text(parts.joined(separator: " · "))
        guard let status = details?.facts.status else { return rest }
        return Text(Image(systemName: "circle.fill")).font(.system(size: 7)).foregroundStyle(Self.statusColor(MangaStatus(status.value)))
            + Text(" ") + Text(MangaStatus.text(status.value)).fontWeight(.semibold) + Text("  ·  ") + rest
    }
    #endif

    #if os(macOS)
    private let tileMinimum: CGFloat = 70
    #elseif os(iOS)
    private let tileMinimum: CGFloat = 58
    #endif

    #if os(tvOS)
    @ViewBuilder private func chapterList(_ details: MangaDetails) -> some View {
        let progress = store.progress(comic)
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            HStack {
                if chapters.count > 1 {
                    // As the episode lists: the heading turns the list around, its arrow showing the order.
                    Button { withAnimation(.smooth) { newestFirst.toggle() } } label: {
                        HStack(spacing: 10) {
                            Image(systemName: newestFirst ? "arrow.down" : "arrow.up").contentTransition(.symbolEffect(.replace))
                            Text(L10n.text("Chapters"))
                            Text("\(chapters.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .glassPill()
                    .accessibilityLabel(L10n.text("Reverse Order"))
                    .accessibilityAddTraits(newestFirst ? .isSelected : [])
                } else {
                    SectionHeader(title: details.isSingle ? L10n.text("Pages") : L10n.text("Chapters"))
                }
                Spacer()
                if chapters.count > 1 { chapterFilterMenu }
            }
            if details.groups.count > 1 {
                ChipRow {
                    HStack(spacing: 10) {
                        ForEach(Array(details.groups.enumerated()), id: \.offset) { index, item in
                            Chip(title: "\(item.title) (\(item.chapters.count))", selected: index == group) { group = index }
                        }
                    }
                }
            }
            if details.isSingle {
                Button { read(at: 0, page: progress?.page ?? 0) } label: { Label(L10n.text("Read"), systemImage: "book") }.controlButton()
            } else {
                let shown = details.groups.indices.contains(group) ? details.groups[group].chapters : chapters
                let visible = filtered(shown)
                // The video page's episode chips: Liquid Glass capsules that turn white under focus, the chapter last read
                // shown selected. The columns are as wide as nearly every name needs, down to two to a line; the rare longer
                // one takes a second line, so no chapter's name is cut (QA, 12-22).
                let column = Self.chapterColumn(shown)
                if visible.isEmpty {
                    chapterFilterEmpty
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: column), spacing: 16)], spacing: 14) {
                    ForEach(newestFirst ? visible.reversed() : visible) { chapter in
                        let last = chapter.id == progress?.chapterID
                        let read = store.isChapterRead(chapter, of: comic)
                        Chip(title: chapter.title, selected: last, fill: true, symbol: store.isBookmarked(chapter.id, of: comic) ? "bookmark.fill" : nil,
                             read: read, lines: 2, leading: column > 330) { open(chapter, last: last) }
                            .contextMenu { chapterMenu(chapter, read: read, in: shown) }
                            .accessibilityLabel(accessibilityLabel(for: chapter, last: last, read: read))
                    }
                }
                // Room for the focused chip, which grows toward the trailing edge.
                .padding(.trailing, 16).padding(.vertical, 6)
            }
        }
        .tvFocusSection()
    }

    /// The least width of a chapter's chip: what 95 of 100 names here fit in (a Chinese character counts as two letters).
    private static func chapterColumn(_ chapters: [MangaChapter]) -> CGFloat {
        let sizes = chapters.map { $0.title.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E7F ? 2 : 1) } }.sorted()
        guard let usual = sizes.isEmpty ? nil : sizes[min(sizes.count - 1, sizes.count * 95 / 100)] else { return 170 }
        return switch usual {
        case ...8: 170
        case ...19: 320
        case ...33: 520
        default: 700
        }
    }
    #else
    private enum ChapterStyle { case row, card, tile }

    /// The chapters: a heading with the order, filter and cache buttons; the source's groups (volumes, languages) as a row
    /// of small chips; then a list of rows with each chapter's title, upload day, read state, bookmark and cache badge, the
    /// chapter being read lifted out with its page. A run whose titles are only numbers ("1", "2"…) is a compact grid of
    /// number tiles instead. `columns`: rows side by side on a wide page; `gutter`: how far the group chips may run out to
    /// the screen's edges. Lazy throughout: a 1,000-chapter run builds only the rows on screen, with no glass per row.
    @ViewBuilder private func chapterList(_ details: MangaDetails, columns: Int = 1, gutter: CGFloat = 0) -> some View {
        let progress = store.progress(comic)
        VStack(alignment: .leading, spacing: 14) {
            chapterHeader(details)
            if searchingChapters {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L10n.text("Search Chapters"), text: $chapterQuery)
                        .textFieldStyle(.plain)
                        .focused($chapterSearchFocused)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("manga.chapters.searchField")
                    if !chapterQuery.isEmpty {
                        Button { chapterQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Clear Search"))
                    }
                }
                .padding(.horizontal, 14).frame(height: 40)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if details.groups.count > 1 { groupStrip(details, gutter: gutter) }
            if details.isSingle {
                Button { read(at: 0, page: progress?.page ?? 0) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "book.fill").font(.footnote)
                        Text(progress == nil ? L10n.text("Read") : L10n.text("Continue")).font(.subheadline.weight(.semibold))
                        if let progress { Text(L10n.text("p. %d", progress.page + 1)).font(.footnote).foregroundStyle(.secondary) }
                        MangaChapterCacheBadge(comic: comic, chapter: nil)
                    }
                    .padding(.horizontal, 18).frame(height: 44)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .contextMenu { MangaChapterCacheMenuItems(comic: named, chapter: nil, chapters: []) }
            } else {
                let shown = details.groups.indices.contains(group) ? details.groups[group].chapters : chapters
                let visible = filtered(shown)
                let ordered = newestFirst ? Array(visible.reversed()) : visible
                let dates = details.chapterDates
                if visible.isEmpty {
                    chapterFilterEmpty
                } else if MangaChapterLayout.numbersOnly(shown, dates: dates) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: tileMinimum), spacing: 8)], spacing: 8) {
                        ForEach(ordered) { chapter in chapterButton(chapter, in: shown, progress: progress, dates: dates, style: .tile) }
                    }
                } else if columns > 1 {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 8) {
                        ForEach(ordered) { chapter in chapterButton(chapter, in: shown, progress: progress, dates: dates, style: .card) }
                    }
                } else {
                    // One rounded panel with hairlines between the rows, as a grouped list.
                    let lastID = ordered.last?.id
                    LazyVStack(spacing: 0) {
                        ForEach(ordered) { chapter in
                            chapterButton(chapter, in: shown, progress: progress, dates: dates, style: .row)
                                .overlay(alignment: .bottom) {
                                    if chapter.id != lastID {
                                        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5).padding(.leading, 46).padding(.trailing, 14)
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.06)))
                }
            }
        }
    }

    /// "Chapters 8", and at the trailing end the order, the filter and the cache menu as one set of small round buttons.
    private func chapterHeader(_ details: MangaDetails) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(details.isSingle ? L10n.text("Pages") : L10n.text("Chapters")).font(.title3.weight(.bold))
            if !details.isSingle { Text("\(chapters.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            if chapters.count > 1 {
                // As Apple TV's episode lists: an arrow, up for the first chapter first, down for the newest; it turns
                // over and the chapters move to their new places.
                Button { withAnimation(.smooth(duration: 0.4)) { newestFirst.toggle() } } label: {
                    Image(systemName: newestFirst ? "arrow.down" : "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Reverse Order"))
                .accessibilityLabel(L10n.text("Reverse Order"))
                .accessibilityAddTraits(newestFirst ? .isSelected : [])
                .accessibilityIdentifier("manga.chapters.reverse")
            }
            if !details.isSingle, chapters.count > 1 { chapterFilterMenu }
            if !details.isSingle, chapters.count > 20 {
                // A long run is a scroll to find one chapter in: search its titles, or type its
                // number to jump straight to it. Short runs keep the header they have.
                Button {
                    withAnimation(.smooth(duration: 0.3)) {
                        searchingChapters.toggle()
                        if !searchingChapters { chapterQuery = "" }
                    }
                    if searchingChapters { chapterSearchFocused = true }
                } label: {
                    Image(systemName: searchingChapters ? "magnifyingglass.circle.fill" : "magnifyingglass")
                        .font(.subheadline.weight(.bold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Search Chapters"))
                .accessibilityLabel(L10n.text("Search Chapters"))
                .accessibilityAddTraits(searchingChapters ? [.isSelected] : [])
                .accessibilityIdentifier("manga.chapters.search")
            }
            MangaChapterCacheButton(comic: named, chapters: chapters, selection: $selection)
        }
    }

    /// The source's chapter groups (volumes, languages, translations) as one scrolling row of small chips with their
    /// counts, the chosen one white.
    private func groupStrip(_ details: MangaDetails, gutter: CGFloat) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(details.groups.indices, id: \.self) { index in
                        let item = details.groups[index]
                        let on = index == group
                        Button { withAnimation(.smooth(duration: 0.25)) { group = index } } label: {
                            HStack(spacing: 5) {
                                Text(item.title.isEmpty ? L10n.text("Chapters") : ContentText.display(item.title)).lineLimit(1)
                                Text("\(item.chapters.count)").monospacedDigit().opacity(0.55)
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(on ? Color.black : Color.white)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.09)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, gutter)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -gutter)
            .onAppear { reader.scrollTo(group, anchor: .center) }
        }
        .accessibilityIdentifier("manga.chapters.groups")
    }

    private func chapterButton(_ chapter: MangaChapter, in shown: [MangaChapter], progress: MangaLibrary.Progress?,
                               dates: [String: Date], style: ChapterStyle) -> some View {
        let last = chapter.id == progress?.chapterID
        let read = store.isChapterRead(chapter, of: comic)
        let bookmarked = store.isBookmarked(chapter.id, of: comic)
        let chosen = selection.map { $0.contains(chapter.id) }
        return Button { if selection != nil { choose(chapter) } else { open(chapter, last: last) } } label: {
            if style == .tile {
                chapterTile(chapter, last: last, read: read, bookmarked: bookmarked, chosen: chosen)
            } else {
                chapterRow(chapter, last: last, read: read, bookmarked: bookmarked, chosen: chosen,
                           page: last ? progress?.page : nil, date: dates[chapter.id], card: style == .card)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { chapterMenu(chapter, read: read, in: shown) }
        .accessibilityLabel(accessibilityLabel(for: chapter, last: last, read: read))
        .accessibilityAddTraits(chosen == true ? .isSelected : [])
    }

    /// A chapter as a list row: a mark for its state (the book for the one being read, a check once read, a circle while
    /// choosing), the title, the page reached and the upload day under it, then the bookmark and cache badges. The
    /// chapter being read sits on a lighter plate; read ones dim.
    private func chapterRow(_ chapter: MangaChapter, last: Bool, read: Bool, bookmarked: Bool, chosen: Bool?, page: Int?,
                            date: Date?, card: Bool) -> some View {
        var notes: [String] = []
        if let page { notes.append(L10n.text("p. %d", page + 1)) }
        if let date { notes.append(MangaChapterDate.text(date)) }
        let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
        return HStack(spacing: 12) {
            ZStack {
                if let chosen {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.body)
                        .foregroundStyle(chosen ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tertiary))
                } else if last {
                    Image(systemName: "book.fill").font(.footnote.weight(.semibold))
                } else if read {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title).font(.subheadline.weight(last ? .semibold : .regular))
                    .foregroundStyle(read && !last ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(note == nil ? 2 : 1)
                if let note { Text(note).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if bookmarked { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Brand.accent) }
            MangaChapterCacheBadge(comic: comic, chapter: chapter.id)
        }
        .padding(.horizontal, 14).frame(minHeight: 52)
        .background {
            if last || card {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(last ? 0.13 : 0.06))
                    .padding(card ? 0 : 4)
            }
        }
        .contentShape(Rectangle())
    }

    /// A chapter whose title is just its number, as a tile: white for the one being read, dim once read, its bookmark and
    /// cache badges in the corner.
    private func chapterTile(_ chapter: MangaChapter, last: Bool, read: Bool, bookmarked: Bool, chosen: Bool?) -> some View {
        Text(chapter.title).font(.subheadline.weight(last ? .bold : .medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(last ? Color.black : Color.white.opacity(read ? 0.38 : 0.95))
            .padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(last ? Color.white : Color.white.opacity(chosen == true ? 0.24 : read ? 0.05 : 0.1)))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 2) {
                    if bookmarked { Image(systemName: "bookmark.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Brand.accent) }
                    MangaChapterCacheBadge(comic: comic, chapter: chapter.id)
                }
                .padding(4)
            }
            .overlay(alignment: .topLeading) {
                if let chosen {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(last ? AnyShapeStyle(Color.black) : chosen ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tertiary))
                        .padding(4)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    #endif

    /// What VoiceOver says for a chapter: its title, and whether it was read or is the one last read.
    private func accessibilityLabel(for chapter: MangaChapter, last: Bool, read: Bool) -> String {
        if last { return L10n.text("%@, last read", chapter.title) }
        if read { return L10n.text("%@, read", chapter.title) }
        return chapter.title
    }

    /// The chapters the filter keeps: every chapter, or only the unread, cached or bookmarked ones, as Mihon and
    /// Aidoku filter a chapter list. Cached is the download library's completed state, the badge's own test.
    private func filtered(_ shown: [MangaChapter]) -> [MangaChapter] {
        let kept: [MangaChapter] = switch chapterFilter {
        case "unread":
            shown.filter { !store.isChapterRead($0, of: comic) }
        case "cached":
            #if os(tvOS)
            shown
            #else
            shown.filter { ComicDownloadLibrary.shared.item(comic, chapter: $0.id)?.status == .completed }
            #endif
        case "bookmarked":
            shown.filter { store.isBookmarked($0.id, of: comic) }
        default:
            shown
        }
        guard searchingChapters, !chapterQuery.trimmingCharacters(in: .whitespaces).isEmpty else { return kept }
        return kept.filter { MangaLibrary.chapterTitle($0.title, matches: chapterQuery) }
    }

    /// The chapter list's filter, beside the reverse-order button: All, Unread, Cached and Bookmarks, one at a
    /// time. Apple TV keeps no chapter cache, so it is not offered there. The filled icon says a filter is on.
    private var chapterFilterMenu: some View {
        Menu {
            Picker(L10n.text("Filter"), menuIcon: "line.3.horizontal.decrease", selection: $chapterFilter) {
                Label(L10n.text("All"), menuIcon: "list.bullet").tag("all")
                Label(L10n.text("Unread"), menuIcon: "book.closed").tag("unread")
                #if !os(tvOS)
                Label(L10n.text("Cached"), menuIcon: "arrow.down.circle.fill").tag("cached")
                #endif
                Label(L10n.text("Bookmarks"), menuIcon: "bookmark").tag("bookmarked")
            }
            .pickerStyle(.inline)
        } label: {
            #if os(tvOS)
            Label(L10n.text("Filter"),
                  systemImage: chapterFilter == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            #else
            Image(systemName: chapterFilter == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                .font(.subheadline.weight(.bold))
                .frame(width: 34, height: 34)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button)
        .glassPill(selected: chapterFilter != "all")
        #else
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(L10n.text("Filter"))
        #endif
        .accessibilityLabel(L10n.text("Filter"))
        .accessibilityAddTraits(chapterFilter == "all" ? [] : [.isSelected])
        .accessibilityIdentifier("manga.chapters.filter")
    }

    /// A filter that keeps no chapter says so, with the way back to every chapter.
    private var chapterFilterEmpty: some View {
        EmptyResults(symbol: "line.3.horizontal.decrease", title: L10n.text("No Results"),
                     message: L10n.text("Try another title or change your filters."),
                     action: L10n.text("Reset Filters"), actionSymbol: "line.3.horizontal.decrease") {
            withAnimation(.smooth) { chapterFilter = "all"; chapterQuery = ""; searchingChapters = false }
        }
    }

    /// The comic as the details name it, for what the shelf keeps (Continue Reading, bookmarks).
    private var named: MangaComic { details.map { $0.comic.merged(comic) } ?? comic }

    /// A chapter's long-press menu: mark it read or unread, mark it and those before it in its group read (#3720), and
    /// bookmark it (#3721).
    @ViewBuilder private func chapterMenu(_ chapter: MangaChapter, read: Bool, in list: [MangaChapter]) -> some View {
        #if !os(tvOS)
        // While choosing chapters to cache, long-pressing another chapter can take the whole span from the
        // last one tapped to this one (#6539), instead of tapping every chapter between them.
        if let selection, let anchor = selectionAnchor, anchor != chapter.id, selection.contains(anchor),
           list.contains(where: { $0.id == anchor }) {
            Button(L10n.text("Select to Here"), menuIcon: "checkmark.circle") {
                withAnimation(.smooth) { selectRange(to: chapter, in: list) }
            }
        }
        #endif
        Button(read ? L10n.text("Mark as Unread") : L10n.text("Mark as Read"),
               systemImage: read ? "xmark.circle" : "checkmark.circle") {
            store.toggleChapterRead(chapter, of: comic)
        }
        // The first chapter has nothing before it: Mark as Read says it all.
        if list.first != chapter {
            Button(L10n.text("Mark as Read Up to Here"), menuIcon: "text.badge.checkmark") {
                withAnimation(.smooth) { store.markChaptersRead(upTo: chapter, in: list, chapters: chapters, groupEnds: details?.groupEnds ?? [], of: named) }
            }
        }
        let bookmarked = store.isBookmarked(chapter.id, of: comic)
        Button(bookmarked ? L10n.text("Remove Bookmark") : L10n.text("Bookmark Chapter"), systemImage: bookmarked ? "bookmark.slash" : "bookmark") {
            withAnimation(.smooth) { store.toggleBookmark(chapter, at: chapters.firstIndex(of: chapter) ?? 0, of: named) }
        }
        #if !os(tvOS)
        // Cache Chapter, or Remove from Cache (#3700).
        MangaChapterCacheMenuItems(comic: named, chapter: chapter, chapters: chapters)
        #endif
    }

    #if !os(tvOS)
    /// Chooses a chapter to cache, or unchooses it. Choosing one also anchors a range there (#6539).
    private func choose(_ chapter: MangaChapter) {
        guard var chosen = selection else { return }
        // An already-cached chapter is not selectable: it would only inflate the count.
        if chosen.remove(chapter.id) != nil {
            if selectionAnchor == chapter.id { selectionAnchor = nil }
        } else if ComicDownloadLibrary.shared.item(named, chapter: chapter.id)?.status != .completed {
            chosen.insert(chapter.id)
            selectionAnchor = chapter.id
        }
        selection = chosen
    }

    /// Chooses every chapter from the last one tapped to this one, both ends included (#6539);
    /// already-cached chapters stay out, as when tapped one by one. The anchor stays put, so
    /// long-pressing a farther chapter extends the span from the same start. Under a chapter filter only the chapters
    /// it shows are taken, as Select All does: the hidden ones between would be cached unseen.
    private func selectRange(to chapter: MangaChapter, in list: [MangaChapter]) {
        guard var chosen = selection, let anchor = selectionAnchor,
              let start = list.firstIndex(where: { $0.id == anchor }),
              let end = list.firstIndex(of: chapter) else { return }
        let shown = Set(filtered(list).map(\.id))
        for entry in list[min(start, end)...max(start, end)]
        where shown.contains(entry.id) && ComicDownloadLibrary.shared.item(named, chapter: entry.id)?.status != .completed {
            chosen.insert(entry.id)
        }
        selection = chosen
    }

    /// The chapters of the group shown, as the filter leaves them, which Select All picks.
    private var shownChapters: [MangaChapter] {
        guard let details else { return [] }
        return filtered(details.groups.indices.contains(group) ? details.groups[group].chapters : chapters)
    }

    /// Cache and Select All under the chapters while choosing some.
    @ViewBuilder private var selectionBar: some View {
        if selection != nil {
            MangaChapterSelectionBar(comic: named, chapters: chapters, shown: shownChapters, selection: $selection)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    #endif

    #if os(iOS)
    // MARK: The iPhone's and iPad's page

    /// The iPhone and iPad: the cover itself, sharp and whole, over a glow of its own colours; the title under it (beside
    /// it on an iPad), who made it, one quiet line of status, chapters, source and update day, and a wide Read or Continue
    /// with round plates beside it. The synopsis, tags, bookmarks and chapters follow on the dark page. Nothing sits under
    /// the navigation bar's buttons: the page starts below them.
    private var phonePage: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let wide = width >= 700
            let gutter: CGFloat = wide ? 40 : DiscoverLayout.gutter
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if wide { padHero(width: width) } else { phoneHero(width: width) }
                    Group {
                        if !wide, !synopsisText.isEmpty { synopsis }
                        if let details {
                            tagSection(details.facts)
                            MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
                            chapterList(details, columns: wide ? 2 : 1, gutter: gutter)
                        } else if let failure {
                            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                         action: L10n.text("Try Again")) { Task { await load(fresh: true) } }
                        } else {
                            VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
                        }
                    }
                    .padding(.horizontal, gutter)
                    .frame(maxWidth: wide ? 1100 : Layout.maxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    if let details, !details.recommend.isEmpty {
                        MangaShelfRow(title: L10n.text("Related"), comics: details.recommend)
                    }
                }
                // Clear of the tab bar and the mini player at the end.
                .padding(.bottom, 56)
            }
            .scrollIndicators(.hidden)
            #if DEBUG
            .defaultScrollAnchor(MangaQA.detailAnchor)
            #endif
            // Pull to re-ask the source: chapters are kept for 30 minutes, so a just-updated comic otherwise
            // shows its old chapter list with no way to sync it (#7169).
            .refreshable { await load(fresh: true) }
            .safeAreaInset(edge: .bottom, spacing: 0) { selectionBar }
        }
        .background { MangaDetailBackdrop(image: heroGlow) }
        .environment(\.colorScheme, .dark)
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        .barsColorScheme(.dark)
        .animation(.smooth(duration: 0.3), value: details != nil)
        .task(id: coverURL) { await loadHeroCover() }
    }

    /// The iPhone's hero: the cover centred, then the title, creators and facts under it, centred too, and the actions.
    private func phoneHero(width: CGFloat) -> some View {
        let creators = details?.facts.creators ?? []
        return VStack(spacing: 0) {
            heroCoverArt(width: min(max(width * 0.42, 140), 196)).padding(.top, 8)
            Text(ContentText.display(current.title)).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                .lineLimit(titleExpanded ? nil : 3).minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { withAnimation(.smooth) { titleExpanded.toggle() } }
                .padding(.top, 22)
                .accessibilityAddTraits(.isHeader)
            if showsSubtitle(creators) {
                Text(ContentText.display(current.subtitle)).font(.subheadline).multilineTextAlignment(.center).lineLimit(1).opacity(0.7).padding(.top, 4)
            }
            if !creators.isEmpty {
                creatorLinks(creators, centered: true).font(.subheadline.weight(.semibold)).opacity(0.92).padding(.top, 8)
            }
            factsText.font(.footnote).multilineTextAlignment(.center).lineLimit(2).opacity(0.7).padding(.top, 8)
            actionRow.frame(maxWidth: 520).padding(.top, 22)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, DiscoverLayout.gutter)
        .frame(maxWidth: .infinity)
    }

    /// The iPad's hero, as the Mac's: the cover at the leading edge and everything else beside it, the synopsis too.
    private func padHero(width: CGFloat) -> some View {
        let creators = details?.facts.creators ?? []
        return HStack(alignment: .top, spacing: 36) {
            heroCoverArt(width: min(260, width * 0.26))
            VStack(alignment: .leading, spacing: 0) {
                Text(ContentText.display(current.title)).font(.largeTitle.weight(.bold)).lineLimit(titleExpanded ? nil : 3).minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { withAnimation(.smooth) { titleExpanded.toggle() } }
                    .accessibilityAddTraits(.isHeader)
                if showsSubtitle(creators) {
                    Text(ContentText.display(current.subtitle)).font(.title3).lineLimit(1).opacity(0.7).padding(.top, 4)
                }
                if !creators.isEmpty {
                    creatorLinks(creators, centered: false).font(.headline).opacity(0.92).padding(.top, 10)
                }
                factsText.font(.subheadline).lineLimit(2).opacity(0.7).padding(.top, 8)
                actionRow.frame(maxWidth: 440).padding(.top, 24)
                if !synopsisText.isEmpty { synopsis.frame(maxWidth: 640, alignment: .leading).padding(.top, 24) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 40).padding(.top, 16)
        .frame(maxWidth: 1100).frame(maxWidth: .infinity)
    }

    /// A subtitle that only repeats the author (a Tachiyomi extension sends the author as one) is left out.
    private func showsSubtitle(_ creators: [MangaDetailFacts.Tag]) -> Bool {
        !current.subtitle.isEmpty && current.subtitle != current.title && !creators.contains { $0.value == current.subtitle }
    }

    /// The cover itself at `width`, 2:3, rounded, with a soft shadow: the list's thumbnail at once, the sharper hero
    /// decode over it when in.
    private func heroCoverArt(width: CGFloat) -> some View {
        Color.clear.frame(width: width, height: (width * 1.5).rounded())
            .overlay {
                ZStack {
                    MangaCover(source: comic.sourceKey, url: coverURL)
                    if let heroCover {
                        Image(decorative: heroCover, scale: 1).resizable().scaledToFill().transition(.opacity)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .readerCover(heroZoom, cornerRadius: 12)
            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
            .accessibilityHidden(true)
    }

    /// A wide Read or Continue (where reading stopped under it), the favorite plate, the source switch and Start Over.
    private var actionRow: some View {
        let progress = store.progress(comic)
        let saved = store.isFavorite(comic)
        return HStack(spacing: 10) {
            Button(action: readOn) {
                HStack(spacing: 10) {
                    Image(systemName: "book.fill").font(.system(size: 17, weight: .semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(progress == nil ? L10n.text("Read") : L10n.text("Continue")).font(.headline)
                        if let progress { Text(MangaProgressText.short(progress)).font(.caption.weight(.medium)).opacity(0.6) }
                    }
                    .lineLimit(1)
                }
                .minimumScaleFactor(0.8)
                .foregroundStyle(.black)
                .padding(.horizontal, 18).frame(maxWidth: .infinity).frame(minHeight: 52)
                .background(Capsule().fill(.white))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(details == nil).opacity(details == nil ? 0.6 : 1)
            .accessibilityIdentifier("manga.read")
            Button {
                if !saved { celebrating = true }
                withAnimation(.smooth) { store.toggleFavorite(current) }
            } label: {
                Image(systemName: saved ? "heart.fill" : "heart").font(.system(size: 20))
                    .foregroundStyle(saved ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.white))
                    .contentTransition(.symbolEffect(.replace))
                    // The heart springs when the comic is saved (#4629), as a video's and a song's do.
                    .modifier(HeartCelebration(running: $celebrating, subject: current.id, on: saved, heartSize: 20))
                    .frame(width: 52, height: 52).glassSurface(.regular, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(saved ? L10n.text("Saved") : L10n.text("Favorite"))
            .accessibilityAddTraits(saved ? .isSelected : [])
            .accessibilityIdentifier("manga.favorite")
            if store.visibleSources.contains(where: { $0.key != comic.sourceKey }) {
                sourceSwitchMenu
                    .labelStyle(.iconOnly)
                    .font(.system(size: 18, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).glassSurface(.regular, in: Circle()).contentShape(Circle())
                    .buttonStyle(.plain)
            }
            if progress != nil, !chapters.isEmpty {
                Button { read(at: 0, page: 0) } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 18, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 52, height: 52).glassSurface(.regular, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Start Over"))
                .accessibilityIdentifier("manga.startOver")
            }
        }
    }

    private var synopsisText: String { current.description.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Four lines with room between them, and More for the rest.
    private var synopsis: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(synopsisText).font(.subheadline).lineSpacing(4).foregroundStyle(.white.opacity(0.82))
                .lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
            if !expanded, synopsisText.count > 80 {
                Text(L10n.text("More")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.smooth) { expanded.toggle() } }
        .accessibilityIdentifier("manga.synopsis")
    }
    #endif

    #if os(macOS)
    // MARK: The Mac's page

    /// The Mac, as its video pages: the cover's colours from the window's top edge under the toolbar; at the hero's foot
    /// the cover with the title beside it, Read or Continue with round plates under it, and the blurb and tags beside
    /// them. The chapters and related comics follow on a dark page.
    private var macPage: some View {
        GeometryReader { geometry in
            let height = MacHeroMetrics.height(for: geometry.size)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    macHero(height: height, width: geometry.size.width)
                    Group {
                        if let details {
                            MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
                            chapterList(details, columns: geometry.size.width > 1250 ? 3 : 2, gutter: MacHeroMetrics.gutter)
                        } else if let failure {
                            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                         action: L10n.text("Try Again")) { Task { await load(fresh: true) } }
                        } else {
                            VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
                        }
                    }
                    .padding(.horizontal, MacHeroMetrics.gutter)
                    if let details, !details.recommend.isEmpty { macRelated(details.recommend) }
                }
                .padding(.bottom, 40)
            }
            // From the window's top edge: the picture runs on under the toolbar, as the video page's.
            .ignoresSafeArea(edges: .top)
            .macHeroScroll(heroHeight: height, past: $macPastHero)
            .safeAreaInset(edge: .bottom, spacing: 0) { selectionBar }
        }
        .background { MangaPageBackground(image: heroCover) }
        .environment(\.colorScheme, .dark)
        .navigationTitle(macPastHero ? current.title : "")
        .artUnderToolbar(titled: macPastHero)
        .animation(.smooth(duration: 0.3), value: details != nil)
        .task(id: coverURL) { await loadHeroCover() }
    }

    private func macHero(height: CGFloat, width: CGFloat) -> some View {
        let blurb = current.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return MacVideoHero(height: height, width: width, backdrop: nil, backdropImage: heroCover, art: heroCover) {
            VStack(alignment: .leading, spacing: 8) {
                    Text(ContentText.display(current.title)).font(.system(size: 36, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                        .frame(maxWidth: 760, alignment: .leading).textSelection(.enabled)
                        .shadow(color: .black.opacity(0.4), radius: 10)
                    if !current.subtitle.isEmpty {
                        Text(current.subtitle).font(.system(size: 16, weight: .medium)).lineLimit(1).opacity(0.85)
                    }
                if let creators = details?.facts.creators, !creators.isEmpty {
                    creatorLinks(creators, centered: false).font(.system(size: 15, weight: .semibold)).opacity(0.9)
                }
                factsText.font(.system(size: 14, weight: .medium)).lineLimit(1).opacity(0.75)
            }
        } actions: {
            macActions
        } side: {
            VStack(alignment: .leading, spacing: 16) {
                if !blurb.isEmpty { MacHeroSynopsis(text: blurb, lines: 4) }
                if let details { tagSection(details.facts) }
            }
        }
    }

    /// Read, or Continue where reading stopped (and where that is), as wide as the plates under it.
    private var macActions: some View {
        let progress = store.progress(comic)
        let saved = store.isFavorite(comic)
        return VStack(alignment: .leading, spacing: 18) {
            Button(action: readOn) {
                HStack(spacing: 8) {
                    Image(systemName: "book.fill")
                    Text(progress == nil ? L10n.text("Read") : L10n.text("Continue"))
                    if let progress { Text(MangaProgressText.short(progress)).fontWeight(.medium).opacity(0.7) }
                }
                .font(.headline).lineLimit(1).frame(maxWidth: .infinity)
            }
            .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
            .disabled(details == nil)
            .accessibilityIdentifier("manga.read")
            HStack(alignment: .top, spacing: 6) {
                MacPlate(symbol: "heart", caption: saved ? L10n.text("Saved") : L10n.text("Favorite"), on: saved, id: "manga.favorite") {
                    withAnimation(.smooth) { store.toggleFavorite(current) }
                }
                sourceSwitchMenu.controlButton().appControlSize(.large)
                // The Mac has no pull to refresh: the chapters are asked again here, or with Command-R (#7538).
                MacPlate(symbol: "arrow.clockwise", caption: L10n.text("Refresh"), id: "manga.refresh") {
                    Task { await load(fresh: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(details == nil)
                if progress != nil, !chapters.isEmpty {
                    MacPlate(symbol: "arrow.counterclockwise", caption: L10n.text("Start Over"), id: "manga.startOver") {
                        read(at: 0, page: 0)
                    }
                }
            }
        }
    }

    private func macRelated(_ comics: [MangaComic]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Related")).font(.headline).padding(.horizontal, MacHeroMetrics.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(comics) { MangaComicLink(comic: $0).frame(width: MangaLayout.cardWidth) }
                }
                .padding(.horizontal, MacHeroMetrics.gutter)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }

    #endif

    /// The cover at the size the hero shows it (larger than the 480 px thumbnails the cover cache keeps).
    private func loadHeroCover() async {
        var decoded: CGImage?
        if !coverURL.isEmpty, let data = try? await MangaImages.shared.data(source: comic.sourceKey, url: coverURL, kind: .cover) {
            decoded = await MangaDecodeGate.shared.decode(foreground: true) { MangaImages.bitmap(data, width: 1100) }
        }
        #if os(tvOS)
        if decoded == nil, details != nil, !Task.isCancelled { decoded = NovelPlainCover.board(for: current.title) }
        #endif
        guard !Task.isCancelled, let decoded else { return }
        #if os(tvOS)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = decoded }
        #else
        let glow = MangaDetailBackdrop.glow(decoded)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = decoded; heroGlow = glow }
        #endif
    }

    private func open(_ chapter: MangaChapter, last: Bool) {
        guard let index = chapters.firstIndex(of: chapter) else { return }
        read(at: index, page: last ? store.progress(comic)?.page ?? 0 : 0)
    }
}

#if !os(tvOS)
/// Under the comic page on the Mac, iPhone and iPad: near black, tinted by a blur of the cover.
struct MangaPageBackground: View {
    let image: CGImage?
    var body: some View {
        ZStack {
            Color(white: 0.05)
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .blur(radius: 90, opaque: true).saturation(1.2).opacity(0.28)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
#endif

#if os(iOS)
/// The picture at the top of the iPhone's comic page, as Discover's title page: the cover across the screen from its top
/// edge, darker toward the title over its foot, which fades into the page. On an iPad, too wide to fill with a portrait
/// cover, the cover stands whole over a blur of itself.
struct MangaPhoneCover: View {
    let image: CGImage?
    let height: CGFloat
    let fills: Bool
    var body: some View {
        Color.clear.frame(height: height)
            .overlay(alignment: .top) {
                if let image {
                    if fills {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(height: height, alignment: .top)
                    } else {
                        ZStack {
                            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                                .blur(radius: 60, opaque: true).saturation(1.2).opacity(0.7)
                            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                                .padding(.top, 90).padding(.bottom, height * 0.36)
                        }
                        .frame(height: height)
                    }
                }
            }
            .overlay {
                ZStack {
                    // The status bar and Back stay readable over a light cover.
                    LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.2)],
                                   startPoint: .top, endPoint: .bottom)
                    LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.55), location: 0.7),
                                           .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .animation(.easeInOut(duration: 0.4), value: image != nil)
            .accessibilityHidden(true)
    }
}
#endif

/// The comic's bookmarked chapters (#3721), above its chapter list: one tap opens the chapter, a long press takes the
/// bookmark away. Nothing shows without any.
private struct MangaBookmarkList: View {
    let comic: MangaComic
    let chapters: [MangaChapter]
    let open: (Int) -> Void
    @State private var store = MangaStore.shared

    var body: some View {
        // In the chapters' order, as the list under them.
        let bookmarks = store.bookmarks(of: comic).sorted { (index($0) ?? .max) < (index($1) ?? .max) }
        if !bookmarks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                #if os(tvOS)
                SectionHeader(title: L10n.text("Bookmarks"))
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(bookmarks) { bookmark in
                        item(bookmark)
                            .contextMenu {
                                Button(L10n.text("Remove Bookmark"), menuIcon: "bookmark.slash", role: .destructive) {
                                    withAnimation(.smooth) { store.removeBookmark(bookmark) }
                                }
                            }
                    }
                }
                #else
                Text(L10n.text("Bookmarks")).font(.title3.weight(.bold))
                // Small chips, as the tags: a bookmark is a way in, not another chapter list.
                MangaFlow(spacing: 8) {
                    ForEach(bookmarks) { bookmark in
                        item(bookmark)
                            .contextMenu {
                                Button(L10n.text("Remove Bookmark"), menuIcon: "bookmark.slash", role: .destructive) {
                                    withAnimation(.smooth) { store.removeBookmark(bookmark) }
                                }
                            }
                    }
                }
                #endif
            }
            #if os(tvOS)
            .tvFocusSection()
            #endif
        }
    }

    /// The chapter by its ID, or where it was if the source renamed its chapters since.
    private func index(_ bookmark: MangaLibrary.Bookmark) -> Int? {
        chapters.firstIndex { $0.id == bookmark.chapterID } ?? (chapters.indices.contains(bookmark.chapterIndex) ? bookmark.chapterIndex : nil)
    }

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: 320), spacing: 8)]
    private func item(_ bookmark: MangaLibrary.Bookmark) -> some View {
        Chip(title: bookmark.chapterTitle, fill: true, symbol: "bookmark.fill") { if let index = index(bookmark) { open(index) } }
            .disabled(chapters.isEmpty)
    }
    #else
    private func item(_ bookmark: MangaLibrary.Bookmark) -> some View {
        Button { if let index = index(bookmark) { open(index) } } label: {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Brand.accent)
                Text(bookmark.chapterTitle).lineLimit(1)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12).frame(height: 32)
            .background(Capsule().fill(Color.white.opacity(0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("%@, bookmarked", bookmark.chapterTitle))
    }
    #endif

}

#if !os(tvOS)
/// Under the iPhone's and iPad's comic page: near black, with the cover's colours glowing down from the top. The glow is
/// the cover shrunk to a dozen pixels and stretched: as soft as a blur, with no blur to draw while the page scrolls
/// over it.
struct MangaDetailBackdrop: View {
    let image: CGImage?

    /// The cover shrunk to 12 × 18 pixels: stretched over the screen it is only its colours.
    static func glow(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: 12, height: 18, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 12, height: 18))
        return context.makeImage()
    }
    var body: some View {
        ZStack(alignment: .top) {
            Color(white: 0.05)
            if let image {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: proxy.size.width, height: proxy.size.height * 0.8, alignment: .top)
                        .clipped()
                        .overlay(Color.black.opacity(0.4))
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.35),
                                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// A tag on the comic page: a small, quiet capsule, so a dozen tags read as one set rather than a row of buttons.
struct MangaTagChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.medium)).lineLimit(1)
            .foregroundStyle(.primary)
            .padding(.horizontal, 11).frame(minHeight: 28)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.09)))
            .contentShape(Capsule())
    }
}

/// How a chapter run is laid out on the comic page.
enum MangaChapterLayout {
    /// Titles that are only numbers or as short ("1", "12.5", "第3话"), with no upload days to show: a grid of number tiles
    /// says it all in a fraction of a list's height.
    static func numbersOnly(_ chapters: [MangaChapter], dates: [String: Date]) -> Bool {
        guard !chapters.isEmpty else { return false }
        if !dates.isEmpty, chapters.contains(where: { dates[$0.id] != nil }) { return false }
        return chapters.allSatisfy { $0.title.count <= 5 }
    }
}

/// A chapter's upload day under its title: "2 days ago" in the last week, a date before that.
@MainActor enum MangaChapterDate {
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()
    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    static func text(_ date: Date, now: Date = Date()) -> String {
        let age = now.timeIntervalSince(date), locale = L10n.locale
        if relative.locale != locale { relative.locale = locale; day.locale = locale }
        if age >= 0, age < 7 * 86_400 { return relative.localizedString(for: date, relativeTo: now) }
        return day.string(from: date)
    }
}
#endif

extension MangaComic {
    /// The details' copy, keeping what the list knew when the details leave it out.
    func merged(_ list: MangaComic) -> MangaComic {
        var comic = self
        if comic.title.isEmpty { comic.title = list.title }
        if comic.cover.isEmpty { comic.cover = list.cover }
        if comic.subtitle.isEmpty { comic.subtitle = list.subtitle }
        return comic
    }
}

/// A tapped tag: the source's `comic.onClickTag` decides where it leads (a category, usually);
/// a source without the handler keeps the plain tag search this used to hard-code.
struct MangaTagResults: View {
    let source: String
    let namespace: String
    let tag: String
    @State private var jump: MangaJump?
    @State private var resolved = false
    var body: some View {
        Group {
            if let jump {
                MangaJumpView(source: source, jump: jump, title: tag)
            } else if resolved {
                MangaSourceResults(source: source, keyword: tag)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            jump = await MangaRuntime.shared.clickTag(source, namespace: namespace, tag: tag)
            resolved = true
        }
    }
}
