#if !os(tvOS)
import SwiftUI
import TVCore

// Comic chapters cached for reading without a connection (#3700). Not on Apple TV: tvOS keeps app files in Caches,
// which it clears when space runs low, so a cache there would vanish when it was needed.

// MARK: On a comic's page

/// A chapter's cache state beside its title: a filled arrow once cached, a ring while on its way.
struct MangaChapterCacheBadge: View {
    let comic: MangaComic
    let chapter: String?
    /// On the accent fill of the chapter last read.
    var onAccent = false

    var body: some View {
        if let item = ComicDownloadLibrary.shared.item(comic, chapter: chapter) {
            if item.status == .completed {
                Image(systemName: "arrow.down.circle.fill").font(.caption2)
                    .foregroundStyle(onAccent ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(Brand.accent))
                    .accessibilityLabel(L10n.text("Cached"))
            } else {
                DownloadState(status: item.status, fraction: item.fraction).scaleEffect(0.85)
            }
        }
    }
}

/// A chapter's long-press menu items: Cache Chapter, or Remove from Cache once cached (Cancel Caching on its way).
struct MangaChapterCacheMenuItems: View {
    let comic: MangaComic
    /// nil: a one-shot comic, cached whole.
    let chapter: MangaChapter?
    let chapters: [MangaChapter]

    var body: some View {
        let library = ComicDownloadLibrary.shared
        if ComicDownloadSupport.allows(comic) {
            if let item = library.item(comic, chapter: chapter?.id) {
                if item.status == .failed || item.status == .paused {
                    Button(L10n.text("Retry"), menuIcon: "arrow.clockwise") { library.retry(item.id) }
                }
                Button(L10n.text(item.status == .completed ? "Remove from Cache" : "Cancel Caching"), menuIcon: "trash", role: .destructive) {
                    library.remove([item.id])
                }
            } else {
                Button(L10n.text(chapter == nil ? "Cache" : "Cache Chapter"), menuIcon: "arrow.down.circle") {
                    library.download(chapter.map { [$0] } ?? [], of: comic, in: chapters)
                }
            }
        }
    }
}

enum ComicDownloadSupport {
    /// Comics of a folder on this device read from it already; anything else can be cached.
    static func allows(_ comic: MangaComic) -> Bool {
        !(ComicFiles.location(of: comic)?.drive.hasPrefix("local.") ?? false)
    }
}

/// The chapter list's cache button: Select Chapters, Cache All, Cache Unread and Cache Next Unread; Done while
/// choosing chapters.
struct MangaChapterCacheButton: View {
    let comic: MangaComic
    let chapters: [MangaChapter]
    @Binding var selection: Set<String>?
    /// In the title page's glass group, which draws the glass.
    var grouped = false
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        if grouped {
            if ComicDownloadSupport.allows(comic) {
                Menu { items } label: {
                    Image(systemName: "arrow.down.circle").font(.system(size: 18, weight: .medium)).frame(width: 46, height: 50).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(L10n.text("Cache"))
                .accessibilityLabel(L10n.text("Cache"))
                .accessibilityIdentifier("manga.cache")
            }
        } else if selection != nil {
            Button { withAnimation(.smooth) { selection = nil } } label: {
                Text(L10n.text("Done")).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 34)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manga.chapters.selectDone")
        } else if ComicDownloadSupport.allows(comic) {
            Menu { items } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 34, height: 34)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.text("Cache"))
            .accessibilityLabel(L10n.text("Cache"))
            .accessibilityIdentifier("manga.chapters.cache")
        }
    }

    @ViewBuilder private var items: some View {
        let library = ComicDownloadLibrary.shared
        if chapters.isEmpty {
            MangaChapterCacheMenuItems(comic: comic, chapter: nil, chapters: [])
        } else {
            Button(L10n.text("Select Chapters"), menuIcon: "checkmark.circle") { withAnimation(.smooth) { selection = [] } }
            Button(L10n.text("Cache All"), menuIcon: "arrow.down.circle") { library.download(chapters, of: comic, in: chapters) }
            let store = MangaStore.shared
            let unread = chapters.filter { !store.isChapterRead($0, of: comic) }
            Button(L10n.text("Cache Unread"), menuIcon: "arrow.down.circle.dotted") { library.download(unread, of: comic, in: chapters) }
                .disabled(unread.isEmpty)
            // The next few unread chapters only, for reading on without caching the whole run: chapters already
            // cached don't count toward the number, so 5 queues five new chapters (fewer at the run's end). The
            // chapter being read is unread until finished, so it is the first of them.
            let next = unread.filter { library.item(comic, chapter: $0.id)?.status != .completed }
            Menu(L10n.text("Cache Next Unread"), menuIcon: "arrow.down.circle.dotted") {
                ForEach([1, 5, 10], id: \.self) { count in
                    Button(count == 1 ? L10n.text("1 Chapter") : L10n.text("%lld Chapters", count)) {
                        library.download(Array(next.prefix(count)), of: comic, in: chapters)
                    }
                }
            }
            .disabled(next.isEmpty)
        }
        if library.comic(id: comic.identity) != nil {
            Divider()
            Button(L10n.text("Cached Chapters"), menuIcon: "books.vertical") {
                let id = comic.identity
                openRoute?(Route { AnyView(ComicDownloadedComicView(id: id)) })
            }
        }
    }
}

