import SwiftUI
import TVCore

/// The Manga page's Library: every comic the viewer keeps, on the bookshelf style they chose.
struct MangaBookshelfView: View {
    @State private var store = MangaStore.shared
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    /// The style on screen: a new one wipes across over it.
    @State private var shown: MangaShelfStyle?
    @State private var changes = 0
    @State private var hand = MangaSpineHand()
    @State private var flight: Flight?
    @Environment(\.openRoute) private var openRoute
    let browse: () -> Void

    /// A book taken off the shelf, and where its cover was.
    struct Flight: Equatable {
        let entry: MangaBookshelf.Entry
        let from: CGRect
    }

    #if os(tvOS)
    /// The shelves run to the screen's edges, past the part a television may cut off; the books stay inside it.
    private static let edge: CGFloat = 80
    private static let least: CGFloat = 220, spacing: CGFloat = 40, gutter = Layout.gutter + edge
    private static let ratio: CGFloat = 1.5
    #elseif os(macOS)
    private static let least: CGFloat = 140, spacing: CGFloat = 20, gutter = DiscoverLayout.gutter
    private static let ratio: CGFloat = 4.0 / 3.0
    #else
    private static let least: CGFloat = 104, spacing: CGFloat = 14, gutter = DiscoverLayout.gutter
    private static let ratio: CGFloat = 4.0 / 3.0
    #endif

    private var entries: [MangaBookshelf.Entry] {
        #if os(tvOS)
        let cached: [MangaComic] = []
        #else
        let library = ComicDownloadLibrary.shared
        let whole = Set(library.completed.map(\.comic))
        let cached = library.comics.filter { whole.contains($0.id) }.map(\.comic)
        #endif
        return MangaBookshelf.entries(category: category, favorites: store.favorites, history: store.history, bookmarks: store.bookmarks, cached: cached,
                                      updates: store.updates, sort: sort, showsFavorites: showsFavorites, showsHistory: showsHistory)
    }

    var body: some View {
        let entries = entries, now = shown ?? style
        GeometryReader { proxy in
            ZStack {
                shelf(now, entries, size: proxy.size)
                    .id(now)
                    .zIndex(Double(changes))
                    .transition(MangaWipe.transition)
                #if !os(tvOS)
                if let flight {
                    MangaBookPreview(flight: flight, size: proxy.size, read: { open(flight.entry, reads: true) }, details: { open(flight.entry, reads: false) }) {
                        self.flight = nil
                    }
                    .id(flight.entry.id)
                    .zIndex(Double(changes) + 1)
                    .transition(.opacity)
                }
                #endif
            }
            .coordinateSpace(.named(MangaSpineRow.space))
        }
        #if os(tvOS)
        .ignoresSafeArea(edges: .horizontal)
        #endif
        .onAppear { shown = style }
        .onChange(of: style) { _, next in change(to: next) }
        #if DEBUG
        // `-qaMangaSpine <n>` turns out the nth book of the spine shelf; `-qaMangaTakes 1` takes it off.
        .task {
            // `-qaMangaWipe <style>` changes to that style after 4 s.
            guard let next = UserDefaults.standard.string(forKey: "qaMangaWipe").flatMap(MangaShelfStyle.init(rawValue:)) else { return }
            try? await Task.sleep(for: .seconds(4))
            change(to: next)
        }
        .task {
            guard let at = (UserDefaults.standard.string(forKey: "qaMangaSpine")).flatMap({ Int($0) }) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard self.entries.indices.contains(at) else { return }
            hand.pull(self.entries[at].id)
            guard UserDefaults.standard.bool(forKey: "qaMangaTakes") else { return }
            try? await Task.sleep(for: .seconds(2))
            flight = Flight(entry: self.entries[at], from: CGRect(x: 120, y: 120, width: 120, height: 180))
        }
        #endif
    }

