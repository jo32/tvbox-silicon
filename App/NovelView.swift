import SwiftUI
import UniformTypeIdentifiers
import TVCore

/// The Novels page's two parts.
enum NovelSection: String, CaseIterable, Identifiable {
    case library, browse
    static let key = "novel.section"
    var id: String { rawValue }
    var title: String { self == .library ? L10n.text("Bookshelf") : L10n.text("Browse") }
    var symbol: String { self == .library ? "books.vertical" : "safari.fill" }
}

/// The Novels section: the viewer's own books on a bookshelf, and a book source's explore lists. Search looks through every
/// source at once, as Legado does, and joins the same book from several sources into one result.
struct NovelView: View {
    @State private var store = NovelStore.shared
    @State private var reading: NovelReading?
    @StoredSetting(NovelSection.key) private var chosen = NovelSection.library
    @StoredSetting(NovelShelfKeys.style) private var shelfStyle = MangaShelfStyle.covers
    @StoredSetting(NovelShelfKeys.featured) private var featuredStyle = MangaFeaturedStyle.cards
    @State private var tint = MangaFeaturedTint()
    /// The first books of the list being browsed.
    @State private var featured: [NovelBook] = []
    @Environment(\.openRoute) private var openRoute
    #if !os(tvOS)
    @State private var importing = false
    @State private var addingByURL = false
    @State private var importMessage: String?
    @State private var addedMessage: String?
    @State private var showingSettings = false
    @StoredSetting(NovelBookshelf.hidesAudiobooksKey) private var hidesAudiobooks = false
    #endif
    #if os(iOS)
    @State private var roomy = false
    #endif

    private var nothing: Bool { store.enabledSources.isEmpty && store.shelf.isEmpty }
    #if !os(tvOS)
    /// The wood is its own light or dark, and the bars over it follow.
    private var barScheme: ColorScheme? { !nothing && chosen == .library && !scripted ? shelfStyle.wood?.scheme : nil }
    /// A layout project draws the bookshelf.
    private var scripted: Bool {
        #if os(iOS)
        LayoutBoard.draws(.books)
        #else
        false
        #endif
    }
    #endif

    var body: some View {
        Group {
            if nothing {
                NovelWelcome().background { Backdrop() }
            } else {
                #if os(tvOS)
                VStack(spacing: 20) { sectionSwitch.zIndex(1); NovelListeningRow().padding(.horizontal, Layout.gutter).zIndex(1); parts }.padding(.top, 20).background { Backdrop() }
                #else
                parts
                    .sectionSwipe(items: NovelSection.allCases, chosen: $chosen)
                #endif
            }
        }
        .tabTitle(L10n.text("Novels"))
        // An audiobook plays in the music player (#9132): its strip belongs here too, or minimizing
        // Now Playing leaves no way back to it from the Novels section.
        .musicPlayerInset()
        .onAppear {
            store.checkShelf()
            // Someone with an empty shelf starts among the books to find.
            if UserDefaults.standard.object(forKey: NovelSection.key) == nil { chosen = store.shelf.isEmpty && store.currentExplore != nil ? .browse : .library }
        }
        .shelfReader($reading)
        #if !os(tvOS)
        .modifier(MangaBarScheme(scheme: barScheme))
        .toolbar { toolbar }
        #if os(iOS)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { roomy = $0 }
        #endif
        .sheet(isPresented: $showingSettings) { NovelReaderSettingsSheet() }
        .sheet(isPresented: $addingByURL) {
            NovelAddByURLSheet { book in
                addedMessage = L10n.text("Added “%@” to the Bookshelf.", book.name)
            }
        }
        .copyingFileImporter(isPresented: $importing, allowedContentTypes: NovelImportTypes.all, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls) where !urls.isEmpty:
                Task { await runImport(urls) }
            case .success:
                importMessage = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            case .failure(let error as CocoaError) where error.code == .userCancelled:
                break
            case .failure(let error):
                importMessage = L10n.text("Import failed: %@", error.localizedDescription)
            }
        }
        .alert(L10n.text("Import Books"), isPresented: Binding(
            get: { importMessage != nil },
            set: { if !$0 { importMessage = nil } }
        )) {
            Button(L10n.text("OK"), role: .cancel) { importMessage = nil }
        } message: {
            Text(importMessage ?? "")
        }
        .alert(L10n.text("Add by URL"), isPresented: Binding(
            get: { addedMessage != nil },
            set: { if !$0 { addedMessage = nil } }
        )) {
            Button(L10n.text("OK"), role: .cancel) { addedMessage = nil }
        } message: {
            Text(addedMessage ?? "")
        }
        #endif
        #if DEBUG
        .task { await NovelQA.start(openRoute: openRoute) }
        #endif
    }

    private var sectionSwitch: some View {
        SectionSwitch(items: NovelSection.allCases.map { .init(value: $0, title: $0.title, symbol: $0.symbol) }, chosen: $chosen, name: "novel") {
            #if os(tvOS)
            RouteLink { NovelSearchView() } label: { Label(L10n.text("Search Books"), systemImage: "magnifyingglass") }.glassPill()
                .accessibilityIdentifier("novel.search")
            if chosen == .library { NovelShelfControlsTV() }
            #endif
        }
    }

    @ViewBuilder private var parts: some View {
        switch chosen {
        case .library: NovelBookshelfView(reading: $reading) { chosen = .browse }
        case .browse: browse
        }
    }

    private var browse: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                    if featuredStyle != .off, featured.count > 2, store.currentExplore != nil {
                        MangaFeatured(comics: featured.map { ShelfVolume(id: $0.id, title: $0.name, detail: $0.author, cover: .book($0), scored: .init($0)) }, style: featuredStyle,
                                      width: proxy.size.width, above: proxy.safeAreaInsets.top, page: tint) { volume in
                            AnyView(Group { if let book = featured.first(where: { $0.id == volume.id }) { NovelDetailView(book: book) } })
                        } tell: { volume in
                            guard var book = featured.first(where: { $0.id == volume.id }) else { return nil }
                            if book.intro.isEmpty { book = (try? await NovelBooks.shared.details(book)) ?? book }
                            return .init(status: book.kind.split(whereSeparator: { ",， ".contains($0) }).first.map { ContentText.display(String($0)) }, blurb: book.intro)
                        }
                        .transition(.opacity)
                    } else {
                        Color.clear.frame(height: max(0, Layout.gutter - Layout.sectionSpacing))
                    }
                    if let source = store.currentExplore {
                        NovelExploreBrowse(source: source, found: { books in
                            guard books.count > 2, books.map(\.id) != featured.map(\.id) else { return }
                            withAnimation(ContinuousMotion.settle) { featured = books }
                        })
                        .id(source.key + source.revision)
                    } else if store.searchable.isEmpty {
                        EmptyResults(symbol: "books.vertical", title: L10n.text("No Book Sources"),
                                     message: L10n.text("Turn on book sources under Sources › Book Sources to read here."))
                    } else {
                        EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search Books"),
                                     message: L10n.text("Your sources have no explore pages. Search for a title or an author."),
                                     action: L10n.text("Search Books"), actionSymbol: "magnifyingglass") { openRoute?(Route { AnyView(NovelSearchView()) }) }
                    }
                }
                .padding(.bottom, Layout.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if !os(tvOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .background { MangaTintedBackdrop(tint: featuredStyle == .off || featured.isEmpty ? nil : tint.tint, scene: tint.scene).underSectionBar() }
        .onChange(of: store.currentExplore?.key) { featured = []; tint.tint = nil; tint.scene = nil }
    }

    // MARK: The bar

    #if !os(tvOS)
    /// The switch in the middle and one menu at the end hold everything the page has.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        #if os(iOS)
        // A wide iPad has its tabs in the middle of the bar: beside them the switch needs no second row.
        ToolbarItem(placement: roomy ? .topBarLeading : .principal) { if !nothing { sectionSwitch } }
        #else
        ToolbarItem(placement: .principal) { if !nothing { sectionSwitch } }
        #endif
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if !nothing {
                    if chosen == .library {
                        #if os(iOS)
                        StandardLayoutButton(page: .books)
                        #endif
                        Menu(L10n.text("Category"), menuIcon: "tag") { NovelShelfCategoryPicker() }
                        Menu(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down") { NovelShelfSortPicker() }
                        Menu(L10n.text("Bookshelf Style"), menuIcon: "books.vertical") { MangaShelfStylePicker(key: NovelShelfKeys.style) }
                        // Audiobooks already have a page of their own; this keeps them off this shelf (#10740).
                        if hidesAudiobooks || store.enabledSources.contains(where: \.isAudio) || store.shelf.contains(where: \.book.isAudio) {
                            Toggle(L10n.text("Hide Audiobooks on Bookshelf"), menuIcon: "eye.slash", isOn: $hidesAudiobooks)
                                .accessibilityIdentifier("novel.shelf.hideAudiobooks")
                        }
                    } else {
                        Menu(L10n.text("Featured Books"), menuIcon: "rectangle.portrait") {
                            MangaFeaturedPicker(key: NovelShelfKeys.featured, standard: .cards, title: L10n.text("Featured Books"))
                        }
                    }
                }
                Section {
                    if !store.searchable.isEmpty {
                        Button(L10n.text("Search Books"), menuIcon: "magnifyingglass") { openRoute?(Route { AnyView(NovelSearchView()) }) }
                            .accessibilityIdentifier("novel.search")
                    }
                    if chosen == .library, !NovelBookshelf.kept(store.shelf, hidingAudiobooks: hidesAudiobooks).isEmpty {
                        let hide = hidesAudiobooks
                        Button(L10n.text("Search Bookshelf"), menuIcon: "text.magnifyingglass") { openRoute?(Route { AnyView(NovelShelfView(hidesAudio: hide)) }) }
                        Button(L10n.text("Select Books"), menuIcon: "checklist") { openRoute?(Route { AnyView(NovelShelfView(hidesAudio: hide, startsEditing: true)) }) }
                            .accessibilityIdentifier("novel.shelf.edit")
                    }
                    // Hidden audiobooks stay within reach even with Music's library or the Audiobooks section switched off.
                    if chosen == .library, hidesAudiobooks {
                        Button(L10n.text("Audiobooks"), menuIcon: "waveform") { openRoute?(Route { AnyView(NovelShelfView(onlyAudio: true)) }) }
                            .accessibilityIdentifier("novel.shelf.audiobooks")
                    }
                }
                Section {
                    Button(L10n.text("Import Books"), menuIcon: "square.and.arrow.down") { importing = true }.accessibilityIdentifier("novel.import")
                    Button(L10n.text("Add by URL"), menuIcon: "link") { addingByURL = true }.accessibilityIdentifier("novel.addByURL")
                }
                Section {
                    Button(L10n.text("Book Sources"), menuIcon: "server.rack") { openRoute?(Route { AnyView(NovelSourcesView()) }) }
                    Button(L10n.text("Settings"), menuIcon: "gearshape") { showingSettings = true }.accessibilityIdentifier("novel.settings")
                }
            } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
            .menuIndicator(.hidden)
            .accessibilityLabel(L10n.text("More")).accessibilityIdentifier("novel.page.more")
        }
    }
    #endif

    #if !os(tvOS)
    private func runImport(_ urls: [URL]) async {
        let results = await store.importLocalBooks(urls: urls)
        let imported = results.filter { $0.book != nil }.count
        let failed = results.filter { $0.error != nil }
        if failed.isEmpty {
            importMessage = L10n.text("Imported %lld book(s).", imported)
        } else {
            let lines = failed.map { "\($0.fileName): \($0.error ?? "")" }
            let summary = imported > 0 ? L10n.text("Imported %lld book(s).", imported) : ""
            importMessage = summary.isEmpty ? lines.joined(separator: "\n") : summary + "\n" + lines.joined(separator: "\n")
        }
    }
    #endif
}