/// Direct top-bar Cache button inside the manga reader (#11447): caches the current chapter, all chapters,
/// unread chapters, or the next few unread chapters without leaving the reader.
struct MangaReaderCacheButton: View {
    let comic: MangaComic
    let chapter: MangaChapter?
    let chapters: [MangaChapter]

    var body: some View {
        let library = ComicDownloadLibrary.shared
        if ComicDownloadSupport.allows(comic) {
            let cached = library.item(comic, chapter: chapter?.id)?.status == .completed
            Menu {
                MangaChapterCacheMenuItems(comic: comic, chapter: chapter, chapters: chapters)
                if !chapters.isEmpty {
                    Divider()
                    Button(L10n.text("Cache All"), menuIcon: "arrow.down.circle") {
                        library.download(chapters, of: comic, in: chapters)
                    }
                    let store = MangaStore.shared
                    let unread = chapters.filter { !store.isChapterRead($0, of: comic) }
                    Button(L10n.text("Cache Unread"), menuIcon: "arrow.down.circle.dotted") {
                        library.download(unread, of: comic, in: chapters)
                    }
                    .disabled(unread.isEmpty)
                    let next = unread.filter { library.item(comic, chapter: $0.id)?.status != .completed }
                    Menu(L10n.text("Cache Next Unread"), menuIcon: "arrow.down.circle.dotted") {
                        ForEach([1, 5, 10], id: \.self) { count in
                            Button(count == 1 ? L10n.text("1 Chapter") : L10n.text("%lld Chapters", count)) {
                                library.download(Array(next.prefix(count)), of: comic, in: chapters)
                            }
                        }
                    }
                    .disabled(next.isEmpty)
                }
            } label: {
                Image(systemName: cached ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .glassSurface(MangaReaderChrome.glass, in: Circle())
            .help(L10n.text("Cache"))
            .accessibilityLabel(L10n.text("Cache"))
            .accessibilityIdentifier("manga.reader.cache")
        }
    }
}

/// Under the chapters while choosing some: Select All for the chapters shown, how many are chosen, and Cache.
struct MangaChapterSelectionBar: View {
    let comic: MangaComic
    let chapters: [MangaChapter]
    /// The group shown, which Select All picks.
    let shown: [MangaChapter]
    @Binding var selection: Set<String>?

    var body: some View {
        let chosen = selection ?? []
        // Chapters already cached are not new work: counting them said "750 selected" when 50 would
        // actually be fetched, so Select All and the count leave them out (as the novel side does).
        let uncached = shown.filter { ComicDownloadLibrary.shared.item(comic, chapter: $0.id)?.status != .completed }
        let fresh = chosen.intersection(Set(uncached.map(\.id)))
        let all = !uncached.isEmpty && uncached.allSatisfy { chosen.contains($0.id) }
        HStack(spacing: 12) {
            Button(L10n.text(all ? "Deselect All" : "Select All")) {
                withAnimation(.smooth) {
                    if all { selection = chosen.subtracting(uncached.map(\.id)) } else { selection = chosen.union(uncached.map(\.id)) }
                }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .accessibilityIdentifier("manga.chapters.selectAll")
            Spacer(minLength: 8)
            Text(L10n.text("%lld selected", fresh.count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Button {
                ComicDownloadLibrary.shared.download(chapters.filter { fresh.contains($0.id) }, of: comic, in: chapters)
                withAnimation(.smooth) { selection = nil }
            } label: {
                Label(L10n.text("Cache"), systemImage: "arrow.down.circle").font(.subheadline.weight(.semibold))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(.background)
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Capsule().fill(.primary))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(fresh.isEmpty).opacity(fresh.isEmpty ? 0.5 : 1)
            .accessibilityIdentifier("manga.chapters.cacheSelected")
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
        // Solid enough that the chapters scrolling under it don't show through its words.
        .background(.thickMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        .frame(maxWidth: 560)
        .padding(.horizontal, 16).padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }
}

/// Cached comics on the Comics page, each opening its page (which opens offline from what was cached).
struct MangaCachedShelf: View {
    var body: some View {
        let library = ComicDownloadLibrary.shared
        let counts = Dictionary(grouping: library.completed, by: \.comic).mapValues(\.count)
        let comics = library.comics.filter { counts[$0.id] != nil }.prefix(30)
        if !comics.isEmpty {
            MangaShelfRow(title: ComicDownloadsView.title, comics: comics.map(\.comic),
                          captions: Dictionary(comics.map { ($0.id, L10n.text("%lld chapters", counts[$0.id] ?? 0)) }, uniquingKeysWith: { a, _ in a }),
                          route: Route { AnyView(ComicDownloadsView()) })
        }
    }
}

// MARK: The cached comics

/// Cached comics and the chapters on their way, with the room they take: the Downloads page's Comics, and the Comics
/// page's Cached Comics.
struct ComicDownloadsView: View {
    /// Inside the Downloads page, which has its own title.
    var embedded = false
    @State private var confirmsDeleteAll = false
    private var library: ComicDownloadLibrary { .shared }

    static var title: String { L10n.text("Cached Comics") }

    var body: some View {
        let page = ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ComicDownloadsHeader(embedded: embedded, deleteAll: { confirmsDeleteAll = true }).padding(.bottom, 14)
                if library.items.isEmpty {
                    EmptyResults(symbol: "books.vertical", title: L10n.text("No Cached Comics"),
                                 message: L10n.text("Cache chapters from a comic's page to read them without a connection."))
                }
                ComicPendingSection(items: library.pending)
                ComicCachedSection()
            }
            .pageContainer()
        }
        .screenBackdrop()
        .task { library.forgetMissing() }
        .confirmationDialog(L10n.text("Delete all cached comics?"), isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
            Button(L10n.text("Delete Cached Items"), role: .destructive) { library.removeAll() }
        }
        if embedded {
            page
        } else {
            page.screenTitle(Self.title)
                #if os(macOS)
                .toolbar(removing: .title)
                #endif
        }
    }
}

private struct ComicDownloadsHeader: View {
    let embedded: Bool
    let deleteAll: () -> Void
    var body: some View {
        let library = ComicDownloadLibrary.shared
        let chapters = library.completed.count
        VStack(alignment: .leading, spacing: 12) {
            #if os(macOS)
            if !embedded { Text(ComicDownloadsView.title).font(.largeTitle.weight(.bold)) }
            #endif
            HStack(spacing: 10) {
                Text([L10n.text("%lld chapters", chapters), DownloadFormat.size(library.size)].joined(separator: " · "))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !library.items.isEmpty {
                    Button(action: deleteAll) { Label(L10n.text("Delete All"), systemImage: "trash") }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).appControlSize(.small)
                        .accessibilityIdentifier("comics.cache.deleteAll")
                }
            }
        }
    }
}

/// Chapters on their way: Pause All (Resume All), Retry All and Cancel All, and a row for each.
private struct ComicPendingSection: View {
    let items: [ComicDownload]
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 8) {
                        SectionHeader(title: L10n.text("Caching"))
                        Spacer(minLength: 8)
                        ComicPendingActions(items: items)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: L10n.text("Caching"))
                        ComicPendingActions(items: items)
                    }
                }
                .padding(.bottom, 6)
                ForEach(items) { ComicPendingRow(item: $0) }
            }
            .padding(.bottom, 18)
        }
    }
}

