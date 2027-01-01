import SwiftUI
import TVCore

/// The RSS page (#6035), opened from Sources › RSS: every feed's articles together, newest first, with a picker
/// at the top left to narrow to one feed. Feeds are added with Add a Source, which recognises a feed or OPML
/// address like any other subscription; Sources lists RSS from the first feed.
struct FeedView: View {
    @Environment(Store.self) private var appStore
    @Environment(\.openRoute) private var openRoute
    @State private var store = FeedStore.shared
    /// The feed the list is narrowed to; nil is every feed together.
    @State private var selected: URL?
    /// Which feeds the chips show: all, the ones whose last refresh failed, or the ones turned off.
    @State private var feedFilter: FeedFilter = .all
    @State private var adding = false
    @State private var choosingFeed = false
    /// The older pages and categories of the script whose feed the page shows (`scriptFeed`).
    @State private var browser = FeedBrowser()
    @State private var categories: [TVCore.Category] = []
    /// The script's category on screen; nil is its own list.
    @State private var category: String?
    @State private var search = FeedSearch()
    @State private var query = ""
    /// Only the starred articles (#6881), until the page closes.
    @State private var starredOnly = false
    /// Starred Only's list has no older pages to ask a script for.
    @State private var noPages = FeedBrowser()
    /// The page lists the kept starred articles themselves, not the stars among a search's or a category's results.
    private var showsStarred: Bool { starredOnly && !isSearching && category == nil }

