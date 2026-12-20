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

    init(selected: URL? = nil) { _selected = State(initialValue: selected) }
    /// Which feeds the chips show: all, the ones whose last refresh failed, or the ones turned off.
    @State private var feedFilter: FeedFilter = .all
    @State private var adding = false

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
    private var scopedUnread: Int { scopedFeeds.reduce(0) { $0 + ($1.unread ?? 0) } }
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

    var body: some View {
        Group {
            if store.feeds.isEmpty {
                // Reachable only after the last feed is removed here: with none subscribed Sources
                // has no RSS row, as it has no Manga or Novels without a source list.
                EmptyResults(symbol: "dot.radiowaves.up.forward", title: L10n.text("No RSS Feeds Yet"),
                             message: L10n.text("Paste an RSS or Atom feed address, or an OPML list, in Add a Source."),
                             action: L10n.text("Add a Source"), actionSymbol: "plus", fills: true) { openAdd() }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        headerRow
                        if let failure = store.failure {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if shown.isEmpty, store.loading {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                        } else if shown.isEmpty {
                            EmptyResults(symbol: "doc.text", title: L10n.text("No Articles Yet"),
                                         message: L10n.text("Articles from your feeds appear here after they refresh."))
                        } else {
                            ForEach(shown) { article in
                                RouteLink { FeedReaderView(article: article, feedTitle: store.title(of: article.feed)) } label: {
                                    ArticleRow(article: article, feedTitle: store.title(of: article.feed))
                                }
                                .glassRow()
                                .contextMenu {
                                    Button {
                                        store.setRead(!article.read, article: article)
                                    } label: {
                                        Label(article.read ? L10n.text("Mark as Unread") : L10n.text("Mark as Read"),
                                              menuIcon: article.read ? "circle" : "checkmark.circle")
                                    }
                                }
                                .accessibilityIdentifier("feed.article." + article.id)
                            }
                        }
                    }
                    .glassRowInsets()
                    .pageContainer()
                }
                #if os(iOS)
                .refreshable { await refreshSelected() }
                #endif
            }
        }
        .background { Backdrop() }
        .tabTitle(L10n.text("RSS"))
        #if !os(tvOS)
        .toolbar {
            ToolbarItemGroup {
                Button { Task { await refreshSelected() } } label: {
                    if !isRefreshing {
                        Image(systemName: "arrow.clockwise")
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
        #endif
        .task { await store.refreshStale() }
        // The list is read when the section first shows it or another feed is chosen; a feed chosen before it
        // was ever fetched (an OPML import's) is fetched then.
        .task(id: selected) {
            await store.show(selected, among: scopedAddresses, excludingOff: activeFilter == .all)
            if let feed = selectedFeed, feed.updated == nil { await store.refresh(feed) }
            #if DEBUG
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
        // The filter narrows the articles themselves, not only the picker: picking one, or a feed
        // entering or leaving its scope, re-reads the list.
        .task(id: selected == nil ? scopedAddresses : nil) {
            guard selected == nil else { return }
            await store.show(nil, among: scopedAddresses, excludingOff: activeFilter == .all)
        }
    }

    /// The picker at the top left and, on Apple TV (no toolbar), Refresh / Add / More beside it.
    /// On iPhone, iPad and Mac those three sit in the toolbar instead.
    private var headerRow: some View {
        HStack(spacing: 12) {
            feedPicker
            Spacer(minLength: 0)
            #if os(tvOS)
            Button { Task { await refreshSelected() } } label: {
                Label(L10n.text("Refresh"), systemImage: "arrow.clockwise")
            }
            .controlButton(prominent: true)
            .disabled(isRefreshing || !canRefresh)
            RouteLink { TVAddSourcePage() } label: {
                Label(L10n.text("Add a Source"), systemImage: "plus")
            }
            .controlButton()
            moreMenu.controlButton()
            #endif
        }
        .tvFocusSection()
    }

    /// All Feeds first, then each feed with its unread count, a warning mark while its last
    /// refresh failed, and Off while turned off. While a filter is on (from More, on All Feeds)
    /// only the feeds it keeps are listed, so a failed feed is one pick away from Turn Off or
    /// Remove. Feeds with an OPML folder are listed in a section per folder.
    private var feedPicker: some View {
        Menu {
            Button { selected = nil } label: {
                if selected == nil {
                    Label(allFeedsTitle, menuIcon: "checkmark")
                } else {
                    Text(allFeedsTitle)
                }
            }
            .accessibilityIdentifier("feed.all")
            // Feeds imported from an OPML list sit under their folder's name (#6688), Ungrouped last.
            ForEach(Array(feedGroups.enumerated()), id: \.offset) { _, group in
                if let title = group.folder ?? (feedGroups.count > 1 ? L10n.text("Ungrouped") : nil) {
                    Section(title) { ForEach(group.feeds) { feed in pickerRow(feed) } }
                } else {
                    ForEach(group.feeds) { feed in pickerRow(feed) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedFeed.map(pickerTitle) ?? allFeedsTitle)
                    .lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .controlButton()
        .accessibilityIdentifier("feed.picker")
    }

    private func pickerRow(_ feed: FeedSubscription) -> some View {
        Button { selected = feed.address } label: {
            if selected == feed.address {
                Label(pickerTitle(feed), menuIcon: "checkmark")
            } else {
                Text(pickerTitle(feed))
            }
        }
        .accessibilityIdentifier("feed.picker." + feed.address.absoluteString)
    }

    /// The feeds the picker lists, grouped by their OPML folder in first-seen order, the
    /// ungrouped last; one unlabelled group while no feed carries a folder.
    private var feedGroups: [(folder: String?, feeds: [FeedSubscription])] {
        let shown = store.feeds.filter(activeFilter.shows)
        guard shown.contains(where: { $0.folder != nil }) else { return [(nil, shown)] }
        var order: [String] = []
        var grouped: [String: [FeedSubscription]] = [:]
        var ungrouped: [FeedSubscription] = []
        for feed in shown {
            guard let folder = feed.folder else { ungrouped.append(feed); continue }
            if grouped[folder] == nil { order.append(folder) }
            grouped[folder, default: []].append(feed)
        }
        var groups = order.map { (folder: String?.some($0), feeds: grouped[$0] ?? []) }
        if !ungrouped.isEmpty { groups.append((nil, ungrouped)) }
        return groups
    }

    private func pickerTitle(_ title: String, unread: Int) -> String {
        unread > 0 ? "\(title) · \(unread)" : title
    }

    private func pickerTitle(_ feed: FeedSubscription) -> String {
        var title = pickerTitle(feed.title, unread: feed.unread ?? 0)
        if feed.needsAttention { title += " ⚠" }
        if !feed.isEnabled { title += " · " + L10n.text("Off") }
        return title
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

    /// The picked feed's actions; on All Feeds, Mark All as Read, the All / Couldn't refresh /
    /// Off filter, and a Remove Feed submenu naming every feed. Removing used to need picking the
    /// feed first and then finding Remove here, which read as "can't delete" from All Feeds (#7608).
    private var moreMenu: some View {
        Menu {
            if let feed = selectedFeed {
                Button { store.markAllRead(in: feed.address) } label: {
                    Label(L10n.text("Mark All as Read"), menuIcon: "checkmark.circle")
                }
                .disabled((feed.unread ?? 0) == 0)
                Button { store.setEnabled(feed, !feed.isEnabled) } label: {
                    Label(L10n.text(feed.isEnabled ? "Turn Off" : "Turn On"),
                          systemImage: feed.isEnabled ? "pause.circle" : "play.circle")
                }
                removeFeedItem(feed, title: L10n.text("Remove Feed"))
            } else {
                Button { store.markAllRead(in: nil, among: scopedAddresses) } label: {
                    Label(L10n.text("Mark All as Read"), menuIcon: "checkmark.circle")
                }
                .disabled(scopedUnread == 0)
                Menu {
                    ForEach(store.feeds) { feed in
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

/// One article in the list: unread articles lead with a dot and a semibold title, as mail does.
private struct ArticleRow: View {
    let article: FeedArticle
    let feedTitle: String
    #if os(tvOS)
    private let titleSize: CGFloat = 30, metaSize: CGFloat = 24
    #else
    private let titleSize: CGFloat = 17, metaSize: CGFloat = 13
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(article.read ? Color.clear : Brand.accent)
                .frame(width: 9, height: 9)
                .padding(.top, titleSize * 0.42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(article.item.title.isEmpty ? L10n.text("Untitled Article") : article.item.title)
                    .font(.system(size: titleSize, weight: article.read ? .regular : .semibold))
                    .foregroundStyle(article.read ? .secondary : .primary)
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
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(article.read ? L10n.text("Read") : L10n.text("Unread"))
    }

    private var meta: String {
        var parts = [feedTitle]
        if let author = article.item.author, !author.isEmpty { parts.append(author) }
        if let date = article.item.published ?? article.item.updated {
            parts.append(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
        return parts.joined(separator: " · ")
    }
}