private struct ComicPendingActions: View {
    let items: [ComicDownload]
    var body: some View {
        let library = ComicDownloadLibrary.shared
        let paused = library.isPaused
        HStack(spacing: 8) {
            if items.contains(where: { $0.status != .failed }) {
                Button { paused ? library.resumeAll() : library.pauseAll() } label: {
                    Label(L10n.text(paused ? "Resume All" : "Pause All"), systemImage: paused ? "play.fill" : "pause.fill")
                }
            }
            if items.filter({ $0.status == .failed }).count > 1 {
                Button { library.retryFailed() } label: { Label(L10n.text("Retry All"), systemImage: "arrow.clockwise") }
            }
            Button(role: .destructive) { library.remove(items.map(\.id)) } label: { Label(L10n.text("Cancel All"), systemImage: "xmark") }
        }
        .labelStyle(.titleAndIcon)
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered).buttonBorderShape(.capsule).appControlSize(.small)
        .fixedSize()
    }
}

/// A chapter on its way: its comic, how far it got or why it stopped, with Pause or Retry, and Cancel.
private struct ComicPendingRow: View {
    let item: ComicDownload
    var body: some View {
        let library = ComicDownloadLibrary.shared
        let comic = library.comic(id: item.comic)?.comic
        HStack(spacing: 12) {
            ComicCoverThumb(comic: comic)
            VStack(alignment: .leading, spacing: 3) {
                Text(comic?.title ?? item.title).font(.headline).lineLimit(1)
                Text(comic == nil || item.chapter.isEmpty ? status : item.title + " · " + status)
                    .font(.subheadline).monospacedDigit().lineLimit(2)
                    .foregroundStyle(item.status == .failed ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            if item.status == .failed || item.status == .paused {
                control("arrow.clockwise", L10n.text("Retry")) { library.retry(item.id) }
            } else {
                DownloadState(status: item.status, fraction: item.fraction)
                control("pause.fill", L10n.text("Pause")) { library.pause(item.id) }
            }
            control("xmark", L10n.text("Cancel Caching")) { library.remove([item.id]) }
        }
        .padding(.vertical, 4)
    }

    private func control(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(.rect)
        }
        .buttonStyle(.borderless).help(title).accessibilityLabel(title)
    }

    private var status: String {
        switch item.status {
        case .queued: ComicDownloadLibrary.shared.waitingForWifi ? L10n.text("Waiting for Wi-Fi") : L10n.text("Waiting")
        case .paused: L10n.text("Paused")
        case .downloading: item.pages.isEmpty ? L10n.text("Getting the page list…") : L10n.text("%lld of %lld pages", item.saved, item.pages.count)
        case .finishing: L10n.text("Finishing…")
        case .failed: item.failure ?? L10n.text("Caching failed")
        case .completed: L10n.text("Cached")
        }
    }
}

/// The comics with cached chapters, each opening its chapters.
private struct ComicCachedSection: View {
    var body: some View {
        let library = ComicDownloadLibrary.shared
        let completed = Dictionary(grouping: library.completed, by: \.comic)
        let comics = library.comics.filter { completed[$0.id] != nil }
        if !comics.isEmpty {
            SectionHeader(title: L10n.text("Cached")).padding(.bottom, 4)
            ForEach(comics) { entry in
                let chapters = completed[entry.id] ?? []
                RouteLink { ComicDownloadedComicView(id: entry.id) } label: {
                    HStack(spacing: 12) {
                        ComicCoverThumb(comic: entry.comic)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.comic.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                            Text([L10n.text("%lld chapters", chapters.count), DownloadFormat.size(chapters.reduce(0) { $0 + $1.size })].joined(separator: " · "))
                                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .glassRow()
                .contextMenu {
                    Button(L10n.text("Delete from Cache"), menuIcon: "trash", role: .destructive) { library.remove(comic: entry.id) }
                }
            }
        }
    }
}

private struct ComicCoverThumb: View {
    let comic: MangaComic?
    var width: CGFloat = 44
    var body: some View {
        Color.clear.frame(width: width, height: width * 4 / 3)
            .overlay { if let comic { MangaCover(source: comic.sourceKey, url: comic.cover, title: comic.title, author: comic.subtitle) } }
            .background(Color.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One comic's cached chapters in reading order: each opens in the reader from its files; Read goes on where reading
/// stopped when that chapter is cached. Chapters still on their way are listed above them.
struct ComicDownloadedComicView: View {
    let id: String
    @State private var reading: MangaReading?
    @State private var confirmsRemove = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openRoute) private var openRoute
    private var library: ComicDownloadLibrary { .shared }

    var body: some View {
        if let entry = library.comic(id: id) {
            content(entry)
                .screenTitle(entry.comic.title)
                .toolbar {
                    Button { confirmsRemove = true } label: { Image(systemName: "trash") }
                        .help(L10n.text("Remove from Cache")).accessibilityLabel(L10n.text("Remove from Cache"))
                }
                .confirmationDialog(entry.comic.title, isPresented: $confirmsRemove, titleVisibility: .visible) {
                    Button(L10n.text("Remove from Cache"), role: .destructive) { library.remove(comic: id); dismiss() }
                }
                #if os(macOS)
                .onChange(of: reading?.id) { _, _ in
                    if let reading { openRoute?(Route { AnyView(MangaReaderView(reading: reading)) }); self.reading = nil }
                }
                #else
                .fullScreenCover(item: $reading) { MangaReaderView(reading: $0) }
                #endif
        } else {
            EmptyResults(symbol: "books.vertical", title: L10n.text("No Cached Comics"), fills: true).screenBackdrop()
        }
    }

    private func content(_ entry: ComicDownloadedComic) -> some View {
        let chapters = library.chapters(of: id)
        let cached = chapters.filter { $0.status == .completed }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ComicDownloadedHeader(entry: entry, cached: cached, read: { open($0, in: entry) }).padding(.bottom, 16)
                ComicPendingSection(items: chapters.filter(\.isPending))
                ForEach(cached) { item in
                    ComicCachedChapterRow(item: item, comic: entry.comic) { open(item, in: entry) }
                }
            }
            .pageContainer()
        }
        .screenBackdrop()
    }

    private func open(_ item: ComicDownload, in entry: ComicDownloadedComic) {
        let index = entry.chapters.firstIndex { $0.id == item.chapter } ?? item.index
        let progress = MangaStore.shared.progress(entry.comic)
        let page = progress?.chapterID == item.chapterID ? progress?.page ?? 0 : 0
        let part = progress?.chapterID == item.chapterID ? progress?.part : nil
        reading = MangaReading(comic: entry.comic, chapters: entry.chapters, chapter: entry.chapters.isEmpty ? 0 : index, page: page, part: part)
    }
}

private struct ComicDownloadedHeader: View {
    let entry: ComicDownloadedComic
    let cached: [ComicDownload]
    let read: (ComicDownload) -> Void

    var body: some View {
        let progress = MangaStore.shared.progress(entry.comic)
        // Continue where reading stopped if that chapter is cached; else the first cached chapter.
        let next = cached.first { $0.chapterID == progress?.chapterID } ?? cached.first
        HStack(alignment: .center, spacing: 16) {
            ComicCoverThumb(comic: entry.comic, width: 96)
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.comic.title).font(.title2.weight(.bold)).lineLimit(2)
                Text([L10n.text("%lld chapters", cached.count), DownloadFormat.size(cached.reduce(0) { $0 + $1.size })].joined(separator: " · "))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                // Both buttons named when they fit beside the cover (iPad, Mac); else the comic page as an icon.
                ViewThatFits(in: .horizontal) {
                    buttons(next, continues: progress != nil && next?.chapterID == progress?.chapterID, compact: false)
                    buttons(next, continues: progress != nil && next?.chapterID == progress?.chapterID, compact: true)
                }
            }
        }
    }