    enum FeedFilter: String, CaseIterable, Identifiable {
        case all, failed, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L10n.text("All")
            case .failed: L10n.text("Couldn't refresh")
            case .off: L10n.text("Off")
            }
        }
        /// Which feeds the picker lists under this filter.
        func shows(_ feed: FeedSubscription) -> Bool {
            switch self {
            case .all: true
            case .failed: feed.needsAttention
            case .off: !feed.isEnabled
            }
        }
    }
    @State private var removing: FeedSubscription?
    /// Feeds about to be removed together (all of them, one OPML folder's, or one filter's), awaiting confirmation.
    @State private var removingMany: FeedRemoval?

    private struct FeedRemoval: Identifiable {
        let id = UUID()
        let feeds: [FeedSubscription]
    }

    /// The All / Couldn't refresh / Off filter shows only while some feed needs attention or is off;
    /// without it every feed shows, so a filter left on Off doesn't empty the list once the last feed
    /// is turned back on.
    private var hasFilters: Bool { store.feeds.contains { $0.needsAttention || !$0.isEnabled } }
    private var activeFilter: FeedFilter { hasFilters ? feedFilter : .all }

    /// The feeds the article list, Refresh and Mark All as Read act on while no single feed is picked:
    /// the ones that are on under All (an off feed's articles leave the list), the ones the filter
    /// names under Couldn't refresh or Off.
    private var scopedFeeds: [FeedSubscription] {
        switch activeFilter {
        case .all: store.feeds.filter(\.isEnabled)
        case .failed, .off: store.feeds.filter(activeFilter.shows)
        }
    }
    private var scopedAddresses: Set<URL> { Set(scopedFeeds.map(\.address)) }
    private var scopedUnread: Int { FeedFolders.unread(feeds: scopedFeeds) }
    /// The picker says when a filter is narrowing All Feeds, and counts only the feeds it keeps.
    private var allFeedsTitle: String {
        let base = activeFilter == .all ? L10n.text("All Feeds")
            : L10n.text("All Feeds") + " · " + activeFilter.title
        return pickerTitle(base, unread: scopedUnread)
    }

    /// The chosen feed's articles, or the newest across every feed: `FeedStore` reads them for the list on screen.
    private var shown: [FeedArticle] { store.articles }
    private var selectedFeed: FeedSubscription? {
        selected.flatMap { address in store.feeds.first { $0.address == address } }
    }

    /// The one feed on screen, when a script makes it: the feed picked, or the only one there is.
    private var scriptFeed: FeedSubscription? {
        let feed = selectedFeed ?? (scopedFeeds.count == 1 ? scopedFeeds.first : nil)
        return feed?.isScript == true ? feed : nil
    }
    /// What `scriptFeed`'s list and categories depend on: another feed, or a refresh of this one.
    private struct ScriptState: Hashable { var feed: URL?, updated: Date? }
    private var scriptState: ScriptState { ScriptState(feed: scriptFeed?.address, updated: scriptFeed?.updated) }
    /// The feeds a search looks in.
    private var searchedFeeds: [FeedSubscription] { selectedFeed.map { [$0] } ?? scopedFeeds }
    private var isSearching: Bool { !search.words.isEmpty }

    /// The articles on screen: a search's, a category's, or the saved ones with the older pages after them.
    private var listed: [FeedArticle] {
        let all: [FeedArticle]
        if showsStarred { all = store.starred.filter { selected == nil || $0.feed == selected } }
        else if isSearching { all = search.articles }
        else if category != nil { all = browser.articles }
        else if browser.articles.isEmpty { all = shown }
        else {
            let saved = Set(shown.map(\.id))
            all = shown + browser.articles.filter { !saved.contains($0.id) }
        }
        return all.filter { store.lists($0) && (!starredOnly || store.isStarred($0)) }
    }
    private var pager: FeedBrowser { showsStarred ? noPages : isSearching ? search.browser : browser }
    private var isLoading: Bool { showsStarred ? false : isSearching ? search.busy : category != nil ? browser.busy : store.loading }

    private func open(_ id: String?, filters: [String: String]? = nil) {
        guard let feed = scriptFeed else { return }
        category = id
        guard let id else { return browser.reset(to: feed) }
        let choices = filters ?? CategoryFilter.initialChoices(categories.first { $0.id == id }?.filters ?? [])
        Task { await browser.load(.category(id, filters: choices), in: [feed]) }
    }

    /// The end of the list came on screen: the script's next page, or more of the saved articles.
    private func more() async {
        if showsStarred { return }
        if isSearching { await search.more() }
        else if browser.hasMore { await browser.loadMore(excluding: category == nil ? Set(shown.map(\.id)) : []) }
        else if category == nil { await store.showMore() }
    }

    var body: some View {
        Group {
            if store.feeds.isEmpty {
                // Reachable only after the last feed is removed here: with none subscribed Sources
                // has no RSS row, as it has no Manga or Novels without a source list.
                EmptyResults(symbol: "dot.radiowaves.up.forward", title: L10n.text("No RSS Feeds Yet"),
                             message: L10n.text("Paste an RSS or Atom feed address, an OPML list, or a feed script (JavaScript or Python), in Add a Source."),
                             action: L10n.text("Add a Source"), actionSymbol: "plus", fills: true) { openAdd() }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        headerRow
                        if !isSearching, !categories.isEmpty { categoryBar }
                        if let failure = store.failure {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        let list = listed
                        if list.isEmpty, isLoading {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                        } else if list.isEmpty, let error = pager.error {
                            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to load this source"), message: error,
                                         action: L10n.text("Try Again"), actionSymbol: "arrow.clockwise") { Task { await reload() } }
                        } else if list.isEmpty, starredOnly, !isLoading {
                            EmptyResults(symbol: "star", title: L10n.text("No Starred Articles"),
                                         message: L10n.text("Star an article from its long-press menu, and it shows here. Turn off Starred Only in the More menu to see everything."))
                        } else if list.isEmpty, store.unreadOnly, !isLoading {
                            EmptyResults(symbol: "checkmark.circle", title: L10n.text("No Unread Articles"),
                                         message: L10n.text("Everything here has been read. Turn off Unread Only in the More menu to see it all."))
                        } else if list.isEmpty, isSearching || category != nil {
                            EmptyResults(symbol: isSearching ? "magnifyingglass" : "doc.text", title: L10n.text("No Results"))
                        } else if list.isEmpty {
                            EmptyResults(symbol: "doc.text", title: L10n.text("No Articles Yet"),
                                         message: L10n.text("Articles from your feeds appear here after they refresh."))
                        } else {
                            FeedArticleRows(articles: list, browser: pager) { await more() }
                        }
                    }
                    .glassRowInsets()
                    .pageContainer()
                }
                #if os(iOS)
                .refreshable { await reload() }
                #endif
                #if !os(tvOS)
                .catalogSearchable(text: $query, prompt: L10n.text("Search"), endsWhenIdle: true)
                .onSearchSubmit { search.run(query, in: searchedFeeds, immediately: true) }
                .onChange(of: query) { _, text in search.run(text, in: searchedFeeds, immediately: false) }
                #endif
            }
        }
        .background { Backdrop() }
        .tabTitle(L10n.text("RSS"))
        #if !os(tvOS)
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await reload() } } label: {
                    if !isRefreshing {
                        Label(L10n.text("Refresh"), systemImage: "arrow.clockwise")
                    } else {
                        ProgressView().appControlSize(.small)
                    }
                }
                .disabled(isRefreshing || !canRefresh)
                .accessibilityLabel(L10n.text("Refresh"))
                .accessibilityIdentifier("feed.refresh")
                Button(action: openAdd) { Label(L10n.text("Add a Source"), systemImage: "plus") }
                    .accessibilityIdentifier("feed.add")
                moreMenu
            }
        }
        .sheet(isPresented: $adding) { AddSourceSheet() }
        .sheet(isPresented: $choosingFeed) { feedPickerPage.environment(appStore) }
        // Apple TV asks in the More menu instead: this page is pushed from Sources, and a dialog on a pushed page
        // hangs tvOS 27 (#272).
        .confirmationDialog(L10n.text("Remove “%@”", removing?.title ?? ""),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { feed in
            Button(L10n.text("Remove Feed"), role: .destructive) {
                if selected == feed.address { selected = nil }
                store.remove(feed)
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.text("Its saved articles and read state are removed too."))
        }
        .confirmationDialog(L10n.text("Remove %d feeds?", removingMany?.feeds.count ?? 0),
                            isPresented: Binding(get: { removingMany != nil }, set: { if !$0 { removingMany = nil } }),
                            titleVisibility: .visible, presenting: removingMany) { removal in
            Button(L10n.text("Remove"), role: .destructive) {
                if let selected, removal.feeds.contains(where: { $0.address == selected }) { self.selected = nil }
                store.remove(removal.feeds)
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.text("Their saved articles and read state are removed too."))
        }
        #endif
        .task { await store.refreshStale() }
        // The list is read when the section first shows it or another feed is chosen; a feed chosen before it
        // was ever fetched (an OPML import's) is fetched then.
        .task(id: selected) {
            await store.show(selected, among: scopedAddresses, excludingOff: activeFilter == .all)
            if let feed = selectedFeed, feed.updated == nil { await store.refresh(feed) }
            #if DEBUG
            // QA: `-qaFeedCategory <id>` opens a script's category, `-qaFeedSearch <words>` searches, and `-qaFeedPages <n>`
            // then loads that many more pages; the log's `feed.page` lines say what came.
            if let id = UserDefaults.standard.string(forKey: "qaFeedCategory") { try? await Task.sleep(for: .seconds(1)); open(id) }
            if let words = UserDefaults.standard.string(forKey: "qaFeedSearch") { search.run(words, in: searchedFeeds, immediately: true) }
            for _ in 0..<UserDefaults.standard.integer(forKey: "qaFeedPages") { try? await Task.sleep(for: .seconds(2)); await more() }
            // QA: `-qaFeedArticle 1` opens the first article, for the reader's screenshots.
            if UserDefaults.standard.bool(forKey: "qaFeedArticle"), let article = store.articles.first {
                let title = store.title(of: article.feed)
                openRoute?(Route { AnyView(FeedReaderView(article: article, feedTitle: title)) })
            }
            #endif
        }
        .onChange(of: store.feeds) { _, feeds in
            if let selected, !feeds.contains(where: { $0.address == selected }) { self.selected = nil }
        }
        .onChange(of: scriptState, initial: true) { old, new in
            categories = scriptFeed?.categories ?? []
            // A refresh keeps the category on screen; another feed starts from its own list, or its first category.
            if old.feed == new.feed, let category, categories.contains(where: { $0.id == category }) { return }
            category = nil
            browser.reset(to: scriptFeed)
            if scriptFeed?.categoriesOnly == true, let first = categories.first { open(first.id) }
        }
        .onChange(of: selected) { if isSearching { search.run(query, in: searchedFeeds, immediately: true) } }
        // The filter narrows the articles themselves, not only the picker: picking one, or a feed
        // entering or leaving its scope, re-reads the list.
        .task(id: selected == nil ? scopedAddresses : nil) {
            guard selected == nil else { return }
            await store.show(nil, among: scopedAddresses, excludingOff: activeFilter == .all)
        }
    }

    /// The script's categories as chips, its own list first, and the chosen one's filters, as a video source shows them.
    @ViewBuilder private var categoryBar: some View {
        ChipRow(scrollTo: category ?? "") {
            HStack(spacing: 8) {
                if scriptFeed?.categoriesOnly != true {
                    Chip(title: L10n.text("Latest"), selected: category == nil) { open(nil) }.id("")
                }
                ForEach(categories) { item in
                    Chip(title: item.name, selected: category == item.id) { open(item.id) }.id(item.id)
                }
            }.padding(.vertical, 4)
        }
        .tvFocusSection()
        .accessibilityIdentifier("feed.categories")
        if let current = categories.first(where: { $0.id == category }), !current.filters.isEmpty,
           case .category(_, let choices) = browser.request {
            CategoryFilterBar(filters: current.filters, choices: choices) { open(current.id, filters: $0) }
        }
    }

    /// The picker at the top left and, on Apple TV (no toolbar), Refresh / Add / More beside it.
    /// On iPhone, iPad and Mac those three sit in the toolbar instead.
    private var headerRow: some View {
        HStack(spacing: 12) {
            feedPicker
            Spacer(minLength: 0)
            #if os(tvOS)
            Button { Task { await reload() } } label: {
                Label(L10n.text("Refresh"), systemImage: "arrow.clockwise")
            }
            .controlButton(prominent: true)
            .disabled(isRefreshing || !canRefresh)
            RouteLink { TVFeedSearchPage(feeds: searchedFeeds) } label: {
                Label(L10n.text("Search"), systemImage: "magnifyingglass")
            }
            .controlButton()
            .accessibilityIdentifier("feed.search")
            RouteLink { TVAddSourcePage() } label: {
                Label(L10n.text("Add a Source"), systemImage: "plus")
            }
            .controlButton()
            moreMenu.controlButton()
            #endif
        }
        .tvFocusSection()
    }

    /// Keep the original picker menu when the visible feeds have no OPML folder.
    /// Only a grouped list needs a page whose folders can be folded.
    @ViewBuilder private var feedPicker: some View {
        let shown = store.feeds.filter(activeFilter.shows)
        if shown.contains(where: { $0.folder != nil }) {
            #if os(tvOS)
            // Pushed pages work on tvOS 27 where dialogs from a pushed page can hang (#272).
            RouteLink { feedPickerPage } label: { feedPickerLabel }
                .controlButton()
                .accessibilityIdentifier("feed.picker")
            #else
            Button { choosingFeed = true } label: { feedPickerLabel }
                .controlButton()
                .accessibilityIdentifier("feed.picker")
            #endif
        } else {
            Menu {
                Button { selected = nil } label: {
                    if selected == nil { Label(allFeedsTitle, menuIcon: "checkmark") }
                    else { Text(allFeedsTitle) }
                }
                .accessibilityIdentifier("feed.all")
                ForEach(shown) { feed in
                    Button { selected = feed.address } label: {
                        if selected == feed.address { Label(pickerTitle(feed), menuIcon: "checkmark") }
                        else { Text(pickerTitle(feed)) }
                    }
                    .accessibilityIdentifier("feed.picker." + feed.address.absoluteString)
                }
            } label: { feedPickerLabel }
            .controlButton()
            .accessibilityIdentifier("feed.picker")
        }
    }

    private var feedPickerLabel: some View {
        HStack(spacing: 6) {
            Text(selectedFeed.map(pickerTitle) ?? allFeedsTitle)
                .lineLimit(1)
            Image(systemName: "chevron.down").imageScale(.small)
        }
    }

    private var feedPickerPage: some View {
        FeedPickerPage(selected: $selected, filter: activeFilter, profileID: appStore.profile.id,
                       defaults: appStore.playbackDefaults)
    }

    private func pickerTitle(_ title: String, unread: Int) -> String {
        unread > 0 ? "\(title) · \(unread)" : title
    }

    private func pickerTitle(_ feed: FeedSubscription) -> String {
        FeedPickerPage.title(feed)
    }

    /// Refresh acts on what is picked: the filtered feeds on All Feeds, the one feed otherwise.
    private var isRefreshing: Bool {
        if let feed = selectedFeed { store.refreshing.contains(feed.address) } else { !store.refreshing.isEmpty }
    }
    /// Nothing to refresh while the Off filter is on: off feeds stay off until turned back on. A picked
    /// feed still refreshes by hand, off or not, as it did before.
    private var canRefresh: Bool {
        selectedFeed != nil || scopedFeeds.contains(where: \.isEnabled)
    }

    /// Refresh, pull to refresh and Try Again: what is on screen, from its first page.
    private func reload() async {
        if isSearching { search.run(search.words, in: searchedFeeds, immediately: true) }
        else if category != nil, let feed = scriptFeed { await browser.load(browser.request, in: [feed]) }
        else { await refreshSelected() }
    }

    private func refreshSelected() async {
        if let feed = selectedFeed { await store.refresh(feed) } else { await store.refreshAll(in: scopedFeeds) }
    }

    /// One feed's Remove item, confirmed the platform's way: a dialog off tvOS, asked again in a
    /// menu on it (see `body`). The label is "Remove Feed" for the picked feed, and the feed's own
    /// title inside All Feeds' Remove Feed submenu, where several feeds are listed.
    @ViewBuilder private func removeFeedItem(_ feed: FeedSubscription, title: String) -> some View {
        #if os(tvOS)
        Menu {
            Section(L10n.text("Its saved articles and read state are removed too.")) {
                Button(role: .destructive) {
                    if selected == feed.address { selected = nil }
                    store.remove(feed)
                } label: {
                    Label(L10n.text("Remove Feed"), menuIcon: "trash")
                }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
        } label: {
            Label(title, menuIcon: "trash")
        }
        .accessibilityIdentifier("feed.remove." + feed.address.absoluteString)
        #else
        Button(role: .destructive) { removing = feed } label: {
            Label(title, menuIcon: "trash")
        }
        .accessibilityIdentifier("feed.remove." + feed.address.absoluteString)
        #endif
    }

    /// Removing several feeds at once, confirmed the same way as one: every feed, one OPML
    /// folder's, or one filter's — the way back out of an OPML import that brought in thousands
    /// (#8364), and out of the dead feeds such an import leaves behind (#8876).
    @ViewBuilder private func removeManyItem(_ feeds: [FeedSubscription], title: String) -> some View {
        #if os(tvOS)
        Menu {
            Section(L10n.text("Their saved articles and read state are removed too.")) {
                Button(role: .destructive) {
                    if let selected, feeds.contains(where: { $0.address == selected }) { self.selected = nil }
                    store.remove(feeds)
                } label: {
                    Label(L10n.text("Remove"), menuIcon: "trash")
                }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
        } label: {
            Label(title, menuIcon: "trash")
        }
        #else
        Button(role: .destructive) { removingMany = FeedRemoval(feeds: feeds) } label: {
            Label(title, menuIcon: "trash")
        }
        #endif
    }

    /// The OPML folders with more than one feed in them, in first-seen order, for removing a
    /// folder's feeds together; a folder holding every feed is Remove All under another name.
    private var removableFolders: [(folder: String, feeds: [FeedSubscription])] {
        var order: [String] = []
        var grouped: [String: [FeedSubscription]] = [:]
        for feed in store.feeds {
            guard let folder = feed.folder else { continue }
            if grouped[folder] == nil { order.append(folder) }
            grouped[folder, default: []].append(feed)
        }
        return order.compactMap { folder in
            let feeds = grouped[folder] ?? []
            return feeds.count > 1 && feeds.count < store.feeds.count ? (folder, feeds) : nil
        }
    }

    /// The Couldn't refresh and Off filters with more than one feed under them, for removing a
    /// filter's feeds together: an OPML import of hundreds leaves its dead feeds under Couldn't
    /// refresh, and picking them out one by one is the complaint in #8876. A filter holding
    /// every feed is Remove All under another name, and one feed is the list below.
    private var removableFilters: [(filter: FeedFilter, feeds: [FeedSubscription])] {
        [FeedFilter.failed, .off].compactMap { filter in
            let feeds = store.feeds.filter(filter.shows)
            return feeds.count > 1 && feeds.count < store.feeds.count ? (filter, feeds) : nil
        }
    }

    /// The picked feed's actions; on All Feeds, Mark All as Read, the All / Couldn't refresh /
    /// Off filter, and a Remove Feed submenu naming the feeds the filter keeps, with removing
    /// all of them, one folder's, or one filter's together at its top. Removing used to need
    /// picking the
    /// feed first and then finding Remove here, which read as "can't delete" from All Feeds (#7608).
    private var moreMenu: some View {
        Menu {
            Button { store.unreadOnly.toggle() } label: {
                if store.unreadOnly {
                    Label(L10n.text("Unread Only"), menuIcon: "checkmark")
                } else {
                    Label(L10n.text("Unread Only"), menuIcon: "circle")
                }
            }
            .accessibilityIdentifier("feed.unreadOnly")
            Button {
                starredOnly.toggle()
                if starredOnly { Task { await store.loadStarred() } }
            } label: {
                if starredOnly {
                    Label(L10n.text("Starred Only"), menuIcon: "checkmark")
                } else {
                    Label(L10n.text("Starred Only"), menuIcon: "star")
                }
            }
            .accessibilityIdentifier("feed.starredOnly")
            Divider()
            if let feed = selectedFeed {
                Button { store.markAllRead(in: feed.address, listed: browser.articles) } label: {
                    Label(L10n.text("Mark All as Read"), menuIcon: "checkmark.circle")
                }
                .disabled((feed.unread ?? 0) == 0 && browser.articles.allSatisfy(store.isRead))
                Button { store.setEnabled(feed, !feed.isEnabled) } label: {
                    Label(L10n.text(feed.isEnabled ? "Turn Off" : "Turn On"),
                          systemImage: feed.isEnabled ? "pause.circle" : "play.circle")
                }
                removeFeedItem(feed, title: L10n.text("Remove Feed"))
            } else {
                Button { store.markAllRead(in: nil, among: scopedAddresses, listed: browser.articles) } label: {
                    Label(L10n.text("Mark All as Read"), menuIcon: "checkmark.circle")
                }
                .disabled(scopedUnread == 0 && browser.articles.allSatisfy(store.isRead))
                Menu {
                    if store.feeds.count > 1 {
                        removeManyItem(store.feeds, title: L10n.text("Remove All Feeds (%d)", store.feeds.count))
                        ForEach(removableFolders, id: \.folder) { group in
                            removeManyItem(group.feeds, title: L10n.text("Remove “%@” Feeds (%d)", group.folder, group.feeds.count))
                        }
                        ForEach(removableFilters, id: \.filter) { group in
                            removeManyItem(group.feeds, title: L10n.text("Remove “%@” Feeds (%d)", group.filter.title, group.feeds.count))
                        }
                        Divider()
                    }
                    // Under a filter, the feeds it keeps, as the picker lists them: with hundreds
                    // imported, naming every feed here buried the ones the filter had picked out.
                    ForEach(store.feeds.filter(activeFilter.shows)) { feed in
                        removeFeedItem(feed, title: feed.title)
                    }
                } label: {
                    Label(L10n.text("Remove Feed"), menuIcon: "trash")
                }
                .accessibilityIdentifier("feed.remove")
                if hasFilters {
                    Section {
                        ForEach(FeedFilter.allCases) { kind in
                            Button { feedFilter = kind } label: {
                                if feedFilter == kind {
                                    Label(kind.title, menuIcon: "checkmark")
                                } else {
                                    Text(kind.title)
                                }
                            }
                            .accessibilityIdentifier("feed.filter." + kind.rawValue)
                        }
                    }
                }
            }
        } label: {
            Label(L10n.text("More"), systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("feed.more")
    }

    private func openAdd() {
        appStore.importError = nil
        #if os(tvOS)
        openRoute?(Route { AnyView(TVAddSourcePage()) })
        #else
        adding = true
        #endif
    }
}

/// The group controls affect only this picker, never the set of feeds read by All Feeds. Group headers
/// show the aggregate count even while closed, including the feeds shown under the selected filter.
private struct FeedPickerPage: View {
    @Environment(Store.self) private var appStore
    @Environment(\.dismiss) private var dismiss
    @State private var store = FeedStore.shared
    @Binding var selected: URL?
    let filter: FeedView.FeedFilter
    let profileID: String
    let defaults: UserDefaults
    @State private var collapsed: [String] = []
    #if !os(tvOS)
    /// The feed a swipe asked to remove, confirmed the same way as the More menu's Remove Feed (#10907).
    @State private var removing: FeedSubscription?
    #endif

    private var groups: [FeedFolders.Group] {
        FeedFolders.groups(feeds: store.feeds.filter(filter.shows))
    }
    private var allGroups: [FeedFolders.Group] {
        FeedFolders.groups(feeds: store.feeds)
    }
    private var allFeedsTitle: String {
        let base = filter == .all ? L10n.text("All Feeds") : L10n.text("All Feeds") + " · " + filter.title
        let feeds = store.feeds.filter { filter == .all ? $0.isEnabled : filter.shows($0) }
        let unread = FeedFolders.unread(feeds: feeds)
        return unread > 0 ? "\(base) · \(unread)" : base
    }

    var body: some View {
        let visible = groups
        Group {
            #if os(tvOS)
            TVSettingsListPage(symbol: "dot.radiowaves.up.forward", title: L10n.text("RSS")) {
                LazyVStack(alignment: .leading, spacing: 8) { rows(visible) }
                    .frame(maxWidth: Layout.settingsWidth).frame(maxWidth: .infinity)
            }
            #else
            MusicSheet(title: L10n.text("RSS"), symbol: "dot.radiowaves.up.forward") {
                List { rows(visible) }
                    .listStyle(.plain)
            }
            #endif
        }
        .onAppear {
            if appStore.profile.id == profileID {
                collapsed = FeedFolders.load(defaults: defaults, among: allGroups)
            }
        }
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Remove “%@”", removing?.title ?? ""),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { feed in
            Button(L10n.text("Remove Feed"), role: .destructive) {
                guard appStore.profile.id == profileID else { return }
                if selected == feed.address { selected = nil }
                store.remove(feed)
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.text("Its saved articles and read state are removed too."))
        }
        #endif
    }

    @ViewBuilder private func rows(_ groups: [FeedFolders.Group]) -> some View {
        pickRow(nil, title: allFeedsTitle).accessibilityIdentifier("feed.all")
        ForEach(groups) { group in
            // A list without any OPML folders is unchanged: no extra level to open.
            if group.folder == nil, groups.count == 1 {
                ForEach(group.feeds) { feed in feedRow(feed) }
            } else {
                folderRow(group)
                if !collapsed.contains(group.id) {
                    ForEach(group.feeds) { feed in feedRow(feed, indented: true) }
                }
            }
        }
    }

    private func folderRow(_ group: FeedFolders.Group) -> some View {
        let closed = collapsed.contains(group.id)
        let name = group.folder ?? L10n.text("Ungrouped")
        let count = L10n.text("%lld unread", group.unread)
        return Button {
            // The sheet/route may still be closing during a profile switch; don't write on its behalf.
            guard appStore.profile.id == profileID else { return }
            withAnimation(.smooth) {
                collapsed = FeedFolders.toggle(group.id, collapsed: collapsed, among: allGroups, defaults: defaults)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: closed ? "chevron.right" : "chevron.down").imageScale(.small)
                    .frame(width: 20)
                Text(name).fontWeight(.semibold).lineLimit(2)
                Spacer(minLength: 8)
                Text(count).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .glassRow()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text(count + " · " + L10n.text(closed ? "Collapsed" : "Expanded")))
        .accessibilityIdentifier("feed.folder." + group.id)
    }

    private func feedRow(_ feed: FeedSubscription, indented: Bool = false) -> some View {
        // The order feeds are listed in is the viewer's to change (#11200): one place at a time
        // among the feeds in the same folder, from the row's menu.
        let peers = store.feeds.filter { $0.folder == feed.folder }
        let place = peers.firstIndex(where: { $0.address == feed.address }) ?? 0
        return pickRow(feed.address, title: Self.title(feed), indented: indented)
            .contextMenu {
                if place > 0 {
                    Button { withAnimation(ContinuousMotion.rows) { store.move(feed, by: -1) } } label: {
                        Label(L10n.text("Move Up"), menuIcon: "arrow.up")
                    }
                }
                if place < peers.count - 1 {
                    Button { withAnimation(ContinuousMotion.rows) { store.move(feed, by: 1) } } label: {
                        Label(L10n.text("Move Down"), menuIcon: "arrow.down")
                    }
                }
            }
            #if !os(tvOS)
            // Swipe left to remove, as the radio stations' rows do (#10907); the same confirmation as the
            // More menu's Remove Feed stands between the swipe and the removal.
            .swipeActions {
                Button {
                    guard appStore.profile.id == profileID else { return }
                    removing = feed
                } label: {
                    Label(L10n.text("Remove Feed"), systemImage: "trash")
                }
                // Red without the role: the role slides the row away before the question is answered.
                .tint(.red)
                .accessibilityIdentifier("feed.picker.remove." + feed.address.absoluteString)
            }
            #endif
            .accessibilityIdentifier("feed.picker." + feed.address.absoluteString)
    }

    private func pickRow(_ address: URL?, title: String, indented: Bool = false) -> some View {
        Button {
            guard appStore.profile.id == profileID,
                  address == nil || store.feeds.contains(where: { $0.address == address }) else { return }
            selected = address
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Text(title).lineLimit(2)
                Spacer(minLength: 8)
                if selected == address {
                    Image(systemName: "checkmark").foregroundStyle(Brand.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, indented ? 28 : 0)
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .glassRow()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityAddTraits(selected == address ? .isSelected : [])
    }

    static func title(_ feed: FeedSubscription) -> String {
        var title = feed.title
        if let unread = feed.unread, unread > 0 { title += " · \(unread)" }
        if feed.needsAttention { title += " ⚠" }
        if !feed.isEnabled { title += " · " + L10n.text("Off") }
        return title
    }
}

/// The articles of a list, then its end: the next page loads as the last article comes on screen, as a video source's
/// does; a page that failed waits for Try Again.
private struct FeedArticleRows: View {
    let articles: [FeedArticle]
    let browser: FeedBrowser
    let more: () async -> Void
    @State private var store = FeedStore.shared

    var body: some View {
        let last = articles.last?.id
        ForEach(articles) { article in
            let read = store.isRead(article)
            RouteLink { FeedReaderView(article: article, feedTitle: store.title(of: article.feed)) } label: {
                ArticleRow(article: article, read: read, starred: store.isStarred(article), feedTitle: store.title(of: article.feed))
            }
            .glassRow()
            .contextMenu {
                Button {
                    store.setRead(!read, article: article)
                } label: {
                    Label(read ? L10n.text("Mark as Unread") : L10n.text("Mark as Read"),
                          menuIcon: read ? "circle" : "checkmark.circle")
                }
                Button {
                    store.setStarred(!store.isStarred(article), article: article)
                } label: {
                    Label(store.isStarred(article) ? L10n.text("Unstar") : L10n.text("Star"),
                          menuIcon: store.isStarred(article) ? "star.slash" : "star")
                }
            }
            .accessibilityIdentifier("feed.article." + article.id)
            .onAppear {
                guard article.id == last, browser.moreError == nil else { return }
                Task { await more() }
            }
        }
        if let message = browser.moreError ?? browser.error {
            VStack(spacing: 12) {
                Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if browser.moreError != nil {
                    Button(L10n.text("Try Again")) { Task { await more() } }
                        .controlButton()
                        .accessibilityIdentifier("feed.more.retry")
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16).tvFocusSection()
        } else if browser.loadingMore || browser.busy {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        } else if browser.hasMore {
            Button(L10n.text("Load More")) { Task { await more() } }
                .controlButton()
                .frame(maxWidth: .infinity).padding(.vertical, 16).tvFocusSection()
                .accessibilityIdentifier("feed.loadMore")
        }
    }
}

#if os(tvOS)
/// Search on Apple TV: a page of its own, so the RSS page doesn't open on the keyboard.
private struct TVFeedSearchPage: View {
    let feeds: [FeedSubscription]
    @State private var search = FeedSearch()
    @State private var query = ""

    private var pending: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if !pending.isEmpty, pending != search.words {
                    SearchQueryButton(query: pending) { search.run(pending, in: feeds, immediately: true) }
                }
                let list = search.articles
                if !list.isEmpty {
                    FeedArticleRows(articles: list, browser: search.browser) { await search.more() }
                } else if search.busy {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                } else if let error = search.browser.error {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to load this source"), message: error)
                } else if !search.words.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"))
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .catalogSearchable(text: $query, prompt: L10n.text("Search"))
        .onSearchSubmit { search.run(query, in: feeds, immediately: true) }
        .background { Backdrop() }
        .screenTitle(L10n.text("RSS"))
    }
}
#endif

/// One article in the list: unread articles lead with a dot and a semibold title, as mail does.
private struct ArticleRow: View {
    let article: FeedArticle
    let read: Bool
    var starred = false
    let feedTitle: String
    #if os(tvOS)
    private let titleSize: CGFloat = 30, metaSize: CGFloat = 24
    #else
    private let titleSize: CGFloat = 17, metaSize: CGFloat = 13
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(read ? Color.clear : Brand.accent)
                .frame(width: 9, height: 9)
                .padding(.top, titleSize * 0.42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(article.item.title.isEmpty ? L10n.text("Untitled Article") : article.item.title)
                    .font(.system(size: titleSize, weight: read ? .regular : .semibold))
                    .foregroundStyle(read ? .secondary : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(meta)
                    .font(.system(size: metaSize)).foregroundStyle(.secondary).lineLimit(1)
                if let summary = article.item.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: metaSize)).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            if starred {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(read ? L10n.text("Read") : L10n.text("Unread"))
    }

    private var meta: String {
        var parts = [feedTitle]
        if let author = article.item.author, !author.isEmpty { parts.append(author) }
        if let date = article.item.published ?? article.item.updated {
            parts.append(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(L10n.locale)))
        }
        return parts.joined(separator: " · ")
    }
}