    private func change(to next: MangaShelfStyle) {
        flight = nil
        changes += 1
        withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.2) : .timingCurve(0.4, 0, 0.2, 1, duration: 0.6)) { shown = next }
    }

    private func open(_ entry: MangaBookshelf.Entry, reads: Bool) {
        openRoute?(Route { AnyView(MangaDetailView(comic: entry.comic, continuesReading: reads)) })
        Task { try? await Task.sleep(for: .seconds(0.6)); flight = nil; hand.pull(nil) }
    }

    // MARK: One style

    private func shelf(_ style: MangaShelfStyle, _ entries: [MangaBookshelf.Entry], size: CGSize) -> some View {
        let room = max(0, min(size.width, Layout.maxWidth) - Self.gutter * 2)
        return ScrollView {
            VStack(spacing: 0) {
                #if !os(tvOS)
                // The category is chosen in a menu, so anything short of all of them is named here, with the way back.
                if category != .all {
                    Button { withAnimation(ContinuousMotion.rows) { category = .all } } label: {
                        HStack(spacing: 7) {
                            Text(category.title).font(.subheadline.weight(.semibold))
                            Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).frame(height: 34)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(category.title).accessibilityHint(L10n.text("Show All"))
                    .accessibilityIdentifier("manga.shelf.category")
                    .frame(width: room, alignment: .leading).padding(.bottom, 16)
                }
                #endif
                if entries.isEmpty { empty(style) }
                else if style == .spines { spines(entries, room: room, height: size.height) }
                else { covers(entries, style, room: room) }
                if category == .all, !store.cloudLibraries.libraries.isEmpty {
                    // Folders of Cloud Files kept as comic libraries.
                    CloudComicLibrariesShelf(libraries: store.cloudLibraries).padding(.top, 28)
                        #if os(tvOS)
                        .padding(.horizontal, Self.edge)
                        #endif
                }
            }
            .padding(.top, style.wood == nil ? 14 : 22).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .environment(\.colorScheme, scheme(style))
        .background { Group { if let wood = style.wood { MangaWoodBackdrop(wood: wood) } else { Backdrop() } }.underSectionBar() }
    }

    @Environment(\.colorScheme) private var system
    private func scheme(_ style: MangaShelfStyle) -> ColorScheme { style.wood?.scheme ?? system }

    private func covers(_ entries: [MangaBookshelf.Entry], _ style: MangaShelfStyle, room: CGFloat) -> some View {
        let count = max(room < 300 ? 2 : 3, Int((room + Self.spacing) / (Self.least + Self.spacing)))
        let width = max(1, (room - Self.spacing * CGFloat(count - 1)) / CGFloat(count))
        let rows = stride(from: 0, to: entries.count, by: count).map { Array(entries[$0..<min($0 + count, entries.count)]) }
        let wood = style.wood, under = wood == nil ? 8 : MangaPlank.height + 8
        return LazyVStack(spacing: wood == nil ? 18 : 24) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(row) { entry in
                        RouteLink { MangaDetailView(comic: entry.comic) } label: {
                            MangaShelfBook(entry: entry, ink: wood?.ink ?? .primary, under: under, standing: wood != nil)
                        }
                        .cardButton()
                        .contextMenu { MangaShelfMenu(entry: entry) }
                        .frame(width: width)
                        .accessibilityIdentifier("manga.shelf.book")
                    }
                }
                .frame(width: room, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { if let wood { MangaPlank(wood: wood).offset(y: (width * Self.ratio).rounded()) } }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
    }

    private func spines(_ entries: [MangaBookshelf.Entry], room: CGFloat, height: CGFloat) -> some View {
        let shelves = MangaBookshelf.shelves(widths: entries.map { Double(MangaSpineLayout.size($0).width + MangaSpineLayout.gap) }, room: Double(room))
        let whole = MangaSpineLayout.height + MangaSpineLayout.above + MangaPlank.height
        // Empty shelves down to the foot of the screen: a bookcase, not a strip of one.
        let spare = max(0, Int((height / whole).rounded(.up)) - shelves.count)
        return LazyVStack(spacing: 0) {
            ForEach(shelves, id: \.lowerBound) { range in
                VStack(spacing: 0) {
                    MangaSpineRow(entries: Array(entries[range]), hand: hand, taken: flight?.entry.id) { entry, from in
                        hand.pull(entry.id)
                        withAnimation(nil) { flight = Flight(entry: entry, from: from) }
                    }
                    .frame(width: room)
                    MangaPlank(wood: .dark)
                }
                .padding(.top, MangaSpineLayout.above)
                #if os(tvOS)
                .focusSection()
                #endif
            }
            ForEach(0..<spare, id: \.self) { _ in
                MangaPlank(wood: .dark).padding(.top, MangaSpineLayout.height + MangaSpineLayout.above)
            }
        }
    }

    private func empty(_ style: MangaShelfStyle) -> some View {
        EmptyResults(symbol: category.symbol, title: L10n.text("No Comics"),
                     message: category == .all ? L10n.text("Comics you read or favorite stand on this shelf.") : L10n.text("No comics in “%@”.", category.title),
                     action: category == .all ? L10n.text("Browse Comics") : L10n.text("Show All"), actionSymbol: category == .all ? "safari" : "books.vertical") {
            if category == .all { browse() } else { category = .all }
        }
        .padding(.top, 60)
    }
}

/// A new shelf style drawn across over the old one from the trailing edge, as the finger would pull it in.
private enum MangaWipe {
    @MainActor static var transition: AnyTransition {
        ContinuousMotion.reduced ? .opacity
            : .asymmetric(insertion: .modifier(active: Cut(shown: 0), identity: Cut(shown: 1)), removal: .modifier(active: Stay(amount: 0.999), identity: Stay(amount: 1)))
    }
    struct Cut: ViewModifier {
        let shown: CGFloat
        func body(content: Content) -> some View { content.clipShape(Edge(shown: shown)) }
    }
    /// The old style under it, there until the new one covers it.
    struct Stay: ViewModifier {
        let amount: Double
        func body(content: Content) -> some View { content.opacity(amount) }
    }
    struct Edge: Shape {
        var shown: CGFloat
        var animatableData: CGFloat { get { shown } set { shown = newValue } }
        func path(in rect: CGRect) -> Path {
            // Past the page's own frame: the wood runs under the bars.
            let all = rect.insetBy(dx: -400, dy: -400)
            guard shown < 1 else { return Path(all) }
            let edge = rect.maxX - rect.width * shown
            return Path(CGRect(x: edge, y: all.minY, width: all.maxX - edge, height: all.height))
        }
    }
}

#if !os(tvOS)
// MARK: - A book in the hand

/// A book taken off the spine shelf: it flies to the middle over the blurred shelf, turning as a book in space, with its
/// title and how far it is read under it. Read opens it; a tap beside it puts it back.
private struct MangaBookPreview: View {
    let flight: MangaBookshelfView.Flight
    let size: CGSize
    let read: () -> Void
    let details: () -> Void
    let gone: () -> Void
    @State private var landed = false
    @State private var cover: CGImage?

    init(flight: MangaBookshelfView.Flight, size: CGSize, read: @escaping () -> Void, details: @escaping () -> Void, gone: @escaping () -> Void) {
        self.flight = flight; self.size = size; self.read = read; self.details = details; self.gone = gone
        let comic = flight.entry.comic
        _cover = State(initialValue: MangaCoverCache.shared.image(comic.sourceKey + "\n" + comic.cover))
    }

    var body: some View {
        let entry = flight.entry, comic = entry.comic
        let width = max(90, min(240, size.width * 0.56, (size.height - 256) / 1.5))
        let middle = CGPoint(x: size.width / 2, y: (size.height - width * 1.5 - 236) / 2 + width * 0.75)
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.35)).ignoresSafeArea()
                .opacity(landed ? 1 : 0)
                .contentShape(Rectangle()).onTapGesture(perform: putBack)
                .accessibilityLabel(L10n.text("Close")).accessibilityAddTraits(.isButton)
            MangaBook3D(cover: cover, title: comic.title, width: width, chapters: entry.count?.total ?? 0)
                .scaleEffect(landed ? 1 : flight.from.height / (width * 1.5))
                .position(landed ? middle : CGPoint(x: flight.from.midX, y: flight.from.midY))
                .simultaneousGesture(TapGesture().onEnded { read() })
            VStack(spacing: 6) {
                Text(ContentText.display(comic.title)).font(.title3.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                if !comic.subtitle.isEmpty { Text(comic.subtitle).font(.subheadline).opacity(0.7).lineLimit(1) }
                MangaShelfProgress(entry: entry, ink: .white).frame(width: 190).padding(.top, 8)
                HStack(spacing: 12) {
                    Button(action: read) {
                        Label(entry.progress == nil ? L10n.text("Read") : L10n.text("Continue"), systemImage: "book.fill")
                            .font(.headline).foregroundStyle(.black).padding(.horizontal, 24).frame(height: 46).background(.white, in: Capsule()).contentShape(Capsule())
                    }
                    .accessibilityIdentifier("manga.preview.read")
                    Button(action: details) {
                        Image(systemName: "info").font(.headline).frame(width: 46, height: 46)
                            .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
                    }
                    .accessibilityLabel(L10n.text("Details"))
                    Menu { MangaShelfMenu(entry: entry) } label: {
                        Image(systemName: "ellipsis").font(.headline).frame(width: 46, height: 46)
                            .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
                    }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L10n.text("More"))
                }
                .buttonStyle(.plain).padding(.top, 16)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
            .frame(width: min(size.width, 460), height: 200, alignment: .top)
            .position(x: size.width / 2, y: middle.y + width * 0.75 + 136)
            .opacity(landed ? 1 : 0).offset(y: landed ? 0 : 16)
        }
        .environment(\.colorScheme, .dark)
        .task {
            if cover == nil { cover = await MangaCover.image(source: comic.sourceKey, url: comic.cover) }
            withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.55, dampingFraction: 0.84)) { landed = true }
            // The sharp cover once it is large.
            if let sharp = await MangaCover.sharp(source: comic.sourceKey, url: comic.cover, width: 800), !Task.isCancelled { cover = sharp }
        }
        #if os(macOS)
        .onExitCommand(perform: putBack)
        #endif
        .accessibilityAction(.escape, putBack)
    }

    private func putBack() {
        withAnimation(ContinuousMotion.settle) { landed = false } completion: { gone() }
    }
}
#endif