    private func buttons(_ next: ComicDownload?, continues: Bool, compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button { if let next { read(next) } } label: {
                Label(L10n.text(continues ? "Continue" : "Read"), systemImage: "book.fill")
            }
            .controlButton(prominent: true)
            .disabled(next == nil)
            .accessibilityIdentifier("comics.cache.read")
            let comic = entry.comic
            RouteLink { MangaDetailView(comic: comic) } label: {
                Label(L10n.text("Comic Page"), systemImage: "book.closed").labelStyle(CompactLabelStyle(compact: compact))
            }
            .controlButton()
            .accessibilityLabel(L10n.text("Comic Page"))
        }
        .fixedSize()
    }
}

/// The icon alone where the title doesn't fit.
private struct CompactLabelStyle: LabelStyle {
    let compact: Bool
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if compact { configuration.icon } else { Label(configuration) }
    }
}

private struct ComicCachedChapterRow: View {
    let item: ComicDownload
    let comic: MangaComic
    let open: () -> Void

    var body: some View {
        let store = MangaStore.shared
        let last = store.progress(comic)?.chapterID == item.chapterID
        let read = !item.chapter.isEmpty && store.readChapters.isRead(item.chapter, of: comic.identity)
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: last ? "book.fill" : read ? "checkmark" : "arrow.down.circle.fill")
                    .font(.caption).foregroundStyle(last || !read ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                Text(item.title).font(.body).foregroundStyle(Color.primary.opacity(read ? 0.6 : 1)).lineLimit(1)
                Spacer(minLength: 8)
                Text([L10n.text("%lld pages", item.pages.count), DownloadFormat.size(item.size)].joined(separator: " · "))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .glassRow()
        .contextMenu {
            Button(L10n.text("Delete from Cache"), menuIcon: "trash", role: .destructive) { ComicDownloadLibrary.shared.remove([item.id]) }
        }
    }
}
#endif