#if !os(tvOS)
/// Adding a book by its page or contents address (#7640): paste the address, the switched-on
/// source for that site reads it, and the book joins the shelf — for a book search can't find.
/// A refusal (no source for the site, no title on the page) is said here, and nothing is added.
private struct NovelAddByURLSheet: View {
    let added: (NovelBook) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = NovelStore.shared
    @State private var address = ""
    @State private var adding = false
    @State private var failure: String?

    var body: some View {
        MusicSheet(title: L10n.text("Add by URL"), symbol: "link") {
            Form {
                Section {
                    TextField(L10n.text("Book Page or Contents Address"), text: $address)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .submitLabel(.go)
                        .onSubmit { add() }
                        .accessibilityIdentifier("novel.addByURL.address")
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(.red)
                    }
                } footer: {
                    Text(L10n.text("Paste a book's page or table-of-contents address. The switched-on book source for that site reads it and the book joins the Bookshelf."))
                }
                Section {
                    Button(adding ? L10n.text("Adding…") : L10n.text("Add to Bookshelf")) { add() }
                        .disabled(adding || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("novel.addByURL.add")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
        }
    }

    private func add() {
        guard !adding else { return }
        adding = true
        failure = nil
        Task {
            do {
                let book = try await store.addToShelf(urlText: address)
                adding = false
                dismiss()
                added(book)
            } catch {
                adding = false
                failure = error.novelMessage
            }
        }
    }
}

/// File types the local-book importer accepts. EPUB's type is not in `UTType`'s standard set on all SDKs.
private enum NovelImportTypes {
    static let all: [UTType] = {
        var types: [UTType] = [.plainText, .pdf]
        if let epub = UTType("org.idpf.epub-container") { types.append(epub) }
        return types
    }()
}
#endif

/// Nothing to read yet: sources come from a Legado list added as a subscription.
private struct NovelWelcome: View {
    #if os(tvOS)
    private let icon: CGFloat = 132, titleSize: CGFloat = 46, text: CGFloat = 28, width: CGFloat = 960
    #else
    private let icon: CGFloat = 84, titleSize: CGFloat = 24, text: CGFloat = 15, width: CGFloat = 440
    #endif
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "text.book.closed.fill")
                .font(.system(size: icon * 0.42, weight: .bold)).foregroundStyle(Brand.accent)
                .frame(width: icon, height: icon).background(Brand.accent.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Text(L10n.text("Read Novels")).font(.system(size: titleSize, weight: .bold))
            Text(L10n.text("Turn on book sources under Sources › Book Sources to read here."))
                .font(.system(size: text)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: width)
            // Also the page's only focusable control on Apple TV, so Back works when the section opens directly.
            RouteLink { NovelSourcesView() } label: { Label(L10n.text("Book Sources"), systemImage: "books.vertical") }
                .controlButton(prominent: true).padding(.top, 10)
                .accessibilityIdentifier("novel.welcome.sources")
        }
        .padding(Layout.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvFocusSection()
    }
}

// MARK: - Explore

/// One source's explore lists (`exploreUrl`): its categories as chips, the chosen one as a grid.
struct NovelExploreBrowse: View {
    let source: NovelSource
    /// On the Audiobooks page's own browsing (#10045): takes the audiobook source picked, and leaves Novels' alone.
    var choose: ((String) -> Void)? = nil
    /// Told the first books of the list on show, for the covers over it.
    var found: (([NovelBook]) -> Void)? = nil
    @Environment(Store.self) private var appStore
    @State private var store = NovelStore.shared
    @State private var kinds: [NovelExploreKind]?
    @State private var failure: String?
    @State private var selected = ""
    @State private var choosingSource = false
    /// The list each heading was left at.
    @State private var lastInSection: [Int: String] = [:]
    /// Every list under the heading shows, not one line of them; and whether that line holds more than fits.
    @State private var allLists = false
    @State private var stripOverflows: [Int: Bool] = [:]
    #if !os(tvOS)
    @Namespace private var sectionMark
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    #endif
    @State private var loadedRevision: Int?
    /// Searching this source alone, from the explore page itself: the words typed, and the words
    /// submitted. Empty `submitted` shows the explore lists again.
    @State private var query = ""
    @State private var submitted = ""
    @FocusState private var searchFocused: Bool
    #if os(tvOS)
    @State private var editingSearch = false
    @State private var searchDraft = ""
    #endif

    #if os(tvOS)
    private static let gutter = Layout.gutter
    #else
    private static let gutter = DiscoverLayout.gutter
    #endif
    private var listPinScope: String { PinnedTabs.scope(kind: "novel", owner: source.key) }
    private var revision: Int { store.exploreRevisions[source.key, default: 0] }
    /// The source's explore lists with the pinned ones first, in pin order.
    private var orderedLists: [(key: String, kind: NovelExploreKind)] {
        appStore.pinnedTabs.arrange(entries, scope: listPinScope, id: \.key)
    }

