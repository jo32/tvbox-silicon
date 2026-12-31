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

extension MangaReading {
    /// Where reading goes on in `comic`, or its start.
    @MainActor init(_ details: MangaDetails, of comic: MangaComic) {
        // Progress is recorded under the merged comic the reader opened, so look there first; and when a
        // source hands back new chapter ids, fall back to the saved chapter index instead of starting over.
        let named = details.comic.merged(comic), store = MangaStore.shared, progress = store.progress(named) ?? store.progress(comic)
        let index = progress.flatMap { progress in details.chapters.firstIndex { $0.id == progress.chapterID } ?? (details.chapters.indices.contains(progress.chapterIndex) ? progress.chapterIndex : nil) }
        self.init(comic: named, chapters: details.chapters, chapter: index ?? 0, page: index == nil ? 0 : progress?.page ?? 0, part: index == nil ? nil : progress?.part, groupEnds: details.groupEnds)
    }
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
    @State private var group = 0
    /// The hero's title in full: a long one stops at three lines until tapped.
    @State private var titleExpanded = false
    #if !os(tvOS)
    @State private var tagsOpen = false
    /// The tags don't fit on their one line.
    @State private var tagsFold = false
    #endif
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
    /// The cover, loaded once for the hero.
    @State private var heroCover: CGImage?
    #if !os(tvOS)
    /// The cover at a dozen pixels: drawn screen-wide it is the page's glow, a blur that costs nothing to draw.
    @State private var heroGlow: CGImage?
    /// Its colour, for the page and Read.
    @State private var heroTint: MangaTint?
    @Environment(\.colorScheme) private var scheme
    #endif

    var body: some View {
        page
            .modifier(MangaNoticeBanner())
            .task { if details == nil { await load() } }
            #if os(macOS)
            .onChange(of: reading?.id) { _, _ in
                if let reading { openRoute?(Route(cover: heroZoom) { AnyView(MangaReaderView(reading: reading)) }); self.reading = nil }
            }
            #else
            .fullScreenCover(item: $reading) {
                MangaReaderView(reading: $0).interactiveDismissDisabled().grows(from: heroZoom).environment(\.coverZoomSpace, covers)
            }
            #endif
    }