// MARK: - The shelf's controls

/// Which books stand on the shelf.
struct MangaShelfCategoryPicker: View {
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    var body: some View {
        Picker(L10n.text("Category"), selection: $category) {
            ForEach(MangaBookshelf.Category.allCases.filter(offered)) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
    private func offered(_ item: MangaBookshelf.Category) -> Bool {
        switch item {
        case .favorites, .new: return showsFavorites
        case .reading: return showsHistory
        case .cached:
            #if os(tvOS)
            return false
            #else
            return true
            #endif
        default: return true
        }
    }
}

struct MangaShelfSortPicker: View {
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    var body: some View {
        Picker(L10n.text("Sort By"), selection: $sort) {
            ForEach(MangaLibrary.FavoriteSort.shelfOrder, id: \.self) { Label($0.shelfTitle, menuIcon: $0.shelfSymbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

struct MangaShelfStylePicker: View {
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    var body: some View {
        Picker(L10n.text("Bookshelf Style"), selection: $style) {
            ForEach(MangaShelfStyle.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

#if os(tvOS)
/// Apple TV has no toolbar: the category, the order and the style stand over the shelf.
struct MangaShelfControlsTV: View {
    @State private var store = MangaStore.shared
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    var body: some View {
        HStack(spacing: 20) {
            Menu { MangaShelfCategoryPicker() } label: { Label(category.title, systemImage: category.symbol) }.menuStyle(.button).glassPill()
            Menu { MangaShelfStylePicker() } label: { Label(style.title, systemImage: style.symbol) }.menuStyle(.button).glassPill()
            Menu { MangaShelfSortPicker() } label: { Label(sort.shelfTitle, systemImage: "arrow.up.arrow.down") }.menuStyle(.button).glassPill()
            Button { store.checkUpdates(force: true) } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel(L10n.text("Check for Updates…"))
                .glassPill().disabled(store.checkingUpdates || store.favorites.isEmpty)
        }
        .fixedSize()
    }
}
#endif