    private var lists: [NovelExploreKind] { (kinds ?? []).filter { !$0.url.isEmpty } }
    /// The lists with an identity each: a repeated entry (each filter dimension's 全部) is its own chip (#5462).
    private var entries: [(key: String, kind: NovelExploreKind)] {
        zip(NovelExploreKind.keys(lists), lists).map { (key: $0.0, kind: $0.1) }
    }
    /// The rows the source lays out, when it lays out more than one: headings and `layout_wrapBefore`
    /// kinds start rows, so filter dimensions stop running together in one strip. Grouped rows keep the
    /// source's order — pinning would pull a kind out of its dimension — so pins apply only to the single
    /// row a source without dimensions gets, heading or not, as before.
    private var groupedEntries: [(heading: String?, entries: [(key: String, kind: NovelExploreKind)])]? {
        let groups = NovelExploreKind.groups(kinds ?? [])
        guard groups.count > 1 else { return nil }
        var rest = entries[...]
        return groups.map { group in
            defer { rest = rest.dropFirst(group.kinds.count) }
            return (heading: group.heading, entries: Array(rest.prefix(group.kinds.count)))
        }
    }
    /// The source's headings with what is under each: the page shows one at a time. A row without a heading belongs to the
    /// one before it. nil without at least two, when the rows show as they are.
    private var sections: [(title: String, rows: [[(key: String, kind: NovelExploreKind)]])]? {
        guard let groupedEntries else { return nil }
        var sections: [(title: String, rows: [[(key: String, kind: NovelExploreKind)]])] = []
        for group in groupedEntries {
            if let heading = group.heading { sections.append((heading, [group.entries])) }
            else if sections.isEmpty { sections.append((L10n.text("All"), [group.entries])) }
            else { sections[sections.count - 1].rows.append(group.entries) }
        }
        return sections.count > 1 ? sections : nil
    }
    /// A heading's lists as genres with their own lists, when the source has them so; else nil.
    private func branches(_ rows: [[(key: String, kind: NovelExploreKind)]]) -> [[(key: String, kind: NovelExploreKind)]]? {
        let entries = rows.flatMap { $0 }
        return NovelExploreKind.branches(entries.map(\.kind))?.map { Array(entries[$0]) }
    }
    /// The heading whose list is on show.
    private func section(of key: String?) -> Int {
        sections?.firstIndex { $0.rows.contains { $0.contains { $0.key == key } } } ?? 0
    }
    /// Goes to a heading: to the list last read under it, or its first.
    private func show(section index: Int) {
        guard let sections, sections.indices.contains(index), index != section(of: current?.key) else { return }
        if let key = current?.key { lastInSection[section(of: key)] = key }
        let keys = sections[index].rows.flatMap { $0.map(\.key) }
        guard let key = lastInSection[index].flatMap({ keys.contains($0) ? $0 : nil }) ?? keys.first else { return }
        withAnimation(ContinuousMotion.settle) { allLists = false; selected = key }
    }
    private var current: (key: String, kind: NovelExploreKind)? {
        entries.first { $0.key == selected } ?? (groupedEntries == nil ? orderedLists.first : entries.first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            header
            Group {
            if !submitted.isEmpty {
                NovelBookGrid(id: source.key + "search:" + submitted, gutter: Self.gutter) { page in
                    try await NovelBooks.shared.search(source.key, keyword: submitted, page: page)
                }
                .id(revision)
            } else if loadedRevision != revision {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            } else if let current {
                NovelBookGrid(id: source.key + current.key, kept: { await NovelBooks.shared.keptExplore(source.key, url: current.kind.url) }, found: found, gutter: Self.gutter) { page in
                    try await NovelBooks.shared.explore(source.key, url: current.kind.url, page: page)
                }
                .id(revision)
            } else if let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                    Task { await load() }
                }
            } else {
                EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search Books"), message: L10n.text("This source has no explore lists. Search it instead."))
            }
            }
            #if !os(tvOS)
            // Tapping the lists or results puts the keyboard away without eating the tap:
            // category chips and books still receive it (simultaneous, not exclusive).
            .simultaneousGesture(TapGesture().onEnded { if searchFocused { searchFocused = false } })
            #endif
        }
        .task(id: revision) { if loadedRevision != revision { await load() } }
        // Picking a category leaves the search and shows that list again.
        .onChange(of: selected) { _, _ in query = ""; submitted = ""; searchFocused = false }
        #if os(tvOS)
        .alert(L10n.text("Search This Source"), isPresented: $editingSearch) {
            TextField(L10n.text("Search"), text: $searchDraft).autocorrectionDisabled()
            Button(L10n.text("Search")) { query = searchDraft; submitSearch() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #endif
    }

    private func submitSearch() {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        submitted = keyword
        #if !os(tvOS)
        // Results replace the lists below; the keyboard would cover them.
        searchFocused = false
        #endif
    }

    /// A compact field at the explore header: about two characters wide until it is focused or
    /// holds words, then it grows to type in. Submitting searches this source alone and shows
    /// the results where the explore lists were; clearing it brings the lists back.
    #if !os(tvOS)
    @ViewBuilder private var searchField: some View {
        if source.searchable {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).allowsHitTesting(false)
                TextField(L10n.text("Search"), text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onSubmit { submitSearch() }
                    .onChange(of: query) { _, text in
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { submitted = "" }
                    }
                    .accessibilityIdentifier("novel.explore.search")
                if !query.isEmpty {
                    Button { query = ""; submitted = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Clear"))
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            #if os(tvOS)
            .frame(width: searchFocused || !query.isEmpty ? 420 : 160, height: 64)
            // GlassKit's glassOrFill isn't built for tvOS; the field keeps the flat fill there.
            .background(Color.primary.opacity(0.06), in: Capsule())
            #else
            .frame(width: searchFocused || !query.isEmpty ? 240 : 96, height: SourceStrip.controlSize)
            .glassOrFill(.regular, Color.primary.opacity(0.06), in: Capsule())
            // The whole capsule focuses the field. Not on Apple TV: there the field takes the remote's press itself.
            .contentShape(Capsule())
            .onTapGesture { searchFocused = true }
            #endif
            .animation(.easeInOut(duration: 0.2), value: searchFocused)
            .animation(.easeInOut(duration: 0.2), value: query.isEmpty)
        }
    }
    #endif

    private func load() async {
        let requestedRevision = revision
        loadedRevision = nil
        failure = nil
        // The lists as last seen show at once; the source's answer replaces them (#2121).
        let kept = await NovelBooks.shared.keptExploreKinds(source.key)
        guard !Task.isCancelled, revision == requestedRevision else { return }
        if let kept { kinds = kept; loadedRevision = requestedRevision }
        do {
            let loaded = try await NovelBooks.shared.exploreKinds(source.key)
            guard !Task.isCancelled, revision == requestedRevision else { return }
            kinds = loaded
        } catch {
            guard !Task.isCancelled, revision == requestedRevision, kept == nil else { return }
            kinds = nil
            failure = error.novelMessage
        }
        loadedRevision = requestedRevision
        #if DEBUG
        // `-qaNovelSection <n>` goes to the source's nth heading; `-qaNovelList <n>` to the nth list under it.
        if let index = UserDefaults.standard.string(forKey: "qaNovelSection").flatMap({ Int($0) }) {
            show(section: index)
            if let list = UserDefaults.standard.string(forKey: "qaNovelList").flatMap({ Int($0) }), let keys = sections?[index].rows.flatMap({ $0.map(\.key) }), keys.indices.contains(list) { selected = keys[list] }
        }
        #endif
    }

    @ViewBuilder private var header: some View {
        #if os(tvOS)
        // As on iPhone (owner, 12-22): a heading, then the source's name (it opens the list of sources to browse) and
        // Search This Source. It replaces a small bare text field and a chip for every book source that explores, which
        // with a list of thousands drew them all at once and made the page crawl.
        let currentKey = current?.key
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Browse Books"))
            HStack(spacing: 20) {
                RouteLink { NovelExploreSourcePickerTV(current: source.key, onlyAudio: choose != nil, pick: choose) } label: {
                    HStack(spacing: 10) {
                        Text(ContentText.display(source.name)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 22, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .glassPill()
                .accessibilityIdentifier("novel.explore.source")
                if source.searchable {
                    Button { searchDraft = submitted; editingSearch = true } label: {
                        Label(submitted.isEmpty ? L10n.text("Search This Source") : submitted, systemImage: "magnifyingglass").lineLimit(1)
                    }
                    .glassPill()
                    .accessibilityIdentifier("novel.explore.search")
                    if !submitted.isEmpty {
                        Button { query = ""; submitted = "" } label: { Label(L10n.text("Clear"), systemImage: "xmark") }
                            .glassPill()
                    }
                }
            }
            if let sections {
                let shown = section(of: currentKey)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(sections.indices, id: \.self) { index in
                            Button { show(section: index) } label: { Text(ContentText.display(sections[index].title)).lineLimit(1) }
                                .glassPill(selected: index == shown)
                                .accessibilityAddTraits(index == shown ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollClipDisabled().tvFocusSection()
                let branches = branches(sections[shown].rows)
                let branch = branches?.first { $0.contains { $0.key == currentKey } }
                let rows = branches.map { [$0.map { $0[0] }] } ?? sections[shown].rows
                ForEach(rows.indices, id: \.self) { row in
                    ChipRow {
                        LazyHStack(spacing: 10) {
                            ForEach(rows[row], id: \.key) { entry in
                                Chip(title: ContentText.display(entry.kind.title), selected: entry.key == (branch?[0].key ?? currentKey)) { selected = entry.key }
                            }
                        }
                    }
                    .id(shown).tvFocusSection()
                }
                if let branch, branch.count > 1 {
                    ChipRow {
                        LazyHStack(spacing: 10) {
                            ForEach(branch, id: \.key) { entry in
                                Chip(title: entry.key == branch[0].key ? L10n.text("All") : ContentText.display(entry.kind.title), selected: entry.key == currentKey) { selected = entry.key }
                            }
                        }
                    }
                    .id(branch[0].key).tvFocusSection()
                }
            } else if let groupedEntries {
                ForEach(Array(groupedEntries.enumerated()), id: \.offset) { _, group in
                    // Lazy: a source may list hundreds of categories (起点中文 has 326), and a chip for each drawn at
                    // once held the main thread for seconds when the page opened (owner, 12-22).
                    ChipRow {
                        LazyHStack(spacing: 10) {
                            ForEach(group.entries, id: \.key) { entry in
                                Chip(title: ContentText.display(entry.kind.title), selected: entry.key == currentKey) { selected = entry.key }
                            }
                        }
                    }
                }
            } else if lists.count > 1 {
                ChipRow {
                    LazyHStack(spacing: 10) {
                        ForEach(orderedLists, id: \.key) { entry in
                            let pinned = appStore.pinnedTabs.contains(scope: listPinScope, id: entry.key)
                            Chip(title: ContentText.display(entry.kind.title), selected: entry.key == currentKey, symbol: pinned ? "pin.fill" : nil) { selected = entry.key }
                                .pinTabMenu(pinned: pinned) {
                                    appStore.pinnedTabs.toggle(scope: listPinScope, id: entry.key)
                                    if !pinned { selected = entry.key }
                                }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Layout.gutter)
        .tvFocusSection()
        #else
        VStack(alignment: .leading, spacing: 10) {
            if compact { browseTitle }
            HStack(spacing: 8) {
                if !compact { browseTitle.padding(.trailing, 6) }
                // A searchable page rather than a menu: with a big book library the menu meant flipping past
                // every name to change the explore source (#4020).
                Button { choosingSource = true } label: {
                    HStack(spacing: 6) {
                        Text(ContentText.display(source.name)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).tint(.primary)
                .accessibilityIdentifier("novel.explore.source")
                .sheet(isPresented: $choosingSource) {
                    NovelExploreSourcePicker(current: source.key, onlyAudio: choose != nil) { key in
                        if let choose { choose(key) } else { store.exploreSource = key }
                    }
                }
                Spacer(minLength: 0)
                searchField
            }
            if let sections {
                let shown = section(of: current?.key)
                sectionTabs(sections.map(\.title), shown: shown)
                VStack(alignment: .leading, spacing: 8) {
                    if let branches = branches(sections[shown].rows) {
                        let branch = branches.first { $0.contains { $0.key == current?.key } }
                        lists(of: [branches.map { $0[0] }], on: branch?[0].key, section: shown)
                        if let branch, branch.count > 1 { sublists(branch).id(branch[0].key).transition(.opacity) }
                    } else {
                        lists(of: sections[shown].rows, on: current?.key, section: shown)
                    }
                }
                .id(shown).transition(.opacity)
            } else if let groupedEntries {
                ForEach(Array(groupedEntries.enumerated()), id: \.offset) { _, group in
                    SourceStrip(items: group.entries.map { .init(id: $0.key, name: ContentText.display($0.kind.title)) },
                                selection: current?.key ?? "", select: { selected = $0 })
                        .environment(\.glassControls, false)
                }
            } else if lists.count > 1 {
                SourceStrip(items: orderedLists.map { .init(id: $0.key, name: ContentText.display($0.kind.title), pinned: appStore.pinnedTabs.contains(scope: listPinScope, id: $0.key)) },
                            selection: current?.key ?? "", select: { selected = $0 },
                            actions: { id in AnyView(PinTabButton(pinned: appStore.pinnedTabs.contains(scope: listPinScope, id: id)) {
                                appStore.pinnedTabs.toggle(scope: listPinScope, id: id)
                                if appStore.pinnedTabs.contains(scope: listPinScope, id: id) { selected = id }
                            }) })
                    // Plain chips: glass ones in the scrolling page made SwiftUI rework their glass every frame, a
                    // dropped frame in five while scrolling (measured with -qaNovelAutoScroll; plain: none).
                    .environment(\.glassControls, false)
            }
        }
        .padding(.horizontal, DiscoverLayout.gutter)
        #endif
    }

    #if !os(tvOS)
    private var compact: Bool {
        #if os(macOS)
        false
        #else
        sizeClass == .compact
        #endif
    }

    private var browseTitle: some View {
        Text(L10n.text("Browse Books")).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1).fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    /// The source's headings as a line of words, the one on show underlined: plain, so the lists under them are the only
    /// chips. It scrolls when a source has many.
    private func sectionTabs(_ titles: [String], shown: Int) -> some View {
        ScrollStrip(scrollTo: "section\(shown)") {
            HStack(spacing: 24) {
                ForEach(titles.indices, id: \.self) { index in
                    let on = index == shown
                    Button { show(section: index) } label: {
                        Text(ContentText.display(titles[index])).font(.subheadline.weight(on ? .bold : .medium)).lineLimit(1)
                            .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .frame(height: 32)
                            .overlay(alignment: .bottom) {
                                if on { Capsule().fill(Color.primary).frame(height: 2.5).matchedGeometryEffect(id: "mark", in: sectionMark) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .id("section\(index)")
                }
            }
            .scrollTargetLayout()
        }
        .accessibilityIdentifier("novel.explore.sections")
    }

    /// The lists under a heading on one line, with a button for all of them at once when they don't fit.
    private func lists(of rows: [[(key: String, kind: NovelExploreKind)]], on: String?, section: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.indices, id: \.self) { row in
                    SourceStrip(items: rows[row].map { .init(id: $0.key, name: ContentText.display($0.kind.title)) },
                                selection: on ?? "", select: { key in withAnimation(ContinuousMotion.settle) { selected = key } }, wraps: allLists,
                                overflows: { stripOverflows[section] = $0 })
                        .environment(\.glassControls, false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if stripOverflows[section] == true || allLists {
                Button { withAnimation(ContinuousMotion.settle) { allLists.toggle() } } label: {
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                        .rotationEffect(.degrees(allLists ? 180 : 0))
                        .frame(width: 30, height: 30)
                        .background(Color.primary.opacity(0.09), in: Circle())
                        .frame(height: Self.chipHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .help(L10n.text(allLists ? "Show Less" : "Show All"))
                .accessibilityLabel(L10n.text(allLists ? "Show Less" : "Show All"))
                .accessibilityIdentifier("novel.explore.all")
            }
        }
    }
    private static let chipHeight = SourceStrip.controlSize

    /// What is under a genre, quieter than the genres: words, the one on show on a faint plate.
    private func sublists(_ branch: [(key: String, kind: NovelExploreKind)]) -> some View {
        ScrollStrip(scrollTo: current?.key) {
            HStack(spacing: 2) {
                ForEach(branch, id: \.key) { entry in
                    let on = entry.key == current?.key
                    Button { withAnimation(ContinuousMotion.highlight) { selected = entry.key } } label: {
                        Text(entry.key == branch[0].key ? L10n.text("All") : ContentText.display(entry.kind.title))
                            .font(.subheadline.weight(on ? .semibold : .regular)).lineLimit(1)
                            .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .padding(.horizontal, 12).frame(height: Self.subHeight)
                            .background { if on { Capsule().fill(Color.primary.opacity(0.12)).matchedGeometryEffect(id: "sub", in: sectionMark) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .id(entry.key)
                }
            }
            .scrollTargetLayout()
        }
        .accessibilityIdentifier("novel.explore.sublists")
    }
    #if os(macOS)
    private static let subHeight: CGFloat = 26
    #else
    private static let subHeight: CGFloat = 36
    #endif
    #endif
}

#if os(tvOS)
/// Apple TV's explore source chooser: a filter, then every source with explore lists as a row, drawn as it scrolls
/// into view (a list can hold thousands); picking one goes back to the page with it.
struct NovelExploreSourcePickerTV: View {
    let current: String
    /// From the Audiobooks page (#10045): the audiobook sources alone, and picking one leaves
    /// Novels' explore source as it was, as on the phone.
    var onlyAudio = false
    var pick: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var store = NovelStore.shared
    @State private var query = ""
    @FocusState private var focused: String?

    private var shown: [NovelSource] {
        (onlyAudio ? store.audioExplorable : store.explorable).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        TVSettingsListPage(symbol: "text.book.closed", title: L10n.text("Book Sources"), subtitle: L10n.text("%lld sources", shown.count)) {
            TVSettingsSection {
                TVSettingsField(title: L10n.text("Search Sources"), text: $query, prose: true, emptyValue: L10n.text("All"))
            }
            // Books first; audiobook sources (听书, #1130), whose chapters play in the music player, under their own heading.
            let books = shown.filter { !$0.isAudio }, audio = shown.filter(\.isAudio)
            if !books.isEmpty {
                TVSettingsSection(title: audio.isEmpty ? nil : L10n.text("Books")) { rows(books) }
            }
            if !audio.isEmpty {
                TVSettingsSection(title: L10n.text("Audiobooks"),
                                  footer: L10n.text("Their chapters are recordings, which play in the music player.")) { rows(audio) }
            }
        }
        // On the source being browsed, as the comic source picker does (#10511).
        .defaultFocus($focused, current)
    }

    private func rows(_ sources: [NovelSource]) -> some View {
        TVSettingsColumns {
            ForEach(sources) { item in
                let chosen = item.key == current
                TVSettingsAction(title: ContentText.display(item.name), value: chosen ? "✓" : nil) {
                    if let pick { pick(item.key) } else { store.exploreSource = item.key }
                    dismiss()
                }
                .focused($focused, equals: item.key)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}
#endif

/// The explore source chooser (#4020): every source with explore lists, with a field to cut the names down.
struct NovelExploreSourcePicker: View {
    let current: String
    var onlyAudio = false
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = NovelStore.shared
    @State private var query = ""
    /// The source in use has been on screen since the list opened (#10511).
    @State private var currentShown = false

    private var shown: [NovelSource] {
        (onlyAudio ? store.audioExplorable : store.explorable).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        // Opens on the source in use rather than at the top, as the video source picker does (#9625).
        let target = query.isEmpty ? SourcePickerScroll.target(picked: current, visibleKeys: shown.map(\.key)) : nil
        MusicSheet(title: L10n.text("Book Sources"), symbol: "text.book.closed") {
            ScrollViewReader { proxy in
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L10n.text("Search Sources"), text: $query)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .accessibilityIdentifier("novel.explore.sourceSearch")
                    }
                }
                Section {
                    ForEach(shown) { item in
                        Button { pick(item.key); dismiss() } label: {
                            HStack {
                                Text(ContentText.display(item.name))
                                Spacer()
                                if item.key == current { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(item.key)
                        .onAppear { if item.key == current { currentShown = true } }
                    }
                }
            }
            // One `scrollTo` as the sheet appears comes before the lazy rows are laid out and is dropped, so ask
            // again, a tenth of a second apart, until the source in use has been on screen (about a second at most).
            .task(id: target) {
                guard let target, !currentShown else { return }
                for _ in 0..<12 {
                    await Task.yield()
                    proxy.scrollTo(target, anchor: .center)
                    try? await Task.sleep(for: .milliseconds(100))
                    if currentShown || Task.isCancelled { return }
                }
            }
            }
        }
    }
}

/// An audiobook source's lists, opened from the Audiobooks page (#10045). Another source picked at the top takes its
/// place here; the one Novels browses stays as it was.
struct NovelAudiobookSourcePage: View {
    let source: NovelSource
    @State private var store = NovelStore.shared
    @State private var picked: String?

    var body: some View {
        let current = store.audioExplorable.first { $0.key == picked ?? source.key } ?? source
        ScrollView {
            NovelExploreBrowse(source: current, choose: { picked = $0 }).id(current.key + current.revision)
                .padding(.vertical, Layout.gutter)
                .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        #if !os(tvOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .background { Backdrop() }
        .screenTitle(L10n.text("Audiobooks"))
        .musicPlayerInset()
    }
}

/// An endless grid of books, a page at a time.
struct NovelBookGrid: View {
    var id: String
    /// The first page as last seen, shown until `load` answers (#2121).
    var kept: (() async -> [NovelBook]?)? = nil
    var found: (([NovelBook]) -> Void)? = nil
    var gutter = Layout.gutter
    let load: (Int) async throws -> [NovelBook]
    @State private var books: [NovelBook] = []
    @State private var page = 0
    @State private var finished = false
    @State private var loading = false
    @State private var failure: String?
    /// Which list a load belongs to, as in the manga grid: switching filter mid-load left the new
    /// list blank with no button, its load refused by the old load's `loading` flag.
    @State private var generation = 0
    @State private var loadingGeneration: Int?
    /// The list whose books are shown. `.task(id:)` runs again each time the grid shows, and Back from a book emptied the
    /// list, loaded it again and lost the place it was scrolled to (#4360); a new list (another tab) still starts over.
    @State private var shownID: String?

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: NovelLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(books) { book in
                    NovelBookLink(book: book)
                        .onAppear { if book.id == books.last?.id { Task { await more() } } }
                }
            }
            .padding(.horizontal, gutter)
            if books.isEmpty, loading, failure == nil { ProgressView().padding(.top, 60) }
            footer
        }
        .onChange(of: books.prefix(8).map(\.id)) {
            guard let found else { return }
            var known = Set<String>()
            var first: [NovelBook] = []
            for book in books.prefix(30) where first.count < 8 && !book.cover.isEmpty && known.insert(book.id).inserted { first.append(book) }
            found(first)
        }
        .task(id: id) {
            guard shownID != id || books.isEmpty else { return }
            shownID = id
            await reset()
        }
    }

    @ViewBuilder private var footer: some View {
        if let failure {
            EmptyResults(symbol: "exclamationmark.triangle", title: books.isEmpty ? L10n.text("Unable to Load") : L10n.text("Unable to Load More"),
                         message: failure, action: L10n.text("Try Again")) { Task { await more() } }
        } else if books.isEmpty, finished {
            EmptyResults(symbol: "books.vertical", title: L10n.text("No Books"))
        } else if loading, !books.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(24)
        } else if !finished, !books.isEmpty {
            // Apple TV has no scrolling past the end to trigger the next page: a button does it.
            Button(L10n.text("Load More")) { Task { await more() } }.controlButton().frame(maxWidth: .infinity).padding(24)
        }
    }

    private func reset() async {
        generation += 1
        books = []; page = 0; finished = false; failure = nil
        if let kept {
            let gen = generation
            loading = true
            let last = await kept()
            guard gen == generation else { return }
            loading = false
            if let last { books = last }
        }
        await more()
    }

    private func more() async {
        let gen = generation
        guard loadingGeneration != gen, !finished else { return }
        loadingGeneration = gen
        loading = true; failure = nil
        defer {
            if loadingGeneration == gen { loadingGeneration = nil }
            if gen == generation { loading = false }
        }
        do {
            let found = try await load(page + 1)
            guard gen == generation else { return }
            // The first page takes the place of what was kept from last time.
            var known = page == 0 ? [] : Set(books.map(\.id))
            let fresh = found.filter { known.insert($0.id).inserted }
            books = page == 0 ? fresh : books + fresh
            page += 1
            // A list without pages answers every page with the same books.
            finished = fresh.isEmpty
        } catch is CancellationError {
        } catch {
            guard gen == generation, !Task.isCancelled else { return }
            failure = error.novelMessage
        }
    }
}

// MARK: - Search

/// Searches every switched-on source, a few at a time; the same book from several sources is one result.
/// From the Audiobooks page (`onlyAudio`, #11219) it asks the audiobook sources alone: that page's own
/// search field only filters the shelf, so a title not on it was never searched for at all.
struct NovelSearchView: View {
    var onlyAudio = false
    @State private var store = NovelStore.shared
    @State private var query = ""
    @State private var submitted = ""
    @State private var hits: [NovelSearchHit] = []
    @State private var searched = 0
    @State private var failed = 0
    @State private var total = 0
    @State private var running = false
    /// Set by Stop until the next search. Part of the search task's id, so Stop cancels it at once: it used to wait for
    /// the next source to answer, and with every slot on a slow source that was up to half a minute (#1841).
    @State private var stopping = false
    /// Which search is the current one: a cancelled search ends after the next one started, and must not clear its
    /// `running`.
    @State private var generation = 0
    @Environment(\.openRoute) private var openRoute
    /// Bumped to search the same words again (after the scope changes).
    @State private var round = 0

    /// `asked`: words to search for as it opens (a book on someone's profile).
    init(asked: String = "", onlyAudio: Bool = false) {
        self.onlyAudio = onlyAudio
        _query = State(initialValue: asked)
        _submitted = State(initialValue: asked)
    }

    /// The sources this search asks: the audiobook ones alone from the Audiobooks page, else the chosen scope.
    private var scope: [NovelSource] { onlyAudio ? store.audioSearchable : store.searchScope }
    private var title: String { L10n.text(onlyAudio ? "Search Audiobooks" : "Search Books") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                #if os(tvOS)
                if !onlyAudio { scopeChips }
                #endif
                #if os(tvOS)
                // One line: how to match, and how far the search is at its end. Stacked, they pushed No Results and its
                // advice below the screen (QA, 12-22).
                HStack(spacing: 24) {
                    dimensionPicker
                    modePicker
                    Spacer(minLength: 24)
                    if !submitted.isEmpty { progress }
                }
                .frame(minHeight: 66)
                .padding(.horizontal, Layout.gutter)
                .tvFocusSection()
                #else
                dimensionPicker.padding(.horizontal, Layout.gutter)
                modePicker.padding(.horizontal, Layout.gutter)
                #endif
                if submitted.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: title,
                                 message: onlyAudio ? L10n.text("Searches all %lld switched-on audiobook sources.", scope.count)
                                    : store.searchSource.map { L10n.text("Searches %@.", $0.name) }
                                    ?? (store.searchGroup == nil ? L10n.text("Searches all %lld switched-on book sources.", store.searchScope.count)
                                    : L10n.text("Searches the %lld switched-on sources in %@.", store.searchScope.count, store.searchGroup ?? "")))
                } else {
                    #if !os(tvOS)
                    progress.padding(.horizontal, Layout.gutter)
                    #endif
                    LazyVGrid(columns: NovelLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                        ForEach(hits) { hit in
                            NovelBookLink(book: hit.book, alternatives: hit.books, caption: caption(hit))
                        }
                    }
                    .padding(.horizontal, Layout.gutter)
                    if !running, hits.isEmpty {
                        EmptyResults(symbol: "books.vertical", title: L10n.text("No Results"),
                                     message: L10n.text("No source found “%@”. Try a shorter title, or the author's name.", submitted))
                    }
                }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .catalogSearchable(text: $query, prompt: L10n.text("Title or author"))
        .onSearchSubmit { submit(query) }
        // Emptied, the field ends the search, and the page and the next visit start empty: the words used to come back
        // whenever the page opened again (#1841).
        .onChange(of: query) { _, text in
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !submitted.isEmpty else { return }
            submitted = ""; hits = []; searched = 0; failed = 0; searchedKey = nil
            if !onlyAudio { store.lastSearch = ("", []) }
        }
        #if os(tvOS)
        // The tvOS keyboard has no return key that submits: search as the text settles.
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(1100))
            if !Task.isCancelled { submit(query) }
        }
        #endif
        .screenTitle(title)
        #if !os(tvOS)
        .toolbar { if !onlyAudio { ToolbarItem { scopeMenu } } }
        #endif
        .onChange(of: store.searchGroup) { _, _ in if !onlyAudio, !submitted.isEmpty { stopping = false; round += 1 } }
        .onChange(of: store.searchSourceKey) { _, _ in if !onlyAudio, !submitted.isEmpty { stopping = false; round += 1 } }
        .onChange(of: store.searchDimension) { _, _ in if !submitted.isEmpty { stopping = false; round += 1 } }
        .onChange(of: store.searchMode) { _, _ in if !submitted.isEmpty { stopping = false; round += 1 } }
        .task(id: "\(submitted)#\(round)#\(stopping)") { await search() }
        .onAppear {
            if !onlyAudio, submitted.isEmpty, !store.lastSearch.keyword.isEmpty {
                let keyword = store.lastSearch.keyword
                query = keyword; hits = store.lastSearch.hits; submitted = keyword; searchedKey = SearchKey(keyword: keyword, round: round)
            }
            #if DEBUG
            if let text = UserDefaults.standard.string(forKey: "qaNovelQuery"), submitted.isEmpty { query = text; submitted = text }
            #endif
        }
    }

    private struct SearchKey: Equatable {
        var keyword: String
        var round: Int
    }
    private var searchKey: SearchKey { SearchKey(keyword: submitted, round: round) }

    @State private var openedFirst = false
    /// The `searchKey` whose results are already on screen (from a run or `store.lastSearch`), so returning from a
    /// book's page does not run `.task(id:)` again (#2125).
    @State private var searchedKey: SearchKey?

    private func submit(_ text: String) {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, keyword != submitted || stopping else { return }
        // The same words again after Stop search again.
        searchedKey = nil
        stopping = false
        submitted = keyword
    }

    private func caption(_ hit: NovelSearchHit) -> String {
        let count = hit.books.count
        let sources = count == 1 ? store.name(of: hit.book.sourceKey) : L10n.text("%lld sources", count)
        return ContentText.display(hit.book.author.isEmpty ? sources : hit.book.author + " · " + sources)
    }

    /// What the search matches: the title, or the author (#2974).
    private var dimensionPicker: some View {
        Picker(L10n.text("Search By"), selection: $store.searchDimension) {
            Text(L10n.text("Title")).tag(CatalogSearchDimension.title)
            Text(L10n.text("Author")).tag(CatalogSearchDimension.author)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
        .accessibilityIdentifier("novel.search.dimension")
    }

    private var modePicker: some View {
        Picker(L10n.text("Search Mode"), selection: $store.searchMode) {
            Text(L10n.text("Fuzzy")).tag(CatalogSearchMode.fuzzy)
            Text(L10n.text("Exact")).tag(CatalogSearchMode.exact)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
        .accessibilityIdentifier("novel.search.mode")
    }

    @ViewBuilder private var progress: some View {
        if running || failed > 0 {
            HStack(spacing: 10) {
                if running { ProgressView().appControlSize(.small) }
                Text(running ? L10n.text("Searched %lld of %lld sources", searched, total)
                             : L10n.text("%lld sources didn't answer", failed))
                    #if os(tvOS)
                    .font(.system(size: 25)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    #else
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    #endif
                if running {
                    Button(L10n.text("Stop")) { stopping = true }
                        #if os(tvOS)
                        .controlButton()
                        #else
                        .buttonStyle(.borderless).font(.footnote.weight(.semibold))
                        #endif
                        .accessibilityIdentifier("novel.search.stop")
                }
            }
        }
    }

    private var scopeTitle: String {
        store.searchSource?.name ?? store.searchGroup ?? L10n.text("All Sources")
    }

    #if !os(tvOS)
    /// Where to search: every source that is on, one group of them (big lists file thousands under groups),
    /// or the source being explored (#2873).
    private var scopeMenu: some View {
        Menu {
            Picker(L10n.text("Search In"), selection: Binding(get: { store.searchSourceKey != nil ? "__current__" : (store.searchGroup ?? "") }, set: { store.searchSourceKey = nil; store.searchGroup = $0.isEmpty ? nil : $0 })) {
                Text(L10n.text("All Sources (%lld)", store.searchable.count)).tag("")
                ForEach(store.searchGroups, id: \.name) { group in Text("\(group.name) (\(group.count))").tag(group.name) }
            }
            .pickerStyle(.inline)
            if let current = store.currentSearchSource {
                Button {
                    store.searchSourceKey = current.key; store.searchGroup = nil
                } label: {
                    Label(ContentText.display(current.name), menuIcon: store.searchSourceKey == current.key ? "checkmark" : "book")
                }
                .accessibilityLabel(L10n.text("Current Source"))
            }
        } label: {
            Label(scopeTitle, systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(L10n.text("Search In"))
        .accessibilityIdentifier("novel.search.scope")
    }
    #else
    private var scopeChips: some View {
        ChipRow {
            HStack(spacing: 10) {
                Chip(title: L10n.text("All Sources (%lld)", store.searchable.count), selected: store.searchGroup == nil && store.searchSourceKey == nil) { store.searchSourceKey = nil; store.searchGroup = nil }
                ForEach(store.searchGroups.prefix(30), id: \.name) { group in
                    Chip(title: "\(ContentText.display(group.name)) (\(group.count))", selected: store.searchGroup == group.name) { store.searchSourceKey = nil; store.searchGroup = group.name }
                }
                if let current = store.currentSearchSource {
                    Chip(title: ContentText.display(current.name), selected: store.searchSourceKey == current.key) {
                        store.searchSourceKey = current.key; store.searchGroup = nil
                    }
                }
            }
        }
        .padding(.horizontal, Layout.gutter)
        .tvFocusSection()
    }
    #endif

    private func search() async {
        guard !submitted.isEmpty, !stopping else { return }
        let key = searchKey
        guard searchedKey != key else { return }
        let keyword = submitted
        let sources = scope
        generation += 1
        let mine = generation
        hits = []; searched = 0; failed = 0; total = sources.count; running = true
        defer { if generation == mine { running = false } }
        // A big list holds thousands of sources. Merging and publishing on every answer used to sort the accumulated
        // hits and redraw the grid thousands of times on the main thread, which made the search look even slower than
        // the network. Collect answers for a short interval instead; they are merged in arrival order, so the result
        // is the same. Cancelling this task (Stop, new words, leaving the page) ends the loop and drops the stream,
        // which cancels the searches still running.
        var pending: [[NovelBook]] = []
        var lastFlush = ContinuousClock.now
        for await answer in NovelBooks.search(keyword, in: sources) {
            if Task.isCancelled || key != searchKey { break }
            searched += 1
            searchedKey = key
            switch answer.result {
            case .success(let books): pending.append(books)
            case .failure: failed += 1
            }
            let now = ContinuousClock.now
            guard pending.count >= 8 || lastFlush.duration(to: now) >= .milliseconds(120) else { continue }
            flush(&pending, keyword: keyword, generation: mine)
            lastFlush = now
        }
        // Only the current search flushes what it collected. A search replaced by new words or a scope
        // change used to flush its pending answers here anyway, merging the old words' books into the new
        // search's grid and overwriting `store.lastSearch` with the old keyword.
        if !pending.isEmpty, key == searchKey { flush(&pending, keyword: keyword, generation: mine) }
        if !Task.isCancelled, key == searchKey { searchedKey = key }
    }

    /// Merges the answers collected since the last flush in one pass: one sort and one published change instead of
    /// one per source. The books keep their arrival order, which is what `merge` uses to break equal ranks.
    private func flush(_ pending: inout [[NovelBook]], keyword: String, generation mine: Int) {
        guard !pending.isEmpty, generation == mine else { return }
        NovelBooks.merge(pending.flatMap { $0 }, into: &hits, keyword: keyword,
                         dimension: store.searchDimension, mode: store.searchMode)
        pending.removeAll()
        // The audiobook search leaves Novels' last search as it was: its hits are not that search's.
        if !onlyAudio { store.lastSearch = (keyword, hits) }
        #if DEBUG
        // `-qaNovelOpenFirst 1`: opens the first exact match once a few sources have it.
        if UserDefaults.standard.bool(forKey: "qaNovelOpenFirst"), let hit = hits.first, hit.books.count >= 2, !openedFirst {
            openedFirst = true
            openRoute?(Route { AnyView(NovelDetailView(book: hit.book, alternatives: hit.books)) })
        }
        #endif
    }
}

// MARK: - Shelf

extension View {
    /// A chapter check can push the tapped book out of the first 20 while it loads (#8348).
    /// Keep the cover on the page so losing the card doesn't dismiss the reader. The Favorites
    /// page's bookshelf section reads through it too (#9080).
    func shelfReader(_ reading: Binding<NovelReading?>) -> some View {
        #if os(macOS)
        self
        #else
        modifier(ShelfReader(reading: reading))
        #endif
    }
}

#if !os(macOS)
private struct ShelfReader: ViewModifier {
    @Binding var reading: NovelReading?
    /// The book tapped, whose cover the reader grows out of.
    @State private var opened = OpenedCover()
    @Environment(\.coverZoomSpace) private var covers
    func body(content: Content) -> some View {
        content.environment(\.openedCover, opened)
            .fullScreenCover(item: $reading) {
                NovelReaderView(reading: $0).interactiveDismissDisabled().grows(from: opened.zoom).environment(\.coverZoomSpace, covers)
            }
    }
}
#endif

struct NovelShelfView: View {
    /// From Music's Audiobooks tile (#8044): the shelf's audiobooks only, under their own title.
    var onlyAudio = false
    /// From the Novels page with audiobooks hidden on its shelf (#10740).
    var hidesAudio = false
    /// Opened to choose books: with the ticks out.
    var startsEditing = false
    @Environment(\.openRoute) private var openRoute
    @State private var store = NovelStore.shared
    @State private var reading: NovelReading?
    @State private var started = false
    /// A full shelf is long: a search finds a book by its title or author, as typed or by pinyin (#7271).
    @State private var query = ""
    /// Books and audiobooks share one shelf, mixed together; these chips show one kind at a time
    /// (#2168, #6181, #7369). They appear only on a shelf that holds both kinds.
    private enum ShelfKind { case all, books, audio }
    @State private var kind = ShelfKind.all
    #if !os(tvOS)
    /// The filter by time or source (#10675), and Edit: a card then ticks instead of opening, so a full shelf can be
    /// emptied at once (#1845).
    @State private var picks = ReadingPicks()
    #endif
    #if os(iOS)
    /// Dragging across covers ticks a run of them, as Playback History does (#10742).
    @State private var selectionFrames: [String: CGRect] = [:]
    @State private var swipe: HistorySwipeSelection?
    @State private var ignoredSwipe = false
    /// When a swipe last selected, so the tap a short one ends in doesn't undo it.
    @State private var lastSwipe = Date.distantPast
    @GestureState private var swiping = false
    private static let selectionSpace = "novelShelfSelection"
    #endif
    /// The shelf's order (#8490), kept across visits.
    @StoredSetting("novel.shelfSort") private var sort = NovelLibrary.ShelfSort.recent
    private var shelf: [NovelLibrary.ShelfBook] { NovelLibrary.sorted(NovelBookshelf.kept(store.shelf, hidingAudiobooks: hidesAudio), by: sort) }
    private var shown: [NovelLibrary.ShelfBook] {
        let all = shelf, audio = all.filter(\.book.isAudio).count
        // With one kind left the chips go, so its choice goes with them.
        let mixed = audio > 0 && audio < all.count
        var entries = all.filter { onlyAudio ? $0.book.isAudio : (!mixed || kind == .all || $0.book.isAudio == (kind == .audio)) }
        #if !os(tvOS)
        entries = picks.filter(entries, key: { $0.book.sourceKey }, updated: { $0.updated })
        #endif
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return entries }
        SourceNameMatch.warm(entries.flatMap { [$0.book.name, $0.book.author] })
        return entries.filter { SourceNameMatch.matches(typed, $0.book.name) || SourceNameMatch.matches(typed, $0.book.author) }
    }
    private var typedTitle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sourceSearchRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("Search for “%@”", typedTitle)).font(.body.weight(.medium)).lineLimit(1)
                Text(L10n.text("Searches all %lld switched-on audiobook sources.", store.audioSearchable.count))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.06)) }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    private var filtered: Bool {
        #if os(tvOS)
        false
        #else
        picks.filters
        #endif
    }
    #if !os(tvOS)
    private var sources: [String] {
        ReadingHistoryFilter.sourceKeys(store.shelf.filter { onlyAudio ? $0.book.isAudio : !(hidesAudio && $0.book.isAudio) }) { $0.book.sourceKey }
    }
    #endif
    var body: some View {
        let shown = shown
        let all = shelf
        let books = all.filter { !$0.book.isAudio }.count
        ScrollView {
            if !onlyAudio && books > 0 && books < all.count {
                ChipRow {
                    HStack(spacing: 10) {
                        Chip(title: L10n.text("All (%lld)", all.count), selected: kind == .all) { withAnimation(ContinuousMotion.rows) { kind = .all } }
                        Chip(title: "\(L10n.text("Books")) (\(books))", selected: kind == .books) { withAnimation(ContinuousMotion.rows) { kind = .books } }
                        Chip(title: "\(L10n.text("Audiobooks")) (\(all.count - books))", selected: kind == .audio) { withAnimation(ContinuousMotion.rows) { kind = .audio } }
                    }
                }
                .padding(.horizontal, Layout.gutter)
                .padding(.top, Layout.gutter)
                .tvFocusSection()
            }
            // The field above only filters this shelf; the same words can go on to the audiobook sources (#11219).
            if onlyAudio, !typedTitle.isEmpty, !store.audioSearchable.isEmpty {
                RouteLink { NovelSearchView(asked: typedTitle, onlyAudio: true) } label: { sourceSearchRow }
                    .tileButton()
                    .accessibilityIdentifier("novel.audiobooks.search")
                    .padding(.horizontal, Layout.gutter)
                    .padding(.top, Layout.gutter)
                    .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                    .tvFocusSection()
            }
            if shown.isEmpty && !query.isEmpty { EmptyResults.search(query) }
            // The audiobook sources themselves (#10045): they were only in Novels' explore picker, so this page had the
            // shelf and nothing to listen to next, on Apple TV too.
            if onlyAudio, query.isEmpty, !store.audioExplorable.isEmpty {
                ChipRow {
                    // Lazy: a list can hold thousands of sources.
                    LazyHStack(spacing: 10) {
                        ForEach(store.audioExplorable) { source in
                            RouteLink { NovelAudiobookSourcePage(source: source) } label: {
                                Label(ContentText.display(source.name), systemImage: "headphones")
                                    .font(.subheadline.weight(.medium)).lineLimit(1)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background { Capsule().fill(.primary.opacity(0.06)) }
                                    .contentShape(Capsule())
                            }
                            #if os(tvOS)
                            .glassPill()
                            #else
                            .buttonStyle(.plain)
                            #endif
                            .accessibilityIdentifier("novel.audiobooks.source." + source.key)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Layout.gutter)
                .padding(.top, Layout.gutter)
                .tvFocusSection()
            }
            #if !os(tvOS)
            ReadingFilterTags(picks: picks, name: store.name(of:)).padding(.top, Layout.gutter)
            if shown.isEmpty, query.isEmpty, picks.filters {
                EmptyResults(symbol: "line.3.horizontal.decrease", title: L10n.text("No Matches"), action: L10n.text("Show All"),
                             actionSymbol: "xmark") { withAnimation(ContinuousMotion.rows) { picks.showAll() } }
            }
            #endif
            if shown.isEmpty && query.isEmpty && onlyAudio && !filtered && store.audioExplorable.isEmpty {
                EmptyResults(symbol: "headphones", title: L10n.text("No Audiobooks Yet"),
                             message: L10n.text("Audiobooks you add to the Bookshelf from a book source appear here.")) { EmptyView() }
            }
            LazyVGrid(columns: NovelLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(shown) { entry in
                    #if os(tvOS)
                    NovelShelfBookLink(entry: entry, reading: $reading)
                    #else
                    NovelShelfBookLink(entry: entry, reading: $reading, ticked: picks.editing ? picks.selected.contains(entry.id) : nil) { tick(entry.id) }
                    #if os(iOS)
                    .background {
                        if picks.editing {
                            GeometryReader { geometry in
                                Color.clear.preference(key: SelectionFrames.self,
                                    value: [entry.id: geometry.frame(in: .named(Self.selectionSpace))])
                            }
                        }
                    }
                    #endif
                    #endif
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            #if os(iOS)
            .onPreferenceChange(SelectionFrames.self) { selectionFrames = $0 }
            .modifier(SwipeSelectionGesture(active: picks.editing, space: Self.selectionSpace,
                                            fallback: selectionSwipe(eligible: Set(shown.map(\.id))),
                                            changed: { selectionMoved(from: $0, to: $1, eligible: Set(shown.map(\.id))) }) {
                swipe = nil; ignoredSwipe = false
            })
            // Around the gesture too, which reads its places in it.
            .coordinateSpace(name: Self.selectionSpace)
            .onChange(of: swiping) { _, active in
                if !active { swipe = nil; ignoredSwipe = false }
            }
            .onChange(of: shown.map(\.id)) {
                // A new search or filter invalidates the hit targets for this drag.
                if swiping { swipe = nil; ignoredSwipe = true }
            }
            .onChange(of: picks.editing) {
                swipe = nil
                if swiping { ignoredSwipe = true }
            }
            #endif
        }
        .browseSearchable(text: $query, prompt: L10n.text("Title or author"))
        // The keyboard's Search with nothing here to show goes on to the audiobook sources (#11219).
        .onSearchSubmit {
            let title = typedTitle
            guard onlyAudio, !title.isEmpty, self.shown.isEmpty, !store.audioSearchable.isEmpty else { return }
            openRoute?(Route { AnyView(NovelSearchView(asked: title, onlyAudio: true)) })
        }
        .background { Backdrop() }
        .screenTitle(L10n.text(onlyAudio ? "Audiobooks" : "Bookshelf"))
        .shelfReader($reading)
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if picks.editing {
                    HStack(spacing: 14) {
                        ReadingFilterButton(picks: picks, sources: sources, name: store.name(of:))
                        Button(L10n.text("Done")) { picks.finish() }.accessibilityIdentifier("novel.shelf.done")
                    }
                } else {
                    HStack(spacing: 14) {
                        Menu {
                            Picker(L10n.text("Sort By"), selection: $sort) {
                                Text(L10n.text("Recently Read")).tag(NovelLibrary.ShelfSort.recent)
                                Text(L10n.text("Title")).tag(NovelLibrary.ShelfSort.title)
                                Text(L10n.text("Author")).tag(NovelLibrary.ShelfSort.author)
                                Text(L10n.text("Recently Added")).tag(NovelLibrary.ShelfSort.added)
                            }
                        } label: {
                            MenuIcon.toolbarImage("arrow.up.arrow.down")
                        }
                        .accessibilityLabel(L10n.text("Sort By"))
                        .accessibilityIdentifier("novel.shelf.sort")
                        ReadingFilterButton(picks: picks, sources: sources, name: store.name(of:))
                        Button(L10n.text("Edit")) { picks.editing = true }
                            .accessibilityIdentifier("novel.shelf.edit")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if picks.editing {
                ReadingSelectionBar(picks: picks, shown: shown.map(\.id), action: L10n.text("Remove %lld books", picks.selected.count),
                                    question: L10n.text("Remove %lld books from the Bookshelf?", picks.selected.count),
                                    confirm: L10n.text("Remove from Bookshelf")) {
                    withAnimation(ContinuousMotion.rows) { store.removeAll(store.shelf.filter { picks.selected.contains($0.id) }) }
                    picks.finish()
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: picks.editing)
        .onAppear { if startsEditing, !started { started = true; picks.editing = true } }
        // Not while a search is typed: books are ticked over several searches.
        .onChange(of: shown.map(\.id)) { _, ids in if query.isEmpty, !picks.selected.isEmpty { picks.keep(ids) } }
        .onChange(of: sources) { _, keys in picks.keepSource(among: keys) }
        #endif
    }

    #if !os(tvOS)
    private func tick(_ id: String) {
        #if os(iOS)
        if Date().timeIntervalSince(lastSwipe) < 0.3 { return }
        #endif
        picks.toggle(id)
    }
    #endif

    #if os(iOS)
    /// Begin with a horizontal swipe on a cover while choosing; a vertical drag remains a normal scroll.
    /// Once the direction has been chosen, every crossed cover has the starting cover's new tick state.
    private func selectionSwipe(eligible: Set<String>) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(Self.selectionSpace))
            .updating($swiping) { _, active, _ in active = true }
            .onChanged { value in
                let sideways = abs(value.translation.width) > abs(value.translation.height) * 1.4
                selectionMoved(from: value.startLocation, to: value.location, eligible: eligible, sideways: sideways)
            }
    }

    private func selectionMoved(from start: CGPoint, to point: CGPoint, eligible: Set<String>, sideways: Bool = true) {
        guard picks.editing, !ignoredSwipe else { return }
        if swipe == nil {
            guard sideways,
                  let id = selectionFrames.first(where: { $0.value.contains(start) })?.key else {
                ignoredSwipe = true
                return
            }
            swipe = HistorySwipeSelection(start: start, adding: !picks.selected.contains(id))
        }
        if var current = swipe {
            current.visit(point, frames: selectionFrames, eligible: eligible, selected: &picks.selected)
            swipe = current
            lastSwipe = Date()
        }
    }
    #endif
}

#if !os(tvOS)
/// The reader's settings reached from the Novels section instead of from inside a book (#7901). The panel that
/// normally holds them lives in the reader, so a saved value that crashes books on open also takes away the
/// only way to change it. The page turn and a reset stay within reach here while a book cannot be opened.
private struct NovelReaderSettingsSheet: View {
    @State private var store = NovelStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingReset = false

    var body: some View {
        NavigationStack {
            Form {
                #if os(iOS)
                // The effect turns need a finger on iPhone and iPad only, as its own picker already gates; offering
                // Curl on the Mac was a dead control that looked broken (#8138). Both settings read the same choice.
                if store.pageTurn == .pages {
                    Section(L10n.text("Page Turn")) {
                        Picker(L10n.text("Page Turn"), selection: $store.turnStyle) {
                            ForEach(NovelTurnStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                    }
                }
                #endif
                Section {
                    Button(L10n.text("Reset"), role: .destructive) { confirmingReset = true }
                        .accessibilityIdentifier("novel.settings.reset")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }
                }
            }
            .alert(L10n.text("Reset"), isPresented: $confirmingReset) {
                Button(L10n.text("Reset"), role: .destructive) { store.resetReaderSettings() }
                Button(L10n.text("Cancel"), role: .cancel) { }
            }
        }
        #if os(macOS)
        .frame(width: 400, height: 170)
        #endif
    }
}
#endif