    #if !os(tvOS)
    private var page: some View { bookPage }
    #else
    /// Apple TV, as the book page: the book beside its title, facts, description, buttons and tags, over a blur of the
    /// cover, then the chapters. One title, which scrolls away with its hero:
    /// a second one pinned over it cut through it (QA, 12-22).
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                hero
                VStack(alignment: .leading, spacing: 56) {
                    if let details {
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
        // Progress is recorded under the merged comic the reader opened, so look there first; and when a
        // source hands back new chapter ids, fall back to the saved chapter index instead of starting over.
        let progress = store.progress(named) ?? store.progress(comic)
        if let progress, let index = chapters.firstIndex(where: { $0.id == progress.chapterID })
            ?? (chapters.indices.contains(progress.chapterIndex) ? progress.chapterIndex : nil)
            ?? (chapters.isEmpty ? 0 : nil) {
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
        TVBookHero(cover: heroCover, title: current.title, chapters: chapters.count) {
            Text(ContentText.display(current.title)).font(.system(size: 60, weight: .bold, design: .serif)).lineLimit(2).minimumScaleFactor(0.6)
                .shadow(color: .black.opacity(0.4), radius: 12)
            factsLine.font(.callout.weight(.medium)).lineLimit(1)
            BangumiLine(book: .init(current))
            if !current.description.isEmpty {
                Text(ContentText.display(current.description.trimmingCharacters(in: .whitespacesAndNewlines))).font(.callout).lineSpacing(4).lineLimit(3)
                    .opacity(0.85).frame(maxWidth: 1150, alignment: .leading)
            }
            tvActions.padding(.top, 14)
            if let details, details.tags.contains(where: { MangaTagKind($0.name) != .status }) { tags(details).padding(.top, 10) }
        }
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
    /// The comic's tags on one line, with a chevron that opens them all (a tap on one still goes where the source sends it,
    /// #8152). Opened, a group the page doesn't know (a hentai site's "female", "parody") has its name over its chips.
    /// Authors, artists and the status are in the heading, not here.
    @ViewBuilder private func tagSection(_ facts: MangaDetailFacts) -> some View {
        let all = facts.genres.map { ($0.namespace, $0.value) } + facts.groups.flatMap { group in group.values.map { (group.name, $0) } }
        if !all.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 16) {
                    if tagsOpen {
                        if !facts.genres.isEmpty {
                            MangaFlow(spacing: 8) { ForEach(facts.genres, id: \.self) { tagChip($0.namespace, $0.value) } }
                        }
                        ForEach(Array(facts.groups.enumerated()), id: \.offset) { _, group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(ContentText.display(group.name)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                                MangaFlow(spacing: 8) { ForEach(group.values, id: \.self) { tagChip(group.name, $0) } }
                            }
                        }
                    } else {
                        MangaFlow(spacing: 8) { ForEach(Array(all.prefix(14).enumerated()), id: \.offset) { _, tag in tagChip(tag.0, tag.1) } }
                            .onGeometryChange(for: Bool.self) { $0.size.height > 40 } action: { tagsFold = $0 }
                            .frame(height: 28, alignment: .top).clipped()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Its room is kept while everything fits, or the line would change with it.
                let folds = tagsOpen || tagsFold || all.count > 14 || !facts.groups.isEmpty
                if all.count > 3 {
                    Button { withAnimation(ContinuousMotion.settle) { tagsOpen.toggle() } } label: {
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(tagsOpen ? 180 : 0))
                            .frame(width: 32, height: 28).background(Capsule().fill(Color.primary.opacity(0.09))).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text(tagsOpen ? "Show Less" : "Show All"))
                    .accessibilityIdentifier("manga.tags.more")
                    .opacity(folds ? 1 : 0).disabled(!folds).accessibilityHidden(!folds)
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

    private func creatorNames(_ creators: [MangaDetailFacts.Tag]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(creators.prefix(4).enumerated()), id: \.offset) { index, creator in
                RouteLink { MangaTagResults(source: comic.sourceKey, namespace: creator.namespace, tag: creator.value) } label: {
                    Text(ContentText.display(creator.value)) + Text(index < min(creators.count, 4) - 1 ? "," : "")
                }
                .buttonStyle(.plain)
                .lineLimit(1)
            }
        }
        .accessibilityIdentifier("manga.creators")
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
    @ViewBuilder private func chapterList(_ details: MangaDetails, wide: Bool = false, columns: Int = 1, gutter: CGFloat = 0) -> some View {
        let progress = store.progress(comic)
        VStack(alignment: .leading, spacing: 14) {
            chapterHeader(details, wide: wide)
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
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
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
                } else if wide {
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
                                        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 46).padding(.trailing, 14)
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.06)))
                }
            }
        }
    }

    /// "Chapters 8", and at the trailing end the order, the filter and the cache menu as one set of small round buttons.
    private func chapterHeader(_ details: MangaDetails, wide: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(details.isSingle ? L10n.text("Pages") : L10n.text("Chapters")).font(wide ? .system(size: DiscoverLayout.heading, weight: .semibold) : .title3.weight(.bold))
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
                            .foregroundStyle(on ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(on ? Color.primary : Color.primary.opacity(0.09)))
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
            // A card has its mark at the end: before the title it left a hole in every chapter without one.
            if !card || chosen != nil {
                ZStack {
                    if let chosen {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.body)
                            .foregroundStyle(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    } else if last {
                        Image(systemName: "book.fill").font(.footnote.weight(.semibold))
                    } else if read {
                        Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title).font(.subheadline.weight(last ? .semibold : .regular))
                    .foregroundStyle(read && !last ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(note == nil ? 2 : 1)
                if let note { Text(note).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if bookmarked { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Brand.accent) }
            MangaChapterCacheBadge(comic: comic, chapter: chapter.id)
            if card, chosen == nil {
                if last { Image(systemName: "book.fill").font(.footnote.weight(.semibold)) }
                else if read { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tertiary) }
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 52)
        .background {
            if last || card {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(last ? 0.13 : 0.06))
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
            .foregroundStyle(last ? AnyShapeStyle(.background) : AnyShapeStyle(.primary.opacity(read ? 0.38 : 0.95)))
            .padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(last ? Color.primary : Color.primary.opacity(chosen == true ? 0.24 : read ? 0.05 : 0.1)))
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
                        .foregroundStyle(last ? AnyShapeStyle(.background) : chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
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
        switch chapterFilter {
        case "unread":
            return shown.filter { !store.isChapterRead($0, of: comic) }
        case "cached":
            #if os(tvOS)
            return shown
            #else
            return shown.filter { ComicDownloadLibrary.shared.item(comic, chapter: $0.id)?.status == .completed }
            #endif
        case "bookmarked":
            return shown.filter { store.isBookmarked($0.id, of: comic) }
        default:
            return shown
        }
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
            withAnimation(.smooth) { chapterFilter = "all" }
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

    #if !os(tvOS)
    // MARK: The title page

    /// iPhone, iPad and Mac: the comic as a book standing in space on a page washed in its cover's colour, light or dark as
    /// the system is. The title, who made it, its source and where it stands follow; then Read in the cover's colour with
    /// the chapter, favorite and cache buttons in one glass group, the source's numbers, the tags, what it is about, and
    /// the chapters. A wide window has the book beside its words, and one leading edge from the book to the
    /// chapters and the related comics (`BookPageHero`).
    private var bookPage: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let wide = BookPage.isWide(width)
            wholePage(wide: wide) { ScrollViewReader { reader in
                ScrollView {
                    #if os(iOS)
                    if failure != nil, details == nil, PlayerLayoutLibrary.shared.redraws(.comic) != nil { chapterPart(wide: false, columns: 1).padding(.horizontal, DiscoverLayout.gutter) }
                    LayoutDetail(page: .comic, title: layoutTitle, items: layoutChapters, wide: wide, open: { open(chapters[$0], last: store.progress(comic)?.chapterID == chapters[$0].id) }, read: { if details != nil { readOn() } },
                                 part: { layoutPart($0, size: $1, width: width, reader: reader) }) {
                                     LayoutSections(page: .comic, wide: wide, title: layoutTitle, part: { layoutSection($0, geometry.size, reader) ?? layoutPart($0, size: $1, width: width, reader: reader) }) { blocks(geometry.size, reader) }
                                         .padding(.bottom, LayoutSections<EmptyView>.arranges(.comic) ? 56 : 0)
                                 }
                    #else
                    blocks(geometry.size, reader)
                    #endif
                }
                .scrollIndicators(.hidden)
                #if DEBUG
                .defaultScrollAnchor(MangaQA.detailAnchor)
                #endif
                #if os(macOS)
                .macHeroScroll(heroHeight: 420, past: $macPastHero)
                #else
                // Pull to re-ask the source: chapters are kept for 30 minutes, so a just-updated comic otherwise
                // shows its old chapter list with no way to sync it (#7169).
                .refreshable { await load(fresh: true) }
                #endif
                .safeAreaInset(edge: .bottom, spacing: 0) { selectionBar }
                .onAppear { if selection != nil { Task { try? await Task.sleep(for: .seconds(0.1)); withAnimation(.smooth) { reader.scrollTo(Self.chaptersID, anchor: .top) } } } }
            } }
        }
        .background { MangaTitleBackdrop(glow: heroGlow, tint: heroTint) }
        #if os(macOS)
        .navigationTitle(macPastHero ? current.title : "")
        .bandlessToolbar()
        #else
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { moreMenu } }
        .animation(.smooth(duration: 0.3), value: details != nil)
        .task(id: coverURL + (details == nil ? "" : "|")) { await loadHeroCover() }
    }

    /// The page as a layout project's scene, but for choosing chapters.
    private func wholePage<Page: View>(wide: Bool, @ViewBuilder _ page: @escaping () -> Page) -> some View {
        #if os(iOS)
        LayoutWhole(page: .comic, gives: selection != nil, book: heroZoom, away: reading != nil, title: layoutTitle, items: layoutChapters, related: layoutRelated, wide: wide, more: { layoutRows(from: $0) },
                    open: { if chapters.indices.contains($0) { open(chapters[$0], last: store.progress(comic)?.chapterID == chapters[$0].id) } },
                    does: ["read": { if details != nil { readOn() } }, "retry": { Task { await load(fresh: true) } }, "favorite": { if !store.isFavorite(comic) { celebrating = true }; store.toggleFavorite(current) }, "select": { if details != nil { withAnimation(.smooth) { selection = [] } } }], standard: page)
        #else
        page()
        #endif
    }

    private func blocks(_ size: CGSize, _ reader: ScrollViewProxy) -> some View {
        let width = size.width, wide = BookPage.isWide(width)
        return VStack(alignment: .leading, spacing: wide ? 40 : 26) {
            if wide { wideHero(size, reader) } else { tallHero(width: width, reader: reader) }
            chapterBlock(width)
            if let details, !details.recommend.isEmpty {
                MangaShelfRow(title: L10n.text("Related"), comics: details.recommend, gutter: BookPage.margin(width))
            }
        }
        // Clear of the tab bar and the mini player at the end.
        .padding(.bottom, 56)
    }
    private func wideHero(_ size: CGSize, _ reader: ScrollViewProxy) -> some View {
        BookPageHero(page: size, facts: factTable) { book(width: $0) } words: {
            let table = BookPage.hasFacts(size, factTable)
            heading(wide: true, standing: !table)
            actionRow(reader).frame(maxWidth: 460).padding(.top, 22)
            about(wide: true, stats: !table).frame(maxWidth: BookPage.prose, alignment: .leading).padding(.top, 22)
        }
    }
    @ViewBuilder private func chapterBlock(_ width: CGFloat) -> some View {
        if BookPage.isWide(width) {
            VStack(alignment: .leading, spacing: 30) {
                chapterPart(wide: true, columns: max(2, min(5, Int((width - BookPage.margin(width) * 2) / 270))))
            }
            .padding(.horizontal, BookPage.margin(width))
        } else {
            chapterPart(wide: false, columns: 1)
                .padding(.horizontal, DiscoverLayout.gutter)
                .frame(maxWidth: Layout.maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }

    #if os(iOS)
    /// The sections of the page as it is, for a script whose base is standard.
    private func layoutSection(_ name: String, _ size: CGSize, _ reader: ScrollViewProxy) -> AnyView? {
        let width = size.width, gutter = DiscoverLayout.gutter
        switch name {
        case "top": return AnyView(BookPage.isWide(width) ? AnyView(wideHero(size, reader)) : AnyView(tallHero(width: width, reader: reader)))
        case "book": return AnyView(tallBook(width).padding(.horizontal, gutter))
        case "heading": return AnyView(heading(wide: false, standing: true).padding(.horizontal, gutter))
        case "actions": return AnyView(actionRow(reader).padding(.top, 18).padding(.horizontal, gutter))
        case "about": return AnyView(about(wide: false, stats: true).padding(.top, 20).padding(.horizontal, gutter))
        case "chapters": return AnyView(chapterBlock(width))
        case "related": return details.flatMap { $0.recommend.isEmpty ? nil : AnyView(MangaShelfRow(title: L10n.text("Related"), comics: $0.recommend, gutter: BookPage.margin(width))) }
        default: return nil
        }
    }
    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    private var layoutTitle: PageData.Title {
        let facts = details?.facts, author = facts?.creators.map(\.value).joined(separator: ", ") ?? ""
        return .init(name: ContentText.display(current.title), overview: ContentText.display(synopsisText), kind: "comic", source: ContentText.display(store.name(of: comic.sourceKey)),
                     rating: current.stars.flatMap { $0 > 0 ? $0 : nil }, poster: URL(string: coverURL), author: ContentText.display(author.isEmpty ? current.subtitle : author), count: details == nil ? nil : chapters.count,
                     status: facts?.status.map { MangaStatus.text($0.value) } ?? "",
                     tags: details?.tags.filter { MangaTagKind($0.name) != .status }.flatMap(\.values).prefix(20).map { ContentText.display($0) } ?? [], place: store.progress(comic).map { MangaProgressText.short($0) } ?? "", comic: comic.sourceKey, saved: store.isFavorite(comic),
                     busy: continuesReading && details == nil && failure == nil, failed: details == nil ? failure ?? "" : "")
    }
    private var layoutRelated: [PageData.Volume] {
        (details?.recommend ?? []).prefix(20).map { one in
            .init(id: one.identity, name: ContentText.display(one.title), author: ContentText.display(one.subtitle), poster: URL(string: one.cover), comic: one.sourceKey, open: { openRoute?(Route { AnyView(MangaDetailView(comic: one)) }) })
        }
    }
    private var layoutChapters: [PageData.Row] { layoutRows(from: 0) }
    private func layoutRows(from: Int) -> [PageData.Row] {
        let place = store.progress(comic)?.chapterID
        return chapters.dropFirst(from).prefix(PageData.mostRows).map { .init(name: ContentText.display($0.title), read: store.isChapterRead($0, of: comic), current: $0.id == place) }
    }
    /// The page's blocks by the names a script has for them, without margins of their own.
    private func layoutPart(_ name: String, size: CGFloat?, width: CGFloat, reader: ScrollViewProxy) -> AnyView? {
        switch name {
        case "Book": AnyView(book(width: size ?? min(max(width * 0.46, 150), 210)).padding(.bottom, 20))
        case "Heading": AnyView(heading(wide: false, standing: true).frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": AnyView(actionRow(reader))
        case "Facts": details.flatMap { stats($0.facts).isEmpty ? nil : AnyView(statRow(stats($0.facts))) }
        case "Genres", "Tags": details.map { AnyView(tagSection($0.facts)) }
        case "Overview": synopsisText.isEmpty ? nil : AnyView(FoldingText(text: ContentText.display(synopsisText), font: .subheadline).frame(maxWidth: .infinity, alignment: .leading))
        case "Bookmarks": details == nil ? nil : AnyView(MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) })
        case "Chapters":
            if let details {
                AnyView(chapterList(details, wide: BookPage.isWide(width), columns: max(2, min(5, Int((width - 40) / 270)))).id(Self.chaptersID))
            } else { failure == nil ? AnyView(chapterPart(wide: false, columns: 1)) : nil }
        case "Related": details.flatMap { $0.recommend.isEmpty ? nil : AnyView(MangaShelfRow(title: L10n.text("Related"), comics: $0.recommend, gutter: DiscoverLayout.gutter)) }
        default: nil
        }
    }
    #endif
    private static let chaptersID = "chapters"

    /// The bookmarks and the chapters, or why there are none yet.
    @ViewBuilder private func chapterPart(wide: Bool, columns: Int) -> some View {
        if let details {
            MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
            chapterList(details, wide: wide, columns: columns, gutter: wide ? 0 : DiscoverLayout.gutter).id(Self.chaptersID)
        } else if let failure {
            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                         action: L10n.text("Try Again")) { Task { await load(fresh: true) } }
        } else {
            VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
        }
    }

    /// What the page offers beyond reading: refresh, the same comic elsewhere, from the start again.
    private var moreMenu: some View {
        Menu {
            Button(L10n.text("Refresh"), menuIcon: "arrow.clockwise") { Task { await load(fresh: true) } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(details == nil)
                .accessibilityIdentifier("manga.refresh")
            if store.visibleSources.contains(where: { $0.key != comic.sourceKey }) { sourceSwitchMenu }
            if store.progress(comic) != nil, !chapters.isEmpty {
                Button(L10n.text("Start Over"), menuIcon: "arrow.counterclockwise") { read(at: 0, page: 0) }
                    .accessibilityIdentifier("manga.startOver")
            }
        } label: { Image(systemName: "ellipsis") }
        .menuIndicator(.hidden)
        .accessibilityLabel(L10n.text("More"))
        .accessibilityIdentifier("manga.more")
    }

    private func book(width: CGFloat) -> some View {
        MangaBook3D(cover: heroCover ?? MangaCoverCache.shared.image(comic.sourceKey + "\n" + coverURL), title: current.title, synopsis: ContentText.display(synopsisText), width: width, chapters: chapters.count, swingsIn: swingsIn)
            #if os(iOS)
            // The zoom keeps only what is inside its frame: room for the turned book's corners and its shadow.
            .padding(44)
            .readerCover(heroZoom, cornerRadius: 0)
            .padding(-44)
            #elseif os(macOS)
            .modifier(MacBookCover(reader: heroZoom, picture: heroCover ?? MangaCoverCache.shared.image(comic.sourceKey + "\n" + coverURL)))
            #endif
            .simultaneousGesture(TapGesture().onEnded { if details != nil { readOn() } })
    }

    private func tallBook(_ width: CGFloat) -> some View {
        book(width: min(max(width * 0.46, 150), 210)).frame(maxWidth: .infinity).padding(.top, 14).padding(.bottom, 34)
    }
    private func tallHero(width: CGFloat, reader: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tallBook(width)
            heading(wide: false, standing: true)
            actionRow(reader).padding(.top, 18)
            about(wide: false, stats: true).padding(.top, 20)
        }
        .padding(.horizontal, DiscoverLayout.gutter)
    }

    /// The title, then a line each for who made it, its source, and where it stands.
    private func heading(wide: Bool, standing showsStanding: Bool) -> some View {
        let creators = details?.facts.creators ?? []
        // A wide page has room for who made it and its source side by side.
        let line = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
        return VStack(alignment: .leading, spacing: wide ? 9 : 7) {
            Text(ContentText.display(current.title)).font(wide ? BookPage.title : .title.weight(.bold)).lineLimit(titleExpanded ? nil : 3).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture { withAnimation(.smooth) { titleExpanded.toggle() } }
                #if os(macOS)
                .textSelection(.enabled)
                #endif
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 3)
            if showsSubtitle(creators), !creators.isEmpty, wide { Text(ContentText.display(current.subtitle)).lineLimit(1).foregroundStyle(.secondary) }
            line {
                if !creators.isEmpty {
                    // Side by side, the names on one line at their own width: a flow takes all there is.
                    fact("person") { if wide { creatorNames(creators) } else { creatorLinks(creators, centered: false) } }
                } else if showsSubtitle(creators) {
                    fact("person") { Text(ContentText.display(current.subtitle)).lineLimit(1) }
                }
                if showsSubtitle(creators), !creators.isEmpty, !wide { Text(ContentText.display(current.subtitle)).lineLimit(1).foregroundStyle(.secondary) }
                if showsStanding { fact("globe") { Text(ContentText.display(store.name(of: comic.sourceKey))).lineLimit(1) } }
            }
            if showsStanding { standing.lineLimit(2).foregroundStyle(.secondary) }
            BangumiLine(book: .init(current))
        }
        .font(wide ? BookPage.facts : .subheadline)
    }

    private func fact(_ symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
            content()
        }
    }

    /// "Ongoing · 159 chapters · 12 unread · updated…", the status with its coloured dot.
    private var standing: Text {
        var parts: [String] = []
        if let details, !details.isSingle, !chapters.isEmpty {
            parts.append(L10n.text("%lld Chapters", chapters.count))
            let unread = chapters.filter { !store.isChapterRead($0, of: comic) }.count
            if unread > 0, unread < chapters.count { parts.append(L10n.text("%lld unread", unread)) }
        }
        if let update = details?.updateTime, !update.isEmpty { parts.append(L10n.text("Updated %@", update)) }
        let rest = Text(parts.isEmpty ? " " : parts.joined(separator: " · "))
        guard let status = details?.facts.status else { return rest }
        return Text(Image(systemName: "circle.fill")).font(.system(size: 7)).foregroundStyle(Self.statusColor(MangaStatus(status.value)))
            + Text(" ") + Text(MangaStatus.text(status.value)).fontWeight(.semibold) + Text(parts.isEmpty ? "" : "  ·  ") + rest
    }

    /// The same and the source's numbers, for a wide page's table.
    private var factTable: [BookFact] {
        guard let details else { return [] }
        var table = [BookFact(name: L10n.text("Source"), value: ContentText.display(store.name(of: comic.sourceKey)))]
        if let status = details.facts.status { table.append(.init(name: L10n.text("Status"), value: MangaStatus.text(status.value), dot: Self.statusColor(MangaStatus(status.value)))) }
        if !details.isSingle, !chapters.isEmpty {
            table.append(.init(name: L10n.text("Chapters"), value: "\(chapters.count)"))
            let unread = chapters.filter { !store.isChapterRead($0, of: comic) }.count
            if unread < chapters.count { table.append(.init(name: L10n.text("Unread"), value: "\(unread)")) }
        }
        if !details.updateTime.isEmpty { let update = details.updateTime; table.append(.init(name: L10n.text("Updated"), value: update)) }
        for stat in stats(details.facts) where !table.contains(where: { $0.name == stat.name }) { table.append(.init(name: stat.name, value: stat.value)) }
        return table
    }

    /// A subtitle that only repeats the author (a Tachiyomi extension sends the author as one) is left out.
    private func showsSubtitle(_ creators: [MangaDetailFacts.Tag]) -> Bool {
        !current.subtitle.isEmpty && current.subtitle != current.title && !creators.contains { $0.value == current.subtitle }
    }

    /// Read, or Continue where reading stopped, in the cover's colour; beside it one glass group: choose chapters, favorite,
    /// cache.
    private func actionRow(_ reader: ScrollViewProxy) -> some View {
        let progress = store.progress(comic), saved = store.isFavorite(comic)
        let tint = heroTint ?? .plain
        return HStack(spacing: 12) {
            Button(action: readOn) {
                HStack(spacing: 10) {
                    Image(systemName: "book.fill").font(.system(size: 16, weight: .semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(progress == nil ? L10n.text("Read") : L10n.text("Continue")).font(.headline)
                        if let progress { Text(MangaProgressText.short(progress)).font(.caption.weight(.medium)).opacity(0.75) }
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
            .disabled(details == nil).opacity(details == nil ? 0.6 : 1)
            .accessibilityIdentifier("manga.read")
            HStack(spacing: 0) {
                if ComicDownloadSupport.allows(comic), chapters.count > 1 {
                    Button {
                        withAnimation(.smooth) {
                            selection = selection == nil ? [] : nil
                            if selection != nil { reader.scrollTo(Self.chaptersID, anchor: .top) }
                        }
                    } label: { groupIcon("checklist") }
                    .buttonStyle(.plain)
                    .help(L10n.text("Select Chapters"))
                    .accessibilityLabel(L10n.text("Select Chapters"))
                    .accessibilityAddTraits(selection == nil ? [] : .isSelected)
                    .accessibilityIdentifier("manga.select")
                }
                Button {
                    if !saved { celebrating = true }
                    withAnimation(.smooth) { store.toggleFavorite(current) }
                } label: {
                    groupIcon(saved ? "heart.fill" : "heart")
                        .foregroundStyle(saved ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.primary))
                        .contentTransition(.symbolEffect(.replace))
                        // The heart springs when the comic is saved (#4629), as a video's and a song's do.
                        .modifier(HeartCelebration(running: $celebrating, subject: current.id, on: saved, heartSize: 18))
                }
                .buttonStyle(.plain)
                .help(saved ? L10n.text("Saved") : L10n.text("Favorite"))
                .accessibilityLabel(saved ? L10n.text("Saved") : L10n.text("Favorite"))
                .accessibilityAddTraits(saved ? .isSelected : [])
                .accessibilityIdentifier("manga.favorite")
                MangaChapterCacheButton(comic: named, chapters: chapters, selection: $selection, grouped: true)
                    .disabled(details == nil)
            }
            .padding(.horizontal, 6)
            .glassSurface(.regular, in: Capsule())
        }
    }

    private func groupIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 50).contentShape(Rectangle())
    }

    // MARK: Numbers, tags and synopsis

    @ViewBuilder private func about(wide: Bool, stats showsStats: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let facts = details?.facts {
                if showsStats, !stats(facts).isEmpty { statRow(stats(facts)) }
                tagSection(facts)
            }
            if !synopsisText.isEmpty {
                FoldingText(text: ContentText.display(synopsisText), font: wide ? BookPage.facts : .subheadline)
                    .accessibilityIdentifier("manga.synopsis")
            }
        }
    }

    private func stats(_ facts: MangaDetailFacts) -> [(name: String, value: String)] {
        var stats = facts.stats.map { (name: ContentText.display($0.name), value: ContentText.display($0.value)) }
        if stats.isEmpty, let stars = current.stars, stars > 0 { stats.append((L10n.text("Rating"), String(format: "%.1f", stars))) }
        return stats
    }

    /// The source's numbers side by side, a hairline between them.
    private func statRow(_ stats: [(name: String, value: String)]) -> some View {
        HStack(spacing: 0) {
            ForEach(stats.indices, id: \.self) { at in
                VStack(spacing: 2) {
                    Text(stats[at].value).font(.headline).monospacedDigit()
                    Text(stats[at].name).font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) { if at > 0 { Rectangle().fill(.primary.opacity(0.15)).frame(width: 0.5, height: 26) } }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: CGFloat(stats.count) * 130)
        .accessibilityIdentifier("manga.stats")
    }

    private var synopsisText: String { current.description.trimmingCharacters(in: .whitespacesAndNewlines) }

    #endif

    /// The cover at the size the hero shows it (larger than the 480 px thumbnails the cover cache keeps).
    private func loadHeroCover() async {
        #if !os(tvOS)
        // The list's thumbnail has the colours already: the page opens in them.
        if heroTint == nil, let small = MangaCoverCache.shared.image(comic.sourceKey + "\n" + coverURL) {
            heroTint = MangaTint(small); heroGlow = MangaDetailBackdrop.glow(small)
        }
        #endif
        var decoded: CGImage?
        if !coverURL.isEmpty, let data = try? await MangaImages.shared.data(source: comic.sourceKey, url: coverURL, kind: .cover) {
            decoded = await MangaDecodeGate.shared.decode(foreground: true) { MangaImages.bitmap(data, width: 1100) }
        }
        if decoded == nil, details != nil, !Task.isCancelled { decoded = DrawnCover.picture(title: current.title, author: current.subtitle) }
        #if !os(tvOS)
        // A comic without a cover still has a page and a button of some colour.
        if decoded == nil, heroTint == nil { heroTint = .plain }
        #endif
        guard !Task.isCancelled, let decoded else { return }
        #if os(tvOS)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = decoded }
        #else
        let glow = MangaDetailBackdrop.glow(decoded)
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = decoded; heroGlow = glow; heroTint = MangaTint(decoded) }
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
            .background(Capsule().fill(Color.primary.opacity(0.08)))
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

/// Under the title page: the cover's colour, pale in light mode and deep in dark, with its other colours glowing down
/// from the top. The glow is a dozen pixels stretched, so nothing is blurred while the page scrolls over it.
struct MangaTitleBackdrop: View {
    let glow: CGImage?
    let tint: MangaTint?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            if let tint { tint.page(scheme) } else { Backdrop() }
            if let glow {
                GeometryReader { proxy in
                    Image(decorative: glow, scale: 1).resizable().interpolation(.high)
                        .frame(width: proxy.size.width, height: proxy.size.height * 0.75)
                        .opacity(scheme == .dark ? 0.32 : 0.3)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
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
