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
    var id: String { comic.identity }
}

/// A comic's page: cover, details, tags, chapters, and the Read / Continue button.
struct MangaDetailView: View {
    let comic: MangaComic
    /// Opens the reader where the viewer stopped as soon as the chapters load: a Continue Reading widget's tap.
    var continuesReading = false
    @State private var store = MangaStore.shared
    @State private var details: MangaDetails?
    @State private var failure: String?
    @State private var reading: MangaReading?
    @State private var newestFirst = false
    /// Which chapters the list shows: "all", "unread", "cached" (not on Apple TV) or "bookmarked".
    @State private var chapterFilter = "all"
    @State private var group = 0
    @State private var expanded = false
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
    #if !os(tvOS)
    /// The cover, loaded once for the hero.
    @State private var heroCover: CGImage?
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
            .fullScreenCover(item: $reading) { MangaReaderView(reading: $0) }
            #endif
    }

    #if os(macOS)
    private var page: some View { macPage }
    #elseif os(iOS)
    private var page: some View { phonePage }
    #else
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                header
                if let details {
                    if !details.tags.isEmpty { tags(details) }
                    MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
                    chapterList(details)
                    if !details.recommend.isEmpty {
                        MangaShelfRow(title: L10n.text("Related"), comics: details.recommend).padding(.horizontal, -Layout.gutter)
                    }
                } else if let failure {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                        Task { await load(fresh: true) }
                    }
                } else {
                    VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(current.title)
    }
    #endif

    private func load(fresh: Bool = false) async {
        failure = nil
        // A refresh of a page already showing chapters says what it found, so a pull that changes nothing on screen
        // still reads as done (#7538).
        let shown = fresh ? details?.chapters.count : nil
        do {
            let loaded = try await MangaRuntime.shared.details(comic.sourceKey, id: comic.id, fresh: fresh)
            details = loaded
            if let shown {
                let added = loaded.chapters.count - shown
                store.notice = added > 0 ? L10n.text("%lld new chapters", added) : L10n.text("Up to Date")
            }
            store.saw(loaded.chapters.count, of: comic)
            if let index = store.progress(comic).flatMap({ progress in loaded.groups.firstIndex { $0.chapters.contains { $0.id == progress.chapterID } } }) { group = index }
            if continuesReading, reading == nil, !fresh { readOn() }
            #if DEBUG
            // `-qaMangaReadUpTo <n>` and `-qaMangaBookmarks <n,n>`: what the chapters' long-press menu does, for screenshots.
            if let upTo = UserDefaults.standard.object(forKey: "qaMangaReadUpTo") as? String, let at = Int(upTo), loaded.chapters.indices.contains(at) {
                store.markChaptersRead(upTo: loaded.chapters[at], in: loaded.chapters, chapters: loaded.chapters, of: named)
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
        } catch {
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
        reading = MangaReading(comic: details.comic.merged(comic), chapters: details.chapters, chapter: index, page: page, part: part)
    }

    /// Switches to this comic on another installed source (#2489): searches the other source by title and opens the
    /// first match, like the novel detail's source switch. Hidden when there is only this source. A source with no
    /// match, or one that fails, says so in the notice instead of opening an empty page.
    private var sourceSwitchMenu: some View {
        let others = store.sources.filter { $0.key != comic.sourceKey }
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
        } catch {
            store.notice = error.mangaMessage
        }
    }

    #if os(tvOS)
    private let coverWidth: CGFloat = 300
    #elseif os(macOS)
    private let coverWidth: CGFloat = 180
    #else
    private let coverWidth: CGFloat = 128
    #endif

    private var cover: some View {
        Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit).frame(width: coverWidth)
            .overlay { MangaCover(source: comic.sourceKey, url: coverURL) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
    }

    private var sourceLine: some View {
        HStack(spacing: 5) {
            Image(systemName: "puzzlepiece.extension")
            Text(store.name(of: comic.sourceKey))
            if let update = details?.updateTime, !update.isEmpty { Text("·"); Text(update) }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    // MARK: Header

    #if os(tvOS)
    private var header: some View {
        HStack(alignment: .top, spacing: Layout.cardSpacing * 1.5) {
            cover
            VStack(alignment: .leading, spacing: 10) {
                Text(ContentText.display(current.title)).font(.title2.weight(.bold)).lineLimit(3)
                if !current.subtitle.isEmpty { Text(current.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                sourceLine
                if !current.description.isEmpty {
                    Text(current.description).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                }
                // Room above and below the buttons for the focus lift, which grew Continue over the source line.
                tvActions.padding(.top, 26)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tvFocusSection()
    }

    private var tvActions: some View {
        let progress = store.progress(comic)
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
            Button(action: readOn) {
                Label(progress == nil ? L10n.text("Read") : L10n.text("Continue"), systemImage: "book.fill").lineLimit(1).padding(.horizontal, 6)
            }
            .controlButton(prominent: true)
            .disabled(details == nil)
            Button { store.toggleFavorite(current) } label: {
                Label(store.isFavorite(comic) ? L10n.text("Saved") : L10n.text("Favorite"), systemImage: store.isFavorite(comic) ? "heart.fill" : "heart").lineLimit(1)
            }
            .controlButton()
            sourceSwitchMenu.controlButton()
            }
            // Where reading stopped, under the buttons and clear of them when Continue is focused.
            if let progress {
                Text(MangaProgressText.short(progress)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.leading, 8)
            }
        }
    }
    #elseif os(iOS)
    /// Three lines, and More for the rest.
    private var blurb: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(current.description).font(.callout).foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            if !expanded, current.description.count > 60 {
                Text(L10n.text("More")).font(.callout.weight(.semibold))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.smooth) { expanded.toggle() } }
    }
    #endif

    // MARK: Tags and chapters

    private func tags(_ details: MangaDetails) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(details.tags.enumerated()), id: \.offset) { _, tag in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ContentText.display(tag.name)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(minWidth: 44, alignment: .leading)
                    MangaFlow(spacing: 8) {
                        ForEach(tag.values, id: \.self) { value in
                            RouteLink { MangaTagResults(source: comic.sourceKey, namespace: tag.name, tag: value) } label: { Text(value).lineLimit(1) }
                                .mangaPill()
                        }
                    }
                }
            }
        }
        .tvFocusSection()
    }

    #if os(macOS)
    private let chapterMinimum: CGFloat = 150
    #else
    private let chapterMinimum: CGFloat = 104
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
                // shown selected. Names longer than a chip holds get wider columns, as episode names get rows there.
                let longNames = (shown.map(\.title.count).max() ?? 0) > 6
                if visible.isEmpty {
                    chapterFilterEmpty
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: longNames ? 320 : 170), spacing: 8)], spacing: 8) {
                    ForEach(newestFirst ? visible.reversed() : visible) { chapter in
                        let last = chapter.id == progress?.chapterID
                        let read = store.isChapterRead(chapter, of: comic)
                        Chip(title: chapter.title, selected: last, fill: true, symbol: store.isBookmarked(chapter.id, of: comic) ? "bookmark.fill" : nil,
                             read: read) { open(chapter, last: last) }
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
    #else
    @ViewBuilder private func chapterList(_ details: MangaDetails) -> some View {
        let progress = store.progress(comic)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Text(details.isSingle ? L10n.text("Pages") : L10n.text("Chapters")).font(.title3.weight(.bold))
                if !details.isSingle { Text("\(chapters.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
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
                Spacer(minLength: 0)
                if !details.isSingle, chapters.count > 1 { chapterFilterMenu }
                MangaChapterCacheButton(comic: named, chapters: chapters, selection: $selection)
            }
            if details.groups.count > 1 {
                SourceStrip(items: details.groups.indices.map { .init(id: "\($0)", name: details.groups[$0].title, count: details.groups[$0].chapters.count) },
                            selection: "\(group)") { group = Int($0) ?? 0 }
            }
            if details.isSingle {
                Button { read(at: 0, page: progress?.page ?? 0) } label: { chapterLabel(L10n.text("Read"), last: progress != nil, cache: .some(nil)) }
                    .buttonStyle(.plain).frame(maxWidth: 240)
                    .contextMenu { MangaChapterCacheMenuItems(comic: named, chapter: nil, chapters: []) }
            } else {
                let shown = details.groups.indices.contains(group) ? details.groups[group].chapters : chapters
                let visible = filtered(shown)
                // Names longer than a chip holds get wider columns, as on tvOS above: at 104 a long name
                // truncates to 「第十一话 千年…」, hiding the part that tells chapters apart (#7443).
                let longNames = (shown.map(\.title.count).max() ?? 0) > 6
                if visible.isEmpty {
                    chapterFilterEmpty
                }
                GlassGroup(spacing: 10) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: longNames ? 160 : chapterMinimum), spacing: 10)], spacing: 10) {
                        ForEach(newestFirst ? visible.reversed() : visible) { chapter in
                            let last = chapter.id == progress?.chapterID
                            let read = store.isChapterRead(chapter, of: comic)
                            Button { if selection != nil { choose(chapter) } else { open(chapter, last: last) } } label: {
                                chapterLabel(chapter.title, last: last, read: read, bookmarked: store.isBookmarked(chapter.id, of: comic),
                                             cache: .some(chapter.id), selected: selection.map { $0.contains(chapter.id) })
                            }
                            .buttonStyle(.plain)
                            .contextMenu { chapterMenu(chapter, read: read, in: shown) }
                            .accessibilityLabel(accessibilityLabel(for: chapter, last: last, read: read))
                        }
                    }
                }
            }
        }
    }

    /// A chapter as a glass capsule; the one last read is filled with the accent, a finished one is dimmed with a
    /// small checkmark, as the novel list dims the chapters before the one being read. `cache`: the chapter whose cache
    /// state shows at its end (nil inside for a one-shot comic); `selected`: chosen or not, while choosing chapters.
    private func chapterLabel(_ title: String, last: Bool, read: Bool = false, bookmarked: Bool = false, cache: String?? = .none,
                              selected: Bool? = nil) -> some View {
        HStack(spacing: 5) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.caption)
                    .foregroundStyle(last ? AnyShapeStyle(Brand.onAccent) : selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            } else if last { Image(systemName: "book.fill").font(.caption2) }
            else if read { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
            if bookmarked { Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(last ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(Brand.accent)) }
            if case .some(let chapter) = cache { MangaChapterCacheBadge(comic: comic, chapter: chapter, onAccent: last) }
        }
        .font(.subheadline.weight(last ? .semibold : .regular))
        .foregroundStyle(last ? Brand.onAccent : Color.primary.opacity(read ? 0.55 : 1))
        .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 42)
        .glassOrFill(last ? .regular.tint(Brand.accent).interactive() : .regular.interactive(),
                     last ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
        .contentShape(Capsule())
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
                withAnimation(.smooth) { store.markChaptersRead(upTo: chapter, in: list, chapters: chapters, of: named) }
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
    // MARK: The iPhone's page

    /// The iPhone and iPad, as Discover's title page: the cover from the screen's top edge, and over its foot the title, one
    /// line of facts, a wide Read or Continue with round plates beside it, and the blurb. Tags, chapters and related comics
    /// follow on a dark page tinted by the cover.
    private var phonePage: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fills = width < 600
            let height = fills ? width * 1.3 : min(640, width * 0.62)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    phoneHero(height: height, fills: fills)
                    Group {
                        if let details {
                            if !details.tags.isEmpty { tags(details) }
                            MangaBookmarkList(comic: comic, chapters: chapters) { read(at: $0, page: 0) }
                            chapterList(details)
                        } else if let failure {
                            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                         action: L10n.text("Try Again")) { Task { await load(fresh: true) } }
                        } else {
                            VStack(spacing: 14) { ProgressView(); MangaWaitNote() }.frame(maxWidth: .infinity).padding(40)
                        }
                    }
                    .padding(.horizontal, DiscoverLayout.gutter)
                    .frame(maxWidth: Layout.maxWidth, alignment: .leading)
                    if let details, !details.recommend.isEmpty {
                        MangaShelfRow(title: L10n.text("Related"), comics: details.recommend)
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            // Pull to re-ask the source: chapters are kept for 30 minutes, so a just-updated comic otherwise
            // shows its old chapter list with no way to sync it (#7169).
            .refreshable { await load(fresh: true) }
            .safeAreaInset(edge: .bottom, spacing: 0) { selectionBar }
        }
        .background { MangaPageBackground(image: heroCover) }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(edges: .top)
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .animation(.smooth(duration: 0.3), value: details != nil)
        .task(id: coverURL) { await loadHeroCover() }
    }

    private func phoneHero(height: CGFloat, fills: Bool) -> some View {
        let progress = store.progress(comic)
        let saved = store.isFavorite(comic)
        return VStack(spacing: 14) {
            Text(ContentText.display(current.title)).font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.7).shadow(color: .black.opacity(0.4), radius: 10)
            Text(phoneFacts).font(.system(size: 13)).multilineTextAlignment(.center).lineLimit(2).opacity(0.85)
            HStack(spacing: 12) {
                Button(action: readOn) {
                    HStack(spacing: 7) {
                        Image(systemName: "book.fill")
                        Text(progress == nil ? L10n.text("Read") : L10n.text("Continue"))
                        if let progress { Text(MangaProgressText.short(progress)).fontWeight(.medium).opacity(0.55) }
                    }
                    .font(.system(size: 17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 54)
                    .background(Capsule().fill(.white))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(details == nil).opacity(details == nil ? 0.6 : 1)
                .accessibilityIdentifier("manga.read")
                Button { withAnimation(.smooth) { store.toggleFavorite(current) } } label: {
                    Image(systemName: saved ? "heart.fill" : "heart").font(.system(size: 21))
                        .foregroundStyle(saved ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.white))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 54, height: 54).glassSurface(.regular, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(saved ? L10n.text("Saved") : L10n.text("Favorite"))
                .accessibilityAddTraits(saved ? .isSelected : [])
                .accessibilityIdentifier("manga.favorite")
                sourceSwitchMenu
                    .labelStyle(.iconOnly)
                    .font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 54, height: 54).glassSurface(.regular, in: Circle()).contentShape(Circle())
                    .buttonStyle(.plain)
                if progress != nil, !chapters.isEmpty {
                    Button { read(at: 0, page: 0) } label: {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 54, height: 54).glassSurface(.regular, in: Circle()).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Start Over"))
                    .accessibilityIdentifier("manga.startOver")
                }
            }
            .frame(maxWidth: 520)
            if !current.description.isEmpty { blurb.frame(maxWidth: 560) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .bottom)
        .background(alignment: .top) { MangaPhoneCover(image: heroCover, height: height, fills: fills) }
    }

    /// The source, when it last updated and how many chapters.
    private var phoneFacts: String {
        var facts = [store.name(of: comic.sourceKey)]
        if let update = details?.updateTime, !update.isEmpty { facts.append(L10n.text("Updated %@", update)) }
        if let details, !details.isSingle, !chapters.isEmpty { facts.append("\(L10n.text("Chapters")) \(chapters.count)") }
        return facts.joined(separator: " · ")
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
                            chapterList(details)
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
        .artUnderToolbar()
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
                Text(macFacts).font(.system(size: 14, weight: .medium)).lineLimit(1).opacity(0.75)
            }
        } actions: {
            macActions
        } side: {
            VStack(alignment: .leading, spacing: 16) {
                if !blurb.isEmpty { MacHeroSynopsis(text: blurb, lines: 4) }
                if let details, !details.tags.isEmpty { tags(details) }
            }
        }
    }

    /// The source, when it last updated and how many chapters, in one line.
    private var macFacts: String {
        var facts = [store.name(of: comic.sourceKey)]
        if let update = details?.updateTime, !update.isEmpty { facts.append(L10n.text("Updated %@", update)) }
        if let details, !details.isSingle, !chapters.isEmpty { facts.append("\(L10n.text("Chapters")) \(chapters.count)") }
        return facts.joined(separator: " · ")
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

    #if !os(tvOS)
    /// The cover at the size the hero shows it (larger than the 480 px thumbnails the cover cache keeps).
    private func loadHeroCover() async {
        guard !coverURL.isEmpty,
              let data = try? await MangaImages.shared.data(source: comic.sourceKey, url: coverURL, kind: .cover) else { return }
        let decoded = await MangaDecodeGate.shared.decode(foreground: true) { MangaImages.bitmap(data, width: 1100) }
        guard !Task.isCancelled, let decoded else { return }
        withAnimation(.easeInOut(duration: 0.4)) { heroCover = decoded }
    }
    #endif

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
                #else
                Text(L10n.text("Bookmarks")).font(.title3.weight(.bold))
                #endif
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
    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]
    #endif
    private func item(_ bookmark: MangaLibrary.Bookmark) -> some View {
        Button { if let index = index(bookmark) { open(index) } } label: {
            HStack(spacing: 5) {
                Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Brand.accent)
                Text(bookmark.chapterTitle).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.subheadline)
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 42)
            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("%@, bookmarked", bookmark.chapterTitle))
    }
    #endif
}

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
